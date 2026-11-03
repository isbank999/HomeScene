import Foundation
import Combine

struct BindingPoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var control: ControlID
    var x: Float
    var y: Float
    var z: Float
    // Explicit per-installation mapping; the scan's original HomeKit target stays intact.
    var positionNeedsReview: Bool?
    var localControls: [String: ControlID]?
    func resolvedControl(contextID: String) -> ControlID { localControls?[contextID] ?? control }
}
/// Describes the saved model, not whether RoomPlan supplied semantic metadata.
/// A missing value preserves the meaning and encoding of existing parametric scenes.
enum SceneCaptureRepresentation: String, Codable {
    case solidMesh
}
struct SceneDocument: Codable {
    var schemaVersion = 1
    var id = UUID()  // A new scan gets a NEW identity and no old bindings.
    var modelFile = "room.usdz"
    var points: [BindingPoint] = []
    var geometry: ScanGeometry?
    var review: ScanReview?
    var assets: SceneAssetDigests?
    var scanCapture: ScanAppearanceCapture?
    var origin: SceneOrigin?
    var catalog: SceneObjectCatalog?
    var appearance: SceneAppearanceLayer?
    var previousScanReview: ScanReview?
    var previousScanAppearance: SceneAppearanceLayer?
    var captureRepresentation: SceneCaptureRepresentation? = nil
    /// Schema 7: actual surface scan saved while semantic processing was unavailable.
    var solidCapture: SolidScanSidecar? = nil
    /// A real mesh can receive markers immediately. Parametric rooms retain
    /// their existing structure check; neither path approves old marker poses.
    var allowsDevicePlacement: Bool { captureRepresentation == .solidMesh || review?.acceptedAt != nil }
}
@MainActor
final class SceneStore: ObservableObject {
    var importStageDirectory: URL?
    var packageImportTicket:UUID?
    @Published var packageBusy=false
    @Published var pendingImport: PreparedSceneImport?
    @Published var document = SceneDocument()
    @Published var modelURL: URL?
    @Published var error: String?
    let directory: URL
    init(directory: URL? = nil, createDirectory:Bool = true) {
        self.directory = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scene", isDirectory: true)
        do {
            if createDirectory { try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true) }
            let url = self.directory.appendingPathComponent("scene.json")
            if FileManager.default.fileExists(atPath: url.path) {
                let decoded = try JSONDecoder().decode(SceneDocument.self, from: Data(contentsOf: url)).validated()
                document = decoded
                let model = self.directory.appendingPathComponent(decoded.modelFile)
                if FileManager.default.fileExists(atPath: model.path) { modelURL = model }
                else { self.error = "场景模型文件缺失，请重新扫描或复制完整场景目录" }
            }
        } catch { self.error = error.localizedDescription }
    }
    // Commit the manifest before publishing a new scan to the viewer.
    func installScan(modelFile: String, geometry: ScanGeometry? = nil, scanCapture: ScanAppearanceCapture? = nil, captureRepresentation: SceneCaptureRepresentation? = nil) throws {
        guard !modelFile.isEmpty, URL(fileURLWithPath: modelFile).lastPathComponent == modelFile,
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(modelFile).path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard geometry?.isValid ?? true else { throw CocoaError(.fileReadCorruptFile) }
        var next = SceneDocument(modelFile: modelFile, geometry: geometry, review: geometry == nil ? nil : ScanReview())
        next.captureRepresentation = captureRepresentation
        let scan = directory.appendingPathComponent(modelFile + ".json")
        if FileManager.default.fileExists(atPath: scan.path) {
            let assets = try SceneAssetDigests(modelURL: directory.appendingPathComponent(modelFile), scanURL: scan)
            next.assets = assets
            let scanData=try Data(contentsOf:scan)
            if let solid=try? SolidScanSidecar.read(scanData) {
                guard captureRepresentation == .solidMesh,geometry == nil else { throw SceneTransferError.invalidScan }
                next.solidCapture=solid
            } else {
                next.catalog = try SceneObjectCatalog.read(scanData, sceneID: next.id, assets: assets)
                next.appearance = SceneAppearanceLayer(sceneID: next.id, scanDigest: assets.scan)
            }
            if var capture=scanCapture {
                capture.roomSceneID=next.id;capture.scanDigest=assets.scan
                if let raw=try JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any],let origin=raw["referenceOriginTransform"] as? [Double],ScanReferenceFrame.validTransform(origin) { capture.referenceOriginTransform=origin }
                next.scanCapture=capture
            }
        }
        next = try next.normalizedSchemaVersion().validated()
        try archiveCurrentScene()
        try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("scene.json"), options: .atomic)
        document = next
        modelURL = directory.appendingPathComponent(modelFile)
        error = nil
    }
    func bind(_ control: ControlID, x: Float, y: Float, z: Float, contextID: String? = nil) {
        guard modelURL == nil || document.allowsDevicePlacement else { error = "请先确认房间户型再保存设备绑定"; return }
        guard x.isFinite, y.isFinite, z.isFinite else { error = "坐标必须为有限数值"; return }
        var next = document
        if let index = next.points.firstIndex(where: { $0.resolvedControl(contextID: contextID ?? "") == control }) {
            next.points[index].x = x; next.points[index].y = y; next.points[index].z = z; next.points[index].positionNeedsReview = nil
        } else { next.points.append(BindingPoint(control: control, x: x, y: y, z: z)) }
        commit(next)
    }
    @discardableResult func mapExistingPoint(_ pointID: UUID, to target: ControlID, contextID: String) -> Bool {
        guard UUID(uuidString: contextID) != nil,
              let index = document.points.firstIndex(where: { $0.id == pointID }) else {
            error = "当前标记或本机映射上下文无效"; return false
        }
        guard !document.points.contains(where: { $0.id != pointID && $0.resolvedControl(contextID: contextID) == target }) else {
            error = "该控制点已对应另一个标记，请选择正确的灯具服务"; return false
        }
        var next = document
        if next.points[index].localControls == nil { next.points[index].localControls = [:] }
        next.points[index].localControls?[contextID] = target
        return commit(next)
    }
    func attachGeometry(_ geometry: ScanGeometry) {
        guard geometry.isValid else { error = "扫描尺寸缺失或无效，请重新扫描"; return }
        var next = document
        next.geometry = geometry
        next.review = ScanReview()
        commit(next)
    }
    func setMeasurement(wallID: UUID, length: Double?, height: Double?) {
        guard document.geometry?.walls.contains(where: { $0.id == wallID }) == true,
              length.map({ $0.isFinite && $0 > 0 }) ?? true,
              height.map({ $0.isFinite && $0 > 0 }) ?? true else { error = "实测尺寸必须为大于零的有限数值"; return }
        var next = document
        var review = next.review ?? ScanReview()
        review.measurements[wallID.uuidString] = WallMeasurement(length: length, height: height)
        next.review = review
        commit(next)
    }
    func setUniformHeight(_ height: Double?) {
        guard height.map({ $0.isFinite && $0 > 0 }) ?? true else { error = "层高必须为大于零的有限数值"; return }
        var next = document
        var review = next.review ?? ScanReview()
        review.uniformHeight = height
        next.review = review
        commit(next)
    }
    func setStructureChecked(_ checked: Bool) {
        var next = document
        var review = next.review ?? ScanReview()
        review.structureChecked = checked
        review.acceptedAt = nil
        next.review = review
        commit(next)
    }
    func acceptScan() -> Bool {
        guard let geometry = document.geometry, var review = document.review, review.canAccept(geometry) else {
            error = "请先核对并确认墙、转角、门、窗和开口；实测尺寸可稍后填写"; return false
        }
        review.acceptedAt = Date()
        var next = document
        next.review = review
        return commit(next)
    }
    @discardableResult func commit(_ next: SceneDocument) -> Bool {
        do {
            let validated = try next.normalizedSchemaVersion().validated()
            try JSONEncoder().encode(validated).write(to: directory.appendingPathComponent("scene.json"), options: .atomic)
            document = validated
            error = nil
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func delete(_ point: BindingPoint) {
        var next = document
        next.points.removeAll { $0.id == point.id }
        commit(next)
    }
    var exportFiles: [URL] {
        guard let modelURL else { return [] }
        return [directory.appendingPathComponent("scene.json"), modelURL,
                directory.appendingPathComponent(document.modelFile + ".json")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

extension SceneStore {
    var rescanRevision:String? {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(document)).map(ScanReferenceFrame.hash)
    }
    /// A rescan is staged independently; this is the only operation that replaces the live model.
    func replaceWithRescan(_ draft:SceneStore,expectedRevision:String) throws {
        guard rescanRevision == expectedRevision,modelURL != nil,draft.directory != directory,
              let raw=try? Data(contentsOf:directory.appendingPathComponent("scene.json")),
              let disk=try? JSONDecoder().decode(SceneDocument.self,from:raw) else { throw SceneTransferError.invalidManifest }
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        guard ScanReferenceFrame.hash(try encoder.encode(disk)) == expectedRevision,
              let draftModel=draft.modelURL else { throw SceneTransferError.invalidManifest }
        var next=try draft.document.validated()
        let actual=try SceneAssetDigests(modelURL:draftModel,scanURL:draft.directory.appendingPathComponent(next.modelFile+".json"))
        guard next.assets?.model == actual.model,next.assets?.scan == actual.scan else { throw SceneTransferError.invalidModel }
        next.id=document.id
        next.points=document.points.map { point in var copy=point;copy.positionNeedsReview=true;return copy }
        if let solid=next.solidCapture {
            guard try SolidScanSidecar.read(Data(contentsOf:draft.directory.appendingPathComponent(next.modelFile+".json"))) == solid else { throw SceneTransferError.invalidScan }
            next.catalog=nil;next.appearance=nil
        } else {
            next.catalog=try SceneObjectCatalog.read(Data(contentsOf:draft.directory.appendingPathComponent(next.modelFile+".json")),sceneID:next.id,assets:actual)
            next.appearance=SceneAppearanceLayer(sceneID:next.id,scanDigest:actual.scan)
        }
        next.previousScanReview=document.review
        next.previousScanAppearance=document.appearance
        next.review=next.geometry == nil ? nil:ScanReview();next.review?.uniformHeight=document.review?.uniformHeight
        next.scanCapture?.roomSceneID=next.id
        next=try next.normalizedSchemaVersion().validated()
        let name="room-rescan-\(UUID()).usdz"
        let model=directory.appendingPathComponent(name),scan=directory.appendingPathComponent(name+".json")
        do {
            try FileManager.default.copyItem(at:draftModel,to:model)
            try FileManager.default.copyItem(at:draft.directory.appendingPathComponent(next.modelFile+".json"),to:scan)
            let copied=try SceneAssetDigests(modelURL:model,scanURL:scan)
            guard copied.model == actual.model,copied.scan == actual.scan else { throw SceneTransferError.invalidModel }
            next.modelFile=name
            try archiveCurrentScene()
            try JSONEncoder().encode(next).write(to:directory.appendingPathComponent("scene.json"),options:.atomic)
            document=next;modelURL=model;error=nil
        } catch {
            try? FileManager.default.removeItem(at:model);try? FileManager.default.removeItem(at:scan);throw error
        }
    }
}

import Foundation
import CryptoKit

struct SceneAssetDigests: Codable {
    let model: String
    let scan: String
    init(model:String,scan:String) { self.model=model;self.scan=scan }
    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let count=try autoreleasepool { () throws -> Int in
                guard let data=try handle.read(upToCount:1_048_576),!data.isEmpty else { return 0 }
                hasher.update(data:data);return data.count
            }
            if count==0 { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    init(modelURL: URL, scanURL: URL) throws {
        model = try Self.hash(modelURL)
        scan = try Self.hash(scanURL)
    }
}
struct PreparedSceneImport: Identifiable {
    let id = UUID()
    let document: SceneDocument
    let directory: URL
    var modelURL: URL { directory.appendingPathComponent(document.modelFile) }
}

extension SceneDocument {
    func preservingLocalMapping(from current: SceneDocument, contextID: String?) throws -> SceneDocument {
        var next = try validated()
        if let contextID, next.id == current.id {
            for index in next.points.indices {
                if let target = current.points.first(where: { $0.id == next.points[index].id })?.localControls?[contextID] {
                    if next.points[index].localControls == nil { next.points[index].localControls = [:] }
                    next.points[index].localControls?[contextID] = target
                }
            }
        }
        return try next.validated()
    }
    func resolvedPoints(contextID: String) -> [BindingPoint] {
        points.filter { $0.positionNeedsReview != true }.map { point in
            var copy = point
            copy.control = point.resolvedControl(contextID: contextID)
            return copy
        }
    }
    var requiresSchemaVersion2: Bool {
        (appearance?.overrides.contains { $0.texture != nil } ?? false)
            || (previousScanAppearance?.overrides.contains { $0.texture != nil } ?? false)
    }
    /// Only edit/save paths may advance or lower a supported document version.
    /// Import validation deliberately rejects a new feature disguised as an old format.
    func normalizedSchemaVersion() -> SceneDocument {
        var result = self
        if (1...7).contains(schemaVersion) { result.schemaVersion = solidCapture != nil ? 7 : captureRepresentation != nil ? 6 : origin?.plan?.hasOpeningFixtures == true ? 5 : origin?.plan?.hasInteriorEdits == true ? 4 : origin?.plan != nil ? 3 : requiresSchemaVersion2 ? 2 : 1 }
        return result
    }
    func validated() throws -> SceneDocument {
        guard (1...7).contains(schemaVersion), schemaVersion >= 2 || !requiresSchemaVersion2,
              schemaVersion >= 3 || origin?.plan == nil,
              schemaVersion >= 4 || origin?.plan?.hasInteriorEdits != true,
              schemaVersion >= 5 || origin?.plan?.hasOpeningFixtures != true,
              schemaVersion >= 6 || captureRepresentation == nil,
              schemaVersion >= 7 || solidCapture == nil,
              !modelFile.isEmpty, modelFile != ".", modelFile != "..",
              !modelFile.contains("/"), !modelFile.contains("\\"), modelFile.lowercased().hasSuffix(".usdz"),
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              Set(points.map(\.id)).count == points.count,
              Set(points.map(\.control)).count == points.count,
              geometry?.isValid ?? true, origin?.isValid ?? true else { throw SceneTransferError.invalidManifest }
        if let solidCapture {
            guard solidCapture.isValid,captureRepresentation == .solidMesh,assets != nil,
                  geometry == nil,catalog == nil,origin == nil,review == nil,appearance == nil else { throw SceneTransferError.invalidManifest }
        }
        if let plan=origin?.plan {
            guard let catalog,let geometry,let origin,
                  try ManualPlanBuilder.matches(plan:plan,height:origin.height,catalog:catalog,geometry:geometry) else { throw SceneTransferError.invalidManifest }
        }
        let contexts = Set(points.flatMap { Array(($0.localControls ?? [:]).keys) })
        guard contexts.allSatisfy({ UUID(uuidString: $0) != nil }),
              contexts.allSatisfy({ context in Set(points.map { $0.resolvedControl(contextID: context) }).count == points.count }) else {
            throw SceneTransferError.invalidManifest
        }
        if let scanCapture {
            guard scanCapture.isValid,scanCapture.roomSceneID == id,assets?.scan == scanCapture.scanDigest else { throw SceneTransferError.invalidManifest }
        }
        if let catalog {
            guard catalog.isValid, catalog.sceneID == id,
                  assets.map({ $0.model == catalog.modelDigest && $0.scan == catalog.scanDigest }) ?? true else { throw SceneTransferError.invalidManifest }
        }
        if let appearance {
            guard appearance.isValid, appearance.sceneID == id,
                  assets.map({ $0.scan == appearance.scanDigest }) ?? true,
                  catalog.map({ $0.scanDigest == appearance.scanDigest }) ?? true else { throw SceneTransferError.invalidManifest }
        }
        if let appearance, let catalog {
            for override in appearance.overrides where override.texture != nil {
                if let object = catalog.objects.first(where: { $0.id == override.objectID }),
                   object.kind != .wall && object.kind != .floor { throw SceneTransferError.invalidManifest }
            }
        }
        if let previousScanAppearance { guard previousScanAppearance.isValid else { throw SceneTransferError.invalidManifest } }
        if let previousScanReview {
            guard previousScanReview.uniformHeight.map({ $0.isFinite && $0 > 0 }) ?? true,
                  previousScanReview.measurements.values.allSatisfy({ value in
                      (value.length.map { $0.isFinite && $0 > 0 } ?? true) && (value.height.map { $0.isFinite && $0 > 0 } ?? true)
                  }) else { throw SceneTransferError.invalidManifest }
        }
        var result = self
        if let review {
            guard review.uniformHeight.map({ $0.isFinite && $0 > 0 }) ?? true, review.measurements.values.allSatisfy({ measurement in
                (measurement.length.map { $0.isFinite && $0 > 0 } ?? true) &&
                (measurement.height.map { $0.isFinite && $0 > 0 } ?? true)
            }) else { throw SceneTransferError.invalidManifest }
        }
        if let geometry {
            if review?.canAccept(geometry) != true { result.review?.acceptedAt = nil }
        } else { result.review = nil }
        return result
    }
}
enum SceneTransferError: LocalizedError {
    case missingFiles, duplicateNames, invalidManifest, invalidModel, invalidScan, missingManifest, mismatchedFiles
    case selectionCount(Int)
    var errorDescription: String? {
        switch self {
        case .selectionCount(let count): return "当前选择了 \(count) 个文件；请选择同一次导出的全部三个文件（两个 JSON 和一个 USDZ）"
        case .missingManifest: return "未找到场景清单；请选择同一次导出的两个 JSON 和一个 USDZ，传输后文件名带编号也可以"
        case .mismatchedFiles: return "三个文件不属于同一次导出，或文件内容已改变；请重新导出并完整传输"
        case .missingFiles: return "请同时选择 scene.json、它引用的 USDZ 和同名扫描 JSON 三个文件"
        case .duplicateNames: return "所选文件有重名，请只选择同一个场景的三个文件"
        case .invalidManifest: return "场景版本、模型路径、坐标、绑定或验收记录无效"
        case .invalidModel: return "模型不是有效的 USDZ 文件"
        case .invalidScan: return "扫描 JSON 无效或与场景中的结构摘要不一致"
        }
    }
}

extension SceneStore {
    func ensureTransferDigests() {
        guard let modelURL, document.assets == nil else { return }
        do {
            let assets = try SceneAssetDigests(modelURL: modelURL, scanURL: directory.appendingPathComponent(document.modelFile + ".json"))
            var next = document
            next.assets = assets
            _ = commit(next)
        } catch { self.error = "场景文件不完整，暂时无法生成导出校验：\(error.localizedDescription)" }
    }
    func prepareImport(_ urls: [URL]) {
        discardImport()
        let stage = directory.appendingPathComponent(".import-\(UUID())", isDirectory: true)
        var accessed: [URL] = []
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        do {
            for url in urls where url.startAccessingSecurityScopedResource() { accessed.append(url) }
            guard urls.count == 3 else { throw SceneTransferError.selectionCount(urls.count) }
            let names=urls.map(\.lastPathComponent)
            guard Set(names).count == names.count else { throw SceneTransferError.duplicateNames }
            for url in urls {
                let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard values.isRegularFile == true,values.isSymbolicLink != true else { throw SceneTransferError.missingFiles }
                guard (values.fileSize ?? 0) <= 50_000_000 || url.pathExtension.lowercased() == "usdz" else { throw SceneTransferError.invalidScan }
            }
            // AirDrop and Files may add duplicate-name suffixes. Identify the manifest by content,
            // then require digests when its referenced assets have been renamed.
            let manifests=try urls.filter { url in
                guard url.pathExtension.lowercased() == "json",
                      (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= 5_000_000,
                      let object=(try? JSONSerialization.jsonObject(with:Data(contentsOf:url))) as? [String:Any] else { return false }
                return object["modelFile"] is String && object["points"] is [Any] && object["schemaVersion"] != nil
            }
            guard manifests.count == 1,let manifest=manifests.first else { throw SceneTransferError.missingManifest }
            let imported=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
            let models=urls.filter { $0.pathExtension.lowercased() == "usdz" }
            let scans=urls.filter { $0 != manifest && $0.pathExtension.lowercased() == "json" }
            guard models.count == 1,scans.count == 1,let model=models.first,let scan=scans.first else { throw SceneTransferError.missingFiles }
            if let assets=imported.assets {
                guard try SceneAssetDigests.hash(model) == assets.model,
                      try SceneAssetDigests.hash(scan) == assets.scan else { throw SceneTransferError.mismatchedFiles }
            } else {
                guard model.lastPathComponent == imported.modelFile,scan.lastPathComponent == imported.modelFile+".json" else { throw SceneTransferError.mismatchedFiles }
            }
            let handle = try FileHandle(forReadingFrom: model)
            let header = try handle.read(upToCount: 4)
            try handle.close()
            guard header == Data([0x50, 0x4b, 0x03, 0x04]) else { throw SceneTransferError.invalidModel }
            if let solid=imported.solidCapture {
                guard try scan.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0 <= 50_000_000,
                      try SolidScanSidecar.read(Data(contentsOf:scan)) == solid else { throw SceneTransferError.invalidScan }
            } else {
                guard try scan.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 50_000_000,
                      let json = try JSONSerialization.jsonObject(with: Data(contentsOf: scan)) as? [String: Any],
                      let walls = json["walls"] as? [[String: Any]], !walls.isEmpty,
                      json["doors"] is [Any], json["windows"] is [Any], json["openings"] is [Any] else { throw SceneTransferError.invalidScan }
                let rawSurfaces = ["walls", "doors", "windows", "openings"].flatMap { json[$0] as? [[String: Any]] ?? [] }
                let rawIDs = rawSurfaces.compactMap { ($0["identifier"] as? String).flatMap(UUID.init(uuidString:)) }
                guard rawIDs.count == rawSurfaces.count, Set(rawIDs).count == rawIDs.count,
                      rawSurfaces.allSatisfy({ surface in
                          guard let dimensions = surface["dimensions"] as? [Double], dimensions.count == 3,
                                let transform = surface["transform"] as? [Double], transform.count == 16 else { return false }
                          return dimensions.allSatisfy(\.isFinite) && dimensions[0] > 0 && dimensions[1] > 0 && transform.allSatisfy(\.isFinite)
                      }) else { throw SceneTransferError.invalidScan }
                if let geometry = imported.geometry {
                    let rawSurfaces = ["walls", "doors", "windows", "openings"].flatMap { json[$0] as? [[String: Any]] ?? [] }
                    let ids = rawSurfaces.compactMap { ($0["identifier"] as? String).flatMap(UUID.init(uuidString:)) }
                    guard ids.count == rawSurfaces.count, Set(ids) == Set(geometry.surfaces.map(\.id)) else { throw SceneTransferError.invalidScan }
                }
                if let appearance = imported.appearance {
                    guard try SceneAssetDigests.hash(scan) == appearance.scanDigest else { throw SceneTransferError.invalidScan }
                }
                if let catalog = imported.catalog {
                    let actualAssets = try SceneAssetDigests(modelURL: model, scanURL: scan)
                    let rebuilt = try SceneObjectCatalog.read(Data(contentsOf: scan), sceneID: imported.id, assets: actualAssets)
                    guard catalog.modelDigest == rebuilt.modelDigest, catalog.scanDigest == rebuilt.scanDigest,
                          catalog.objects == rebuilt.objects else { throw SceneTransferError.invalidScan }
                }
            }
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: model, to: stage.appendingPathComponent(imported.modelFile))
            try FileManager.default.copyItem(at: scan, to: stage.appendingPathComponent(imported.modelFile + ".json"))
            importStageDirectory = stage
            pendingImport = PreparedSceneImport(document: imported, directory: stage)
            error = nil
        } catch {
            try? FileManager.default.removeItem(at: stage)
            self.error = "导入失败：\(error.localizedDescription)；当前场景已保留"
        }
    }
    func discardImport() {
        packageImportTicket=nil;packageBusy=false
        if let importStageDirectory { try? FileManager.default.removeItem(at: importStageDirectory) }
        importStageDirectory = nil
        pendingImport = nil
    }
    func finishImport(_ prepared: PreparedSceneImport, localContextID: String? = nil) -> Bool {
        guard pendingImport?.id == prepared.id else { return false }
        let name = "import-\(UUID()).usdz"
        let model = directory.appendingPathComponent(name)
        let scan = directory.appendingPathComponent(name + ".json")
        do {
            var next = try prepared.document.preservingLocalMapping(from: document, contextID: localContextID)
            if next.id != document.id { try archiveCurrentScene() }
            try FileManager.default.copyItem(at: prepared.modelURL, to: model)
            try FileManager.default.copyItem(at: prepared.directory.appendingPathComponent(next.modelFile + ".json"), to: scan)
            next.modelFile = name
            next.assets = try SceneAssetDigests(modelURL: model, scanURL: scan)
            try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("scene.json"), options: .atomic)
            document = next
            modelURL = model
            error = nil
            discardImport()
            return true
        } catch {
            try? FileManager.default.removeItem(at: model)
            try? FileManager.default.removeItem(at: scan)
            self.error = "导入保存失败：\(error.localizedDescription)；当前场景已保留"
            return false
        }
    }
}

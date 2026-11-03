import Foundation
import RealityKit
import ModelIO

struct NativeRoomProduct:Sendable {
    let model:URL
    let cameras:[NativeCameraAlignment.Camera]
    let skipped:Int,invalid:Int
    var tiles:NativeRoomTileReport?
}
protocol NativeRoomEngine:Sendable {
    func reconstruct(input:URL,workspace:URL,progress:@escaping @Sendable (Double)->Void)async throws->NativeRoomProduct
}
enum NativeRoomFailure:LocalizedError {
    case unsupported,busy,insufficient,alignment,changed,timedOut,failed
    var errorDescription:String? {
        switch self {
        case .unsupported:return "这台设备暂不支持本机实景重建。原扫描已保留。"
        case .busy:return "另一个模型仍在生成，请稍后重试。"
        case .insufficient:return "现有照片的机位不足，暂时无法连续重建。原扫描已保留。"
        case .alignment:return "新模型与原扫描的坐标未能可靠对齐，暂不替换房间。"
        case .changed:return "原扫描已更新，请重新打开后生成。"
        case .timedOut:return "本次生成用时过长，已停止。原扫描已保留。"
        case .failed:return "本次未能生成完整模型。原扫描已保留。"
        }
    }
}
actor SystemNativeRoomEngine:NativeRoomEngine {
    static let shared=SystemNativeRoomEngine()
    private var session:PhotogrammetrySession?
    private var currentID:UUID?
    static var supported:Bool {
        if #available(iOS 18.0,macOS 15.0,macCatalyst 18.0,*) { return PhotogrammetrySession.isSupported }
        return false
    }
    func reconstruct(input:URL,workspace:URL,progress:@escaping @Sendable (Double)->Void)async throws->NativeRoomProduct {
        guard #available(iOS 18.0,macOS 15.0,macCatalyst 18.0,*),Self.supported else { throw NativeRoomFailure.unsupported }
        guard session==nil else { throw NativeRoomFailure.busy }
        try Task.checkCancellation()
        var config=PhotogrammetrySession.Configuration()
        config.isObjectMaskingEnabled=false;config.ignoreBoundingBox=true
        config.sampleOrdering = .sequential;config.featureSensitivity = .high
        let session=try PhotogrammetrySession(input:input,configuration:config),id=UUID()
        self.session=session;currentID=id
        let watchdog=Task { [weak self] in
            try? await Task.sleep(nanoseconds:600_000_000_000)
            if !Task.isCancelled { await self?.cancel(id) }
        }
        defer { watchdog.cancel();self.session=nil;currentID=nil }
        return try await withTaskCancellationHandler(operation:{
            let began=ProcessInfo.processInfo.systemUptime
            let useTiles=NativeRoomTilePolicy.experimentallyEnabled
            var detailTimeout:Task<Void,Never>?
            defer { detailTimeout?.cancel() }
            let output=workspace.appendingPathComponent("native.usdz")
            try session.process(requests:[.modelFile(url:output,detail:.reduced),.poses]+(useTiles ? [.bounds]:[]))
            var cameras=[NativeCameraAlignment.Camera](),model=false,completed=false,failure:Error?
            var skipped=Set<Int>(),invalid=Set<Int>(),bounds:BoundingBox?,plan:NativeRoomTilePlan?,tileURLs=[URL](),tileModels=Set<URL>(),tileFailed=false
            var phase=0,tileIndex=0,tileProgress=[PhotogrammetrySession.Request:Double](),fallbackReason="request"
            var baselineSeconds=0.0,detailBegan:Double?
            var skippedDetail:NativeRoomTileReport?
            for try await event in session.outputs {
                switch event {
                case .requestProgress(let request,let value):
                    if case .modelFile = request {
                        if phase==0 { progress(value*(useTiles ? 0.5:1)) }
                        else { tileProgress[request]=value;progress(0.5+0.5*tileProgress.values.reduce(0,+)/Double(max(1,tileURLs.count))) }
                    }
                case .skippedSample(let id):skipped.insert(id)
                case .invalidSample(let id,_):invalid.insert(id)
                case .requestError(let request,let error):
                    if phase==0 { if case .bounds = request {} else { failure=error;session.cancel() } }
                    else { tileFailed=true }
                case .requestComplete(_,let result):
                    switch result {
                    case .modelFile(let url):if phase==0 { model=true } else { tileModels.insert(url) }
                    case .bounds(let value):bounds=value
                    case .poses(let poses):
                        cameras=poses.posesBySample.compactMap { key,pose in
                            guard let url=poses.urlsBySample[key] else { return nil }
                            let m=pose.transform.matrix
                            return .init(name:url.lastPathComponent,transform:(0..<4).flatMap { c in (0..<4).map { Double(m[c][$0]) } })
                        }
                    default:break
                    }
                case .processingCancelled:
                    if Task.isCancelled { throw CancellationError() };if let failure { throw failure }
                    if phase==1,model { tileFailed=true;fallbackReason="timeout";completed=true }
                    else { throw NativeRoomFailure.timedOut }
                case .processingComplete:
                    if phase==0,let bounds {
                        baselineSeconds=ProcessInfo.processInfo.systemUptime-began
                        let low=[Double(bounds.min.x),Double(bounds.min.y),Double(bounds.min.z)],high=[Double(bounds.max.x),Double(bounds.max.y),Double(bounds.max.z)]
                        if NativeRoomTilePolicy.canAttempt(baselineSeconds:baselineSeconds,views:cameras.count) {
                            let partition=Task.detached { try NativeRoomTilePlan.adaptive(model:output,low:low,high:high) }
                            do { plan=try await withTaskCancellationHandler(operation:{ try await partition.value },onCancel:{ partition.cancel() }) }
                            catch is CancellationError { throw CancellationError() }
                            catch { skippedDetail = .init(status:.fallback,requestedCells:0,sharedPlanes:0,sampledPlanes:0,maximumGapMeters:nil,reason:"partition",baselineSeconds:baselineSeconds,detailSeconds:0) }
                            try Task.checkCancellation()
                        } else if NativeRoomTilePlan.make(low:low,high:high) != nil {
                            skippedDetail = .init(status:.fallback,requestedCells:0,sharedPlanes:0,sampledPlanes:0,maximumGapMeters:nil,reason:"baseline-budget",baselineSeconds:baselineSeconds,detailSeconds:0)
                        }
                        if let plan {
                            phase=1;tileURLs=plan.cells.map { workspace.appendingPathComponent("tile-\($0.index).usdz") }
                            detailBegan=ProcessInfo.processInfo.systemUptime
                            detailTimeout=Task { [weak self] in
                                try? await Task.sleep(nanoseconds:UInt64(NativeRoomTilePolicy.maximumExtraSeconds*1_000_000_000))
                                if !Task.isCancelled { await self?.cancel(id) }
                            }
                            do { try session.process(requests:[tileRequest(plan.cells[0],url:tileURLs[0])]);continue }
                            catch { tileFailed=true;fallbackReason="request-unavailable" }
                        }
                    } else if phase==1,!tileFailed,let plan {
                        if !tileModels.contains(tileURLs[tileIndex]) { tileFailed=true;fallbackReason="incomplete" }
                        else if tileIndex+1<tileURLs.count {
                            tileIndex+=1
                            do { try session.process(requests:[tileRequest(plan.cells[tileIndex],url:tileURLs[tileIndex])]);continue }
                            catch { tileFailed=true;fallbackReason="request-unavailable" }
                        }
                    }
                    completed=true
                default:break
                }
                if completed { break }
            }
            try Task.checkCancellation()
            detailTimeout?.cancel()
            if let failure { throw failure }
            guard completed,model,cameras.count>=6 else { throw NativeRoomFailure.failed }
            if let plan {
                if phase==1,!tileFailed,tileURLs.count==plan.cells.count,tileModels.count==tileURLs.count {
                    let models=tileURLs
                    let assembling=Task.detached { try NativeRoomTileArchive.assemble(models:models,plan:plan,directory:workspace) }
                    do {
                        let (tiled,checked)=try await withTaskCancellationHandler(operation:{ try await assembling.value },onCancel:{ assembling.cancel() })
                        var report=checked;report.baselineSeconds=baselineSeconds;report.detailSeconds=ProcessInfo.processInfo.systemUptime-(detailBegan ?? began)
                        try Task.checkCancellation();progress(1)
                        return .init(model:tiled,cameras:cameras,skipped:skipped.count,invalid:invalid.count,tiles:report)
                    } catch is CancellationError { throw CancellationError() }
                    catch { fallbackReason=(error as? NativeRoomTileFailure).map { String(describing:$0) } ?? "archive" }
                }
                progress(1)
                return .init(model:output,cameras:cameras,skipped:skipped.count,invalid:invalid.count,tiles:.init(status:.fallback,requestedCells:plan.cells.count,sharedPlanes:0,sampledPlanes:0,maximumGapMeters:nil,reason:fallbackReason,baselineSeconds:baselineSeconds,detailSeconds:detailBegan.map { ProcessInfo.processInfo.systemUptime-$0 } ?? 0))
            }
            progress(1);return .init(model:output,cameras:cameras,skipped:skipped.count,invalid:invalid.count,tiles:skippedDetail)
        },onCancel:{ Task { await self.cancel(id) } })
    }
    @available(iOS 18.0,macOS 15.0,macCatalyst 18.0,*)
    private func tileRequest(_ cell:NativeRoomTilePlan.Cell,url:URL)->PhotogrammetrySession.Request {
        let min=SIMD3<Float>(cell.low.map(Float.init)),max=SIMD3<Float>(cell.high.map(Float.init))
        return .modelFile(url:url,detail:.reduced,geometry:.init(bounds:.init(min:min,max:max)))
    }
    private func cancel(_ id:UUID) { if currentID==id { session?.cancel() } }
}

/// Embedded, bounded provenance. Source USD/image payloads are preserved byte for
/// byte, not rendered, and flattened on subsequent rebuilds rather than nested.
struct NativeRoomRecord:Codable,Sendable {
    static let entry="HomeSceneNative.usda",key="homesceneNativeV1"
    let version:Int
    let originalEntries:[NativeRoomArchive.Entry]
    let originalModelDigest:String
    let originalScan:Data
    let portableFrames:[ScanReferenceFrame]?
    let alignment:NativeCameraAlignment
    let statistics:SolidScanStatistics
    let inputViews:Int,skipped:Int,invalid:Int
    let seconds:Double
    var tiles:NativeRoomTileReport?
    func layer()throws->Data {
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let payload=try encoder.encode(self)
        guard payload.count<=6_000_000 else { throw SolidScanMeshError.limit }
        return Data(("#usda 1.0\n( customLayerData = { string homesceneNativePayloadV1 = \""+payload.base64EncodedString()+"\" } )\n").utf8)
    }
    static func read(extracted:URL,root:Data)throws->Self? {
        guard let text=String(data:root.prefix(256000),encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\"") else { throw SolidScanMeshError.encoding }
        let url=extracted.appendingPathComponent(entry),size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard (1...8_001_000).contains(size) else { throw SolidScanMeshError.limit }
        let data=try Data(contentsOf:url)
        guard ScanReferenceFrame.hash(data)==String(text[start..<end]) else { throw SolidScanMeshError.invalidGeometry }
        let opening=Data("#usda 1.0\n( customLayerData = { string homesceneNativePayloadV1 = \"".utf8),closing=Data("\" } )\n".utf8)
        guard data.starts(with:opening),data.suffix(closing.count)==closing,
              let payload=Data(base64Encoded:data.dropFirst(opening.count).dropLast(closing.count)),payload.count<=6_000_000 else { throw SolidScanMeshError.encoding }
        let record=try PropertyListDecoder().decode(Self.self,from:payload)
        guard record.version==1,!record.originalEntries.isEmpty,record.originalEntries.count<=100,
              Set(record.originalEntries.map(\.name)).count==record.originalEntries.count,
              record.originalEntries.allSatisfy({ ScanStructureArchive.validName($0.name) && SceneObjectCatalog.isDigest($0.digest) }),
              record.portableFrames.map({ $0.count<=20 && $0.allSatisfy(\.isValid) }) ?? true,
              record.originalScan.count<=2_000_000,SceneObjectCatalog.isDigest(record.originalModelDigest) else { throw SolidScanMeshError.invalidGeometry }
        return record
    }
}

struct NativeRoomSource:Sendable {
    let model:URL,scan:URL
    let expectedModelDigest:String,expectedScanDigest:String
    let frames:[ScanReferenceFrame]
}
struct NativeRoomResult:Sendable {
    let export:SolidScanExport
    let record:NativeRoomRecord
}
enum NativeRoomReconstruction {
    /// No SceneStore writes here. Only a fully generated and checked model is
    /// moved into the caller's independent draft directory.
    static func generate(source:NativeRoomSource,directory:URL,engine:any NativeRoomEngine=SystemNativeRoomEngine.shared,
                         progress:@escaping @Sendable (Double)->Void={ _ in })async throws->NativeRoomResult {
        let workspace=directory.appendingPathComponent(".native-work-"+UUID().uuidString),start=Date()
        try FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:workspace) }
        let preparation=Task.detached { try prepare(source:source,workspace:workspace) }
        let prepared=try await withTaskCancellationHandler(operation:{ try await preparation.value },onCancel:{ preparation.cancel() })
        try Task.checkCancellation()
        let product=try await engine.reconstruct(input:prepared.input,workspace:workspace,progress:progress)
        try Task.checkCancellation()
        let finishing=Task.detached {
            try finish(source:source,prepared:prepared,product:product,directory:directory,workspace:workspace,start:start)
        }
        let result=try await withTaskCancellationHandler(operation:{ try await finishing.value },onCancel:{ finishing.cancel() })
        if Task.isCancelled { result.export.discard();throw CancellationError() }
        return result
    }
    private struct Prepared:Sendable {
        let input:URL,sourceFiles:[(name:String,url:URL)],originalEntries:[NativeRoomArchive.Entry]
        let originalModelDigest:String,originalScan:Data,frames:[ScanReferenceFrame],portableFrames:[ScanReferenceFrame]?
        let recoveryDigest:String?
    }
    private static func validate(_ source:NativeRoomSource)throws {
        guard try SceneAssetDigests.hash(source.model)==source.expectedModelDigest,
              try SceneAssetDigests.hash(source.scan)==source.expectedScanDigest else { throw NativeRoomFailure.changed }
    }
    private static func prepare(source:NativeRoomSource,workspace:URL)throws->Prepared {
        try validate(source)
        let dir=workspace.appendingPathComponent("source"),entries=try NativeRoomArchive.extract(source.model,to:dir)
        guard let first=entries.first,first.name.hasSuffix(".usda") else { throw SolidScanMeshError.invalidGeometry }
        let root=try Data(contentsOf:dir.appendingPathComponent(first.name),options:.mappedIfSafe)
        let previous=try NativeRoomRecord.read(extracted:dir,root:root)
        let recovery=try SolidScanRecovery.read(modelURL:source.model)
        let frames=previous?.portableFrames ?? (recovery.map { $0.textures.isEmpty ? $0.references:$0.textures } ?? source.frames)
        guard (6...64).contains(frames.count),frames.allSatisfy(\.isValid),Set(frames.map(\.id)).count==frames.count,
              zip(frames,frames.dropFirst()).allSatisfy({ $0.timestamp<$1.timestamp }) else { throw NativeRoomFailure.insufficient }
        let scan=try Data(contentsOf:source.scan),originalScan=previous?.originalScan ?? scan
        guard originalScan.count<=2_000_000 else { throw SolidScanMeshError.limit }
        if (try? SolidScanSidecar.read(originalScan))==nil {
            _=try SceneObjectCatalog.read(originalScan,sceneID:UUID(),assets:.init(model:source.expectedModelDigest,scan:ScanReferenceFrame.hash(originalScan)))
        }
        let originalEntries=previous?.originalEntries ?? entries
        let sourceFiles=try originalEntries.map { entry -> (name:String,url:URL) in
            let name=entry.name==SolidScanRecovery.entryName ? entry.name:"Source/"+entry.name
            let url=dir.appendingPathComponent(previous==nil ? entry.name:name)
            guard try SceneAssetDigests.hash(url)==entry.digest else { throw SolidScanMeshError.invalidGeometry }
            return (name,url)
        }
        let input=workspace.appendingPathComponent("input");try FileManager.default.createDirectory(at:input,withIntermediateDirectories:true)
        for (index,frame) in frames.enumerated() {
            try Task.checkCancellation();try frame.jpeg.write(to:input.appendingPathComponent(String(format:"frame-%03d.jpg",index)),options:.atomic)
        }
        return .init(input:input,sourceFiles:sourceFiles,originalEntries:originalEntries,
                     originalModelDigest:previous?.originalModelDigest ?? source.expectedModelDigest,originalScan:originalScan,frames:frames,
                     portableFrames:recovery==nil ? frames:nil,recoveryDigest:recovery?.digest)
    }
    private static func finish(source:NativeRoomSource,prepared:Prepared,product:NativeRoomProduct,directory:URL,workspace:URL,start:Date)throws->NativeRoomResult {
        try Task.checkCancellation();try validate(source)
        let original=prepared.frames.enumerated().map { NativeCameraAlignment.Camera(name:String(format:"frame-%03d.jpg",$0.offset),transform:$0.element.cameraTransform) }
        let alignment:NativeCameraAlignment
        do { alignment=try .solve(original:original,reconstructed:product.cameras) } catch { throw NativeRoomFailure.alignment }
        let nativeDir=workspace.appendingPathComponent("render"),nativeEntries=try NativeRoomArchive.extract(product.model,to:nativeDir)
        guard let rootEntry=nativeEntries.first,["usda","usdc"].contains(URL(fileURLWithPath:rootEntry.name).pathExtension) else { throw NativeRoomFailure.failed }
        let statistics=try meshStatistics(product.model)
        let record=NativeRoomRecord(version:1,originalEntries:prepared.originalEntries,originalModelDigest:prepared.originalModelDigest,
            originalScan:prepared.originalScan,portableFrames:prepared.portableFrames,alignment:alignment,statistics:statistics,inputViews:prepared.frames.count,
            skipped:product.skipped,invalid:product.invalid,seconds:Date().timeIntervalSince(start),tiles:product.tiles)
        let layer=try record.layer(),layerURL=workspace.appendingPathComponent(NativeRoomRecord.entry);try layer.write(to:layerURL)
        var metadata="string \(NativeRoomRecord.key) = \"\(ScanReferenceFrame.hash(layer))\""
        if let digest=prepared.recoveryDigest { metadata+="\nstring \(SolidScanRecovery.metadataKey) = \"\(digest)\"" }
        let m=alignment.matrix
        // USD matrix4d uses row vectors; AR/simd arrays are column-major.
        let rows=(0..<4).map { c in "("+(0..<4).map { String(format:"%.12g",locale:Locale(identifier:"en_US_POSIX"),m[c*4+$0]) }.joined(separator:", ")+")" }.joined(separator:", ")
        let root="#usda 1.0\n(defaultPrim = \"AlignedCapture\"\n metersPerUnit = 1\n upAxis = \"Y\"\n customLayerData = {\n\(metadata)\n})\ndef Xform \"AlignedCapture\" {\n matrix4d xformOp:transform = (\(rows))\n uniform token[] xformOpOrder = [\"xformOp:transform\"]\n def Xform \"Photogrammetry\" (prepend references = @Render/\(rootEntry.name)@) {}\n}\n"
        let rootURL=workspace.appendingPathComponent("SolidScan.usda");try Data(root.utf8).write(to:rootURL)
        let output=workspace.appendingPathComponent("completed.usdz")
        let files=[(name:"SolidScan.usda",url:rootURL),(name:NativeRoomRecord.entry,url:layerURL)]
            + nativeEntries.map { (name:"Render/"+$0.name,url:nativeDir.appendingPathComponent($0.name)) } + prepared.sourceFiles
        try SolidScanStoredArchive.write(files,to:output)
        try Task.checkCancellation();try validate(source)
        let result=SolidScanExport(directory:directory,modelFile:"room-native-\(UUID()).usdz",hasSemanticRoom:(try? SolidScanSidecar.read(prepared.originalScan))==nil)
        do {
            try FileManager.default.moveItem(at:output,to:result.modelURL)
            let scan=result.hasSemanticRoom ? prepared.originalScan:try JSONEncoder().encode(SolidScanSidecar(statistics:statistics))
            try scan.write(to:result.scanURL,options:.atomic)
            return .init(export:result,record:record)
        } catch { result.discard();throw error }
    }
    static func meshStatistics(_ url:URL)throws->SolidScanStatistics {
        let asset=MDLAsset(url:url),meshes=asset.childObjects(of:MDLMesh.self).compactMap { $0 as? MDLMesh }
        var vertices=0,faces=0
        for mesh in meshes {
            vertices+=mesh.vertexCount
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                guard submesh.geometryType == .triangles,submesh.indexCount%3==0 else { throw NativeRoomFailure.failed }
                faces+=submesh.indexCount/3
            }
        }
        let s=SolidScanStatistics(chunkCount:meshes.count,vertexCount:vertices,triangleCount:faces,colouredFaceCount:0)
        guard SolidScanSidecar(statistics:s).isValid else { throw SolidScanMeshError.limit }
        return s
    }
}

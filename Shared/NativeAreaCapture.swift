import Foundation
import RealityKit
import simd
import CoreVideo

/// Native HEIC bytes retain the sensor metadata. Decoded RGB/depth is never
/// serialised instead of the original image or invented for missing samples.
struct NativeAreaSampleInfo:Codable,Sendable {
    let camera:[Double]?,intrinsics:[Double]?,gravity:[Double]?
    let hasDepth:Bool
    let sessionID:UUID?
    var usable:Bool {
        camera.map(NativeCameraAlignment.rigid) == true && intrinsics.map { $0.count==9 && $0.allSatisfy(\.isFinite) && $0[0]>0 && $0[4]>0 } == true
        && gravity.map { $0.count==3 && $0.allSatisfy(\.isFinite) && $0.reduce(0) { $0+$1*$1 }>0.01 } == true && hasDepth && sessionID != nil
    }
}
protocol NativeAreaSampleInspecting:Sendable { func inspect(_ url:URL)throws->NativeAreaSampleInfo }
struct SystemNativeAreaSampleInspector:NativeAreaSampleInspecting {
    func inspect(_ url:URL)throws->NativeAreaSampleInfo {
        guard #available(iOS 18.0,macOS 15.0,macCatalyst 18.0,*) else { throw NativeRoomFailure.unsupported }
        return try autoreleasepool {
            let sample=try PhotogrammetrySample(contentsOf:url)
            let camera=sample.camera.map { value in (0..<4).flatMap { c in (0..<4).map { Double(value.transform[c][$0]) } } }
            let intrinsics=sample.camera.map { value in (0..<3).flatMap { c in (0..<3).map { Double(value.intrinsics[c][$0]) } } }
            return .init(camera:camera,intrinsics:intrinsics,gravity:sample.gravity.map { [$0.x,$0.y,$0.z] },hasDepth:sample.depthDataMap != nil,sessionID:sample.sessionID)
        }
    }
}
struct NativeAreaCapturePayload:Sendable {
    static let entry="HomeSceneAreaCapture.usda",key="homesceneAreaCaptureV1"
    static let maximumShots=90,maximumRawBytes=60_000_000,maximumLayerBytes=80_001_000
    struct Image:Codable,Sendable {
        let name:String,digest:String,bytes:Data,info:NativeAreaSampleInfo
    }
    struct Record:Codable,Sendable { let version:Int;let coordinateSpace:String;let images:[Image] }
    let record:Record,layer:Data
    var digest:String { ScanReferenceFrame.hash(layer) }
    var cameras:[NativeCameraAlignment.Camera] {
        record.images.compactMap { image in image.info.usable ? image.info.camera.map { .init(name:image.name,transform:$0) }:nil }
    }
    static func prepare(images:URL,inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector())throws->Self {
        let attrs=try images.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard attrs.isDirectory==true,attrs.isSymbolicLink != true else { throw NativeRoomFailure.insufficient }
        let files=try FileManager.default.contentsOfDirectory(at:images,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[])
        let photos=files.filter { ["heic","heif","jpg","jpeg"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent<$1.lastPathComponent }
        guard (6...maximumShots).contains(photos.count) else { throw NativeRoomFailure.insufficient }
        var records=[Image](),total=0
        for file in photos {
            try Task.checkCancellation()
            let a=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard a.isRegularFile==true,a.isSymbolicLink != true,let size=a.fileSize,(1...10_000_000).contains(size),
                  total<=maximumRawBytes-size,ScanStructureArchive.validName(file.lastPathComponent) else { throw SolidScanMeshError.limit }
            let data=try Data(contentsOf:file),info=try inspector.inspect(file)
            guard data.count==size,try SceneAssetDigests.hash(file)==ScanReferenceFrame.hash(data) else { throw NativeRoomFailure.changed }
            records.append(.init(name:file.lastPathComponent,digest:ScanReferenceFrame.hash(data),bytes:data,info:info));total+=size
        }
        return try encode(.init(version:1,coordinateSpace:"objectCaptureSession",images:records))
    }
    private static func validate(_ record:Record)throws {
        let images=record.images,usable=images.filter { $0.info.usable }
        guard record.version==1,record.coordinateSpace=="objectCaptureSession",(6...maximumShots).contains(images.count),
              Set(images.map(\.name)).count==images.count,images.reduce(0,{ $0+$1.bytes.count })<=maximumRawBytes,
              images.allSatisfy({ ScanStructureArchive.validName($0.name) && !$0.name.contains("/") && ["heic","heif","jpg","jpeg"].contains(($0.name as NSString).pathExtension.lowercased()) && !$0.bytes.isEmpty && $0.bytes.count<=10_000_000 && ScanReferenceFrame.hash($0.bytes)==$0.digest }),
              usable.count>=6,usable.count*10>=images.count*7,Set(usable.compactMap { $0.info.sessionID }).count==1 else { throw NativeRoomFailure.insufficient }
    }
    static func encode(_ record:Record)throws->Self {
        try validate(record);let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let bytes=try encoder.encode(record)
        // Leave room for metadata; never throw away sensor bytes to meet a cap.
        guard bytes.count<=60_000_500 else { throw SolidScanMeshError.limit }
        let layer=Data(("#usda 1.0\n( customLayerData = { string homesceneAreaPayloadV1 = \""+bytes.base64EncodedString()+"\" } )\n").utf8)
        guard layer.count<=maximumLayerBytes else { throw SolidScanMeshError.limit }
        return .init(record:record,layer:layer)
    }
    static func read(extracted:URL,root:Data)throws->Self? {
        guard let text=String(data:root.prefix(256000),encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\"") else { throw SolidScanMeshError.encoding }
        let url=extracted.appendingPathComponent(entry),size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard (1...maximumLayerBytes).contains(size) else { throw SolidScanMeshError.limit }
        let layer=try Data(contentsOf:url)
        guard ScanReferenceFrame.hash(layer)==String(text[start..<end]) else { throw SolidScanMeshError.invalidGeometry }
        let opening=Data("#usda 1.0\n( customLayerData = { string homesceneAreaPayloadV1 = \"".utf8),closing=Data("\" } )\n".utf8)
        guard layer.starts(with:opening),layer.suffix(closing.count)==closing,
              let bytes=Data(base64Encoded:layer.dropFirst(opening.count).dropLast(closing.count)),bytes.count<=60_000_500 else { throw SolidScanMeshError.encoding }
        let record=try PropertyListDecoder().decode(Record.self,from:bytes);try validate(record)
        return .init(record:record,layer:layer)
    }
    func restore(to directory:URL)throws {
        guard !FileManager.default.fileExists(atPath:directory.path) else { throw SolidScanMeshError.destination }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do {
            for image in record.images { try Task.checkCancellation();try image.bytes.write(to:directory.appendingPathComponent(image.name),options:.atomic) }
        } catch { try? FileManager.default.removeItem(at:directory);throw error }
    }
}

struct NativeAreaCaptureJob:Codable,Identifiable,Sendable {
    enum Phase:String,Codable { case capturing,captured,reconstructing,ready,interrupted }
    enum StopReason:String,Codable { case user,resourceLimit,background }
    let id:UUID,sceneID:UUID,revision:String?,replacing:Bool,createdAt:Date
    var phase:Phase
    var imageCount=0
    var stopReason:StopReason?
    var detailFallback:Bool?
    var supplement:NativeAreaSupplementSeed?
    var superseded:Bool?
    var viewpointSummary:NativeAreaViewpointSummary?
    static func create(in root:URL,sceneID:UUID,revision:String?,replacing:Bool)throws->Self {
        let job=Self(id:UUID(),sceneID:sceneID,revision:revision,replacing:replacing,createdAt:Date(),phase:.capturing)
        let directory=job.directory(in:root)
        try FileManager.default.createDirectory(at:directory.appendingPathComponent("images"),withIntermediateDirectories:true)
        try job.save(in:root);return job
    }
    func directory(in root:URL)->URL { root.appendingPathComponent(id.uuidString) }
    func save(in root:URL)throws { try JSONEncoder().encode(self).write(to:directory(in:root).appendingPathComponent("job.json"),options:.atomic) }
    static func latest(in root:URL,sceneID:UUID,replacing:Bool)->Self? {
        let dirs=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.contentModificationDateKey],options:[])) ?? []
        let recent=dirs.sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)>((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        return recent.prefix(64).compactMap { dir -> Self? in
            guard UUID(uuidString:dir.lastPathComponent) != nil,let a=try? dir.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),a.isDirectory==true,a.isSymbolicLink != true,
                  let size=try? dir.appendingPathComponent("job.json").resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=32768,
                  let bytes=try? Data(contentsOf:dir.appendingPathComponent("job.json")),let job=try? JSONDecoder().decode(Self.self,from:bytes),
                  job.id.uuidString==dir.lastPathComponent,job.sceneID==sceneID,job.replacing==replacing,job.imageCount>=0,job.imageCount<=maximumStoredShots,job.superseded != true,
                  job.supplement.map({ $0.isValid && $0.parentJobID != job.id }) ?? true,job.revision.map(SceneObjectCatalog.isDigest) ?? true else { return nil }
            // An interrupted camera startup has no resumable samples. Keep the
            // directory for diagnosis, but do not strand the user on Generate.
            if job.imageCount==0,job.phase != .ready {
                let images=(try? FileManager.default.contentsOfDirectory(at:dir.appendingPathComponent("images"),includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[])) ?? []
                guard images.contains(where:{ file in
                    ["heic","heif","jpg","jpeg"].contains(file.pathExtension.lowercased()) &&
                    (try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).map { $0.isRegularFile==true && $0.isSymbolicLink != true } == true
                }) else { return nil }
            }
            return job
        }.sorted { $0.createdAt>$1.createdAt }.first
    }
    private static let maximumStoredShots=250
}

struct NativeAreaReconstructionResult:Sendable { let export:SolidScanExport;let alignment:NativeCameraAlignment;let inputViews:Int;var tiles:NativeRoomTileReport?;var texture:NativeRoomTexture.Report?;var viewpoints:NativeAreaViewpointSummary? }
enum NativeAreaReconstruction {
    private struct Input:Sendable {
        let directory:URL,key:String,digest:String,cameras:[NativeCameraAlignment.Camera],views:Int
        let files:[(name:String,url:URL)]
        var viewpoints:NativeAreaViewpointSummary?=nil
        var supplement:NativeAreaSupplementInput?=nil
        var viewLoader:(@Sendable (URL)throws->NativeRoomTexture.View?)?=nil
    }
    static func supplement(baseModel:URL,expectedDigest:String,added:URL,directory:URL,engine:any NativeRoomEngine=SystemNativeRoomEngine.shared,
                           inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector(),progress:@escaping @Sendable (Double)->Void={ _ in },
                           viewLoader:(@Sendable (URL)throws->NativeRoomTexture.View?)?=nil)async throws->NativeAreaReconstructionResult {
        try await run(directory:directory,engine:engine,progress:progress) { workspace in
            let input=try NativeAreaSupplementInput.prepare(baseModel:baseModel,digest:expectedDigest,added:added,workspace:workspace,inspector:inspector)
            return .init(directory:input.imagesDirectory,key:NativeAreaCompositeArchive.key,digest:"",cameras:input.canonicalCameras,views:input.images.count,files:[],supplement:input,viewLoader:viewLoader)
        }
    }
    static func generate(images:URL,directory:URL,engine:any NativeRoomEngine=SystemNativeRoomEngine.shared,
                         inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector(),progress:@escaping @Sendable (Double)->Void={ _ in })async throws->NativeAreaReconstructionResult {
        try await run(directory:directory,engine:engine,progress:progress) { workspace in
            let payload=try NativeAreaSensorArchive.prepare(images:images,inspector:inspector)
            let input=try payload.restore(to:workspace.appendingPathComponent("input"))
            return .init(directory:input.imagesDirectory,key:NativeAreaSensorArchive.key,digest:input.digest,cameras:input.cameras,views:input.record.images.count,
                        files:try input.archiveFiles(manifestAt:workspace.appendingPathComponent(NativeAreaSensorArchive.entry)),viewpoints:.make(input.record.images.map(\.info)))
        }
    }
    static func rebuild(model:URL,expectedDigest:String,directory:URL,engine:any NativeRoomEngine=SystemNativeRoomEngine.shared,
                        progress:@escaping @Sendable (Double)->Void={ _ in })async throws->NativeAreaReconstructionResult {
        try await run(directory:directory,engine:engine,progress:progress) { workspace in
            guard try SceneAssetDigests.hash(model)==expectedDigest else { throw NativeRoomFailure.changed }
            let source=workspace.appendingPathComponent("source"),entries=try NativeRoomArchive.extract(model,to:source)
            guard entries.first?.name=="SolidScan.usda" else { throw NativeRoomFailure.insufficient }
            let root=try Data(contentsOf:source.appendingPathComponent("SolidScan.usda"))
            if let payload=try NativeAreaCompositeArchive.read(extracted:source,root:root) {
                let input=NativeAreaSupplementInput(imagesDirectory:payload.imagesDirectory,images:payload.record.images,canonicalSessionID:payload.record.canonicalSessionID,baseModelDigest:payload.record.baseModelDigest)
                return .init(directory:input.imagesDirectory,key:NativeAreaCompositeArchive.key,digest:"",cameras:input.canonicalCameras,views:input.images.count,files:[],supplement:input)
            }
            if let payload=try NativeAreaSensorArchive.read(extracted:source,root:root) {
                let input=try payload.restore(to:workspace.appendingPathComponent("input"))
                return .init(directory:input.imagesDirectory,key:NativeAreaSensorArchive.key,digest:input.digest,cameras:input.cameras,views:input.record.images.count,
                             files:try input.archiveFiles(manifestAt:workspace.appendingPathComponent(NativeAreaSensorArchive.entry)),viewpoints:.make(input.record.images.map(\.info)))
            }
            guard let payload=try NativeAreaCapturePayload.read(extracted:source,root:root) else { throw NativeRoomFailure.insufficient }
            let input=workspace.appendingPathComponent("input");try payload.restore(to:input)
            return .init(directory:input,key:NativeAreaCapturePayload.key,digest:payload.digest,cameras:payload.cameras,views:payload.record.images.count,
                         files:[(NativeAreaCapturePayload.entry,source.appendingPathComponent(NativeAreaCapturePayload.entry))],viewpoints:.make(payload.record.images.map(\.info)))
        }
    }
    /// Retained native drafts can improve their texture without reconstructing
    /// another mesh or starting the camera. This produces an independent draft.
    static func enhanceExisting(model:URL,expectedDigest:String,directory:URL,stage:(@Sendable (String)->Void)?=nil,
                                onViewpoints:(@Sendable (NativeAreaViewpointSummary?)->Void)?=nil)async throws->SolidScanExport {
        let task=Task.detached {
            let workspace=directory.appendingPathComponent(".texture-work-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:workspace) }
            // Decode/restore is a separate lifetime from photo/atlas processing.
            // Return file URLs and small entry metadata, never the legacy plist.
            let prepared=try autoreleasepool { () throws -> (source:URL,entries:[NativeRoomArchive.Entry],images:URL,viewpoints:NativeAreaViewpointSummary?,mappings:[UUID:[Double]]?) in
                guard try SceneAssetDigests.hash(model)==expectedDigest else { throw NativeRoomFailure.changed }
                let source=workspace.appendingPathComponent("source"),entries=try NativeRoomArchive.extract(model,to:source)
                stage?("source-extracted")
                guard entries.first?.name=="SolidScan.usda" else { throw NativeRoomFailure.insufficient }
                let root=try Data(contentsOf:source.appendingPathComponent("SolidScan.usda")),images:URL,viewpoints:NativeAreaViewpointSummary?,mappings:[UUID:[Double]]?
                if let payload=try NativeAreaCompositeArchive.read(extracted:source,root:root) {
                    images=payload.imagesDirectory;viewpoints=payload.viewpoints;mappings=payload.cameraMappings
                } else if let payload=try NativeAreaSensorArchive.read(extracted:source,root:root) {
                    stage?("sensor-v2-read");images=payload.imagesDirectory;viewpoints = .make(payload.record.images.map(\.info))
                    mappings=nil
                } else if let payload=try NativeAreaCapturePayload.read(extracted:source,root:root) {
                    stage?("sensor-v1-read")
                    images=workspace.appendingPathComponent("input");try payload.restore(to:images)
                    viewpoints = .make(payload.record.images.map(\.info))
                    mappings=nil
                    stage?("sensor-v1-restored")
                } else { throw NativeRoomFailure.insufficient }
                return (source,entries,images,viewpoints,mappings)
            }
            onViewpoints?(prepared.viewpoints)
            stage?("before-texture")
            let product=try NativeRoomTextureArchive.enhance(model:model,images:prepared.images,workspace:workspace,extracted:(prepared.source,prepared.entries),stage:stage,cameraMappings:prepared.mappings)
            guard try SceneAssetDigests.hash(model)==expectedDigest else { throw NativeRoomFailure.changed }
            let result=SolidScanExport(directory:directory,modelFile:"room-detail-\(UUID()).usdz",hasSemanticRoom:false)
            do {
                let stats=try NativeRoomReconstruction.meshStatistics(product.model)
                try Task.checkCancellation();try FileManager.default.moveItem(at:product.model,to:result.modelURL)
                try JSONEncoder().encode(SolidScanSidecar(statistics:stats)).write(to:result.scanURL,options:.atomic)
                return result
            } catch { result.discard();throw error }
        }
        let result=try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        if Task.isCancelled { result.discard();throw CancellationError() };return result
    }
    private static func run(directory:URL,engine:any NativeRoomEngine,progress:@escaping @Sendable (Double)->Void,
                            prepare:@escaping @Sendable (URL)throws->Input)async throws->NativeAreaReconstructionResult {
        let workspace=directory.appendingPathComponent(".area-work-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:workspace) }
        let preparing=Task.detached { try prepare(workspace) }
        let input=try await withTaskCancellationHandler(operation:{ try await preparing.value },onCancel:{ preparing.cancel() })
        try Task.checkCancellation()
        let product=try await engine.reconstruct(input:input.directory,workspace:workspace,progress:{ progress($0*0.78) })
        try Task.checkCancellation()
        progress(0.8)
        let exporting=Task.detached { try finish(input:input,product:product,directory:directory,workspace:workspace) }
        let result=try await withTaskCancellationHandler(operation:{ try await exporting.value },onCancel:{ exporting.cancel() })
        if Task.isCancelled { result.export.discard();throw CancellationError() };progress(1);return result
    }
    private static func finish(input:Input,product:NativeRoomProduct,directory:URL,workspace:URL)throws->NativeAreaReconstructionResult {
        let alignment:NativeCameraAlignment
        do { alignment=try .solve(original:input.cameras,reconstructed:product.cameras) } catch is CancellationError { throw CancellationError() } catch { throw NativeRoomFailure.alignment }
        let m=alignment.matrix
        let matrix=simd_float4x4(columns:(SIMD4(Float(m[0]),Float(m[1]),Float(m[2]),Float(m[3])),SIMD4(Float(m[4]),Float(m[5]),Float(m[6]),Float(m[7])),SIMD4(Float(m[8]),Float(m[9]),Float(m[10]),Float(m[11])),SIMD4(Float(m[12]),Float(m[13]),Float(m[14]),Float(m[15]))))
        let composite:NativeAreaCompositeArchive?
        do { composite=try input.supplement?.align(product:product,canonical:alignment,inspectorViews:input.viewLoader) }
        catch is CancellationError { throw CancellationError() }
        catch { throw NativeRoomFailure.alignment }
        var texture:NativeRoomTextureArchive.Product?
        do { texture=try NativeRoomTextureArchive.enhance(model:product.model,images:input.directory,workspace:workspace,transform:matrix,cameraMappings:composite?.cameraMappings) }
        catch is CancellationError { throw CancellationError() }
        catch { /* Optional enhancement must not discard the native baseline. */ }
        let render=workspace.appendingPathComponent("render"),entries=try NativeRoomArchive.extract(texture?.model ?? product.model,to:render)
        guard let first=entries.first,["usda","usdc"].contains((first.name as NSString).pathExtension) else { throw NativeRoomFailure.failed }
        let stats=try NativeRoomReconstruction.meshStatistics(product.model)
        let rows=(0..<4).map { c in "("+(0..<4).map { String(format:"%.12g",locale:Locale(identifier:"en_US_POSIX"),m[c*4+$0]) }.joined(separator:", ")+")" }.joined(separator:", ")
        let root="#usda 1.0\n(defaultPrim = \"AreaCapture\"\n metersPerUnit = 1\n upAxis = \"Y\"\n customLayerData = { string \(input.key) = \"\(composite?.digest ?? input.digest)\"\(product.tiles?.usdMetadata ?? "") })\ndef Xform \"AreaCapture\" {\n matrix4d xformOp:transform = (\(rows))\n uniform token[] xformOpOrder = [\"xformOp:transform\"]\n def Xform \"Surface\" (prepend references = @Render/\(first.name)@) {}\n}\n"
        let rootURL=workspace.appendingPathComponent("SolidScan.usda")
        try Data(root.utf8).write(to:rootURL)
        let temporary=workspace.appendingPathComponent("completed.usdz")
        let inputFiles=try composite?.archiveFiles(manifestAt:workspace.appendingPathComponent(NativeAreaCompositeArchive.entry)) ?? input.files
        try SolidScanStoredArchive.write([(name:"SolidScan.usda",url:rootURL)]+inputFiles+entries.map { (name:"Render/"+$0.name,url:render.appendingPathComponent($0.name)) },to:temporary)
        try Task.checkCancellation()
        let result=SolidScanExport(directory:directory,modelFile:"room-area-\(UUID()).usdz",hasSemanticRoom:false)
        do {
            try FileManager.default.moveItem(at:temporary,to:result.modelURL)
            try JSONEncoder().encode(SolidScanSidecar(statistics:stats)).write(to:result.scanURL,options:.atomic)
            return .init(export:result,alignment:alignment,inputViews:input.views,tiles:product.tiles,texture:texture?.report,viewpoints:composite?.viewpoints ?? input.viewpoints)
        } catch { result.discard();throw error }
    }
}

@MainActor enum NativeAreaSceneCommit {
    static func apply(draft:SceneStore,to scene:SceneStore,job:NativeAreaCaptureJob)throws {
        guard job.phase == .ready,let model=draft.modelURL,draft.document.captureRepresentation == .solidMesh else { throw NativeRoomFailure.failed }
        if job.replacing {
            guard let revision=job.revision,scene.document.id==job.sceneID else { throw NativeRoomFailure.changed }
            try scene.replaceWithRescan(draft,expectedRevision:revision)
        } else {
            let manifest=scene.directory.appendingPathComponent("scene.json")
            if let revision=job.revision {
                guard scene.rescanRevision==revision,scene.document.id==job.sceneID else { throw NativeRoomFailure.changed }
                let disk=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest))
                let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
                guard ScanReferenceFrame.hash(try encoder.encode(disk))==revision else { throw NativeRoomFailure.changed }
            } else {
                guard scene.modelURL==nil,!FileManager.default.fileExists(atPath:manifest.path),job.sceneID.uuidString=="00000000-0000-0000-0000-000000000000" else { throw NativeRoomFailure.changed }
            }
            let name="room-area-\(UUID()).usdz",destination=scene.directory.appendingPathComponent(name),sidecar=scene.directory.appendingPathComponent(name+".json")
            do {
                try FileManager.default.copyItem(at:model,to:destination)
                try FileManager.default.copyItem(at:model.appendingPathExtension("json"),to:sidecar)
                let actual=try SceneAssetDigests(modelURL:destination,scanURL:sidecar)
                guard actual.model==draft.document.assets?.model,actual.scan==draft.document.assets?.scan else { throw NativeRoomFailure.changed }
                try scene.installScan(modelFile:name,captureRepresentation:.solidMesh)
            } catch { try? FileManager.default.removeItem(at:destination);try? FileManager.default.removeItem(at:sidecar);throw error }
        }
        if let seed=job.supplement {
            let root=scene.directory.appendingPathComponent(".area-captures")
            if var parent=try? NativeAreaSupplementSeed.parent(of:job,in:root),parent.id==seed.parentJobID {
                parent.superseded=true;try? parent.save(in:root)
            }
        }
    }
}

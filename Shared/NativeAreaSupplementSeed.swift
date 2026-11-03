import Foundation

enum NativeAreaSupplementFailure:LocalizedError {
    case capacity
    var errorDescription:String? { "原稿资料较多，本次可用补扫容量不足。原稿已保留，请先使用现有草稿或另开一次完整扫描。" }
}

/// The parent draft is copied before starting a new camera session. Cancelling
/// the child can only remove its own folder, never the parent or current room.
struct NativeAreaSupplementSeed:Codable,Sendable {
    let parentJobID:UUID,modelFile:String,modelDigest:String,scanDigest:String
    let imageCount:Int,rawBytes:Int
    var isValid:Bool {
        ScanStructureArchive.validName(modelFile) && !modelFile.contains("/") && modelFile.hasSuffix(".usdz") &&
        SceneObjectCatalog.isDigest(modelDigest) && SceneObjectCatalog.isDigest(scanDigest) &&
        (6...112).contains(imageCount) && (1...NativeAreaSensorArchive.maximumRawBytes-NativeAreaCaptureBudget.reserveBytes-12*NativeAreaSensorArchive.maximumImageBytes).contains(rawBytes)
    }
    static func parent(of child:NativeAreaCaptureJob,in root:URL)throws->NativeAreaCaptureJob {
        guard let seed=child.supplement,seed.isValid else { throw NativeRoomFailure.insufficient }
        let folder=root.appendingPathComponent(seed.parentJobID.uuidString)
        let parent=try JSONDecoder().decode(NativeAreaCaptureJob.self,from:Data(contentsOf:folder.appendingPathComponent("job.json")))
        let doc=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:folder.appendingPathComponent("draft/scene.json")))
        guard parent.id==seed.parentJobID,parent.sceneID==child.sceneID,parent.phase == .ready,parent.superseded != true,parent.supplement==nil,
              doc.assets?.model==seed.modelDigest else { throw NativeRoomFailure.changed };return parent
    }
    static func create(from parent:NativeAreaCaptureJob,in root:URL)throws->NativeAreaCaptureJob {
        guard parent.phase == .ready,parent.supplement==nil,parent.superseded != true else { throw NativeRoomFailure.insufficient }
        let folder=parent.directory(in:root).appendingPathComponent("draft"),manifest=folder.appendingPathComponent("scene.json")
        let folderAttrs=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),manifestAttrs=try manifest.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard folderAttrs.isDirectory==true,folderAttrs.isSymbolicLink != true,manifestAttrs.isRegularFile==true,manifestAttrs.isSymbolicLink != true,
              let size=manifestAttrs.fileSize,(1...1_000_000).contains(size) else { throw NativeRoomFailure.insufficient }
        let data=try Data(contentsOf:manifest),doc=try JSONDecoder().decode(SceneDocument.self,from:data)
        guard doc.captureRepresentation == .solidMesh,let assets=doc.assets,ScanStructureArchive.validName(doc.modelFile),!doc.modelFile.contains("/") else { throw NativeRoomFailure.insufficient }
        let model=folder.appendingPathComponent(doc.modelFile),scan=model.appendingPathExtension("json")
        func verify(_ url:URL,_ digest:String)throws {
            let a=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard a.isRegularFile==true,a.isSymbolicLink != true,try SceneAssetDigests.hash(url)==digest else { throw NativeRoomFailure.changed }
        }
        try verify(model,assets.model);try verify(scan,assets.scan)
        var child=try NativeAreaCaptureJob.create(in:root,sceneID:parent.sceneID,revision:parent.revision,replacing:parent.replacing)
        let childFolder=child.directory(in:root)
        do {
            let baseline=childFolder.appendingPathComponent("baseline"),inspection=childFolder.appendingPathComponent(".seed-inspection")
            try FileManager.default.createDirectory(at:baseline,withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:inspection,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:inspection) }
            for file in [model,scan,manifest] {
                try Task.checkCancellation();try FileManager.default.copyItem(at:file,to:baseline.appendingPathComponent(file.lastPathComponent))
            }
            let stats=try autoreleasepool { () throws -> (count:Int,bytes:Int) in
                let (_,images)=try NativeAreaSupplementInput.retained(model:baseline.appendingPathComponent(doc.modelFile),digest:assets.model,workspace:inspection)
                return (images.count,images.reduce(0) { $0+$1.size })
            }
            let seed=Self(parentJobID:parent.id,modelFile:doc.modelFile,modelDigest:assets.model,scanDigest:assets.scan,imageCount:stats.count,rawBytes:stats.bytes)
            guard seed.isValid else { throw NativeAreaSupplementFailure.capacity }
            guard try Data(contentsOf:manifest)==data else { throw NativeRoomFailure.changed }
            try verify(model,assets.model);try verify(scan,assets.scan)
            try verify(baseline.appendingPathComponent(doc.modelFile+".json"),assets.scan)
            child.supplement=seed;try child.save(in:root);return child
        } catch { try? FileManager.default.removeItem(at:childFolder);throw error }
    }
}

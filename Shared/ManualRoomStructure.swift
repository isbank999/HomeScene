import Foundation

/// Read-only capture shared by the regular editor and explicit scan-outline repair.
struct RoomStructureResources {
    typealias Failure=ManualRoomEditSource.Failure
    let project:WholeHomeDocument
    let room:HomeRoomRecord
    let scene:SceneDocument
    let directory:URL
    let rawData:Data
    let raw:[String:Any]
    let projectData:Data
    private let projectFingerprint:Data
    private let hashes:[String:String]
    static func fingerprint<T:Encodable>(_ value:T)throws->Data { let e=JSONEncoder();e.outputFormatting = .sortedKeys;return try e.encode(value) }
    static func checkDirectory(_ url:URL)throws {
        let v=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]);guard v.isDirectory==true,v.isSymbolicLink != true else { throw Failure.changed }
    }
    static func checkFile(_ url:URL,limit:Int)throws {
        let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]);guard v.isRegularFile==true,v.isSymbolicLink != true,let n=v.fileSize,(1...limit).contains(n) else { throw Failure.changed }
    }
    init(project:WholeHomeDocument,roomID:UUID,directory:URL)throws {
        try Self.checkDirectory(directory);try Self.checkDirectory(directory.appendingPathComponent("rooms"))
        guard project.isValid,let room=project.rooms.first(where:{ $0.id==roomID }) else { throw Failure.changed }
        let root=directory.appendingPathComponent("rooms/"+room.folder.uuidString);try Self.checkDirectory(root)
        let manifest=directory.appendingPathComponent("project.json");try Self.checkFile(manifest,limit:10_000_000)
        let projectData=try Data(contentsOf:manifest),disk=try JSONDecoder().decode(WholeHomeDocument.self,from:projectData)
        let fingerprint=try Self.fingerprint(project)
        guard try Self.fingerprint(disk)==fingerprint else { throw Failure.changed }
        try Self.checkFile(root.appendingPathComponent("scene.json"),limit:5_000_000)
        let sceneData=try Data(contentsOf:root.appendingPathComponent("scene.json"))
        let scene=try JSONDecoder().decode(SceneDocument.self,from:sceneData).validated()
        guard scene.id==room.sceneID else { throw Failure.changed }
        try Self.checkFile(root.appendingPathComponent(scene.modelFile),limit:450_000_000)
        try Self.checkFile(root.appendingPathComponent(scene.modelFile+".json"),limit:50_000_000)
        let raw=try Data(contentsOf:root.appendingPathComponent(scene.modelFile+".json"))
        guard let json=try JSONSerialization.jsonObject(with:raw) as? [String:Any],
              let assets=scene.assets,try SceneAssetDigests(modelURL:root.appendingPathComponent(scene.modelFile),scanURL:root.appendingPathComponent(scene.modelFile+".json")).model==assets.model,
              ScanReferenceFrame.hash(raw)==assets.scan,
              try SceneObjectCatalog.read(raw,sceneID:scene.id,assets:assets).objects==scene.catalog?.objects,
              room.validAddedObjects(in:scene),room.validLampBindings(in:scene) else { throw Failure.changed }
        self.project=project;self.room=room;self.scene=scene;self.directory=directory;self.projectData=projectData
        projectFingerprint=fingerprint
        rawData=raw;self.raw=json
        var files:[String:Int]=["project.json":10_000_000,"rooms/"+room.folder.uuidString+"/scene.json":5_000_000,
                              "rooms/"+room.folder.uuidString+"/"+scene.modelFile:450_000_000,
                              "rooms/"+room.folder.uuidString+"/"+scene.modelFile+".json":50_000_000]
        if !(room.furnitureModels ?? []).isEmpty { try Self.checkDirectory(directory.appendingPathComponent("furniture")) }
        if !room.photos.isEmpty { try Self.checkDirectory(directory.appendingPathComponent("photos")) }
        for model in room.furnitureModels ?? [] { try FurnitureModelFiles.validate(directory.appendingPathComponent("furniture/"+model.filename),digest:model.digest);files["furniture/"+model.filename]=FurnitureModelFiles.maximumSize }
        for photo in room.photos { let u=directory.appendingPathComponent("photos/"+photo.filename);try Self.checkFile(u,limit:8_000_000);try WholeHomePackage.validPhoto(u,digest:photo.digest);files["photos/"+photo.filename]=8_000_000 }
        var values:[String:String]=[:]
        for (name,limit) in files { try Task.checkCancellation();let u=directory.appendingPathComponent(name);try Self.checkFile(u,limit:limit);values[name]=try SceneAssetDigests.hash(u) }
        let prefix="rooms/"+room.folder.uuidString+"/"
        guard values["project.json"]==ScanReferenceFrame.hash(projectData),values[prefix+"scene.json"]==ScanReferenceFrame.hash(sceneData),
              values[prefix+scene.modelFile]==scene.assets?.model,values[prefix+scene.modelFile+".json"]==scene.assets?.scan else { throw Failure.changed }
        hashes=values
    }
    func validate(project:WholeHomeDocument)throws {
        guard try Self.fingerprint(project)==projectFingerprint else { throw Failure.changed }
        try Self.checkDirectory(directory);try Self.checkDirectory(directory.appendingPathComponent("rooms"));try Self.checkDirectory(directory.appendingPathComponent("rooms/"+room.folder.uuidString))
        if !(room.furnitureModels ?? []).isEmpty { try Self.checkDirectory(directory.appendingPathComponent("furniture")) }
        if !room.photos.isEmpty { try Self.checkDirectory(directory.appendingPathComponent("photos")) }
        for (name,digest) in hashes { try Task.checkCancellation();let u=directory.appendingPathComponent(name);try Self.checkFile(u,limit:450_000_000);guard try SceneAssetDigests.hash(u)==digest else { throw Failure.changed } }
    }
}

/// Immutable source for an authored room or an explicitly requested parametric scan edit.
struct ManualRoomEditSource {
    let resources:RoomStructureResources
    var project:WholeHomeDocument { resources.project }
    var room:HomeRoomRecord { resources.room }
    var scene:SceneDocument { resources.scene }
    var directory:URL { resources.directory }
    var projectData:Data { resources.projectData }
    let plan:ManualRoomPlan
    let legacyRectangle:Bool
    let scanStructure:ScanRoomStructureSource?
    var height:Double { scanStructure?.record.height ?? scene.origin!.height }
    static func fingerprint<T:Encodable>(_ value:T)throws->Data { try RoomStructureResources.fingerprint(value) }
    static func checkDirectory(_ url:URL)throws { try RoomStructureResources.checkDirectory(url) }
    static func checkFile(_ url:URL,limit:Int)throws { try RoomStructureResources.checkFile(url,limit:limit) }
    init(project:WholeHomeDocument,roomID:UUID,directory:URL,allowScan:Bool=false)throws {
        try self.init(resources:RoomStructureResources(project:project,roomID:roomID,directory:directory),allowScan:allowScan)
    }
    init(resources:RoomStructureResources,allowScan:Bool=false,repair:ScanOutlineResolution?=nil)throws {
        try resources.validate(project:resources.project);self.resources=resources
        let scene=resources.scene,json=resources.raw
        if let origin=scene.origin {
            guard repair==nil,origin.isValid,scene.scanCapture==nil,json["homeSceneSource"] as? String==origin.kind else { throw Failure.unsupported }
            scanStructure=nil;legacyRectangle=origin.plan==nil;plan=try origin.plan ?? Self.legacyPlan(scene)
        } else {
            guard allowScan else { throw Failure.unsupported }
            let value=try ScanRoomStructureSource(scene:scene,raw:json,rawData:resources.rawData,modelURL:resources.directory.appendingPathComponent("rooms/"+resources.room.folder.uuidString+"/"+scene.modelFile),repair:try repair.map { try ScanOutlineRepairSource(resources:resources).record($0) })
            scanStructure=value;legacyRectangle=false;plan=value.record.plan
        }
    }
    func validate(project:WholeHomeDocument)throws { try resources.validate(project:project) }
    private static func legacyPlan(_ scene:SceneDocument)throws->ManualRoomPlan {
        guard let o=scene.origin,o.plan==nil,let catalog=scene.catalog,let geometry=scene.geometry else { throw Failure.unsupported }
        let walls=catalog.objects.filter { $0.kind == .wall },floors=catalog.objects.filter { $0.kind == .floor }
        guard walls.count==4,floors.count==1,catalog.objects.count==5,geometry.surfaces.count==4 else { throw Failure.unsupported }
        let w=o.width,d=o.depth,h=o.height,t=0.1
        let dimensions=[[w+2*t,h,t],[d,h,t],[w+2*t,h,t],[d,h,t]]
        let centers=[[0,h/2,-d/2-t/2],[w/2+t/2,h/2,0],[0,h/2,d/2+t/2],[-w/2-t/2,h/2,0]]
        func same(_ a:[Double],_ b:[Double])->Bool { a.count==b.count && zip(a,b).allSatisfy { abs($0-$1)<1e-8 } }
        for i in 0..<4 {
            let p=centers[i],transform:[Double]=(i==1 || i==3) ? [0,0,-1,0,0,1,0,0,1,0,0,0,p[0],p[1],p[2],1]:[1,0,0,0,0,1,0,0,0,0,1,0,p[0],p[1],p[2],1]
            guard same(walls[i].dimensions,dimensions[i]),same(walls[i].transform,transform),geometry.walls.contains(where:{ $0.id==walls[i].id && abs($0.height-h)<1e-8 }) else { throw Failure.unsupported }
        }
        guard same(floors[0].dimensions,[w,t,d]),same(floors[0].transform,[1,0,0,0,0,1,0,0,0,0,1,0,0,-t/2,0,1]) else { throw Failure.unsupported }
        return try ManualRoomPlan(vertices:[.init(id:walls[0].id,x:-w/2,z:-d/2),.init(id:walls[1].id,x:w/2,z:-d/2),.init(id:walls[2].id,x:w/2,z:d/2),.init(id:walls[3].id,x:-w/2,z:d/2)],floorID:floors[0].id).validated(height:h)
    }
    enum Failure:LocalizedError {
        case unsupported,changed,unchanged,confirmation
        var errorDescription:String? { switch self {
        case .unsupported:return "此入口仅编辑手动建立的房间；扫描房间或含自动采集的房间结构暂不支持直接修改。原资料保留。"
        case .changed:return "项目、房间或资源已改变，请关闭后重新打开结构编辑。原资料保留。"
        case .unchanged:return "轮廓、层高和名称尚未变化，请调整后再预览。"
        case .confirmation:return "请先核对新外形与保留家具的位置，再确认更新。"
        } }
    }
}
struct ManualRoomStructureDraft {
    let source:ManualRoomEditSource
    let room:HomeRoomRecord
    let document:SceneDocument
    let directory:URL
    let geometryChanged:Bool
    let outsideObjectIDs:[UUID]
    let orphanAppearanceCount:Int
    private let fingerprint:Data
    static func prepare(source:ManualRoomEditSource,definition:ManualRoomDefinition,stagingParent:URL=FileManager.default.temporaryDirectory)throws->Self {
        try source.validate(project:source.project)
        guard definition.plan != nil,FloorPlanReference.sameImage(definition.reference,source.scene.origin?.reference) else { throw ManualRoomEditSource.Failure.unsupported }
        let folder=stagingParent.appendingPathComponent("HomeSceneStructure-"+UUID().uuidString)
        do {
            var next=try source.scanStructure?.build(definition:definition,scene:source.scene,in:folder) ?? definition.buildDraft(in:folder)
            let old=source.scene,oldDigest=old.assets!.scan,newDigest=next.assets!.scan
            let changed=oldDigest != newDigest
            let referenceChanged=try ManualRoomEditSource.fingerprint(next.origin?.reference) != ManualRoomEditSource.fingerprint(old.origin?.reference)
            guard changed || referenceChanged || definition.name.trimmingCharacters(in:.whitespacesAndNewlines) != source.room.name else { throw ManualRoomEditSource.Failure.unchanged }
            next.id=old.id
            next.catalog = .init(sceneID:old.id,modelDigest:next.assets!.model,scanDigest:newDigest,objects:next.catalog!.objects)
            next.points=old.points.map { p in var n=p;if changed { n.positionNeedsReview=true };return n }
            next.appearance = .init(sceneID:old.id,scanDigest:newDigest,overrides:old.appearance?.overrides ?? [])
            next.previousScanReview=changed ? old.review:old.previousScanReview
            next.previousScanAppearance=changed ? old.appearance:old.previousScanAppearance
            next.review=changed ? ScanReview():old.review
            next=try next.normalizedSchemaVersion().validated()
            var room=source.room;room.name=definition.name.trimmingCharacters(in:.whitespacesAndNewlines)
            let activeIDs=Set((room.addedObjects ?? []).filter { $0.sourceScanDigest==oldDigest && room.object(id:$0.id,in:old) != nil }.map(\.id))
            let activeModels=Set((room.furnitureModels ?? []).filter { model in
                room.matches(model:model,in:old) && (activeIDs.contains(model.objectID) || next.catalog?.objects.contains(where:{ $0.id==model.objectID }) == true)
            }.map(\.id))
            room.addedObjects=room.addedObjects?.map { activeIDs.contains($0.id) ? .init(object:$0.object,sourceScanDigest:newDigest):$0 }
            room.furnitureModels=room.furnitureModels?.map { m in
                guard activeModels.contains(m.id) else { return m }
                return .init(id:m.id,objectID:m.objectID,sourceScanDigest:newDigest,title:m.title,issue:m.issue,digest:m.digest,sourceDimensions:m.sourceDimensions,imageCount:m.imageCount,createdAt:m.createdAt,imported:m.imported,importOrientation:m.importOrientation)
            }
            room.furniturePlacements=room.furniturePlacements?.map { p in
                guard activeModels.contains(p.modelID) else { return p }
                return .init(objectID:p.objectID,modelID:p.modelID,sourceScanDigest:newDigest,x:p.x,y:p.y,z:p.z,heading:p.heading,scale:p.scale,shapeCorrection:p.shapeCorrection,meshCleanup:p.meshCleanup,surfaceColor:p.surfaceColor,partColors:p.partColors)
            }
            room.lampBindings=room.lampBindings?.map { b in
                guard b.sourceScanDigest==oldDigest,room.furnitureModels?.contains(where:{ activeModels.contains($0.id) && $0.objectID==b.objectID })==true else { return b }
                return .init(objectID:b.objectID,sourceScanDigest:newDigest,control:b.control,localControls:b.localControls,circuitApprovals:b.circuitApprovals)
            }
            if source.scanStructure != nil {
                let oldFrames=Dictionary(uniqueKeysWithValues:(old.scanCapture?.frames ?? []).map { ($0.id,$0) })
                let newFrames=Dictionary(uniqueKeysWithValues:(next.scanCapture?.frames ?? []).map { ($0.id,$0) })
                var seen:Set<ObjectScanReference>=[]
                room.scanReferences=try room.scanReferences?.compactMap { link in
                    var value=link
                    if link.scanDigest==oldDigest,source.room.object(id:link.objectID,in:old) != nil,room.object(id:link.objectID,in:next) != nil,
                       let before=oldFrames[link.frameID],let after=newFrames[link.frameID],
                       try ManualRoomEditSource.fingerprint(before)==ManualRoomEditSource.fingerprint(after) {
                        value = .init(objectID:link.objectID,frameID:link.frameID,scanDigest:newDigest)
                    }
                    return seen.insert(value).inserted ? value:nil
                }
            }
            guard room.validAddedObjects(in:next),room.validLampBindings(in:next),FurniturePlacement.valid(room.furniturePlacements ?? [],models:room.furnitureModels ?? []) else { throw ManualRoomEditSource.Failure.changed }
            let visible=FurnitureRenderItem.items(room:room,document:next,directory:source.directory)
            let outside=visible.filter { definition.plan?.contains(x:$0.placement.x,z:$0.placement.z) != true }.map { $0.record.objectID }
            try JSONEncoder().encode(next).write(to:folder.appendingPathComponent("scene.json"),options:.atomic)
            return try Self(source:source,room:room,document:next,directory:folder,geometryChanged:changed,outsideObjectIDs:outside,orphanAppearanceCount:next.orphanedAppearance.count,fingerprint:ManualRoomEditSource.fingerprint(next))
        } catch { try? FileManager.default.removeItem(at:folder);throw error }
    }
    func validate()throws {
        try ManualRoomEditSource.checkDirectory(directory)
        for (name,limit) in [("scene.json",5_000_000),(document.modelFile,450_000_000),(document.modelFile+".json",50_000_000)] { try ManualRoomEditSource.checkFile(directory.appendingPathComponent(name),limit:limit) }
        let current=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:directory.appendingPathComponent("scene.json"))).validated()
        guard try ManualRoomEditSource.fingerprint(current)==fingerprint,
              try SceneAssetDigests.hash(directory.appendingPathComponent(document.modelFile))==document.assets?.model,
              try SceneAssetDigests.hash(directory.appendingPathComponent(document.modelFile+".json"))==document.assets?.scan else { throw ManualRoomEditSource.Failure.changed }
    }
    func discard() { try? FileManager.default.removeItem(at:directory) }
}
extension WholeHomeStore {
    @discardableResult func saveManualRoomStructure(_ draft:ManualRoomStructureDraft,confirmed:Bool)->Bool {
        let folder=UUID(),target=directory.appendingPathComponent("rooms/"+folder.uuidString)
        let history=directory.appendingPathComponent(".saved-projects"),backup=history.appendingPathComponent(UUID().uuidString+".json"),latest=history.appendingPathComponent("latest.txt")
        var created=false,backupCreated=false,pointerWritten=false,previousPointer:Data?
        let pointer=Data(backup.deletingPathExtension().lastPathComponent.utf8)
        do {
            guard confirmed else { throw ManualRoomEditSource.Failure.confirmation }
            guard !transferBusy,pendingProjectImport==nil,draft.source.directory.standardizedFileURL==directory.standardizedFileURL else { throw ManualRoomEditSource.Failure.changed }
            try draft.source.validate(project:document);try draft.validate()
            guard let i=document.rooms.firstIndex(where:{ $0.id==draft.room.id }) else { throw ManualRoomEditSource.Failure.changed }
            for node in [history,latest] {
                if let attributes=try? FileManager.default.attributesOfItem(atPath:node.path),attributes[.type] as? FileAttributeType == .typeSymbolicLink { throw ManualRoomEditSource.Failure.changed }
            }
            if FileManager.default.fileExists(atPath:history.path) { try ManualRoomEditSource.checkDirectory(history) }
            if FileManager.default.fileExists(atPath:latest.path) { try ManualRoomEditSource.checkFile(latest,limit:100);previousPointer=try Data(contentsOf:latest) }
            guard !FileManager.default.fileExists(atPath:target.path) else { throw ManualRoomEditSource.Failure.changed }
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:false);created=true;try ManualRoomEditSource.checkDirectory(target)
            var scene=draft.document,review=draft.geometryChanged ? ScanReview():(draft.document.review ?? ScanReview())
            review.structureChecked=true;review.acceptedAt=Date();scene.review=review
            scene=try scene.validated()
            try JSONEncoder().encode(scene).write(to:target.appendingPathComponent("scene.json"),options:.atomic)
            for name in [scene.modelFile,scene.modelFile+".json"] { try FileManager.default.copyItem(at:draft.directory.appendingPathComponent(name),to:target.appendingPathComponent(name)) }
            guard try SceneAssetDigests.hash(target.appendingPathComponent(scene.modelFile))==scene.assets?.model,
                  try SceneAssetDigests.hash(target.appendingPathComponent(scene.modelFile+".json"))==scene.assets?.scan else { throw ManualRoomEditSource.Failure.changed }
            var next=document;next.rooms[i]=draft.room;next.rooms[i].folder=folder
            guard next.isValid else { throw SceneTransferError.invalidManifest }
            try draft.source.validate(project:document)
            if !FileManager.default.fileExists(atPath:history.path) { try FileManager.default.createDirectory(at:history,withIntermediateDirectories:false) }
            try draft.source.projectData.write(to:backup,options:.atomic);backupCreated=true
            guard (try? Data(contentsOf:latest))==previousPointer else { throw ManualRoomEditSource.Failure.changed }
            try pointer.write(to:latest,options:.atomic);pointerWritten=true
            guard commit(next) else { throw ManualRoomEditSource.Failure.changed }
            return true
        } catch {
            // Clean only this attempt's new folder, backup and pointer. Never restore the project manifest.
            if pointerWritten,(try? Data(contentsOf:latest))==pointer {
                if let previousPointer { try? previousPointer.write(to:latest,options:.atomic) } else { try? FileManager.default.removeItem(at:latest) }
            }
            if backupCreated { try? FileManager.default.removeItem(at:backup) }
            if created { try? FileManager.default.removeItem(at:target) }
            self.error="房间结构未更新：\(error.localizedDescription)";return false
        }
    }
}

import Foundation
import Darwin

/// An independent object belongs to a scan snapshot, without changing that scan's catalog.
struct AddedRoomObject:Codable,Equatable,Identifiable {
    let object:SceneObject
    let sourceScanDigest:String
    var id:UUID { object.id }
    var isValid:Bool {
        object.isValid && object.kind == .furniture && SceneObjectCatalog.isDigest(sourceScanDigest)
        && object.dimensions.allSatisfy { $0 > 0 && $0 <= 1000 }
        && object.transform.allSatisfy { abs($0) <= 1000 }
        && (0..<3).allSatisfy { column in (0..<3).reduce(0.0) { $0+pow(object.transform[column*4+$1],2) } > 0.000001 }
    }
    static func valid(_ values:[Self])->Bool {
        values.count <= 100 && Set(values.map(\.id)).count == values.count && values.allSatisfy(\.isValid)
    }
}

extension HomeRoomRecord {
    func validAddedObjects(in scene:SceneDocument)->Bool {
        let added=addedObjects ?? []
        guard AddedRoomObject.valid(added) else { return false }
        guard !added.isEmpty else { return true }
        guard sceneID == scene.id,let assets=scene.assets,let catalog=scene.catalog,catalog.isValid,
              catalog.sceneID == scene.id,catalog.modelDigest == assets.model,catalog.scanDigest == assets.scan else { return false }
        return Set(added.map(\.id)).isDisjoint(with:Set(catalog.objects.map(\.id)))
    }
    func object(id:UUID,in scene:SceneDocument)->SceneObject? {
        guard sceneID == scene.id,let assets=scene.assets,let catalog=scene.catalog,catalog.isValid,
              catalog.sceneID == scene.id,catalog.modelDigest == assets.model,catalog.scanDigest == assets.scan,
              validAddedObjects(in:scene) else { return nil }
        if let scanned=catalog.objects.first(where: { $0.id == id }) { return scanned }
        return addedObjects?.first { $0.id == id && $0.sourceScanDigest == assets.scan && $0.isValid }?.object
    }
}

struct FurnitureAdditionDraft {
    let addedObject:AddedRoomObject
    let record:FurnitureModelRecord
    var placement:FurniturePlacement
    let url:URL
    let sceneID:UUID
    private let sourceModelDigest:String
    private let sceneFingerprint:String
    private let directory:URL
    var renderItem:FurnitureRenderItem { FurnitureRenderItem(record:record,placement:placement,url:url,addedObject:addedObject.object) }

    private init(addedObject:AddedRoomObject,record:FurnitureModelRecord,placement:FurniturePlacement,url:URL,scene:SceneDocument,directory:URL)throws {
        self.addedObject=addedObject;self.record=record;self.placement=placement;self.url=url
        sceneID=scene.id;sourceModelDigest=scene.assets!.model;sceneFingerprint=try Self.fingerprint(scene);self.directory=directory
    }
    static func prepare(scene:SceneDocument,recipe:FurnitureCatalogRecipe,title:String,position:[Double],heading:Double,
                        stagingParent:URL=FileManager.default.temporaryDirectory)throws->Self {
        let source=try scene.validated(),name=title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard recipe.isValid,!name.isEmpty,name.count <= 80,position.count == 3,
              position.allSatisfy({ $0.isFinite && abs($0) <= 1000 }),heading.isFinite,
              let assets=source.assets,let catalog=source.catalog,catalog.isValid,
              catalog.sceneID == source.id,catalog.modelDigest == assets.model,catalog.scanDigest == assets.scan else { throw Failure.invalid }
        let normalized=HomeRoomPose.normalizedHeading(heading),radians=normalized*Double.pi/180,c=cos(radians),s=sin(radians)
        let transform=[c,0,s,0,0,1,0,0,-s,0,c,0,position[0],position[1]+recipe.dimensions[1]/2,position[2],1]
        let object=SceneObject(id:UUID(),kind:.furniture,category:recipe.kind.rawValue,dimensions:recipe.dimensions,transform:transform)
        let added=AddedRoomObject(object:object,sourceScanDigest:assets.scan)
        guard added.isValid else { throw Failure.invalid }
        let directory=stagingParent.appendingPathComponent("HomeSceneFurnitureAddition-"+UUID().uuidString,isDirectory:true)
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let id=UUID(),url=directory.appendingPathComponent(id.uuidString+".usdz")
            try recipe.writeUSDZ(to:url);try FurnitureModelFiles.validate(url)
            let record=FurnitureModelRecord(id:id,objectID:object.id,sourceScanDigest:assets.scan,title:name,issue:.shape,
                digest:try SceneAssetDigests.hash(url),sourceDimensions:recipe.dimensions,imageCount:0,createdAt:Date(),imported:true)
            let placement=FurniturePlacement(objectID:object.id,modelID:id,sourceScanDigest:assets.scan,
                x:position[0],y:position[1],z:position[2],heading:normalized,scale:1)
            guard record.isValid,placement.isValid else { throw Failure.invalid }
            try Task.checkCancellation()
            return try Self(addedObject:added,record:record,placement:placement,url:url,scene:source,directory:directory)
        } catch { try? FileManager.default.removeItem(at:directory);throw error }
    }
    func discard() { try? FileManager.default.removeItem(at:directory) }

    static func prepareImported(scene:SceneDocument,asset:FurnitureImportAsset,inspection:FurnitureImportInspection,
                                orientation:FurnitureImportOrientation,scale:Double,title:String,kind:FurnitureCatalogKind?,
                                position:[Double],heading:Double,stagingParent:URL=FileManager.default.temporaryDirectory)throws->Self {
        let source=try scene.validated(),name=title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let dimensions=inspection.dimensions(orientation:orientation,scale:scale),!name.isEmpty,name.count<=80,
              position.count==3,position.allSatisfy({ $0.isFinite && abs($0)<=1000 }),heading.isFinite,
              let assets=source.assets,let catalog=source.catalog,catalog.isValid,
              catalog.sceneID==source.id,catalog.modelDigest==assets.model,catalog.scanDigest==assets.scan else { throw Failure.invalid }
        try FurnitureModelFiles.validate(asset.url,digest:asset.digest)
        let angle=HomeRoomPose.normalizedHeading(heading),radians=angle*Double.pi/180,c=cos(radians),s=sin(radians)
        let transform=[c,0,s,0,0,1,0,0,-s,0,c,0,position[0],position[1]+dimensions[1]/2,position[2],1]
        let object=SceneObject(id:UUID(),kind:.furniture,category:kind?.rawValue ?? "importedFurniture",dimensions:dimensions,transform:transform)
        let added=AddedRoomObject(object:object,sourceScanDigest:assets.scan)
        guard added.isValid else { throw Failure.invalid }
        let folder=stagingParent.appendingPathComponent("HomeSceneImportedAddition-"+UUID().uuidString,isDirectory:true)
        do {
            try Task.checkCancellation();try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let id=UUID(),url=folder.appendingPathComponent(id.uuidString+".usdz")
            try FileManager.default.copyItem(at:asset.url,to:url);try FurnitureModelFiles.validate(url,digest:asset.digest)
            let record=FurnitureModelRecord(id:id,objectID:object.id,sourceScanDigest:assets.scan,title:name,issue:.detail,
                digest:asset.digest,sourceDimensions:dimensions,imageCount:0,createdAt:Date(),imported:true,
                importOrientation:orientation == .asLoaded ? nil:orientation)
            let placement=FurniturePlacement(objectID:object.id,modelID:id,sourceScanDigest:assets.scan,
                x:position[0],y:position[1],z:position[2],heading:angle,scale:scale,shapeCorrection:orientation.correction)
            guard record.isValid,placement.isValid else { throw Failure.invalid }
            try Task.checkCancellation()
            return try Self(addedObject:added,record:record,placement:placement,url:url,scene:source,directory:folder)
        } catch { try? FileManager.default.removeItem(at:folder);throw error }
    }

    /// A starting estimate only: floor surfaces may use local Y or local Z as their thin axis.
    static func suggestedPosition(scene:SceneDocument,kind:FurnitureCatalogKind,dimensions:[Double])->[Double] {
        if let point=scene.origin?.plan?.interiorPoint { return [point.x,0,point.z] }
        let objects=scene.catalog?.objects.filter(\.isValid) ?? []
        let floors=objects.filter { object in
            guard object.kind == .floor,let thin=(0..<3).min(by: { object.dimensions[$0] < object.dimensions[$1] }) else { return false }
            let length=sqrt((0..<3).reduce(0.0) { $0+pow(object.transform[thin*4+$1],2) })
            return length > 0.000001 && abs(object.transform[thin*4+1])/length >= 0.8
        }
        if let floor=floors.max(by: { $0.dimensions.sorted().suffix(2).reduce(1,*) < $1.dimensions.sorted().suffix(2).reduce(1,*) }),
           let thin=(0..<3).min(by: { floor.dimensions[$0] < floor.dimensions[$1] }) {
            let position=[floor.transform[12],floor.transform[13]+abs(floor.transform[thin*4+1])*floor.dimensions[thin]/2,floor.transform[14]]
            if position.allSatisfy({ $0.isFinite && abs($0) <= 1000 }) { return position }
        }
        let walls=objects.filter { $0.kind == .wall }
        var bases:[Double]=[]
        for wall in walls {
            var halfHeight:Double=0
            for axis in 0..<3 { halfHeight += abs(wall.transform[axis*4+1])*wall.dimensions[axis]/2 }
            let base:Double=wall.transform[13]-halfHeight
            if base.isFinite,abs(base) <= 1000 { bases.append(base) }
        }
        bases.sort()
        if !walls.isEmpty,!bases.isEmpty {
            let x=walls.map { $0.transform[12] }.reduce(0,+)/Double(walls.count),z=walls.map { $0.transform[14] }.reduce(0,+)/Double(walls.count)
            if x.isFinite,z.isFinite,abs(x) <= 1000,abs(z) <= 1000 { return [x,bases[bases.count/2],z] }
        }
        return [0,0,0]
    }
    private static func fingerprint(_ scene:SceneDocument)throws->String {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return ScanReferenceFrame.hash(try encoder.encode(scene))
    }
    fileprivate func validate(room:HomeRoomRecord,at roomRoot:URL)throws {
        let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:roomRoot.appendingPathComponent("scene.json"))).validated()
        guard scene.id == sceneID,room.sceneID == sceneID,try Self.fingerprint(scene) == sceneFingerprint,
              scene.assets?.scan == addedObject.sourceScanDigest,scene.assets?.model == sourceModelDigest,
              room.validAddedObjects(in:scene),let catalog=scene.catalog,
              !catalog.objects.contains(where: { $0.id == addedObject.id }),
              !(room.addedObjects ?? []).contains(where: { $0.id == addedObject.id }),
              !(room.furnitureModels ?? []).contains(where: { $0.objectID == addedObject.id }) else { throw Failure.changed }
        let model=roomRoot.appendingPathComponent(scene.modelFile),scan=roomRoot.appendingPathComponent(scene.modelFile+".json")
        for file in [model,scan,roomRoot.appendingPathComponent("scene.json")] {
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true,values.isSymbolicLink != true else { throw Failure.invalid }
        }
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard assets.scan == addedObject.sourceScanDigest,assets.model == sourceModelDigest,
              try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:sceneID,assets:assets).objects == catalog.objects else { throw Failure.changed }
    }
    fileprivate static func checkedDirectory(_ url:URL)throws {
        let values=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory == true,values.isSymbolicLink != true else { throw Failure.invalid }
    }
    fileprivate static func copyExclusive(_ source:URL,to target:URL,onCreate:()->Void)throws {
        let descriptor=Darwin.open(target.path,O_WRONLY|O_CREAT|O_EXCL,mode_t(0o600))
        guard descriptor >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        onCreate()
        let output=FileHandle(fileDescriptor:descriptor,closeOnDealloc:true);defer { try? output.close() }
        let input=try FileHandle(forReadingFrom:source);defer { try? input.close() }
        var size=0
        while let bytes=try input.read(upToCount:1_048_576),!bytes.isEmpty {
            size += bytes.count;guard size <= FurnitureModelFiles.maximumSize else { throw Failure.invalid }
            try output.write(contentsOf:bytes)
        }
        try output.synchronize()
    }
    enum Failure:LocalizedError {
        case invalid,changed,limit
        var errorDescription:String? {
            switch self {
            case .invalid:return "新增家具的尺寸、位置、模型或来源无效"
            case .changed:return "项目或房间快照已更新，请关闭草稿后重新添加；原数据保留"
            case .limit:return "项目最多保留 100 个独立家具模型，请先减少模型数量"
            }
        }
    }
}

extension WholeHomeStore {
    @discardableResult func saveFurnitureAddition(_ draft:FurnitureAdditionDraft,roomID:UUID,expectedRevision:Int)->Bool {
        var copied=false
        let target=furnitureURL(draft.record)
        do {
            guard document.revision == expectedRevision,let index=document.rooms.firstIndex(where: { $0.id == roomID }),
                  draft.addedObject.isValid,draft.record.isValid,draft.placement.isValid,
                  draft.record.objectID == draft.addedObject.id,draft.placement.objectID == draft.addedObject.id,
                  draft.placement.modelID == draft.record.id,draft.record.sourceScanDigest == draft.addedObject.sourceScanDigest,
                  draft.placement.sourceScanDigest == draft.addedObject.sourceScanDigest,
                  draft.record.sourceDimensions == draft.addedObject.object.dimensions,
                  !document.furnitureModels.contains(where: { $0.id == draft.record.id }),
                  !(document.rooms[index].addedObjects ?? []).contains(where: { $0.id == draft.addedObject.id }),
                  !FileManager.default.fileExists(atPath:target.path) else { throw FurnitureAdditionDraft.Failure.changed }
            guard document.furnitureModels.count < 100 else { throw FurnitureAdditionDraft.Failure.limit }
            let room=document.rooms[index],roomRoot=roomDirectory(room),folder=target.deletingLastPathComponent()
            for path in [directory,directory.appendingPathComponent("rooms"),roomRoot] { try FurnitureAdditionDraft.checkedDirectory(path) }
            try draft.validate(room:room,at:roomRoot)
            try FurnitureModelFiles.validate(draft.url,digest:draft.record.digest)
            if FileManager.default.fileExists(atPath:folder.path) { try FurnitureAdditionDraft.checkedDirectory(folder) }
            else { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true) }
            try FurnitureAdditionDraft.copyExclusive(draft.url,to:target) { copied=true }
            try FurnitureModelFiles.validate(target,digest:draft.record.digest)
            try draft.validate(room:room,at:roomRoot)
            var next=document
            next.rooms[index].addedObjects=(next.rooms[index].addedObjects ?? [])+[draft.addedObject]
            next.rooms[index].furnitureModels=(next.rooms[index].furnitureModels ?? [])+[draft.record]
            next.rooms[index].furniturePlacements=(next.rooms[index].furniturePlacements ?? [])+[draft.placement]
            guard commit(next) else { throw NSError(domain:"HomeScene.FurnitureAddition",code:1,userInfo:[NSLocalizedDescriptionKey:error ?? "项目保存失败"]) }
            return true
        } catch {
            if copied { try? FileManager.default.removeItem(at:target) }
            self.error="新增家具未保存：\(error.localizedDescription)";return false
        }
    }
    @discardableResult func removeAddedObject(objectID:UUID,roomID:UUID,expectedRevision:Int)->Bool {
        guard document.revision == expectedRevision,let index=document.rooms.firstIndex(where: { $0.id == roomID }),
              document.rooms[index].addedObjects?.contains(where: { $0.id == objectID }) == true else {
            error="新增家具已变化，请重新打开列表；原数据保留";return false
        }
        var next=document
        next.rooms[index].lampBindings?.removeAll { $0.objectID == objectID }
        if next.rooms[index].lampBindings?.isEmpty==true { next.rooms[index].lampBindings=nil }
        next.rooms[index].addedObjects?.removeAll { $0.id == objectID }
        next.rooms[index].furniturePlacements?.removeAll { $0.objectID == objectID }
        next.rooms[index].furnitureModels?.removeAll { $0.objectID == objectID }
        next.rooms[index].scanReferences?.removeAll { $0.objectID == objectID }
        for photoIndex in next.rooms[index].photos.indices where next.rooms[index].photos[photoIndex].objectID == objectID {
            next.rooms[index].photos[photoIndex].objectID=nil
        }
        if next.rooms[index].addedObjects?.isEmpty == true { next.rooms[index].addedObjects=nil }
        if next.rooms[index].furnitureModels?.isEmpty == true { next.rooms[index].furnitureModels=nil }
        if next.rooms[index].furniturePlacements?.isEmpty == true { next.rooms[index].furniturePlacements=nil }
        if next.rooms[index].scanReferences?.isEmpty == true { next.rooms[index].scanReferences=nil }
        // Assets remain recoverable for project history; only current metadata is detached.
        return commit(next)
    }
}

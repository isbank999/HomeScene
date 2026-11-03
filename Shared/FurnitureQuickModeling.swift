import Foundation
import Darwin

struct FurnitureQuickModelSelection {
    let objectID:UUID
    let recipe:FurnitureCatalogRecipe
    var surfaceColor:FurnitureSurfaceColor?=nil
    var referenceFrameIDs:[UUID]=[]
}

/// Generated assets stay outside the project until one explicit atomic save.
struct FurnitureQuickModelDraft {
    struct Entry {
        let record:FurnitureModelRecord
        let placement:FurniturePlacement
        let url:URL
        var addedObject:SceneObject?=nil
    }
    let sceneID:UUID
    let sourceScanDigest:String
    let sourceModelDigest:String
    let entries:[Entry]
    private let sceneFingerprint:String
    private let objects:[SceneObject]
    private let allowedReplacements:Set<UUID>
    private let directory:URL
    private let sourceRoom:HomeRoomRecord?

    private init(scene:SceneDocument,entries:[Entry],objects:[SceneObject],allowedReplacements:Set<UUID>,directory:URL,room:HomeRoomRecord?)throws {
        sceneID=scene.id;sourceScanDigest=scene.assets!.scan;sourceModelDigest=scene.assets!.model
        sceneFingerprint=try Self.fingerprint(scene);self.entries=entries;self.objects=objects
        self.allowedReplacements=allowedReplacements;self.directory=directory
        sourceRoom=room
    }
    var renderItems:[FurnitureRenderItem] { entries.map { FurnitureRenderItem(record:$0.record,placement:$0.placement,url:$0.url,addedObject:$0.addedObject) } }
    func overriding(existing:[FurnitureRenderItem])->[FurnitureRenderItem] {
        let selected=Set(entries.map { $0.record.objectID })
        return existing.filter { !selected.contains($0.record.objectID) }+renderItems
    }
    /// This synchronous generator is intended for a background task; it never opens a store.
    static func prepare(scene:SceneDocument,selections:[FurnitureQuickModelSelection],stagingParent:URL=FileManager.default.temporaryDirectory,allowReplacing:Set<UUID>=[],room:HomeRoomRecord?=nil,preserveExistingColors:Bool=true)throws->Self {
        let source=try scene.validated()
        guard let catalog=source.catalog,let assets=source.assets,catalog.isValid,
              catalog.sceneID == source.id,catalog.scanDigest == assets.scan,catalog.modelDigest == assets.model,
              !selections.isEmpty,selections.count <= 100,
              Set(selections.map(\.objectID)).count == selections.count,
              allowReplacing.isSubset(of:Set(selections.map(\.objectID))) else { throw Failure.invalidSelection }
        if let room {
            guard room.sceneID==source.id,room.validAddedObjects(in:source) else { throw Failure.invalidSelection }
        }
        let objects=try selections.map { selection->SceneObject in
            let candidate=room?.object(id:selection.objectID,in:source) ?? catalog.objects.first { $0.id==selection.objectID }
            guard let object=candidate,object.kind == .furniture,
                  selection.recipe.isValid,selection.recipe.dimensions == object.dimensions,
                  selection.surfaceColor?.isValid ?? true,
                  selection.referenceFrameIDs.count<=20,Set(selection.referenceFrameIDs).count==selection.referenceFrameIDs.count,
                  Set(selection.referenceFrameIDs).isSubset(of:Set(source.scanCapture?.frames.map(\.id) ?? [])) else { throw Failure.invalidSelection }
            if let before=room?.furniturePlacements?.first(where:{ $0.objectID==object.id }) {
                guard allowReplacing.contains(object.id),before.isValid,
                      let old=room?.furnitureModels?.first(where:{ $0.id==before.modelID }),room?.matches(model:old,in:source)==true else { throw Failure.invalidSelection }
                if selection.recipe.bedAppearance != nil || selection.recipe.seatingAppearance != nil {
                    guard before.shapeCorrection==nil,before.meshCleanup==nil,(before.partColors ?? []).isEmpty,
                          let old=room?.furnitureModels?.first(where:{ $0.id==before.modelID }),
                          old.photoAppearance != nil || old.seatingAppearance != nil || old.imageCount==0 else { throw Failure.invalidSelection }
                }
            }
            return object
        }
        let directory=stagingParent.appendingPathComponent("HomeSceneQuickFurniture-"+UUID().uuidString,isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var entries:[Entry]=[]
            for (selection,object) in zip(selections,objects) {
                try Task.checkCancellation()
                let id=UUID(),url=directory.appendingPathComponent(id.uuidString+".usdz")
                try selection.recipe.writeUSDZ(to:url)
                try FurnitureModelFiles.validate(url)
                let suffix=selection.recipe.silhouette == .original ? "":" · \(selection.recipe.silhouette.title)"
                let photo=selection.recipe.bedAppearance != nil || selection.recipe.seatingAppearance != nil
                let title=photo ? "\(selection.recipe.kind.title) · 参考实景":"标准\(selection.recipe.kind.title)\(suffix)（示意）"
                let record=FurnitureModelRecord(id:id,objectID:object.id,sourceScanDigest:assets.scan,
                    title:title,issue:.shape,digest:try SceneAssetDigests.hash(url),
                    sourceDimensions:object.dimensions,imageCount:selection.referenceFrameIDs.count,createdAt:Date(),imported:true,
                    photoAppearance:selection.recipe.bedAppearance,seatingAppearance:selection.recipe.seatingAppearance)
                let dims=selection.recipe.dimensions
                let bounds=FurnitureModelBounds(min:[-dims[0]/2,0,-dims[2]/2],max:[dims[0]/2,dims[1],dims[2]/2])
                guard record.isValid,var placement=FurniturePlacement.fitted(record:record,object:object,bounds:bounds) else { throw Failure.invalidSelection }
                if let before=room?.furniturePlacements?.first(where:{ $0.objectID==object.id }) {
                    placement.x=before.x;placement.y=before.y;placement.z=before.z;placement.heading=before.heading
                    if selection.recipe.bedAppearance != nil || selection.recipe.seatingAppearance != nil { placement.scale=before.scale }
                    else if preserveExistingColors { placement.surfaceColor=before.surfaceColor }
                }
                if let color=selection.surfaceColor { placement.surfaceColor=color }
                guard placement.isValid else { throw Failure.invalidSelection }
                let added=room?.addedObjects?.first { $0.id==object.id && $0.sourceScanDigest==assets.scan }?.object
                entries.append(Entry(record:record,placement:placement,url:url,addedObject:added))
            }
            try Task.checkCancellation()
            return try Self(scene:source,entries:entries,objects:objects,allowedReplacements:allowReplacing,directory:directory,room:room)
        } catch { try? FileManager.default.removeItem(at:directory);throw error }
    }
    func discard() { try? FileManager.default.removeItem(at:directory) }

    private static func fingerprint<T:Encodable>(_ scene:T)throws->String {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return ScanReferenceFrame.hash(try encoder.encode(scene))
    }
    /// O_EXCL establishes ownership before writing, including partial-write failures.
    fileprivate static func copyExclusive(_ source:URL,to target:URL,onCreate:()->Void)throws {
        let descriptor=Darwin.open(target.path,O_WRONLY|O_CREAT|O_EXCL,mode_t(0o600))
        guard descriptor >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        onCreate()
        let output=FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        defer { try? output.close() }
        let input=try FileHandle(forReadingFrom:source)
        defer { try? input.close() }
        var size=0
        while let bytes=try input.read(upToCount:1_048_576),!bytes.isEmpty {
            size += bytes.count
            guard size <= FurnitureModelFiles.maximumSize else { throw ScenePackage.Failure.invalid }
            try output.write(contentsOf:bytes)
        }
        try output.synchronize()
    }
    @discardableResult fileprivate func validate(room:HomeRoomRecord,at roomDirectory:URL,projectDirectory:URL)throws->SceneDocument {
        if let sourceRoom {
            guard try Self.fingerprint(room)==Self.fingerprint(sourceRoom) else { throw Failure.changed }
        }
        let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:roomDirectory.appendingPathComponent("scene.json"))).validated()
        guard room.sceneID == sceneID,scene.id == sceneID,try Self.fingerprint(scene) == sceneFingerprint,
              scene.assets?.scan == sourceScanDigest,scene.assets?.model == sourceModelDigest,
              let catalog=scene.catalog else { throw Failure.changed }
        let model=roomDirectory.appendingPathComponent(scene.modelFile),scan=roomDirectory.appendingPathComponent(scene.modelFile+".json")
        for file in [roomDirectory.appendingPathComponent("scene.json"),model,scan] {
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile==true,values.isSymbolicLink != true else { throw Failure.changed }
        }
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard assets.scan == sourceScanDigest,assets.model == sourceModelDigest,
              try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:scene.id,assets:assets).objects == catalog.objects,
              room.validAddedObjects(in:scene),
              objects.allSatisfy({ object in room.object(id:object.id,in:scene)==object }),
              Set((room.furniturePlacements ?? []).map(\.objectID)).intersection(Set(objects.map(\.id))).isSubset(of:allowedReplacements) else { throw Failure.changed }
        if sourceRoom != nil {
            for object in objects {
                if let prior=room.furniturePlacements?.first(where:{ $0.objectID==object.id }) {
                    guard let model=room.furnitureModels?.first(where:{ $0.id==prior.modelID }),room.matches(model:model,in:scene) else { throw Failure.changed }
                    try FurnitureModelFiles.validate(projectDirectory.appendingPathComponent("furniture").appendingPathComponent(model.filename),digest:model.digest)
                }
            }
        }
        return scene
    }
    enum Failure:LocalizedError {
        case invalidSelection,changed,limit,unsafeDirectory
        var errorDescription:String? {
            switch self {
            case .invalidSelection:return "请选择当前有效的家具与配色；标准模型尺寸须与对应对象外框一致，替换已有模型须明确勾选"
            case .changed:return "房间、扫描或已放置家具已变化，请关闭草稿后重新生成；原房间保留"
            case .limit:return "项目最多保留 100 个独立家具模型，请减少本次选择"
            case .unsafeDirectory:return "家具目录或目标文件不适合保存；原模型保留"
            }
        }
    }
}

extension WholeHomeStore {
    /// Validate the entire batch first, publish all records/placements with one manifest commit.
    @discardableResult func saveQuickFurnitureDraft(_ draft:FurnitureQuickModelDraft,roomID:UUID,expectedRevision:Int,renderStyle:SceneRenderStyle?=nil,lighting:ScenePresentationLighting?=nil,appearance:SceneAppearanceLayer?=nil,furnitureColors:[UUID:String]=[:])->Bool {
        var copied:[URL]=[]
        do {
            guard document.revision == expectedRevision,let index=document.rooms.firstIndex(where: { $0.id == roomID }),
                  !draft.entries.isEmpty,Set(draft.entries.map { $0.record.objectID }).count == draft.entries.count,
                  Set(draft.entries.map { $0.record.id }).count == draft.entries.count else { throw FurnitureQuickModelDraft.Failure.changed }
            guard document.furnitureModels.count+draft.entries.count <= 100 else { throw FurnitureQuickModelDraft.Failure.limit }
            let room=document.rooms[index],roomRoot=roomDirectory(room),folder=directory.appendingPathComponent("furniture",isDirectory:true)
            let scene=try draft.validate(room:room,at:roomRoot,projectDirectory:directory)
            try validateCuteHomeProjectSnapshot()
            try CuteHomeAppearance.validateSource(scene,room:room,roomDirectory:roomRoot,projectDirectory:directory)
            // Color keys refer to already placed furniture, before generated replacements are appended.
            var next=document
            next.rooms[index]=try CuteHomeAppearance.applying(appearance,furnitureColors:furnitureColors,to:room,in:scene)
            next.rooms[index].furnitureModels=(next.rooms[index].furnitureModels ?? [])+draft.entries.map(\.record)
            let selected=Set(draft.entries.map { $0.record.objectID })
            let generatedPlacements=draft.entries.map { entry in
                var placement=entry.placement
                if let hex=furnitureColors[placement.objectID] { placement.surfaceColor=FurnitureSurfaceColor(hex:hex) }
                return placement
            }
            next.rooms[index].furniturePlacements=(next.rooms[index].furniturePlacements ?? []).filter { !selected.contains($0.objectID) }+generatedPlacements
            if let renderStyle { next.renderStyle=renderStyle == .original ? nil:renderStyle }
            if let lighting { next.presentationLighting=lighting == .original ? nil:lighting }
            guard next.isValid else { throw CuteHomeAppearance.Failure.invalid }
            if FileManager.default.fileExists(atPath:folder.path) {
                let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard values.isDirectory == true,values.isSymbolicLink != true else { throw FurnitureQuickModelDraft.Failure.unsafeDirectory }
            }
            for entry in draft.entries {
                guard entry.record.isValid,entry.placement.isValid,entry.record.objectID == entry.placement.objectID,
                      entry.record.id == entry.placement.modelID,entry.record.sourceScanDigest == draft.sourceScanDigest,
                      entry.placement.sourceScanDigest == draft.sourceScanDigest,
                      !document.furnitureModels.contains(where: { $0.id == entry.record.id }),
                      !FileManager.default.fileExists(atPath:furnitureURL(entry.record).path) else { throw FurnitureQuickModelDraft.Failure.changed }
                try FurnitureModelFiles.validate(entry.url,digest:entry.record.digest)
            }
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            for entry in draft.entries {
                let target=furnitureURL(entry.record)
                try FurnitureQuickModelDraft.copyExclusive(entry.url,to:target) { copied.append(target) }
                try FurnitureModelFiles.validate(target,digest:entry.record.digest)
            }
            // Catch a concurrent scene/scan update while files were being copied.
            try draft.validate(room:room,at:roomRoot,projectDirectory:directory)
            try CuteHomeAppearance.validateSource(scene,room:room,roomDirectory:roomRoot,projectDirectory:directory)
            try validateCuteHomeProjectSnapshot()
            guard commit(next) else { throw NSError(domain:"HomeScene.QuickFurniture",code:1,userInfo:[NSLocalizedDescriptionKey:error ?? "项目保存失败"]) }
            return true
        } catch {
            copied.forEach { try? FileManager.default.removeItem(at:$0) }
            self.error="批量家具未保存：\(error.localizedDescription)";return false
        }
    }
}

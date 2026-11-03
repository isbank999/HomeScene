import Foundation

struct FurnitureColorAssignment {
    let objectID:UUID
    let modelID:UUID
    let color:FurnitureSurfaceColor?
    var clearPartColors=false
}
/// A proposal contains no replacement geometry and cannot change placement or controls.
struct FurnitureColorProposal {
    struct Change {
        let record:FurnitureModelRecord
        let before:FurniturePlacement
        let after:FurniturePlacement
    }
    let sceneID:UUID
    let roomID:UUID
    let changes:[Change]
    private let sceneFingerprint:String
    private let roomFingerprint:String
    var hasChanges:Bool { changes.contains { $0.before != $0.after } }
    static func prepare(scene:SceneDocument,room:HomeRoomRecord,assignments:[FurnitureColorAssignment])throws->Self {
        let scene=try scene.validated()
        guard room.sceneID==scene.id,room.validAddedObjects(in:scene),!assignments.isEmpty,assignments.count<=100,
              Set(assignments.map(\.objectID)).count==assignments.count else { throw Failure.invalid }
        var changes:[Change]=[]
        for value in assignments {
            guard value.color?.isValid ?? true,
                  let record=room.furnitureModels?.first(where:{ $0.id==value.modelID && $0.objectID==value.objectID }),
                  room.matches(model:record,in:scene),
                  let before=room.furniturePlacements?.first(where:{ $0.objectID==value.objectID && $0.modelID==value.modelID }),
                  before.isValid,before.sourceScanDigest==record.sourceScanDigest else { throw Failure.invalid }
            var after=before;after.surfaceColor=value.color
            if value.clearPartColors { after.partColors=nil }
            changes.append(Change(record:record,before:before,after:after))
        }
        return try Self(sceneID:scene.id,roomID:room.id,changes:changes,sceneFingerprint:fingerprint(scene),roomFingerprint:fingerprint(room))
    }
    func preview(_ items:[FurnitureRenderItem])->[FurnitureRenderItem] {
        items.map { item in
            guard let change=changes.first(where:{ $0.record==item.record && $0.before==item.placement }) else { return item }
            return FurnitureRenderItem(record:item.record,placement:change.after,url:item.url,addedObject:item.addedObject)
        }
    }
    fileprivate static func fingerprint<T:Encodable>(_ value:T)throws->String {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return ScanReferenceFrame.hash(try encoder.encode(value))
    }
    fileprivate func validate(room:HomeRoomRecord,at root:URL,projectDirectory:URL)throws {
        guard room.id==roomID,try Self.fingerprint(room)==roomFingerprint else { throw Failure.changed }
        let manifest=root.appendingPathComponent("scene.json")
        let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
        guard scene.id==sceneID,try Self.fingerprint(scene)==sceneFingerprint,let assets=scene.assets,let catalog=scene.catalog else { throw Failure.changed }
        let model=root.appendingPathComponent(scene.modelFile),scan=root.appendingPathComponent(scene.modelFile+".json")
        for file in [manifest,model,scan] {
            let attributes=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard attributes.isRegularFile==true,attributes.isSymbolicLink != true else { throw Failure.changed }
        }
        let actual=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard actual.model==assets.model,actual.scan==assets.scan,
              try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:sceneID,assets:actual).objects==catalog.objects else { throw Failure.changed }
        for change in changes {
            guard room.matches(model:change.record,in:scene),change.after.isValid,
                  room.furniturePlacements?.contains(change.before)==true else { throw Failure.changed }
            let url=projectDirectory.appendingPathComponent("furniture").appendingPathComponent(change.record.filename)
            try FurnitureModelFiles.validate(url,digest:change.record.digest)
        }
    }
    enum Failure:LocalizedError {
        case invalid,changed,noChange
        var errorDescription:String? {
            switch self {
            case .invalid:return "请选择当前已摆放的家具模型和有效颜色"
            case .changed:return "项目、房间或模型已更新，请关闭提案后重新打开；原配色保留"
            case .noChange:return "所选配色与当前相同，无需保存"
            }
        }
    }
}
extension WholeHomeStore {
    @discardableResult func saveColorProposal(_ proposal:FurnitureColorProposal,expectedRevision:Int)->Bool {
        do {
            guard document.revision==expectedRevision,let index=document.rooms.firstIndex(where:{ $0.id==proposal.roomID }) else { throw FurnitureColorProposal.Failure.changed }
            guard proposal.hasChanges else { throw FurnitureColorProposal.Failure.noChange }
            let room=document.rooms[index]
            try proposal.validate(room:room,at:roomDirectory(room),projectDirectory:directory)
            var next=document
            for change in proposal.changes {
                guard let position=next.rooms[index].furniturePlacements?.firstIndex(where:{ $0==change.before }) else { throw FurnitureColorProposal.Failure.changed }
                next.rooms[index].furniturePlacements?[position]=change.after
            }
            // One atomic manifest commit; no model files, scene files or images are written.
            return commit(next)
        } catch { self.error="配色提案未保存：\(error.localizedDescription)";return false }
    }
}

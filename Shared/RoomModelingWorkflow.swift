import Foundation

enum RoomModelingTool:Equatable {
    case add,importModel,refine(UUID),color(UUID)
    var modelID:UUID? { switch self { case .refine(let id),.color(let id):return id;default:return nil } }
    var title:String { switch self { case .add:return "添加家具 / 灯具";case .importModel:return "导入家具 USDZ";case .refine:return "调整 / 修形";case .color:return "参考取色" } }
}
struct RoomModelingRequest:Identifiable {
    let id=UUID()
    let roomID:UUID
    let tool:RoomModelingTool
    let selectedObjectID:UUID?
    func model(room:HomeRoomRecord,scene:SceneDocument)->FurnitureModelRecord? {
        guard room.id==roomID,room.sceneID==scene.id,let id=tool.modelID,
              let model=room.furnitureModels?.first(where:{ $0.id==id }),
              selectedObjectID==model.objectID,room.matches(model:model,in:scene) else { return nil }
        return model
    }
}
enum RoomModelingTransition:Equatable {
    case blocked,open,confirmChanges
    static func evaluate(changed:Bool,stale:Bool,dragging:Bool,comparing:Bool)->Self {
        guard !stale,!dragging,!comparing else { return .blocked }
        return changed ? .confirmChanges:.open
    }
}

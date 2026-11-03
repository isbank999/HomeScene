import SwiftUI

/// Every tool is scoped to the selected room and exact model; no current-room fallback.
struct RoomModelingToolView:View {
    @ObservedObject var project:WholeHomeStore
    let request:RoomModelingRequest
    var onSaved:((FurnitureModelRecord)->Void)?=nil
    @StateObject private var scene:SceneStore
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,request:RoomModelingRequest,onSaved:((FurnitureModelRecord)->Void)?=nil) {
        self.project=project;self.request=request;self.onSaved=onSaved
        let root=project.room(request.roomID).map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        _scene=StateObject(wrappedValue:SceneStore(directory:root,createDirectory:false))
    }
    var body:some View {
        if let room=project.room(request.roomID),scene.error==nil,scene.document.id==room.sceneID {
            switch request.tool {
            case .add: FurnitureAdditionScreen(project:project,roomID:room.id,onSaved:onSaved)
            case .importModel: FurnitureAdditionScreen(project:project,roomID:room.id,startWithImport:true,onSaved:onSaved)
            case .refine,.color:
                if let model=request.model(room:room,scene:scene.document) {
                    FurniturePlacementScreen(project:project,roomID:room.id,record:model,startWithReferenceColor:request.tool == .color(model.id))
                } else { unavailable }
            }
        } else { unavailable }
    }
    private var unavailable:some View {
        NavigationStack {
            ContentUnavailableView("房间或模型已变化",systemImage:"exclamationmark.triangle",description:Text("请关闭此页，返回总览重新选择；已保存资料保留。"))
                .toolbar { Button("关闭") { dismiss() } }
        }
    }
}

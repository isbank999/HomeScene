import SwiftUI
import UIKit
struct WholeHomeImportView:View {
    @ObservedObject var project:WholeHomeStore
    let prepared:PreparedHomeProjectImport
    @Environment(\.dismiss) private var dismiss
    @State private var confirming=false
    var body:some View {
        NavigationStack {
            List {
                Section("待导入全屋项目") {
                    Text("\(prepared.document.rooms.count) 个房间 · \(prepared.document.rooms.flatMap(\.photos).count) 张补充照片")
                    if !prepared.document.furnitureModels.isEmpty { Text("\(prepared.document.furnitureModels.count) 个家具模型与草稿") }
                    let added=prepared.document.rooms.reduce(0) { $0+($1.addedObjects?.count ?? 0) }
                    if added>0 { Text("包含 \(added) 个自行添加的家具／灯具对象") }
                    let lamps=prepared.document.rooms.reduce(0) { $0+($1.lampBindings?.count ?? 0) }
                    if lamps>0 { Text("包含 \(lamps) 条模型灯具绑定；跨设备可能需要重新匹配，预览不控制设备") }
                    Text("显示风格："+(prepared.document.renderStyle ?? .original).title)
                    Text("展示光线："+(prepared.document.presentationLighting ?? .original).title)
                    if let layout=prepared.document.layout { Text("包含 \(layout.poses.count) 个房间位置、\(layout.connections.count) 条连接记录") }
                    Text("确认后替换本机全屋项目并备份旧项目；当前打开的房间不切换。各房间原始坐标保留；有手动布局时一同导入，仍可分别打开使用。")
                }
                ForEach(prepared.document.rooms) { room in
                    NavigationLink(room.name) { WholeHomeImportRoomView(directory:prepared.directory,room:room,renderStyle:prepared.document.renderStyle ?? .original,lighting:prepared.document.presentationLighting ?? .original) }
                }
                if let error=project.error { Text(error).foregroundStyle(.red) }
                Button("确认替换全屋项目") { confirming=true }.buttonStyle(.borderedProminent)
            }.navigationTitle("全屋导入预览")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .confirmationDialog("替换本机全屋项目？",isPresented:$confirming,titleVisibility:.visible) {
                Button("备份并替换") { if project.finishProjectImport(prepared) { dismiss() } }
                Button("取消",role:.cancel) {}
            } message: { Text("原项目资源与清单保留，可从“恢复上次全屋项目”预览恢复。") }
        }
    }
}
private struct WholeHomeImportRoomView:View {
    let directory:URL
    let room:HomeRoomRecord
    let renderStyle:SceneRenderStyle
    let lighting:ScenePresentationLighting
    @StateObject private var scene:SceneStore
    init(directory:URL,room:HomeRoomRecord,renderStyle:SceneRenderStyle,lighting:ScenePresentationLighting) {
        self.directory=directory;self.room=room;self.renderStyle=renderStyle;self.lighting=lighting
        _scene=StateObject(wrappedValue:SceneStore(directory:directory.appendingPathComponent("rooms").appendingPathComponent(room.folder.uuidString)))
    }
    var body:some View {
        List {
            SceneModelPreview(scene:scene,points:scene.document.points.filter { $0.positionNeedsReview != true },appearance:room.displayAppearance(in:scene.document),furniture:FurnitureRenderItem.items(room:room,document:scene.document,directory:directory),renderStyle:renderStyle,presentationLighting:lighting)
            Text("\(scene.document.points.count) 个设备绑定 · 预览不会控制实体设备")
            if let capture=scene.document.scanCapture { NavigationLink("自动参考：\(capture.frames.count) 张") { ScanReferenceFramesView(capture:capture) } }
            if let models=room.furnitureModels,!models.isEmpty {
                Section("家具精扫草稿") {
                    ForEach(models) { model in NavigationLink(model.title) { SavedFurnitureModelView(directory:directory,record:model,isCurrent:room.matches(model:model,in:scene.document),isPlaced:room.furniturePlacements?.contains(where: { $0.modelID == model.id }) == true,isAdded:room.addedObjects?.contains(where:{ $0.id==model.objectID }) == true) } }
                }
            }
            Section("补充照片") {
                ForEach(room.photos) { photo in
                    NavigationLink(photo.note.isEmpty ? "参考照片" : photo.note) {
                        if let image=UIImage(contentsOfFile:directory.appendingPathComponent("photos").appendingPathComponent(photo.filename).path) {
                            ScrollView { Image(uiImage:image).resizable().scaledToFit() }
                        }
                    }
                }
            }
        }.navigationTitle(room.name)
    }
}

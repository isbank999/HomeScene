import SwiftUI

struct HomeRefinedModelView:View {
    let files:HomeRefinedModelFiles
    let sourceSceneID:UUID?
    let onSelection:()->Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var home:HomeStore
    @StateObject private var camera=ViewerCameraControls()
    @State private var value:HomeRefinedModelFiles.Loaded?
    @State private var loading=true
    @State private var saving=false
    @State private var error:String?
    @State private var framed=false
    @State private var editingLamps=false
    private var lamps:[HomeRefinedLamp] { value?.state.lamps.filter{$0.contextID==home.bindingContextID} ?? [] }
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                ZStack {
                    if let value,!editingLamps {
                        RoomViewer(modelURL:value.url,points:[],controls:home.controls,busy:home.busy,onTap:{ _ in },onError:{ error=$0 },catalog:value.state.candidate.catalog,
                            cameraControls:camera,onLoading:{ busy,message in
                                loading=busy;error=message
                                if !busy,message==nil,!framed { framed=true;camera.send(.frame(nil,.oblique)) }
                            },renderStyle:.original,cutawayWalls:true,initialCameraPose:camera.retainedPose,lampPolicy:.homeKit,lampAuthorized:home.authorized,lampErrors:home.controlErrors,backgroundOverride:UIColor(HomeShellStyle.stage),miniatureStudio:true,wallObjectNames:value.state.candidate.wallNames,refinedLamps:lamps)
                    }
                    if loading { ProgressView("正在打开精修小屋…").padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)) }
                }.background(HomeShellStyle.stage).clipShape(RoundedRectangle(cornerRadius:26))
                Text("拖动旋转 · 双指缩放").font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
                if let value {
                    Text(value.state.active ? "已在首页使用，可随时恢复原小屋。":"采用后将在首页显示，原小屋与资料仍保留。")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(value.state.active ? "恢复原小屋":"使用这个小屋") { Task { await select(!value.state.active) } }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(loading || saving || error != nil)
                }
            }.padding(20).background(HomeShellStyle.canvas).navigationTitle("精修小屋")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement:.primaryAction) { Button("放置灯具",systemImage:"lightbulb") { editingLamps=true }.disabled(value==nil || loading || saving) }
                }
                .task { await reload() }
                .sheet(isPresented:$editingLamps,onDismiss:{ Task { await reload() } }) {
                    if let value { HomeRefinedLampEditor(files:files,initial:value,sourceSceneID:sourceSceneID,onSave:onSelection) }
                }
                #if DEBUG
                .background(DebugSimpleHomeCapture(name:"refined-model",ready:value != nil && !loading && error==nil,details:["modelDigest":value?.state.candidate.modelDigest ?? "","active":value?.state.active ?? false,"aiRequests":0]))
                #endif
        }
    }
    private func reload()async {
        do {
            value=try await Task.detached { try files.load(sourceSceneID:sourceSceneID) }.value
            if value==nil { loading=false;error="没有与当前户型对应的精修模型。" }
        } catch { loading=false;self.error=error.localizedDescription }
    }
    private func select(_ active:Bool)async {
        guard let value,!saving else { return };saving=true
        do {
            _=try await Task.detached { try files.select(active:active,expected:value,sourceSceneID:sourceSceneID) }.value
            onSelection();dismiss()
        } catch { self.error=error.localizedDescription }
        saving=false
    }
}

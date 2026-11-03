import SwiftUI

struct ModelingWorkspaceScreen:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    let onOpen:([URL])->Void
    let onAction:(WorkspaceAction)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var summaries:[WorkspaceRoomSummary]=[]
    @State private var search=""
    @State private var attentionOnly=false
    @State private var loading=true
    @State private var reload=UUID()
    @State private var roomName=""
    private var current:HomeRoomRecord? { project.document.rooms.first { $0.sceneID==scene.document.id } }
    private var filtered:[WorkspaceRoomSummary] { WorkspaceInventory.filtered(summaries,search:search,attentionOnly:attentionOnly) }
    var body:some View {
        NavigationStack {
            List {
                Section("当前打开的房间") {
                    if scene.modelURL != nil {
                        Label(current?.name ?? scene.document.origin?.name ?? "尚未收录的房间",systemImage:"location.fill").font(.headline)
                        Text(scene.document.captureRepresentation == .solidMesh ? "实景模型已就绪 · 可直接放置设备" : (scene.document.review?.acceptedAt == nil ? "户型待确认 · 实测尺寸可稍后补充":"户型已确认 · 实测尺寸可选")).font(.caption).foregroundStyle(.secondary)
                        if let current {
                            if let value=summaries.first(where:{ $0.id==current.id }),value.problem==nil {
                                Text(value.matchesCurrent(scene.document) ? "当前房间与项目快照一致":"当前房间与已收录快照不同；下方房间工具编辑的是已收录快照。")
                                    .font(.caption).foregroundStyle(value.matchesCurrent(scene.document) ? Color.secondary:.orange)
                                if value.scene?.assets?.scan != scene.document.assets?.scan {
                                    Text("项目与首页的房间结构不同；独立模型暂不显示。请打开项目中的此房间预览确认。").font(.caption).foregroundStyle(.orange)
                                }
                                roomLink(value,title:"继续编辑已收录房间")
                                if !value.matchesCurrent(scene.document),
                                   (value.scene?.origin == nil && value.scene?.geometry?.surfaces.contains(where:{ $0.confidence=="手动修正" }) != true) || value.scene?.assets?.scan == scene.document.assets?.scan { Button("用当前房间更新项目快照") { _=project.collect(scene,name:current.name) } }
                            }
                        } else {
                            TextField("房间名称",text:$roomName)
                            Button("收录当前房间并继续建模") { _=project.collect(scene,name:roomName) }
                            Text("收录后可添加家具、配色和摆放；此操作保存独立快照。").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack { action("核对户型",.review);action("查看房间对象",.objects) }.buttonStyle(.bordered)
                    } else { Text("先创建或导入一个房间，也可从下方已收录房间继续。") }
                }
                Section("已收录房间 · \(project.document.rooms.count)") {
                    TextField("搜索房间或家具名称",text:$search)
                    Toggle("只看待核对 / 文件异常",isOn:$attentionOnly)
                    if loading { ProgressView("正在读取房间清单…") }
                    ForEach(filtered) { value in
                        if value.problem==nil { roomLink(value) }
                        else { VStack(alignment:.leading,spacing:5) { Label(value.room.name,systemImage:"exclamationmark.triangle");Text(value.problem ?? "").font(.caption).foregroundStyle(.orange) } }
                    }
                    if !loading && filtered.isEmpty { Text(project.document.rooms.isEmpty ? "还没有已收录房间。":"没有符合条件的房间，可清除筛选后重试。").foregroundStyle(.secondary) }
                    if !search.isEmpty || attentionOnly { Button("清除筛选") { search="";attentionOnly=false } }
                    Text("未放置包含尚未采用的草稿、已隐藏或已被另一版本替换的模型；旧扫描记录保留待核对。此处检查文件存在性，打开模型时再校验内容。").font(.caption).foregroundStyle(.secondary)
                }
                Section("创建与导入") {
                    #if !targetEnvironment(macCatalyst)
                    action("扫描新房间",.scan)
                    if scene.modelURL != nil { action("重新扫描当前房间",.rescan) }
                    #else
                    Text("房间扫描和重扫在支持 LiDAR 的 iPhone / iPad 完成；可扫码传到 Mac。").font(.caption).foregroundStyle(.secondary)
                    #endif
                    action("从零手动建模",.manual);action("导入户型图辅助建模",.plan)
                    action("导入场景 / 全屋包",.importScene);action("二维码接收",.receive)
                }
                Section("全屋与展示") {
                    action("直接查看全屋 / 选择房间",.overview).disabled(project.document.rooms.isEmpty)
                    action("全屋布局、照片与项目传输",.project)
                    if scene.modelURL != nil { action("风格 / 日夜展示",.style);action("导出立体展示图",.showcase) }
                }
                Section("恢复与检查") {
                    if scene.hasPreviousScene { action("预览上次切换前房间",.recoverScene) }
                    if project.hasPreviousProject { action("预览上次全屋项目",.recoverProject) }
                    Text("恢复先进入预览并由你确认。未保存的编辑不计入清单，取消编辑会保留原保存状态。").font(.caption).foregroundStyle(.secondary)
                    Button("重新读取房间清单") { reload=UUID() }
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }
            }.navigationTitle("建模工作台")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id:"\(project.document.revision)-\(reload)") {
                loading=true
                let rooms=project.document.rooms,root=project.directory
                let values=await Task.detached(priority:.userInitiated) { rooms.map { WorkspaceInventory.load(room:$0,directory:root) } }.value
                guard !Task.isCancelled else { return };summaries=values;loading=false
            }
            .onAppear { roomName=scene.document.origin?.name ?? "房间 \(project.document.rooms.count+1)" }
        }
    }
    private func action(_ title:String,_ action:WorkspaceAction)->some View { Button(title) { onAction(action) } }
    private func roomLink(_ value:WorkspaceRoomSummary,title:String?=nil)->some View {
        NavigationLink {
            HomeRoomDetails(project:project,roomID:value.id,onOpen:onOpen)
        } label: {
            VStack(alignment:.leading,spacing:5) {
                HStack { Text(title ?? value.room.name).font(.headline);if value.room.sceneID==scene.document.id { Text("当前").font(.caption).foregroundStyle(.blue) } }
                Text(value.detail).font(.caption).foregroundStyle(.secondary)
                if value.scene?.allowsDevicePlacement != true { Text("项目快照户型待确认").font(.caption).foregroundStyle(.orange) }
                if value.pendingPositions>0 { Text("\(value.pendingPositions) 个设备位置待核对").font(.caption).foregroundStyle(.orange) }
            }
        }
    }
}

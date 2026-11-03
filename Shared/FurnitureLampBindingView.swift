import SwiftUI

struct FurnitureLampBindingScreen:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var currentScene:SceneStore
    @ObservedObject var home:HomeStore
    @State private var roomID:UUID?
    @State private var editorTicket=UUID()
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        if let room=project.room(roomID ?? project.document.rooms.first(where:{ $0.sceneID==currentScene.document.id })?.id ?? project.document.rooms.first?.id ?? UUID()) {
            FurnitureLampRoomEditor(project:project,home:home,room:room,onSwitch:{ roomID=$0 },onReload:{ editorTicket=UUID() }).id(room.id.uuidString+editorTicket.uuidString)
        } else {
            NavigationStack {
                Form {
                    Text("先收录房间，再添加或导入一个独立灯具模型。绑定只改本机全屋项目，原扫描和球形标记保持。")
                    Button("收录当前房间") { _=project.collect(currentScene,name:currentScene.document.origin?.name ?? "我的房间") }.disabled(currentScene.modelURL==nil)
                    Text("收录是独立动作，之后取消绑定页不会删除这份快照。")
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }.navigationTitle("灯具模型绑定 / 控制").toolbar { Button("关闭") { dismiss() } }
            }
        }
    }
}
private struct FurnitureLampRoomEditor:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var home:HomeStore
    let room:HomeRoomRecord
    let onSwitch:(UUID)->Void
    let onReload:()->Void
    @StateObject private var scene:SceneStore
    @State private var original:HomeRoomRecord
    @State private var revision:Int
    @State private var objectID:UUID?
    @State private var selected:ControlID?
    @State private var includeOther=false
    @State private var useAsLamp=false
    @State private var includeCircuits=false
    @State private var circuitConfirmed=false
    @State private var removingObjectID:UUID?
    @State private var adding=false
    @State private var discarding=false
    @State private var switching=false
    @State private var remove=false
    @State private var pendingRoom:UUID?
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,home:HomeStore,room:HomeRoomRecord,onSwitch:@escaping(UUID)->Void,onReload:@escaping()->Void) {
        self.project=project;self.home=home;self.room=room;self.onSwitch=onSwitch;self.onReload=onReload
        _original=State(initialValue:room);_revision=State(initialValue:project.document.revision)
        _scene=StateObject(wrappedValue:SceneStore(directory:project.roomDirectory(room)))
    }
    private var items:[FurnitureRenderItem] { FurnitureRenderItem.items(room:original,document:scene.document,directory:project.directory) }
    private func isLamp(_ item:FurnitureRenderItem)->Bool { FurnitureCatalogKind.suggested(for:original.object(id:item.record.objectID,in:scene.document)?.category ?? "")?.isLight==true }
    private var choices:[FurnitureRenderItem] { items.filter { item in includeOther || isLamp(item) || original.lampBindings?.contains(where:{ $0.objectID==item.record.objectID })==true } }
    private var currentItem:FurnitureRenderItem? { items.first { $0.record.objectID==objectID } }
    private var binding:FurnitureLampBinding? { original.lampBindings?.first { $0.objectID==objectID } }
    private var devices:[DeviceControl] { home.controls.filter { FurnitureLampPolicy.homeKit.isCandidate($0) && (includeCircuits || !FurnitureLampPolicy.homeKit.isCircuit($0)) } }
    private var savedTarget:ControlID? { binding?.resolved(contextID:home.bindingContextID) }
    private var dirty:Bool { selected != nil && (selected != savedTarget || circuitConfirmed != (binding?.approvesCircuit(contextID:home.bindingContextID) ?? false)) }
    private var stale:Bool { project.document.revision != revision }
    private var canSave:Bool { !stale && home.authorized && currentItem != nil && devices.contains(where:{ $0.id==selected && FurnitureLampPolicy.homeKit.supports($0,circuitConfirmed:circuitConfirmed) }) && (currentItem.map(isLamp) == true || useAsLamp) }
    var body:some View {
        NavigationStack {
            Form {
                modelSection
                if let item=currentItem { mappingSection(item) }
                savedSection
                helpSection
                if !home.authorized { Text("请在系统设置允许家庭访问；解除本地绑定不需要访问家庭。").foregroundStyle(.orange) }
                if stale { Text("项目已更新，请关闭此页重开；当前选择不会覆盖新数据。").foregroundStyle(.orange) }
                if let error=error ?? project.error ?? scene.error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("灯具模型绑定 / 控制")
            .toolbar { Button("关闭") { if dirty { discarding=true } else { dismiss() } } }
            .interactiveDismissDisabled(dirty)
            .onChange(of:objectID) { _,_ in resetChoice() }
            .onChange(of:selected) { _,id in circuitConfirmed=id==savedTarget && (binding?.approvesCircuit(contextID:home.bindingContextID) ?? false) }
            .onChange(of:includeCircuits) { _,enabled in if !enabled,let device=home.controls.first(where:{ $0.id==selected }),FurnitureLampPolicy.homeKit.isCircuit(device) { selected=nil;circuitConfirmed=false } }
            .onChange(of:includeOther) { _,enabled in if !enabled,let item=currentItem,!isLamp(item),binding==nil { objectID=nil } }
            .onChange(of:home.controls.map(\.id)) { _,_ in if selected==nil { resetChoice() } else if !devices.contains(where:{ $0.id==selected }) { selected=nil;error="控制点列表已变化，请重新选择。" } }
            .onAppear { if objectID==nil { objectID=choices.first?.record.objectID;resetChoice() } }
            .sheet(isPresented:$adding,onDismiss:{ if project.document.revision != revision,!dirty { onReload() } }) { FurnitureAdditionScreen(project:project,roomID:room.id) }
            .confirmationDialog("放弃未保存的匹配选择？",isPresented:$discarding,titleVisibility:.visible) { Button("放弃选择",role:.destructive) { dismiss() };Button("继续编辑",role:.cancel) {} }
            .confirmationDialog("放弃选择并切换房间？",isPresented:$switching,titleVisibility:.visible) { Button("放弃并切换",role:.destructive) { if let pendingRoom { onSwitch(pendingRoom) } };Button("留在本页",role:.cancel) {} }
            .confirmationDialog("解除此模型的绑定？不会切灯，原球形标记保持。",isPresented:$remove,titleVisibility:.visible) { Button("解除绑定",role:.destructive) { save(removing:true) };Button("取消",role:.cancel) {} }
        }
    }
    private var modelSection:some View {
                Section("1 · 选择灯具模型") {
                    Picker("房间",selection:Binding(get:{ room.id },set:{ id in
                        guard id != room.id else { return };if dirty { pendingRoom=id;switching=true } else { onSwitch(id) }
                    })) { ForEach(project.document.rooms) { Text($0.name).tag($0.id) } }
                    Text("选择已摆放的独立模型，再选真实灯光开关。保存不会切灯；关闭面板后，在主场景点击灯具可控制。")
                    Toggle("包含其他模型（手动用作灯具）",isOn:$includeOther)
                    Picker("已摆放模型",selection:$objectID) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(choices,id:\.record.id) { item in Text(item.record.title+" ["+String(item.record.objectID.uuidString.prefix(6))+"]").tag(Optional(item.record.objectID)) }
                    }
                    if let item=currentItem,!isLamp(item) { Toggle("将此模型作为灯具",isOn:$useAsLamp);Text("手动指定控制用途，不修改原模型分类。").font(.caption).foregroundStyle(.secondary) }
                    if items.isEmpty || choices.isEmpty {
                        Text("此房间暂无可选灯具。可先添加落地灯／吊灯；导入的未分类灯具可开启“包含其他模型”。")
                        Button("添加家具 / 灯具") { adding=true }
                    }
                }
    }
    private func mappingSection(_ item:FurnitureRenderItem)->some View {
                    Section("2 · 匹配本机的真实灯") {
                        Text("模型："+item.record.title)
                        if let binding {
                            let id=binding.resolved(contextID:home.bindingContextID),device=home.controls.first { $0.id==id }
                            let state=FurnitureLampState.evaluate(control:device,authorized:home.authorized,busy:home.serviceBusy(id),error:home.controlErrors[id],policy:.homeKit,circuitConfirmed:binding.approvesCircuit(contextID:home.bindingContextID))
                            Text("当前绑定："+(device?.name ?? "本机未匹配")+" · "+state.status.title)
                            if let message=home.controlErrors[id] { Text(message).foregroundStyle(.red) }
                        }
                        Toggle("包含开关／插座灯路",isOn:$includeCircuits)
                        Picker("当前设备的灯光开关",selection:$selected) {
                            Text("请选择").tag(ControlID?.none)
                            ForEach(devices) { device in Text("\(device.homeName) / \(device.room) / \(device.name) [\(device.id.characteristic.uuidString.prefix(6))]").tag(Optional(device.id)) }
                        }
                        if let device=devices.first(where:{ $0.id==selected }) {
                            Text("家庭：\(device.homeName)\n房间：\(device.room)\n控制点：\(device.name)")
                            Text(device.reachable ? "当前在线":"当前离线，可保存绑定，恢复在线后再控制").foregroundStyle(device.reachable ? .green:.orange)
                            if FurnitureLampPolicy.homeKit.isCircuit(device) {
                                Toggle("我确认此开关／插座实际用于照明",isOn:$circuitConfirmed)
                                Text("只绑定选中的这一路，不会把其他插孔或电器当成灯。更换控制点或换一台设备后需重新确认。").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("灯泡服务可直接匹配；普通开关／插座须明确确认用于照明。不按名称自动匹配；同一回路的多个模型共享状态与忙碌锁。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("保存模型与本机灯光匹配") { save() }.disabled(!canSave)
                        if binding != nil { Button("解除此模型的灯具绑定",role:.destructive) { removingObjectID=objectID;remove=true }.disabled(stale) }
                    }
    }
    private var savedSection:some View {
                Section("已保存绑定") {
                    ForEach(original.lampBindings ?? []) { binding in
                        let active=items.first { $0.record.objectID==binding.objectID && $0.record.sourceScanDigest==binding.sourceScanDigest }
                        VStack(alignment:.leading) {
                            Text(active?.record.title ?? "历史／隐藏模型 · "+String(binding.objectID.uuidString.prefix(6)))
                            Text(active == nil ? "当前不参与控制；可选中下面的解除按钮清理记录。":"绑定跟随此对象的当前模型和摆放；隐藏模型时不参与控制。")
                                .font(.caption).foregroundStyle(.secondary)
                            if active==nil { Button("解除这条历史／隐藏绑定") { removingObjectID=binding.objectID;remove=true }.disabled(stale) }
                        }
                    }
                }
    }
    private var helpSection:some View {
                Section("主场景状态提示") {
                    Text("底部状态框：黄=开、蓝=关、橙=处理中、灰=未匹配／离线／未知、红=错误。仅明确绑定的模型可点击；未授权、离线或忙碌时不发送命令。拖动旋转不会切灯。")
                    Text("点击按实际可见网格和最近遮挡判定，透明表面也保守视作遮挡；复杂网格可能提示改用标记／列表。最多4个模型示意点光源，同一开关只发光一次；不是实际采光模拟。编辑、导入预览和展示出图不控制设备。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("灯泡绑定使用全屋包V15，含灯路确认时使用V16；单场景包不含项目家具和灯具绑定。跨端需更新客户端；本轮只部署Mac。亮度在首页“灯光快捷控制 / 亮度·色温”内调节。")
                        .font(.caption).foregroundStyle(.secondary)
                }
    }
    private func resetChoice() {
        if let id=savedTarget,let device=home.controls.first(where:{ $0.id==id }),FurnitureLampPolicy.homeKit.isCircuit(device) { includeCircuits=true }
        selected=savedTarget.flatMap { id in devices.contains(where:{ $0.id==id }) ? id:nil }
        circuitConfirmed=selected==savedTarget && (binding?.approvesCircuit(contextID:home.bindingContextID) ?? false)
        useAsLamp=binding != nil;error=nil
    }
    private func save(removing:Bool=false) {
        guard let objectID=removing ? (removingObjectID ?? objectID):objectID,!stale else { return }
        do {
            if !removing { guard canSave else { return } }
            let device=removing ? nil:devices.first { $0.id==selected }
            let proposal=try FurnitureLampProposal.prepare(scene:scene.document,room:original,objectID:objectID,selected:device,contextID:home.bindingContextID,policy:.homeKit,circuitConfirmed:circuitConfirmed)
            if project.saveLampBinding(proposal,expectedRevision:revision) { dismiss() }
        } catch { self.error=error.localizedDescription }
    }
}

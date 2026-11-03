import SwiftUI

struct FurnitureLampControlScreen:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    @ObservedObject var home:HomeStore
    @State private var rooms:[FurnitureLampPanelRoom]=[]
    @State private var binding=false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text("按房间控制已绑定模型的灯光；同一路多个模型合并显示。不会切换当前房间。")
                    Button("绑定或修改灯具模型") { binding=true }
                    Button("刷新家庭状态") { home.refresh();reload() }
                }
                if !home.authorized { Text("请在系统设置允许家庭访问。").foregroundStyle(.orange) }
                if let error=error ?? home.message { Text(error).foregroundStyle(.red) }
                ForEach(rooms) { room in roomSection(room) }
                Section {
                    Text("亮度与色温只关联同一灯泡服务，不猜测同名设备。点击“色温 / 本机预设”可核对后一起应用；0%不代表电源已关。普通开关／插座只提供开关。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.navigationTitle("灯光快捷控制")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id:project.document.revision) { reload() }
            .sheet(isPresented:$binding,onDismiss:reload) { FurnitureLampBindingScreen(project:project,currentScene:scene,home:home) }
        }
    }
    private func roomSection(_ room:FurnitureLampPanelRoom)->some View {
        Section(room.name) {
            if let issue=room.issue { Text(issue).foregroundStyle(.orange) }
            if room.targets.isEmpty { Text("暂无已摆放且可参与控制的灯具绑定。").foregroundStyle(.secondary) }
            ForEach(groups(room),id:\.control) { target in
                let names=room.targets.filter { $0.control==target.control }.compactMap { room.titles[$0.modelID] }
                FurnitureLampControlRow(target:target,title:names.joined(separator:"、"),controls:home.controls,authorized:home.authorized,busy:home.busy,errors:home.controlErrors,phases:home.commandPhases,policy:.homeKit,onToggle:{ send(target,roomID:room.id) },onBrightness:{ value,descriptor in send(target,roomID:room.id,brightness:(value,descriptor)) },contextID:home.bindingContextID,adjustmentReport:home.lampAdjustmentReports[target.control],onAdjustment:{ plan in
                    home.applyLampAdjustment(plan,stillCurrent:{ [weak project,weak scene] in
                        guard let project,let scene else { return false };return project.lampTargetIsCurrent(target,roomID:room.id,current:scene.document,contextID:home.bindingContextID)
                    })
                })
            }
        }
    }
    private func reload() { rooms=project.lampPanelRooms(current:scene.document,contextID:home.bindingContextID) }
    private func groups(_ room:FurnitureLampPanelRoom)->[FurnitureLampTarget] {
        var seen=Set<ControlID>()
        return room.targets.sorted { $0.circuitConfirmed && !$1.circuitConfirmed }.filter { seen.insert($0.control).inserted }
    }
    private func send(_ target:FurnitureLampTarget,roomID:UUID,brightness:(Double,FurnitureLampBrightness)?=nil) {
        let current=project.lampPanelRooms(current:scene.document,contextID:home.bindingContextID)
        guard project.lampTargetIsCurrent(target,roomID:roomID,current:scene.document,contextID:home.bindingContextID) else { error="绑定、模型或项目已变化，未发送命令。请关闭面板并重新打开项目。";rooms=current;return }
        error=nil
        if let (value,descriptor)=brightness { home.writeLampBrightness(value,descriptor:descriptor,target:target) }
        else { home.toggleLamp(target) }
    }
}

/// Callbacks are injected; debug previews have no HomeKit command path.
struct FurnitureLampControlRow:View {
    let target:FurnitureLampTarget
    let title:String
    let controls:[DeviceControl]
    let authorized:Bool
    let busy:Set<ControlID>
    let errors:[ControlID:String]
    let phases:[ControlID:ControlCommandPhase]
    let policy:FurnitureLampPolicy
    let onToggle:()->Void
    let onBrightness:(Double,FurnitureLampBrightness)->Void
    var contextID:String=""
    var adjustmentReport:String?=nil
    var onAdjustment:((LampAdjustment)->Void)?=nil
    var presetDirectory:URL?=nil
    @State private var stagedIndex:Double?
    @State private var parameterEditor=false
    private var power:DeviceControl? { controls.first { $0.id==target.control } }
    private var state:FurnitureLampState { .evaluate(control:power,authorized:authorized,busy:busy.contains(where:{ $0.sameService(as:target.control) }),error:errors[target.control],policy:policy,circuitConfirmed:target.circuitConfirmed) }
    private var brightness:FurnitureLampBrightness? { .resolve(power:power,controls:controls,policy:policy) }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(title).font(.headline)
            if let power { Text("\(power.homeName) / \(power.room) / \(power.name)").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Text(phases.first(where:{ $0.key.sameService(as:target.control) })?.value.rawValue ?? state.status.title)
                Spacer()
                Button("切换开关",action:onToggle).buttonStyle(.bordered).disabled(!state.canToggle)
            }
            if let message=errors[target.control] { Text(message).font(.caption).foregroundStyle(.red) }
            if let descriptor=brightness { brightnessControls(descriptor) }
            else if power?.serviceType==policy.lightServiceType { Text("此灯未提供唯一、可读写且范围有效的亮度特征。").font(.caption).foregroundStyle(.secondary) }
            if onAdjustment != nil,power?.serviceType==policy.lightServiceType { Button("色温 / 本机预设") { parameterEditor=true }.buttonStyle(.bordered) }
            if let adjustmentReport { Text(adjustmentReport).font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical,6)
        .onChange(of:brightness) { _,_ in stagedIndex=nil }
        .onChange(of:target) { _,_ in stagedIndex=nil }
        .sheet(isPresented:$parameterEditor) {
            if let onAdjustment { LampParameterEditor(target:target,controls:controls,authorized:authorized,busy:busy,policy:policy,contextID:contextID,report:adjustmentReport,directory:presetDirectory,onApply:onAdjustment) }
        }
    }
    private func brightnessControls(_ descriptor:FurnitureLampBrightness)->some View {
        let numeric=controls.first { $0.id==descriptor.id }
        let actual=numeric?.value?.doubleValue
        let validActual=actual.flatMap { $0.isFinite && (0...100).contains($0) ? $0:nil }
        let index=stagedIndex ?? Double(descriptor.scale.index(nearest:validActual))
        let proposed=descriptor.scale.value(at:index)
        let enabled=proposed.map { descriptor.canSubmit($0,target:target,controls:controls,authorized:authorized,busy:busy,policy:policy) } ?? false
        return VStack(alignment:.leading,spacing:8) {
            Text("设备回读亮度："+(validActual.map { String(format:"%.1f%%",$0) } ?? "未知"))
            Slider(value:Binding(get:{ index },set:{ stagedIndex=$0.rounded() }),in:0...Double(descriptor.scale.values.count-1),step:1)
                .disabled(!enabled).accessibilityLabel("待应用亮度")
            HStack {
                Text("待应用："+(proposed.map { String(format:"%.1f%%",$0) } ?? "不可用"))
                Spacer()
                Button("应用亮度") { if let proposed { onBrightness(proposed,descriptor);stagedIndex=nil } }
                    .buttonStyle(.bordered).disabled(!enabled || stagedIndex==nil)
                Button("放弃调整") { stagedIndex=nil }.disabled(stagedIndex==nil)
            }
            if let message=errors[descriptor.id] { Text(message).font(.caption).foregroundStyle(.red) }
            if stagedIndex != nil { Text("尚未发送；外部变化以“设备回读亮度”为准。").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

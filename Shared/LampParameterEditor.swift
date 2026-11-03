import SwiftUI

struct LampParameterEditor:View {
    let target:FurnitureLampTarget
    let controls:[DeviceControl]
    let authorized:Bool
    let busy:Set<ControlID>
    let policy:FurnitureLampPolicy
    let contextID:String
    let report:String?
    let onApply:(LampAdjustment)->Void
    @StateObject private var presets:LampPresetStore
    @State private var brightnessIndex:Double?
    @State private var temperatureIndex:Double?
    @State private var name=""
    @State private var notice:String?
    @State private var discard=false
    @Environment(\.dismiss) private var dismiss
    init(target:FurnitureLampTarget,controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,policy:FurnitureLampPolicy,contextID:String,report:String?,directory:URL?=nil,initialSettings:LampPresetSettings?=nil,onApply:@escaping(LampAdjustment)->Void) {
        self.target=target;self.controls=controls;self.authorized=authorized;self.busy=busy;self.policy=policy;self.contextID=contextID;self.report=report;self.onApply=onApply
        _presets=StateObject(wrappedValue:LampPresetStore(directory:directory))
        let power=controls.first { $0.id==target.control }
        if let value=initialSettings?.brightness,let descriptor=FurnitureLampBrightness.resolve(power:power,controls:controls,policy:policy),descriptor.scale.contains(value) { _brightnessIndex=State(initialValue:Double(descriptor.scale.index(nearest:value))) }
        if let value=initialSettings?.mired,let descriptor=FurnitureLampTemperature.resolve(power:power,controls:controls,policy:policy),descriptor.scale.contains(value) { _temperatureIndex=State(initialValue:Double(descriptor.scale.index(nearestMired:value))) }
    }
    private var power:DeviceControl? { controls.first { $0.id==target.control } }
    private var brightness:FurnitureLampBrightness? { .resolve(power:power,controls:controls,policy:policy) }
    private var temperature:FurnitureLampTemperature? { .resolve(power:power,controls:controls,policy:policy) }
    private var locked:Bool { !authorized || busy.contains(where:{ $0.sameService(as:target.control) }) || power?.reachable != true }
    private var dirty:Bool { brightnessIndex != nil || temperatureIndex != nil }
    private var settings:LampPresetSettings { .init(brightness:brightnessIndex.flatMap { brightness?.scale.value(at:$0) },mired:temperatureIndex.flatMap { temperature?.scale.value(at:$0) }) }
    private var plan:LampAdjustment? { try? settings.plan(target:target,controls:controls,policy:policy) }
    var body:some View {
        NavigationStack {
            Form {
                Section("只调整这盏灯") {
                    Text(power.map { "\($0.homeName) / \($0.room) / \($0.name)" } ?? "当前设备未匹配")
                    Text("载入预设、移动滑杆和保存预设均不切灯；只有“应用待调参数”才发送。不会额外写入电源开关，设备自身可能联动开灯。")
                        .font(.caption).foregroundStyle(.secondary)
                    if locked { Text("未授权、设备离线或此灯路正在处理，暂不能应用。").foregroundStyle(.orange) }
                }
                if let report { Section("最近一次应用结果") { Text(report) } }
                brightnessSection
                temperatureSection
                reviewSection
                presetSection
                if let notice { Text(notice).foregroundStyle(.secondary) }
                if let error=presets.error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("色温 / 本机灯光预设")
            .toolbar { Button("关闭") { if dirty { discard=true } else { dismiss() } } }
            .interactiveDismissDisabled(dirty)
            .onChange(of:brightness) { _,_ in brightnessIndex=nil;notice="亮度控制点或允许范围已变化，旧选择已清除。" }
            .onChange(of:temperature) { _,_ in temperatureIndex=nil;notice="色温控制点或允许范围已变化，旧选择已清除。" }
            .onChange(of:target) { _,_ in brightnessIndex=nil;temperatureIndex=nil;notice="灯具绑定已变化，请重新选择。" }
            .confirmationDialog("放弃尚未应用的参数？已保存预设仍保留。",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃参数并关闭",role:.destructive) { dismiss() };Button("继续调整",role:.cancel) {}
            }
        }
    }
    private var brightnessSection:some View {
        Section("亮度") {
            if let descriptor=brightness {
                let actual=controls.first(where:{ $0.id==descriptor.id })?.value?.doubleValue
                Text("设备回读："+(actual.flatMap { $0.isFinite && (0...100).contains($0) ? String(format:"%.1f%%",$0):nil } ?? "未知"))
                let index=brightnessIndex ?? Double(descriptor.scale.index(nearest:actual))
                Slider(value:Binding(get:{ index },set:{ brightnessIndex=$0.rounded() }),in:0...Double(descriptor.scale.values.count-1),step:1).disabled(locked)
                Text(brightnessIndex==nil ? "未加入本次应用":"待应用："+String(format:"%.1f%%",descriptor.scale.value(at:index) ?? 0))
                Button("本次不调整亮度") { brightnessIndex=nil }.disabled(brightnessIndex==nil)
            } else { Text("未提供唯一、可读写且范围有效的亮度特征。") }
        }
    }
    private var temperatureSection:some View {
        Section("色温 · 左暖右冷") {
            if let descriptor=temperature {
                let actual=controls.first(where:{ $0.id==descriptor.id })?.value?.doubleValue
                Text("设备回读："+temperatureText(actual))
                let index=temperatureIndex ?? Double(descriptor.scale.index(nearestMired:actual))
                Slider(value:Binding(get:{ index },set:{ temperatureIndex=$0.rounded() }),in:0...Double(descriptor.scale.values.count-1),step:1).disabled(locked)
                Text(temperatureIndex==nil ? "未加入本次应用":"待应用："+temperatureText(descriptor.scale.value(at:index)))
                Text("设备允许："+temperatureText(descriptor.scale.values.first)+" ～ "+temperatureText(descriptor.scale.values.last)).font(.caption).foregroundStyle(.secondary)
                Button("本次不调整色温") { temperatureIndex=nil }.disabled(temperatureIndex==nil)
            } else { Text("未提供唯一、可读写且范围有效的色温特征；未猜测设备允许范围。") }
        }
    }
    private var reviewSection:some View {
        Section("核对后应用") {
            if let plan {
                ForEach(Array(plan.steps.enumerated()),id:\.offset) { _,step in Text(step.summary) }
            } else { Text("移动滑杆或载入预设后，在这里核对待调参数。") }
            Button("应用待调参数（本灯）") {
                guard let plan,plan.canSubmit(controls:controls,authorized:authorized,busy:busy,policy:policy) else { return }
                onApply(plan);brightnessIndex=nil;temperatureIndex=nil;notice="已提交请求，请查看设备回读与应用结果。"
            }.disabled(plan?.canSubmit(controls:controls,authorized:authorized,busy:busy,policy:policy) != true)
            Button("放弃全部待调参数") { brightnessIndex=nil;temperatureIndex=nil;notice=nil }.disabled(!dirty)
            Text("先色温，再亮度；逐项写入并回读，失败就停止。不是原子操作，已发送的参数无法撤回，设备可返回不同实际值。手动色温可能影响设备自带的自适应照明，请以Apple家庭的实际状态为准。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var presetSection:some View {
        Section("本机预设 · 载入后再应用") {
            HStack {
                Button("放松建议") { suggest(40,2700,"放松建议") }
                Button("阅读建议") { suggest(80,4000,"阅读建议") }
                Button("夜灯建议") { suggest(10,2700,"夜灯建议") }
            }
            Text("建议只包含该灯支持的参数，并取最近允许值；具体数值在上方核对。本机预设按当前设备上下文与灯路ID保存，不随全屋包传输。").font(.caption).foregroundStyle(.secondary)
            TextField("预设名称",text:$name)
            Button("将待调值保存为本机预设") {
                if presets.save(name:name,settings:settings,contextID:contextID,power:target.control,expectedRevision:presets.document.revision) { name="";notice="预设已保存，尚未向设备发送。" }
            }.disabled(!settings.isValid || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || UUID(uuidString:contextID)==nil)
            ForEach(presets.presets(contextID:contextID,power:target.control)) { preset in
                VStack(alignment:.leading) {
                    Text(preset.name)
                    HStack {
                        Button("载入预设") { load(preset.settings);name=preset.name }
                        Button("删除预设",role:.destructive) { _=presets.remove(preset.id,contextID:contextID,power:target.control,expectedRevision:presets.document.revision) }
                    }
                }
            }
        }
    }
    private func temperatureText(_ value:Double?)->String {
        guard let value,let kelvin=LampTemperatureScale.kelvin(value) else { return "未知" };return String(format:"约 %.0f K",kelvin)
    }
    private func suggest(_ value:Double,_ kelvin:Double,_ title:String) {
        do { let next=try LampPresetSettings.suggestion(brightness:value,kelvin:kelvin,target:target,controls:controls,policy:policy);load(next);name=title;notice="建议已按这盏灯的允许值载入；只含支持的参数，核对后再应用。" } catch { notice=error.localizedDescription }
    }
    private func load(_ settings:LampPresetSettings) {
        do {
            _=try settings.plan(target:target,controls:controls,policy:policy)
            brightnessIndex=settings.brightness.flatMap { value in brightness.map { Double($0.scale.index(nearest:value)) } }
            temperatureIndex=settings.mired.flatMap { value in temperature.map { Double($0.scale.index(nearestMired:value)) } }
            notice="已载入待调值，尚未发送。"
        } catch { notice=error.localizedDescription }
    }
}

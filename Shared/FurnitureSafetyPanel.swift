import SwiftUI
import simd

/// Advisory placement checks. Suggestions enter the existing undoable draft only.
struct FurnitureSafetyPanel:View {
    let moving:[FurnitureSafetyVolume]
    let context:FurnitureSafetyContext
    let enabled:Bool
    let onApply:(SIMD2<Double>)->Void
    @State private var clearance=0.05
    @State private var expanded=false
    @State private var searching=false
    @State private var suggestion:SIMD2<Double>?
    @State private var suggestionToken:Int?
    @State private var error:String?
    @State private var worker:Task<SIMD2<Double>,Error>?
    @State private var waiter:Task<Void,Never>?
    private var issues:[FurnitureSafetyIssue] { enabled ? FurniturePlacementSafety.inspect(moving:moving,context:context,clearance:clearance):[] }
    private var inputToken:Int {
        var h=Hasher();h.combine(enabled);h.combine(clearance);h.combine(context.canSuggest)
        for item in moving+context.obstacles {
            h.combine(item.id);h.combine(item.title);h.combine(String(describing:item.kind));h.combine(item.minY);h.combine(item.maxY)
            for point in item.polygon { h.combine(point.x);h.combine(point.y) }
        }
        h.combine(context.boundary != nil)
        for point in context.boundary ?? [] { h.combine(point.x);h.combine(point.y) }
        return h.finalize()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Label("摆放检查与就近避让",systemImage:"square.3.layers.3d").font(.headline)
            if !enabled { Text("选中家具并等待三维外框就绪后检查。比较、拖动和项目更新时暂停建议。").font(.caption).foregroundStyle(.secondary) }
            else if moving.isEmpty { Text("先选择一件家具，或勾选多件整体检查。") }
            else if issues.isEmpty { Label("当前估算外框未发现冲突",systemImage:"checkmark.circle").foregroundStyle(.green) }
            else {
                DisclosureGroup("有 \(issues.count) 项需要留意",isExpanded:$expanded) {
                    ForEach(Array(issues.prefix(12))) { issue in Text(issue.message).font(.caption).foregroundStyle(.orange) }
                    if issues.count>12 { Text("还有 \(issues.count-12) 项，调整后会重新检查。").font(.caption) }
                }
            }
            Picker("预留间隙",selection:$clearance) {
                Text("不加间隙").tag(0.0);Text("5厘米").tag(0.05);Text("10厘米").tag(0.1)
            }.pickerStyle(.segmented).disabled(searching)
            HStack {
                Button(searching ? "正在查找…":"查找附近空位") { search() }
                    .disabled(!enabled || moving.isEmpty || context.boundary==nil || !context.canSuggest || searching)
                if searching { Button("停止查找") { cancel() } }
                if let suggestion {
                    Button("采用建议（草稿）") {
                        guard enabled,!searching,context.canSuggest,suggestionToken==inputToken else { return }
                        onApply(suggestion);self.suggestion=nil;suggestionToken=nil
                    }.disabled(!enabled || suggestionToken != inputToken)
                }
            }.buttonStyle(.bordered)
            if let suggestion { Text(String(format:"建议平移 X %+.2f 米、Z %+.2f 米；高度、朝向与组内关系保持。",suggestion.x,suggestion.y)).font(.caption) }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            ForEach(Array(context.notes.enumerated()),id:\.offset) { _,note in Text(note).font(.caption).foregroundStyle(.secondary) }
            Text("按估算外框检查家具、墙体、门洞及房间边界；外框可能包含空隙。仅搜索当前位置周围3米内、10厘米网格上的平移空位，不旋转或改变高度，不保证实际通行与尺寸。采用后可撤销，保存仍由你确认。").font(.caption).foregroundStyle(.secondary)
        }.padding(12).background(Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
            .onChange(of:inputToken) { _,_ in cancel();suggestion=nil;suggestionToken=nil;error=nil }
            .onDisappear { cancel() }
    }
    private func cancel() { worker?.cancel();waiter?.cancel();worker=nil;waiter=nil;searching=false }
    private func search() {
        cancel();suggestion=nil;suggestionToken=nil;error=nil
        guard enabled,!moving.isEmpty,context.boundary != nil,context.canSuggest else { return }
        let token=inputToken,objects=moving,room=context,gap=clearance
        searching=true
        let work=Task.detached(priority:.userInitiated) { try FurniturePlacementSafety.suggest(moving:objects,context:room,clearance:gap) }
        worker=work
        waiter=Task { @MainActor in
            let result=await work.result
            guard !Task.isCancelled,token==inputToken else { return }
            searching=false;worker=nil;waiter=nil
            switch result {
            case .success(let delta):
                if simd_length(delta)<0.0001 { error="当前位置已满足本次外框检查，无需移动。" }
                else { suggestion=delta;suggestionToken=token }
            case .failure(let failure):
                if !(failure is CancellationError) { error=failure.localizedDescription }
            }
        }
    }
}

import SwiftUI

struct FloorPlanTraceRoute:Identifiable {
    let id=UUID()
    let reference:FloorPlanReference
    let plan:ManualRoomPlan
}
struct FloorPlanTracingView:View {
    let reference:FloorPlanReference
    let originalPlan:ManualRoomPlan
    let roomHeight:Double
    let finish:(FloorPlanReference,ManualRoomPlan)->Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft:FloorPlanTraceDraft
    @State private var mode:FloorPlanTraceMode
    @State private var meters:String
    @State private var zoom=1.0
    @State private var pan=CGSize.zero
    @State private var opacity=0.85
    @State private var selected:UUID?
    @State private var checked=false
    @State private var applying=false
    @State private var discard=false
    @State private var clear=false
    @State private var error:String?
    init(reference:FloorPlanReference,plan:ManualRoomPlan,roomHeight:Double,finish:@escaping(FloorPlanReference,ManualRoomPlan)->Bool) {
        self.reference=reference;originalPlan=plan;self.roomHeight=roomHeight;self.finish=finish
        _draft=State(initialValue:FloorPlanTraceDraft(reference:reference,plan:plan))
        _mode=State(initialValue:reference.calibration==nil ? .ruler:.outline)
        _meters=State(initialValue:reference.calibration.map { String($0.meters) } ?? "")
    }
    private var size:(width:Double,height:Double) { reference.pixelSize ?? (1,1) }
    private var calibrationPending:Bool { draft.state.calibration.map { $0.meters != number(meters) } ?? false }
    private var plan:ManualRoomPlan? { guard !calibrationPending else { return nil };return try? draft.plan(width:size.width,height:size.height,roomHeight:roomHeight) }
    private var removed:Int { Set(originalPlan.openings.map(\.id)).subtracting(Set(plan?.openings.map(\.id) ?? [])).count }
    var body:some View {
        NavigationStack {
            Form {
                drawingSection
                rulerSection
                outlineSection
                adoptionSection
            }.buttonStyle(.borderless).scrollDisabled(mode == .pan).navigationTitle("户型图描墙与比例")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消描图") { if draft.canUndo { discard=true } else { dismiss() } } } }
                .confirmationDialog("采用描图轮廓替换当前草稿？",isPresented:$applying,titleVisibility:.visible) {
                    Button("采用并返回轮廓编辑") { apply() };Button("继续描图",role:.cancel) {}
                } message: { Text("采用前后的轮廓可在编辑页撤销／重做；图纸比例会作为本地参考资料保留。原房间尚不改变。") }
                .confirmationDialog("放弃本次描图？",isPresented:$discard,titleVisibility:.visible) {
                    Button("放弃描图",role:.destructive) { dismiss() };Button("继续描图",role:.cancel) {}
                }
                .confirmationDialog("清空轮廓与本次继承的门窗？",isPresented:$clear,titleVisibility:.visible) {
                    Button("清空描点与门窗",role:.destructive) { draft.clearOutline();selected=nil;checked=false;error=nil };Button("取消",role:.cancel) {}
                } message: { Text("图纸和标尺保留，此步可撤销；采用前不会修改外部草稿。") }
                .background {
                    #if DEBUG
                    DebugFloorPlanTraceCapture(state:draft.state,ready:false,phase:"trace",error:error,canAdopt:checked && plan != nil,pendingDistance:calibrationPending)
                    #endif
                }
        }.interactiveDismissDisabled(draft.canUndo)
        .onChange(of:meters) { _,_ in checked=false }
        .onChange(of:draft.state.calibration) { _,value in if let value { meters=String(value.meters) };checked=false }
        #if DEBUG
        .task {
            guard CommandLine.arguments.contains("--floor-plan-trace-seed-probe") else { return }
            do {
                try draft.markRuler(.init(u:0.2,v:0.2));try draft.markRuler(.init(u:0.8,v:0.2))
                try draft.calibrate(meters:6,width:size.width,height:size.height);meters="6";mode = .outline
                for (u,v) in [(0.2,0.2),(0.8,0.2),(0.8,0.65),(0.5,0.65),(0.5,0.8),(0.2,0.8)] { try draft.add(.init(u:u,v:v)) }
                try draft.close(width:size.width,height:size.height,roomHeight:roomHeight)
                if CommandLine.arguments.contains("--floor-plan-trace-pending-probe") { try await Task.sleep(nanoseconds:200_000_000);meters="7";checked=true }
                else if CommandLine.arguments.contains("--floor-plan-trace-apply-probe") { checked=true;apply() }
            } catch { self.error=error.localizedDescription }
        }
        #endif
    }
    private var drawingSection:some View {
        Section("1 · 图纸与操作") {
            Text("先点选一段已知尺寸的两端并填写米数，再沿此房间内侧墙角依次描点。可用图纸已有标注，不必重新尺量；尺寸不明时可取消，继续手动估算建模。")
            Picker("图上操作",selection:$mode) { ForEach(FloorPlanTraceMode.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            FloorPlanTracingCanvas(reference:reference,state:draft.state,mode:mode,zoom:zoom,pan:$pan,opacity:opacity,selected:$selected,tap:{ p in
                perform { if mode == .ruler { try draft.markRuler(p) } else if mode == .outline { try draft.add(p) } }
            },move:{ id,p in perform { try draft.move(id,to:p) } }).frame(height:400)
            HStack {
                Button("放大") { zoom=min(6,zoom+0.5) }.disabled(zoom>=6)
                Button("缩小") { zoom=max(1,zoom-0.5) }.disabled(zoom<=1)
                Button("还原视图") { zoom=1;pan = .zero }
                Text(String(format:"%.1f×",zoom)).font(.caption)
            }
            HStack { Text("图纸透明度");Slider(value:$opacity,in:0.2...1) }
            Text(mode == .ruler ? "点击两端建立黄色标尺；拖动端点后需要重新应用比例，第三次点击会开始重选。":mode == .outline ? "依次点击墙角，拖动编号点微调；点选已有角可选择它。至少3角，最多24角；闭合后可继续拖动。":"拖动空白处移动图纸；放大后可查看局部。视图变化不改尺寸与描点。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var rulerSection:some View {
        Section("2 · 已知尺寸与比例") {
            Text("已选标尺端点 \(draft.state.ruler.count) / 2")
            TextField("两端实际距离（米，例如 3.6）",text:$meters).accessibilityLabel("标尺实际距离（米）")
            HStack {
                Button("应用此比例") { perform { try draft.calibrate(meters:number(meters),width:size.width,height:size.height);mode = .outline } }.disabled(draft.state.ruler.count != 2)
                Button("重选标尺") { draft.resetRuler();mode = .ruler;checked=false;error=nil }
            }
            if let c=draft.state.calibration,!calibrationPending,let scale=try? c.metersPerPixel(width:size.width,height:size.height) {
                Text(String(format:"已采用 %.3f 米 · 每原图像素 %.4f 米",c.meters,scale)).font(.caption)
            } else { Text("比例尚未应用，不能生成房间。图纸需等比例、无明显透视或拉伸；程序不会自动校正拍斜或识别尺寸文字。").font(.caption).foregroundStyle(.orange) }
        }
    }
    private var outlineSection:some View {
        Section("3 · 此房间轮廓") {
            HStack {
                Button("撤销") { draft.undo();checked=false;error=nil }.disabled(!draft.canUndo)
                Button("重做") { draft.redo();checked=false;error=nil }.disabled(!draft.canRedo)
                Button("清空描点") { clear=true }.disabled(draft.state.corners.isEmpty)
            }
            Text("已描 \(draft.state.corners.count) 个墙角 · \(draft.state.closed ? "已闭合":"未闭合")")
            if !draft.state.corners.isEmpty {
                Picker("当前墙角",selection:$selected) {
                    Text("请选择").tag(Optional<UUID>.none)
                    ForEach(Array(draft.state.corners.enumerated()),id:\.element.id) { i,p in Text("墙角\(i+1)").tag(Optional(p.id)) }
                }
                Button("移除选中墙角") { if let selected { perform { try draft.remove(selected);self.selected=nil } } }.disabled(selected==nil)
            }
            Button("闭合并检查轮廓") { perform { try draft.close(width:size.width,height:size.height,roomHeight:roomHeight) } }.disabled(draft.state.corners.count<3 || draft.state.calibration==nil || calibrationPending)
            Button("重新打开轮廓，继续描点") { draft.reopen();mode = .outline;checked=false;error=nil }.disabled(!draft.state.closed)
            if let plan { Text(String(format:"外接范围 %.2f × %.2f 米 · 面积 %.2f 平方米",plan.width,plan.depth,abs(plan.signedArea))) }
            else if draft.state.closed { Text(validationIssue ?? "请核对轮廓与比例。").foregroundStyle(.orange) }
        }
    }
    private var adoptionSection:some View {
        Section("4 · 采用前核对") {
            Text("本次只描一间房的闭合外轮廓；内墙、多房间和门窗可在后续逐步完善。采用后回到轮廓编辑，可添加门窗并生成三维草稿，不会直接保存或切换原房间。")
            if removed>0 { Text("采用后将替换当前草稿轮廓，并移除 \(removed) 个未保留的原草稿门窗；可返回后撤销恢复轮廓与门窗。").foregroundStyle(.orange) }
            Toggle("已核对图纸比例与房间轮廓",isOn:$checked)
            Button("采用描图轮廓") { applying=true }.disabled(!checked || plan==nil)
            if let error { Text(error).foregroundStyle(.red) }
        }
    }
    private var validationIssue:String? { if calibrationPending { return "标尺距离已修改，请先点“应用此比例”，再核对轮廓。" };do { _=try draft.plan(width:size.width,height:size.height,roomHeight:roomHeight);return nil } catch { return error.localizedDescription } }
    private func number(_ value:String)->Double { Double(value.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")) ?? .nan }
    private func perform(_ action:()throws->Void) { do { try action();checked=false;error=nil } catch { self.error=error.localizedDescription } }
    private func apply() {
        guard checked,let plan,let calibration=draft.state.calibration else { return }
        var next=reference;next.calibration=calibration
        guard next.isValid,finish(next,plan) else { error=FloorPlanTraceFailure.changed.localizedDescription;return };dismiss()
    }
}
enum FloorPlanTraceMode:CaseIterable,Hashable { case ruler,outline,pan
    var title:String { switch self { case .ruler:return "点选标尺";case .outline:return "描墙角";case .pan:return "移动图纸" } }
}
private struct FloorPlanTracingCanvas:View {
    let reference:FloorPlanReference
    let state:FloorPlanTraceState
    let mode:FloorPlanTraceMode
    let zoom:Double
    @Binding var pan:CGSize
    let opacity:Double
    @Binding var selected:UUID?
    let tap:(FloorPlanImagePoint)->Void
    let move:(UUID,FloorPlanImagePoint)->Void
    @State private var image:UIImage?
    @State private var moving:FloorPlanImagePoint?
    @State private var panStart:CGSize?
    var body:some View {
        GeometryReader { geometry in
            let size:(width:Double,height:Double)=reference.pixelSize ?? (1,1)
            let viewport=FloorPlanViewport(imageWidth:size.width,imageHeight:size.height,viewWidth:geometry.size.width,viewHeight:geometry.size.height,zoom:zoom,panX:pan.width,panY:pan.height)
            let screen:(FloorPlanImagePoint)->CGPoint={ p in let v=viewport.screen(moving?.id==p.id ? moving!:p) ?? (0,0);return CGPoint(x:v.0,y:v.1) }
            ZStack {
                Color(white:0.94)
                if let image,let scale=viewport.scale {
                    Image(uiImage:image).resizable().frame(width:size.width*scale,height:size.height*scale).opacity(opacity).position(x:geometry.size.width/2+pan.width,y:geometry.size.height/2+pan.height).allowsHitTesting(false)
                }
                Path { path in
                    guard let first=state.corners.first else { return };path.move(to:screen(first))
                    for p in state.corners.dropFirst() { path.addLine(to:screen(p)) };if state.closed { path.closeSubpath() }
                }.stroke(Color.blue,lineWidth:3).allowsHitTesting(false)
                if state.ruler.count==2 {
                    Path { $0.move(to:screen(state.ruler[0]));$0.addLine(to:screen(state.ruler[1])) }.stroke(Color.orange,style:StrokeStyle(lineWidth:2,dash:[6,4])).allowsHitTesting(false)
                }
                ForEach(Array(state.corners.enumerated()),id:\.element.id) { i,p in
                    marker(p,label:String(i+1),color:selected==p.id ? .blue:.indigo,enabled:mode == .outline,viewport:viewport,screen:screen)
                }
                ForEach(Array(state.ruler.enumerated()),id:\.element.id) { i,p in
                    marker(p,label:i==0 ? "A":"B",color:.orange,enabled:mode == .ruler,viewport:viewport,screen:screen).opacity(mode == .ruler ? 1:0)
                }
            }.contentShape(Rectangle()).clipped()
                .task { image=UIImage(data:reference.jpeg) }
                .gesture(SpatialTapGesture().onEnded { event in
                    guard mode != .pan else { return }
                    if mode == .outline,let nearby=state.corners.first(where:{ hypot(screen($0).x-event.location.x,screen($0).y-event.location.y)<20 }) { selected=nearby.id;return }
                    if let p=viewport.image(x:event.location.x,y:event.location.y) { tap(p) }
                })
                .simultaneousGesture(DragGesture(minimumDistance:4).onChanged { event in
                    guard mode == .pan else { return };if panStart==nil { panStart=pan }
                    let start=panStart!;pan=CGSize(width:max(-geometry.size.width*2,min(geometry.size.width*2,start.width+event.translation.width)),height:max(-geometry.size.height*2,min(geometry.size.height*2,start.height+event.translation.height)))
                }.onEnded { _ in panStart=nil })
        }
    }
    private func marker(_ p:FloorPlanImagePoint,label:String,color:Color,enabled:Bool,viewport:FloorPlanViewport,screen:@escaping(FloorPlanImagePoint)->CGPoint)->some View {
        Text(label).font(.caption.bold()).foregroundStyle(.white).frame(width:28,height:28).background(color,in:Circle()).position(screen(p))
            .allowsHitTesting(enabled)
            .gesture(DragGesture(minimumDistance:3).onChanged { event in
                guard enabled,let origin=viewport.screen(p),var next=viewport.image(x:origin.0+event.translation.width,y:origin.1+event.translation.height) else { return }
                next.id=p.id;moving=next;selected=p.id
            }.onEnded { _ in if let moving { move(p.id,moving) };moving=nil })
            .accessibilityLabel("\(label)，拖动调整")
    }
}

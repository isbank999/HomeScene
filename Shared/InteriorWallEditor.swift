import SwiftUI

struct InteriorWallEditor:View {
    @Binding var draft:ManualRoomDesignDraft
    let height:Double
    var scanLedger:[ScanRetainedWall]=[]
    var floorY=0.0
    @State private var selected:UUID?
    @State private var error:String?
    @State private var pending:UUID?
    @State private var action=""
    private var walls:[InteriorWall] { draft.plan.partitions ?? [] }
    private var chosen:InteriorWall? { walls.first { $0.id==selected } ?? walls.first }
    var body:some View {
        Section("3 · 内墙 / 隔墙（可选）") {
            Text("外圈不动，在室内添加隔墙。拖动 A／B 两端，或输入坐标、角度与长度；每面内墙单独设高度。门只需显示门洞，无需连接核对。")
                .font(.caption).foregroundStyle(.secondary)
            InteriorWallCanvas(plan:draft.plan,selected:chosen?.id,retained:scanLedger,select:{ selected=$0 },change:{ draft.set($0) }).frame(height:300)
            HStack {
                Button("添加一面内墙") { add() }.disabled(walls.count>=16)
                Button("撤销") { draft.undo();error=nil }.disabled(!draft.canUndo)
                Button("重做") { draft.redo();error=nil }.disabled(!draft.canRedo)
            }
            if let wall=chosen {
                Picker("当前内墙",selection:Binding(get:{ wall.id },set:{ selected=$0 })) {
                    ForEach(Array(walls.enumerated()),id:\.element.id) { i,w in Text("内墙\(i+1) · \(w.length, specifier:"%.2f")m").tag(w.id) }
                }
                InteriorWallFields(wall:wall) { next in var p=draft.plan;p.setPartition(next);draft.set(p);error=nil }.id(wall.id.uuidString+[wall.startX,wall.startZ,wall.endX,wall.endZ,wall.height,wall.thickness].map { String($0) }.joined(separator:","))
                HStack { ForEach(ManualOpeningKind.allCases,id:\.self) { kind in Button("加\(kind.title)") {
                    guard let opening=wall.newOpening(kind) else { error="此墙暂无合适空位，请调整长度、高度或已有门窗。";return }
                    var w=wall;w.openings.append(opening);update(w)
                } } }
                ForEach(wall.openings) { opening in
                    ManualOpeningFields(opening:opening,length:wall.length,apply:{ o in
                        var w=wall;if let i=w.openings.firstIndex(where:{ $0.id==o.id }) { w.openings[i]=o;update(w) }
                    },remove:{ var w=wall;w.openings.removeAll { $0.id==opening.id };update(w) }).id(opening)
                }
                Button("删除此内墙及其门窗",role:.destructive) { pending=wall.id;action="删除" }
            } else { Text("尚未添加规则内墙。原扫描墙保留，除非主动转换。").foregroundStyle(.secondary) }
            if !scanLedger.isEmpty {
                Text("原扫描保留墙").font(.headline)
                ForEach(Array(scanLedger.enumerated()),id:\.element.group) { i,group in
                    if let id=group.wallID {
                        let converted=(draft.plan.suppressedScanWalls ?? []).contains(id)
                        VStack(alignment:.leading) {
                            Text("原墙\(i+1) · \(converted ? (walls.contains { $0.id==id } ? "已转换":"已移除") : "原样保留")")
                            if converted { Button("恢复原扫描墙") { pending=id;action="恢复" } }
                            else { Button("转成可编辑内墙") { pending=id;action="转换" }.disabled(walls.count>=16) }
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let issue=issue { Text(issue).foregroundStyle(.orange) }
            Text("调整外轮廓或比例时，内墙保持原坐标；越界会阻止生成。内墙端点和交叉可相接，暂不自动合并交接网格或检查家具碰墙。取消本页会保留原房间。")
                .font(.caption).foregroundStyle(.secondary)
        }.confirmationDialog(message,isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending=nil } }),titleVisibility:.visible) {
            Button(action=="转换" ? "转换草稿内墙":action=="恢复" ? "恢复草稿中的原墙":"删除草稿内墙",role:action=="删除" ? .destructive:nil) { perform() }
            Button("取消",role:.cancel) { pending=nil }
        }
    }
    private var message:String {
        if action=="转换" { return "转换会重建规则墙网格并贴齐房间地面，原颜色款式可能改变；保留墙与门窗标识。之后可恢复原扫描墙。保存前请预览核对。" }
        if action=="恢复" { return "恢复原扫描网格、位置和门窗，替换此墙的草稿修改；可撤销。" }
        return "删除这面草稿内墙及其门窗？若由扫描转换，原墙继续隐藏，可另点恢复。可撤销。"
    }
    private var issue:String? { do { _=try draft.plan.validated(height:height);return nil } catch { return error.localizedDescription } }
    private func update(_ wall:InteriorWall) { var p=draft.plan;p.setPartition(wall);draft.set(p);error=nil }
    private func add() {
        guard let wall=draft.plan.suggestedPartition(height:height) else { error="暂无合适的默认位置，请先扩大或修正外轮廓。";return }
        update(wall);selected=wall.id
    }
    private func perform() {
        guard let id=pending else { return };defer { pending=nil }
        do {
            var next=draft.plan
            if action=="恢复" { next.restoreScanWall(id) }
            else if action=="转换",let group=scanLedger.first(where:{ $0.wallID==id }) { try next.convertScanWall(group,floorY:floorY);selected=id }
            else if action=="删除" { next.removePartition(id) }
            draft.set(next);error=nil
        } catch { self.error=error.localizedDescription }
    }
}
private struct InteriorWallFields:View {
    let wall:InteriorWall
    let apply:(InteriorWall)->Void
    @State private var values:[String]
    init(wall:InteriorWall,apply:@escaping(InteriorWall)->Void) {
        self.wall=wall;self.apply=apply
        _values=State(initialValue:[wall.startX,wall.startZ,wall.endX,wall.endZ,wall.height,wall.thickness,wall.length,atan2(wall.endZ-wall.startZ,wall.endX-wall.startX)*180/Double.pi].map { String(format:"%.3f",$0) })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack { Text("A 起点 · X（米）");TextField("X",text:$values[0]);Text("Z（米）");TextField("Z",text:$values[1]) }
            HStack { Text("B 终点 · X（米）");TextField("X",text:$values[2]);Text("Z（米）");TextField("Z",text:$values[3]) }
            HStack { Text("高度（米）");TextField("0.5–6",text:$values[4]);Text("厚度（米）");TextField("0.05–0.3",text:$values[5]) }
            Button("应用两端坐标与高度") { if let value=coordinates { apply(value) } }.disabled(coordinates==nil)
            HStack { Text("长度（米）");TextField("0.25–50",text:$values[6]);Text("方向（度）");TextField("小数角度",text:$values[7]) }
            Button("固定 A，应用长度与方向") { if let value=polar { apply(value) } }.disabled(polar==nil)
            Text("方向 0° 沿 +X，90° 沿 +Z。门窗中心沿 A → B 定位，长度变化时保留比例。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var numbers:[Double]? {
        let result=values.compactMap { Double($0.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")) }
        return result.count==8 && result.allSatisfy(\.isFinite) ? result:nil
    }
    private var coordinates:InteriorWall? {
        guard let v=numbers,v[0...3].allSatisfy({ abs($0)<=50 }),(0.5...6).contains(v[4]),(0.05...0.3).contains(v[5]) else { return nil }
        var w=wall;w.startX=v[0];w.startZ=v[1];w.endX=v[2];w.endZ=v[3];w.height=v[4];w.thickness=v[5];return w
    }
    private var polar:InteriorWall? {
        guard let v=numbers,(0.25...50).contains(v[6]),abs(v[7])<=36000,var w=coordinates else { return nil }
        let a=v[7]*Double.pi/180;w.endX=w.startX+cos(a)*v[6];w.endZ=w.startZ+sin(a)*v[6]
        return abs(w.endX)<=50 && abs(w.endZ)<=50 ? w:nil
    }
}
private struct InteriorWallCanvasLayout {
    let scale:Double
    let cx:Double
    let cz:Double
    let width:Double
    let height:Double
    init(plan:ManualRoomPlan,size:CGSize) {
        let xs=plan.vertices.map(\.x)+(plan.partitions ?? []).flatMap { [$0.startX,$0.endX] }
        let zs=plan.vertices.map(\.z)+(plan.partitions ?? []).flatMap { [$0.startZ,$0.endZ] }
        cx=((xs.min() ?? -2)+(xs.max() ?? 2))/2;cz=((zs.min() ?? -2)+(zs.max() ?? 2))/2
        width=size.width;height=size.height
        scale=max(0.1,min((size.width-64)/max(1,(xs.max() ?? 2)-(xs.min() ?? -2)),(size.height-64)/max(1,(zs.max() ?? 2)-(zs.min() ?? -2))))
    }
    func point(_ x:Double,_ z:Double)->CGPoint { CGPoint(x:width/2+(x-cx)*scale,y:height/2+(z-cz)*scale) }
}
private struct InteriorWallCanvas:View {
    let plan:ManualRoomPlan
    let selected:UUID?
    let retained:[ScanRetainedWall]
    let select:(UUID)->Void
    let change:(ManualRoomPlan)->Void
    @State private var dragStart:ManualRoomPlan?
    @State private var dragged:ManualRoomPlan?
    var body:some View {
        GeometryReader { geo in content(InteriorWallCanvasLayout(plan:dragStart ?? plan,size:geo.size)) }
    }
    private func content(_ layout:InteriorWallCanvasLayout)->some View {
        let shown=dragged ?? plan
        return ZStack {
            Color(white:0.96)
            Path { p in if let first=shown.vertices.first { p.move(to:layout.point(first.x,first.z));for v in shown.vertices.dropFirst() { p.addLine(to:layout.point(v.x,v.z)) };p.closeSubpath() } }.stroke(.secondary,lineWidth:3)
            ForEach(retained,id:\.group) { group in
                if let id=group.wallID,!(shown.suppressedScanWalls ?? []).contains(id),let w=group.surfaces.first(where:{ $0.kind == .wall }) {
                    line(w.startX,w.startZ,w.endX,w.endZ,layout).stroke(.gray,style:StrokeStyle(lineWidth:5,dash:[6,4]))
                }
            }
            ForEach(Array((shown.partitions ?? []).enumerated()),id:\.element.id) { i,w in wall(w,index:i,layout:layout) }
        }.clipShape(RoundedRectangle(cornerRadius:10))
    }
    private func line(_ ax:Double,_ az:Double,_ bx:Double,_ bz:Double,_ layout:InteriorWallCanvasLayout)->Path {
        Path { $0.move(to:layout.point(ax,az));$0.addLine(to:layout.point(bx,bz)) }
    }
    private func wall(_ w:InteriorWall,index:Int,layout:InteriorWallCanvasLayout)->some View {
        let a=layout.point(w.startX,w.startZ),b=layout.point(w.endX,w.endZ)
        return ZStack {
            line(w.startX,w.startZ,w.endX,w.endZ,layout).stroke(w.id==selected ? Color.blue:Color.brown,lineWidth:6).onTapGesture { select(w.id) }
            ForEach(w.openings) { o in opening(o,wall:w,layout:layout) }
            Text("内墙\(index+1)").font(.caption).padding(3).background(.regularMaterial).position(x:(a.x+b.x)/2,y:(a.y+b.y)/2-17).onTapGesture { select(w.id) }
            if w.id==selected {
                handle(w,end:0,point:a,scale:layout.scale)
                handle(w,end:1,point:b,scale:layout.scale)
            }
        }
    }
    private func opening(_ o:ManualPlanOpening,wall w:InteriorWall,layout:InteriorWallCanvasLayout)->some View {
        let f=o.width/2/max(0.001,w.length),dx=w.endX-w.startX,dz=w.endZ-w.startZ
        return line(w.startX+dx*(o.position-f),w.startZ+dz*(o.position-f),w.startX+dx*(o.position+f),w.startZ+dz*(o.position+f),layout)
            .stroke(o.kind == .window ? Color.cyan:Color.orange,lineWidth:8).allowsHitTesting(false)
    }
    private func handle(_ w:InteriorWall,end:Int,point:CGPoint,scale:Double)->some View {
        Text(end==0 ? "A":"B").font(.caption.bold()).foregroundStyle(.white).frame(width:32,height:32).background(Color.blue,in:Circle()).position(point)
            .gesture(DragGesture(minimumDistance:0).onChanged { move(w.id,end:end,translation:$0.translation,scale:scale) }.onEnded { _ in
                if let next=dragged { change(next) };dragged=nil;dragStart=nil
            })
    }
    private func move(_ id:UUID,end:Int,translation:CGSize,scale:Double) {
        if dragStart==nil { dragStart=plan };guard var next=dragStart,let old=next.partitions?.first(where:{ $0.id==id }) else { return }
        var w=old;let dx=translation.width/scale,dz=translation.height/scale
        if end==0 { w.startX=((old.startX+dx)*100).rounded()/100;w.startZ=((old.startZ+dz)*100).rounded()/100 }
        else { w.endX=((old.endX+dx)*100).rounded()/100;w.endZ=((old.endZ+dz)*100).rounded()/100 }
        guard [w.startX,w.startZ,w.endX,w.endZ].allSatisfy({ $0.isFinite && abs($0)<=50 }) else { return };next.setPartition(w);dragged=next
    }
}

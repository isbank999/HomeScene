import SwiftUI

struct ManualPlanCanvas:View {
    let plan:ManualRoomPlan
    let selected:UUID?
    var select:(UUID)->Void={ _ in }
    var change:(ManualRoomPlan)->Void={ _ in }
    var underlay:[PlanSurface]=[]
    var reference:FloorPlanReference?=nil
    @State private var dragged:ManualRoomPlan?
    @State private var dragStart:ManualRoomPlan?
    private var displayed:ManualRoomPlan { dragged ?? plan }
    var body:some View {
        GeometryReader { geometry in
            let value=displayed,bounds=bounds(dragStart ?? plan),scale=min((geometry.size.width-54)/bounds.2,(geometry.size.height-54)/bounds.3)
            let center=CGPoint(x:geometry.size.width/2,y:geometry.size.height/2)
            let point:(ManualPlanPoint)->CGPoint={ CGPoint(x:center.x+($0.x-bounds.0)*scale,y:center.y+($0.z-bounds.1)*scale) }
            ZStack {
                Color(white:0.96)
                if let reference,let calibration=reference.calibration,let size=reference.pixelSize,let mpp=try? calibration.metersPerPixel(width:size.width,height:size.height) {
                    FloorPlanReferenceImage(reference:reference).frame(width:size.width*mpp*scale,height:size.height*mpp*scale).opacity(0.45).position(point(.init(x:0,z:0))).allowsHitTesting(false)
                }
                ForEach(underlay) { wall in
                    Path { path in path.move(to:point(.init(x:wall.startX,z:wall.startZ)));path.addLine(to:point(.init(x:wall.endX,z:wall.endZ))) }.stroke(Color.gray.opacity(0.55),style:StrokeStyle(lineWidth:6,dash:[6,4])).allowsHitTesting(false)
                }
                Path { path in
                    guard let first=value.vertices.first else { return };path.move(to:point(first));for p in value.vertices.dropFirst() { path.addLine(to:point(p)) };path.closeSubpath()
                }.fill(Color.brown.opacity(0.12))
                ForEach(Array(value.vertices.enumerated()),id:\.element.id) { index,a in
                    let b=value.vertices[(index+1)%value.vertices.count],start=point(a),end=point(b)
                    Path { $0.move(to:start);$0.addLine(to:end) }.stroke(a.id==selected ? Color.blue:Color.secondary,lineWidth:a.id==selected ? 5:3)
                }
                ForEach(value.openings) { opening in
                    if let (a,b)=value.edge(opening.wallID),value.length(opening.wallID)>0.000001,
                       opening.position.isFinite,(0...1).contains(opening.position),opening.width.isFinite,
                       opening.width>0,opening.width<=value.length(opening.wallID) {
                        let l=value.length(a.id),f=opening.width/2/l
                        let start=point(.init(x:a.x+(b.x-a.x)*(opening.position-f),z:a.z+(b.z-a.z)*(opening.position-f)))
                        let end=point(.init(x:a.x+(b.x-a.x)*(opening.position+f),z:a.z+(b.z-a.z)*(opening.position+f)))
                        Path { $0.move(to:start);$0.addLine(to:end) }.stroke(opening.kind == .window ? Color.cyan:Color.orange,lineWidth:7)
                            .allowsHitTesting(false)
                    }
                }
                ForEach(Array(value.vertices.enumerated()),id:\.element.id) { index,a in
                    let b=value.vertices[(index+1)%value.vertices.count],start=point(a),end=point(b),length=max(0.001,value.length(a.id))
                    let direction=value.signedArea>0 ? 1.0:-1.0
                    let label:String=length*Double(scale)<90 ? "墙\(index+1)":String(format:"墙%d · %.2fm",index+1,length)
                    let offsetX=CGFloat(direction*(b.z-a.z)/length*16),offsetY=CGFloat(-direction*(b.x-a.x)/length*16)
                    let location=CGPoint(x:(start.x+end.x)/2+offsetX,y:(start.y+end.y)/2+offsetY)
                    Text(verbatim:label).font(Font.caption2).padding(3).background(.regularMaterial)
                        .position(location)
                        .onTapGesture { select(a.id) }
                }
                ForEach(Array(value.vertices.enumerated()),id:\.element.id) { index,vertex in
                    Text("\(index+1)").font(.caption.bold()).foregroundStyle(.white).frame(width:30,height:30).background(selected==vertex.id ? Color.blue:Color.gray,in:Circle())
                        .position(point(vertex))
                        .gesture(DragGesture(minimumDistance:0).onChanged { event in
                            select(vertex.id)
                            if dragStart==nil { dragStart=plan }
                            guard var next=dragStart,let i=next.vertices.firstIndex(where:{ $0.id==vertex.id }),scale>0 else { return }
                            next.vertices[i].x += Double(event.translation.width)/scale;next.vertices[i].z += Double(event.translation.height)/scale
                            next.vertices[i].x=(next.vertices[i].x*100).rounded()/100;next.vertices[i].z=(next.vertices[i].z*100).rounded()/100
                            dragged=next
                        }.onEnded { _ in if let next=dragged { change(next) };dragged=nil;dragStart=nil })
                        .accessibilityLabel("转角\(index+1)，拖动修改轮廓")
                }
            }.clipShape(RoundedRectangle(cornerRadius:10))
        }
    }
    private func bounds(_ plan:ManualRoomPlan)->(Double,Double,Double,Double) {
        let xs=plan.vertices.map(\.x)+underlay.flatMap { [$0.startX,$0.endX] },zs=plan.vertices.map(\.z)+underlay.flatMap { [$0.startZ,$0.endZ] },minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2,maxZ=zs.max() ?? 2
        return ((minX+maxX)/2,(minZ+maxZ)/2,max(1,maxX-minX),max(1,maxZ-minZ))
    }
}

struct ManualPlanEditor:View {
    @Binding var draft:ManualRoomDesignDraft
    let height:Double
    var underlay:[PlanSurface]=[]
    var interiorEditing=true
    var scanLedger:[ScanRetainedWall]=[]
    var floorY=0.0
    var presets=true
    var reference:FloorPlanReference?=nil
    @State private var showReference=true
    @State private var selected:UUID?
    @State private var error:String?
    @State private var reset:String?
    private var wall:UUID? { selected.flatMap { draft.plan.edge($0)==nil ? nil:$0 } ?? draft.plan.vertices.first?.id }
    var body:some View {
        Section("1 · 房间轮廓") {
            if presets { HStack { Button("矩形") { reset="矩形" };Button("L 形") { reset="L 形" };Button("飘窗示意") { reset="飘窗示意" } } }
            if reference?.calibration != nil { Toggle("叠加已校准户型图",isOn:$showReference) }
            ManualPlanCanvas(plan:draft.plan,selected:wall,select:{ selected=$0 },change:{ draft.set($0) },underlay:underlay,reference:showReference ? reference:nil).frame(height:300)
            Text("拖动编号转角，点击墙名选择墙段。橙色是门洞／通道，青色是窗。数字是室内净墙长，尺寸可以先估算。")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Button("撤销") { draft.undo();error=nil }.disabled(!draft.canUndo);Button("重做") { draft.redo();error=nil }.disabled(!draft.canRedo) }
            if let id=wall,let index=draft.plan.vertices.firstIndex(where:{ $0.id==id }) {
                Picker("当前墙段 / 起始转角",selection:Binding(get:{ id },set:{ selected=$0 })) {
                    ForEach(Array(draft.plan.vertices.enumerated()),id:\.element.id) { i,p in Text("墙\(i+1) / 转角\(i+1)").tag(p.id) }
                }
                Text(String(format:"选中墙%d · 净长 %.3f m",index+1,draft.plan.length(id))).font(.caption)
                ManualCornerFields(point:draft.plan.vertices[index]) { x,z in
                    var next=draft.plan;next.vertices[index].x=x;next.vertices[index].z=z;draft.set(next)
                }.id(draft.plan.vertices[index])
                HStack {
                    Button("在此墙中点加转角") { insert(id) }.disabled(draft.plan.vertices.count>=24)
                    Button("删除此转角",role:.destructive) { remove(id) }.disabled(draft.plan.vertices.count<=3)
                }
            }
            Text(String(format:"净轮廓外接范围 %.2f × %.2f m · 面积 %.2f m²",draft.plan.width,draft.plan.depth,abs(draft.plan.signedArea))).font(.caption)
        }
        .confirmationDialog("切换为\(reset ?? "")？本页的轮廓与门窗会重置，可撤销。",isPresented:Binding(get:{ reset != nil },set:{ if !$0 { reset=nil } }),titleVisibility:.visible) {
            Button("切换草稿轮廓") { var next:ManualRoomPlan=reset=="L 形" ? .lShape():reset=="飘窗示意" ? .bay():.rectangle();next.partitions=draft.plan.partitions;next.suppressedScanWalls=draft.plan.suppressedScanWalls;draft.set(next);selected=nil;reset=nil;error=nil }
            Button("取消",role:.cancel) { reset=nil }
        }
        Section("2 · 门窗与通道") {
            if let wall {
                HStack { ForEach(ManualOpeningKind.allCases,id:\.self) { kind in Button("加\(kind.title)") { add(kind,wall) } } }
                let entries=draft.plan.openings.filter { $0.wallID==wall }
                if entries.isEmpty { Text("此墙段尚未添加门窗，可选添加。").foregroundStyle(.secondary) }
                ForEach(entries) { opening in
                    ManualOpeningFields(opening:opening,length:draft.plan.length(wall)) { value in
                        var next=draft.plan;if let i=next.openings.firstIndex(where:{ $0.id==value.id }) { next.openings[i]=value;draft.set(next);error=nil }
                    } remove:{ var next=draft.plan;next.openings.removeAll { $0.id==opening.id };draft.set(next);error=nil }
                    .id(opening)
                }
            }
            Text("门洞／通道直接显示洞口，不必连接相邻房间。窗为简化框与玻璃；款式、墙体与实物精度需自行核对。移动转角会跟随墙段保留门窗中心比例与尺寸，生成时检查重叠和越界。")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            if let issue=validationError { Text(issue).foregroundStyle(.orange) }
        }
        if interiorEditing { InteriorWallEditor(draft:$draft,height:height,scanLedger:scanLedger,floorY:floorY) }
    }
    private var validationError:String? { do { _=try draft.plan.validated(height:height);return nil } catch { return error.localizedDescription } }
    private func add(_ kind:ManualOpeningKind,_ wall:UUID) {
        guard let opening=draft.plan.newOpening(kind:kind,wallID:wall,height:height) else { error="此墙暂无合适空位，请先调整轮廓、层高或已有门窗。";return }
        var next=draft.plan;next.openings.append(opening);draft.set(next);error=nil
    }
    private func insert(_ id:UUID) {
        guard let i=draft.plan.vertices.firstIndex(where:{ $0.id==id }),let (a,b)=draft.plan.edge(id) else { return }
        guard !draft.plan.openings.contains(where:{ $0.wallID==id }) else { error="请先删除此墙的门窗，再分段；可随后撤销恢复。";return }
        var next=draft.plan;next.vertices.insert(.init(x:(a.x+b.x)/2,z:(a.z+b.z)/2),at:i+1);draft.set(next);error=nil
    }
    private func remove(_ id:UUID) {
        guard let i=draft.plan.vertices.firstIndex(where:{ $0.id==id }) else { return }
        let previous=draft.plan.vertices[(i+draft.plan.vertices.count-1)%draft.plan.vertices.count].id
        guard !draft.plan.openings.contains(where:{ $0.wallID==id || $0.wallID==previous }) else { error="请先删除相邻两墙的门窗，再删除转角，避免门窗位置丢失。";return }
        var next=draft.plan;next.vertices.remove(at:i);draft.set(next);selected=previous;error=nil
    }
}
private struct ManualCornerFields:View {
    let point:ManualPlanPoint
    let apply:(Double,Double)->Void
    @State private var x:String
    @State private var z:String
    init(point:ManualPlanPoint,apply:@escaping(Double,Double)->Void) { self.point=point;self.apply=apply;_x=State(initialValue:String(format:"%.2f",point.x));_z=State(initialValue:String(format:"%.2f",point.z)) }
    var body:some View {
        HStack { TextField("X（米）",text:$x);TextField("Z（米）",text:$z);Button("应用坐标") { if let x=Double(x),let z=Double(z),x.isFinite,z.isFinite,abs(x)<=50,abs(z)<=50 { apply(x,z) } }.disabled(!valid) }
    }
    private var valid:Bool { if let x=Double(x),let z=Double(z) { return x.isFinite && z.isFinite && abs(x)<=50 && abs(z)<=50 };return false }
}
struct ManualOpeningFields:View {
    let opening:ManualPlanOpening
    let length:Double
    let apply:(ManualPlanOpening)->Void
    let remove:()->Void
    @State private var center:String
    @State private var width:String
    @State private var height:String
    @State private var sill:String
    @State private var fixture:OpeningFixture?
    init(opening:ManualPlanOpening,length:Double,apply:@escaping(ManualPlanOpening)->Void,remove:@escaping()->Void) {
        self.opening=opening;self.length=length;self.apply=apply;self.remove=remove
        _center=State(initialValue:String(format:"%.3f",opening.position*length));_width=State(initialValue:String(format:"%.2f",opening.width));_height=State(initialValue:String(format:"%.2f",opening.height));_sill=State(initialValue:String(format:"%.2f",opening.sill))
        _fixture=State(initialValue:opening.fixture)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(opening.kind.title).font(.headline)
            HStack { Text("中心距墙起点（米）");TextField("米",text:$center) }
            HStack { Text("洞宽（米）");TextField("宽",text:$width);Text("洞高（米）");TextField("高",text:$height) }
            if opening.kind == .window { HStack { Text("窗台离地（米）");TextField("米",text:$sill) } }
            OpeningFixtureFields(opening:dimensionValue ?? opening,fixture:$fixture)
            HStack {
                Button("应用门窗参数") { if let value { apply(value) } }.disabled(value==nil)
                Button("移除此\(opening.kind.title)",role:.destructive,action:remove)
            }
        }.padding(.vertical,8)
    }
    private var dimensionValue:ManualPlanOpening? {
        guard let c=Double(center),let w=Double(width),let h=Double(height),let s=Double(sill),[c,w,h,s].allSatisfy(\.isFinite),length>0 else { return nil }
        var next=opening;next.position=c/length;next.width=w;next.height=h;next.sill=opening.kind == .window ? s:0;next.fixture=fixture;return next
    }
    private var value:ManualPlanOpening? {
        guard let next=dimensionValue,next.fixture?.isValid(for:next) ?? true else { return nil };return next
    }
}

private struct FloorPlanReferenceImage:View {
    let reference:FloorPlanReference
    @State private var image:UIImage?
    var body:some View {
        Group { if let image { Image(uiImage:image).resizable() } }
            .task { image=UIImage(data:reference.jpeg) }
            .onChange(of:reference.jpeg) { _,data in image=UIImage(data:data) }
    }
}

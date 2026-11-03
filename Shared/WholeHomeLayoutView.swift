import SwiftUI
struct WholeHomeLayoutScreen:View {
    @ObservedObject var project:WholeHomeStore
    @State private var rooms:[HomeLayoutRoom]?
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        Group {
            if let rooms { WholeHomeLayoutEditor(project:project,rooms:rooms) }
            else {
                VStack { if let error { Text(error).foregroundStyle(.red) } else { ProgressView("正在读取房间布局…") };Button("关闭") { dismiss() } }.padding()
            }
        }.task {
            let snapshot=project.document,directory=project.directory
            do {
                let loaded=try await Task.detached(priority:.userInitiated) { try HomeLayoutRoom.load(project:snapshot,directory:directory) }.value
                guard !Task.isCancelled else { return }
                guard project.document.id == snapshot.id,project.document.revision == snapshot.revision else { throw ScenePackage.Failure.changed }
                rooms=loaded
            } catch { self.error=error.localizedDescription }
        }
    }
}
private struct WholeHomeLayoutEditor:View {
    @ObservedObject var project:WholeHomeStore
    let rooms:[HomeLayoutRoom]
    @State private var draft:WholeHomeLayoutDraft
    @State private var selected:UUID?
    @State private var viewport:CGRect
    @State private var dragStart:HomeRoomPose?
    @State private var dragTranslation=CGSize.zero
    @State private var preview=false
    @State private var showDoorAssistant=false
    @State private var choosingMovingOpening=false
    @State private var discard=false
    @State private var angleStep=1.0
    @State private var angleText=""
    @FocusState private var angleFocused:Bool
    @State private var aRoom:UUID?
    @State private var bRoom:UUID?
    @State private var aOpening:UUID?
    @State private var bOpening:UUID?
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,rooms:[HomeLayoutRoom]) {
        self.project=project;self.rooms=rooms
        let initial=WholeHomeLayoutDraft(project:project.document,rooms:rooms)
        _draft=State(initialValue:initial);_selected=State(initialValue:rooms.first?.record.id)
        _viewport=State(initialValue:Self.bounds(rooms,layout:initial.layout))
        _aRoom=State(initialValue:rooms.first?.record.id);_bRoom=State(initialValue:rooms.dropFirst().first?.record.id)
    }
    private var selectedPose:HomeRoomPose? { draft.layout.poses.first { $0.roomID == selected } }
    private static func bounds(_ rooms:[HomeLayoutRoom],layout:WholeHomeLayout)->CGRect {
        var xs:[Double]=[],zs:[Double]=[]
        for room in rooms {
            guard let pose=layout.poses.first(where: { $0.roomID == room.record.id }) else { continue }
            for wall in room.surfaces {
                for point in [(wall.startX,wall.startZ),(wall.endX,wall.endZ)] { let p=pose.world(x:point.0,z:point.1);xs.append(p.0);zs.append(p.1) }
            }
        }
        let minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2,maxZ=zs.max() ?? 2
        return CGRect(x:minX-2,y:minZ-2,width:max(4,maxX-minX+4),height:max(4,maxZ-minZ+4))
    }
    private func updated(_ pose:HomeRoomPose,dx:Double=0,dz:Double=0)->HomeRoomPose {
        var next=pose;next.x=(pose.x+dx).rounded(to:0.05);next.z=(pose.z+dz).rounded(to:0.05)
        if let room=rooms.first(where: { $0.record.id == pose.roomID }) { next.sourceScanDigest=room.document.assets!.scan };return next
    }
    private func number(_ key:WritableKeyPath<HomeRoomPose,Double>)->Binding<Double> {
        Binding(get:{ selectedPose?[keyPath:key] ?? 0 },set:{ value in
            guard var pose=selectedPose else { return };pose[keyPath:key]=value
            if key == \HomeRoomPose.heading { pose.heading=Self.normalized(value) }
            if let room=rooms.first(where: { $0.record.id == pose.roomID }) { pose.sourceScanDigest=room.document.assets!.scan }
            draft.setPose(pose)
        })
    }
    private static func normalized(_ degrees:Double)->Double { guard degrees.isFinite else { return degrees };var value=degrees.truncatingRemainder(dividingBy:360);if value > 180 { value -= 360 };if value < -180 { value += 360 };return value }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("选房间 → 拖到合适位置 → 旋转微调 → 预览并保存。门默认显示为门洞，无需逐个匹配；初排仅作摆放起点。")
                        .font(.caption).foregroundStyle(.secondary)
                    canvas.frame(height:320)
                    Text("选择房间后，在图上拖动以平移，步进约 5 cm；超出画面可点适应布局。") .font(.caption)
                    HStack {
                        Button("适应布局") { viewport=Self.bounds(rooms,layout:draft.layout) }
                        Button("撤销") { angleFocused=false;draft.undo();syncAngle() }.disabled(!draft.canUndo)
                        Button("重做") { angleFocused=false;draft.redo();syncAngle() }.disabled(!draft.canRedo)
                        Button("三维组合预览") { preview=true }
                    }.buttonStyle(.bordered)
                    Picker("当前房间",selection:$selected) { ForEach(rooms,id:\.record.id) { Text($0.record.name).tag(Optional($0.record.id)) } }
                    if let pose=selectedPose {
                        HStack { Text("X（米）");TextField("X",value:number(\.x),format:.number);Text("Z（米）");TextField("Z",value:number(\.z),format:.number) }.textFieldStyle(.roundedBorder)
                        HStack { Text("高度偏移（米）");TextField("高度",value:number(\.y),format:.number) }.textFieldStyle(.roundedBorder)
                        VStack(alignment:.leading,spacing:8) {
                            Text("绕房间中心旋转").font(.headline)
                            Picker("微调步进",selection:$angleStep) { Text("5°").tag(5.0);Text("1°").tag(1.0);Text("0.1°").tag(0.1) }.pickerStyle(.segmented)
                            HStack {
                                Button("向左 \(String(format:"%g",angleStep))°") { rotate(to:(selectedPose?.heading ?? 0)-angleStep) }
                                Text(String(format:"当前 %.3f°",pose.heading)).monospacedDigit()
                                Button("向右 \(String(format:"%g",angleStep))°") { rotate(to:(selectedPose?.heading ?? 0)+angleStep) }
                            }.buttonStyle(.bordered)
                            HStack {
                                TextField("输入角度，如 12.3",text:$angleText).textFieldStyle(.roundedBorder).focused($angleFocused).onSubmit { applyAngle() }
                                Button("应用角度") { applyAngle() }.buttonStyle(.bordered)
                            }
                            Text("可输入小数角度。先点应用角度或回车，再检查边缘；旋转保持房间中心位置不变。").font(.caption).foregroundStyle(.secondary)
                        }
                        if let room=rooms.first(where: { $0.record.id == pose.roomID }),room.document.assets?.scan != pose.sourceScanDigest {
                            Text("此房间结构已更新，位置尚待重新核对。编辑坐标/角度或确认位置后才能保存。").foregroundStyle(.orange)
                            Button("确认此房间位置") { var next=pose;next.sourceScanDigest=room.document.assets!.scan;draft.setPose(next) }
                        }
                    }
                    Divider()
                    doorAssistant
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("全屋房间对齐")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if draft.hasChanges { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("保存布局") { if project.saveLayout(draft) { dismiss() } }.disabled(!draft.needsSave) }
            }
            .sheet(isPresented:$preview) { WholeHomeCompositionPreview(rooms:rooms,layout:draft.layout,directory:project.directory,renderStyle:project.document.renderStyle ?? .original,presentationLighting:project.document.presentationLighting ?? .original) }
            .confirmationDialog("放弃本次布局调整？",isPresented:$discard,titleVisibility:.visible) { Button("放弃调整",role:.destructive) { dismiss() };Button("继续编辑",role:.cancel) {} }
        }.interactiveDismissDisabled(draft.hasChanges)
        .onAppear { syncAngle() }
        .onChange(of:selected) { _,_ in angleFocused=false;syncAngle() }
        .onChange(of:selectedPose?.heading) { _,_ in if !angleFocused { syncAngle() } }
        .onChange(of:aRoom) { _,_ in aOpening=nil;choosingMovingOpening=false }.onChange(of:bRoom) { _,_ in bOpening=nil;choosingMovingOpening=true }
    }
    private var canAssist:Bool { aRoom != bRoom && aOpening != nil && bOpening != nil }
    private var doorAssistant:some View {
        DisclosureGroup("用门洞帮助摆房间（可选）",isExpanded:$showDoorAssistant) {
            VStack(alignment:.leading,spacing:12) {
                Text("只有想借门洞快速摆好两间相邻房间时才用。直接拖动、旋转也能保存，可随时跳过此工具。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("1. 选一间保持不动的房间").font(.headline)
                connectionPicker("保持不动",room:$aRoom,opening:$aOpening)
                Text("2. 选一间要移过来的房间").font(.headline)
                connectionPicker("要移动的房间",room:$bRoom,opening:$bOpening)
                Picker("点图选择",selection:$choosingMovingOpening) {
                    Text("选固定房间门洞").tag(false)
                    Text("选移动房间门洞").tag(true)
                }.pickerStyle(.segmented)
                Text("也可直接点图上带编号的圆点。蓝色属于固定房间，橙色属于移动房间，编号与列表一致。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("把两个门洞靠在一起") { alignSelectedOpenings(flip:false) }.buttonStyle(.borderedProminent).disabled(!canAssist)
                if !canAssist { Text("先为两间不同房间各选一个门洞。").font(.caption).foregroundStyle(.secondary) }
                Button("房间叠在一起？换到门洞另一侧") { alignSelectedOpenings(flip:true) }.buttonStyle(.bordered).disabled(!canAssist)
                Text("效果不合适可撤销。请目视检查房间是否放在正确一侧；扫描门宽和墙厚的差异仍可能留下接缝。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("更多工具与对齐细节") {
                    VStack(alignment:.leading,spacing:10) {
                        Button("只记录两间相邻，不移动房间") {
                            if let aRoom,let bRoom,let aOpening,let bOpening { draft.addConnection(HomeOpeningConnection(aRoom:aRoom,aOpening:aOpening,bRoom:bRoom,bOpening:bOpening)) }
                        }.disabled(!canAssist)
                        ForEach(draft.layout.connections) { connection in
                            HStack {
                                VStack(alignment:.leading) {
                                    Text((rooms.first { $0.record.id == connection.aRoom }?.record.name ?? "房间")+" ↔ "+(rooms.first { $0.record.id == connection.bRoom }?.record.name ?? "房间"))
                                    if let gap=draft.gap(connection,rooms:rooms) { Text(String(format:"平面门中心差 %.2f 米",gap)).font(.caption) }
                                    else { Text("旧门洞记录已失效，可忽略或移除；不影响保存布局。").font(.caption).foregroundStyle(.secondary) }
                                    if let difference=draft.openingDifferences(connection,rooms:rooms) { Text(String(format:"方向差 %.3f° · 门宽差 %.1f cm",difference.angle,difference.width*100)).font(.caption) }
                                }
                                Spacer();Button("移除记录") { draft.removeConnection(connection.id) }
                            }
                        }
                        Text("这些数值仅作平面摆放参考，不检查门洞高度或实际通行性。").font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical,6)
                }
            }.padding(.vertical,10)
        }
    }
    private func syncAngle() { angleText=String(format:"%.3f",selectedPose?.heading ?? 0) }
    private func rotate(to degrees:Double) {
        guard let room=rooms.first(where: { $0.record.id == selected }) else { return }
        angleFocused=false;draft.rotateRoom(room,to:degrees);syncAngle()
    }
    private func applyAngle() {
        guard let value=Double(angleText.replacingOccurrences(of:",",with:".")),value.isFinite else { project.error="角度请输入有效数字，可包含小数";return }
        project.error=nil;rotate(to:value)
    }
    private func alignSelectedOpenings(flip:Bool) {
        guard let aRoom,let bRoom,let aOpening,let bOpening else { return }
        let connection=HomeOpeningConnection(aRoom:aRoom,aOpening:aOpening,bRoom:bRoom,bOpening:bOpening)
        guard draft.alignOpenings(connection,rooms:rooms,flip:flip) else { project.error="此门洞暂时无法用于辅助摆放。可换一个门洞，或收起此工具手动摆放。";return }
        angleFocused=false;selected=bRoom;syncAngle();project.error=nil
    }
    private func connectionPicker(_ title:String,room:Binding<UUID?>,opening:Binding<UUID?>)->some View {
        VStack {
            Picker(title,selection:room) { Text("请选择房间").tag(UUID?.none);ForEach(rooms,id:\.record.id) { Text($0.record.name).tag(Optional($0.record.id)) } }
            Picker("门洞 / 通道",selection:opening) {
                Text("点图或选择一个门洞").tag(UUID?.none)
                if let source=rooms.first(where: { $0.record.id == room.wrappedValue }) { ForEach(Array(source.openings.enumerated()),id:\.element.id) { index,item in Text("\(item.kind == .door ? "门洞" : "通道") \(index+1) · \(String(format:"%.2f",item.width)) m").tag(Optional(item.id)) } }
            }
        }
    }
    private func openingHit(_ point:CGPoint,scale:CGFloat,origin:CGPoint)->UUID? {
        let roomID=choosingMovingOpening ? bRoom : aRoom
        guard let room=rooms.first(where: { $0.record.id == roomID }),let pose=draft.layout.poses.first(where: { $0.roomID == roomID }) else { return nil }
        let candidates=room.openings.map { opening ->(UUID,Double) in
            let center=pose.world(x:(opening.startX+opening.endX)/2,z:(opening.startZ+opening.endZ)/2)
            return (opening.id,hypot(Double(origin.x)+center.0*Double(scale)-Double(point.x),Double(origin.y)+center.1*Double(scale)-Double(point.y)))
        }
        guard let nearest=candidates.min(by: { $0.1 < $1.1 }),nearest.1 <= 22 else { return nil };return nearest.0
    }
    private var canvas:some View {
        GeometryReader { proxy in
            let scale=min(proxy.size.width/viewport.width,proxy.size.height/viewport.height)
            let origin=CGPoint(x:(proxy.size.width-viewport.width*scale)/2-viewport.minX*scale,y:(proxy.size.height-viewport.height*scale)/2-viewport.minY*scale)
            Canvas { context,size in
                for room in rooms {
                    guard let original=draft.layout.poses.first(where: { $0.roomID == room.record.id }) else { continue }
                    let pose=(dragStart?.roomID == original.roomID) ? updated(dragStart!,dx:dragTranslation.width/scale,dz:dragTranslation.height/scale) : original
                    func screen(_ x:Double,_ z:Double)->CGPoint { let p=pose.world(x:x,z:z);return CGPoint(x:origin.x+p.0*scale,y:origin.y+p.1*scale) }
                    for wall in room.surfaces {
                        var path=Path();path.move(to:screen(wall.startX,wall.startZ));path.addLine(to:screen(wall.endX,wall.endZ))
                        let color:Color=wall.kind == .door || wall.kind == .opening ? .green : (room.record.id == selected ? .orange : .blue)
                        context.stroke(path,with:.color(color),lineWidth:wall.kind == .wall ? 3 : 5)
                    }
                    if showDoorAssistant,room.record.id == aRoom || room.record.id == bRoom {
                        let moving=room.record.id == bRoom,color:Color=moving ? .orange : .blue
                        for (index,opening) in room.openings.enumerated() {
                            let center=screen((opening.startX+opening.endX)/2,(opening.startZ+opening.endZ)/2)
                            let chosen=opening.id == (moving ? bOpening : aOpening),radius:CGFloat=chosen ? 13 : 10
                            let circle=Path(ellipseIn:CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2))
                            context.fill(circle,with:.color(chosen ? color : .white))
                            context.stroke(circle,with:.color(color),lineWidth:2)
                            context.draw(Text("\(index+1)").font(.caption.bold()).foregroundColor(chosen ? .white : color),at:center)
                        }
                    }
                    let xs=room.surfaces.flatMap { [$0.startX,$0.endX] },zs=room.surfaces.flatMap { [$0.startZ,$0.endZ] }
                    context.draw(Text(room.record.name).font(.caption).foregroundColor(room.record.id == selected ? .orange : .primary),at:screen(((xs.min() ?? 0)+(xs.max() ?? 0))/2,((zs.min() ?? 0)+(zs.max() ?? 0))/2))
                }
            }.background(Color.secondary.opacity(0.08)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:3).onChanged { value in
                if showDoorAssistant,openingHit(value.startLocation,scale:scale,origin:origin) != nil { return }
                if dragStart == nil { dragStart=selectedPose };dragTranslation=value.translation
            }.onEnded { value in
                if showDoorAssistant,openingHit(value.startLocation,scale:scale,origin:origin) != nil { dragStart=nil;dragTranslation = .zero;return }
                if let start=dragStart { draft.setPose(updated(start,dx:value.translation.width/scale,dz:value.translation.height/scale)) }
                dragStart=nil;dragTranslation = .zero
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                guard showDoorAssistant,let opening=openingHit(value.location,scale:scale,origin:origin) else { return }
                if choosingMovingOpening { bOpening=opening } else { aOpening=opening;choosingMovingOpening=true }
            })
        }
    }
}
private extension Double { func rounded(to step:Double)->Double { (self/step).rounded()*step } }

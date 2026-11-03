import SwiftUI

struct FurnitureQuickLayoutScreen:View {
    @ObservedObject var project:WholeHomeStore
    var currentScene:SceneStore?=nil
    var initialRoomID:UUID?=nil
    @State private var roomID:UUID?
    @State private var tool:RoomModelingRequest?
    @State private var coveringEditor=false
    @State private var editorID=UUID()
    @State private var returnSelection:UUID?
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        Group {
            if let room=project.room(roomID ?? initialRoomID ?? project.document.rooms.first(where:{ $0.sceneID==currentScene?.document.id })?.id ?? project.document.rooms.first?.id ?? UUID()) {
                if coveringEditor { ProgressView("正在编辑房间 · "+room.name) }
                else {
                    FurnitureQuickLayoutEditor(project:project,room:room,initialSelection:returnSelection,onSwitch:{ roomID=$0;returnSelection=nil },onTool:{ requested,selected in
                        returnSelection=selected;coveringEditor=true;tool=RoomModelingRequest(roomID:room.id,tool:requested,selectedObjectID:selected)
                    }).id(room.id.uuidString+editorID.uuidString)
                }
            } else {
                NavigationStack {
                    VStack(alignment:.leading,spacing:14) {
                        Text("先收录一个房间，再快速摆放家具。").font(.headline)
                        if let currentScene,currentScene.modelURL != nil {
                            Button("收录当前房间并继续") {
                                if project.collect(currentScene,name:currentScene.document.origin?.name ?? "房间 1") { roomID=project.document.rooms.first { $0.sceneID==currentScene.document.id }?.id }
                            }.buttonStyle(.borderedProminent)
                            Text("收录是独立动作；之后取消摆放不删除这份快照。").font(.caption).foregroundStyle(.secondary)
                        }
                        if let error=project.error { Text(error).foregroundStyle(.red) }
                    }.padding().navigationTitle("房间总览 / 快速摆放")
                    .toolbar { Button("关闭") { dismiss() } }
                }
            }
        }
        .sheet(item:$tool,onDismiss:{ editorID=UUID();coveringEditor=false }) { request in
            RoomModelingToolView(project:project,request:request,onSaved:{ returnSelection=$0.objectID })
        }
    }
}

private struct FurnitureQuickLayoutEditor:View {
    @ObservedObject var project:WholeHomeStore
    let room:HomeRoomRecord
    let onSwitch:(UUID)->Void
    let onTool:(RoomModelingTool,UUID?)->Void
    @StateObject private var scene:SceneStore
    @State private var revision:Int
    @State private var sourceRoom:HomeRoomRecord
    private let storedSafetyBoundary:[SIMD2<Double>]?
    private let safetyFixtures:[FurnitureSafetyVolume]?
    @State private var original:[FurnitureRenderItem]
    @State private var draft:FurnitureQuickLayoutDraft
    @State private var selected:UUID?
    @State private var geometry:[UUID:FurnitureVisibleGeometry]=[:]
    @State private var dragStart:[FurniturePlacement]?
    @State private var groupMode=false
    @State private var groupIDs:Set<UUID>=[]
    @State private var groupAngle="15"
    @State private var groupGap=0.1
    @State private var dragTranslation=CGSize.zero
    @State private var viewport=CGRect(x:-3,y:-3,width:6,height:6)
    @State private var step=0.05
    @State private var snap=false
    @State private var comparing=false
    @State private var cutaway=true
    @State private var ready=false
    @State private var focusRequest:UUID?
    @State private var wallID:UUID?
    @State private var gap=0.05
    @State private var discard=false
    @State private var switching=false
    @State private var pendingRoom:UUID?
    @State private var pendingTool:RoomModelingTool?
    @State private var changingTool=false
    @State private var approvedTool=false
    @State private var decisionProbeTriggered=false
    @State private var error:String?
    @State private var wroteProbe=false
    @State private var groupProbePhase=0
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,room:HomeRoomRecord,initialSelection:UUID?=nil,onSwitch:@escaping(UUID)->Void,onTool:@escaping(RoomModelingTool,UUID?)->Void) {
        self.project=project;self.room=room;self.onSwitch=onSwitch;self.onTool=onTool
        _revision=State(initialValue:project.document.revision);_sourceRoom=State(initialValue:room)
        let store=SceneStore(directory:project.roomDirectory(room),createDirectory:false),items=FurnitureRenderItem.items(room:room,document:store.document,directory:project.directory)
        storedSafetyBoundary=FurnitureSafetyScene.storedBoundary(scene:store.document,directory:store.directory)
        safetyFixtures=FurnitureSafetyScene.fixtureObstacles(scene:store.document,directory:store.directory)
        _scene=StateObject(wrappedValue:store);_original=State(initialValue:items)
        _draft=State(initialValue:FurnitureQuickLayoutDraft(items.map(\.placement)));_selected=State(initialValue:items.first(where:{ $0.record.objectID==initialSelection })?.record.objectID ?? items.first?.record.objectID)
    }
    private var stale:Bool { project.document.revision != revision }
    private var previewMatches:Bool {
        ready && items.allSatisfy { geometry[$0.record.id]?.matches(record:$0.record,placement:$0.placement)==true }
    }
    private var walls:[PlanSurface] { scene.document.geometry?.walls.filter { !$0.curved } ?? [] }
    private var selection:Set<UUID> { groupMode ? groupIDs:Set(selected.map { [$0] } ?? []) }
    private var poses:[FurniturePlacement] {
        guard dragStart != nil,let moved=try? dragging() else { return draft.placements }
        let byID=Dictionary(uniqueKeysWithValues:moved.map { ($0.objectID,$0) })
        return draft.placements.map { byID[$0.objectID] ?? $0 }
    }
    private func group(placements:[FurniturePlacement]?=nil)throws->FurnitureGroupLayout {
        var shapes:[UUID:FurniturePlanFootprint]=[:]
        for item in original { shapes[item.record.objectID]=footprint(item) }
        return try FurnitureGroupLayout(placements:placements ?? poses,selected:selection,footprints:shapes)
    }
    private var safetyEnabled:Bool { previewMatches && !stale && !comparing && dragStart==nil }
    private var safetyMoving:[FurnitureSafetyVolume] {
        items.filter { selection.contains($0.record.objectID) }.compactMap { item in
            FurnitureSafetyScene.volume(pose:item.placement,footprint:footprint(item),title:item.record.title)
        }
    }
    private var safetyContext:FurnitureSafetyContext {
        FurnitureSafetyScene.context(scene:scene.document,items:items,geometry:geometry,excluding:selection,boundary:storedSafetyBoundary,fixtures:safetyFixtures,fixturesReady:safetyFixtures != nil)
    }
    private var safetyPanel:some View {
        FurnitureSafetyPanel(moving:safetyMoving,context:safetyContext,enabled:safetyEnabled) { delta in
            guard safetyEnabled else { return }
            groupOperation { try $0.translated(dx:delta.x,dz:delta.y) };focusRequest=UUID()
        }
    }
    private var selectedPose:FurniturePlacement? { (comparing ? draft.original:poses).first { $0.objectID==selected } }
    private var selectedItem:FurnitureRenderItem? { original.first { $0.record.objectID==selected } }
    private var items:[FurnitureRenderItem] {
        if comparing { return original }
        return original.map { item in FurnitureRenderItem(record:item.record,placement:poses.first { $0.objectID==item.record.objectID } ?? item.placement,url:item.url,addedObject:item.addedObject) }
    }
    private func footprint(_ item:FurnitureRenderItem)->FurniturePlanFootprint {
        if let measured=geometry[item.record.id],measured.digest==item.record.digest { return .init(bounds:measured.localBounds) }
        let size=item.addedObject?.dimensions ?? item.record.sourceDimensions
        // A temporary outline until the actual renderer reports this model's local bounds.
        let s=item.placement.scale
        return .init(bounds:.init(min:[-size[0]/s/2,0,-size[2]/s/2],max:[size[0]/s/2,size[1]/s,size[2]/s/2]))
    }
    var body:some View {
        navigation
            .interactiveDismissDisabled(draft.hasChanges || dragStart != nil)
            .onChange(of:selected) { _,_ in chooseNearestWall();focusRequest=UUID() }
            .onChange(of:groupMode) { _,enabled in
                if enabled {
                    groupIDs=Set(selected.map { [$0] } ?? [])
                    #if DEBUG
                    if CommandLine.arguments.contains("--group-layout-probe") { groupIDs=Set(original.prefix(3).map { $0.record.objectID }) }
                    #endif
                }
                else if let selected,!groupIDs.contains(selected) { self.selected=original.first(where:{ groupIDs.contains($0.record.objectID) })?.record.objectID }
                chooseNearestWall();focusRequest=UUID()
            }
            .onChange(of:geometry) { _,_ in writeProbe() }
            .onChange(of:ready) { _,_ in writeProbe() }
            .task { configure();fit() }
    }
    private var navigation:some View {
        NavigationStack {
            ScrollView { content.padding() }.navigationTitle("房间总览 / 快速摆放")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { if draft.hasChanges { discard=true } else { dismiss() } } }
                    ToolbarItem(placement:.confirmationAction) { Button("保存摆放（\(draft.changedCount)件）") { save() }
                        .disabled(!draft.hasChanges || !previewMatches || comparing || dragStart != nil || stale) }
                }
                .confirmationDialog("放弃本房间的摆放调整？",isPresented:$discard,titleVisibility:.visible) {
                    Button("放弃调整",role:.destructive) { dismiss() };Button("继续编辑",role:.cancel) {}
                }
                .sheet(isPresented:$changingTool,onDismiss:{
                    if approvedTool { approvedTool=false;openPendingTool() } else { pendingTool=nil }
                }) { toolDecision }
                .confirmationDialog("放弃本房间未保存的调整并切换？",isPresented:$switching,titleVisibility:.visible) {
                    Button("放弃调整并切换",role:.destructive) { if let pendingRoom { onSwitch(pendingRoom) } }
                    Button("留在此房间",role:.cancel) { pendingRoom=nil }
                }
        }
    }
    private var content:some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("查看房间",selection:Binding(get:{ room.id },set:{ id in
                guard id != room.id else { return };if draft.hasChanges { pendingRoom=id;switching=true } else { onSwitch(id) }
            })) { ForEach(project.document.rooms) { Text($0.name).tag($0.id) } }.disabled(dragStart != nil)
            Text("切换只浏览项目快照，不替换首页房间。可单件或多选调整；一次保存本房间的所有调整。这里不控制灯。").font(.caption).foregroundStyle(.secondary)
            workflowTools
            plan.frame(height:300)
            planActions
            Text("平面图：右为 +X，下为 +Z。橙色为基准家具，青色为其他已选件，虚线框是整组范围；蓝线是靠墙辅助。重叠时展开列表勾选。").font(.caption).foregroundStyle(.secondary)
            targets
            if groupMode { groupControls }
            else if let pose=selectedPose,let item=selectedItem { editControls(pose,item:item) }
            if !original.isEmpty { safetyPanel }
            if original.isEmpty { Text("此房间暂无已摆放的独立模型。可先从“添加家具 / 灯具”、USDZ导入或“参考款式 · 批量建模”保存模型；原扫描占位只作背景，不在这里移动。") }
            Toggle("对比调整前",isOn:$comparing).disabled(dragStart != nil)
            Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
            preview
            if stale { Text("项目已更新，请关闭此页重开；当前草稿不会覆盖新数据。").foregroundStyle(.orange) }
            if let error=error ?? project.error ?? scene.error { Text(error).foregroundStyle(.red) }
            Text("只改位置和水平朝向；大小、颜色、裁切与修形保留。设备标记不随家具移动。贴地／靠墙后可查看摆放检查。外框检查和空位建议仅供建模参考，不保证真实尺寸或实际通行。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var toolDecision:some View {
        NavigationStack {
            Form {
                Section("即将打开："+(pendingTool?.title ?? "家具工具")) {
                    Text("本房间有 \(draft.changedCount) 件家具的摆放尚未保存。请选择如何继续；已保存模型和其他房间保留。")
                    Button("保存摆放并继续") {
                        if save(close:false) { approvedTool=true;changingTool=false }
                    }.disabled(!previewMatches || comparing || dragStart != nil || stale)
                    Button("放弃未保存摆放并继续",role:.destructive) { approvedTool=true;changingTool=false }.disabled(stale)
                    Button("返回编辑") { changingTool=false }
                    if !previewMatches { Text("三维预览尚未就绪，暂不能保存。可返回编辑等待预览完成，或放弃未保存摆放后继续。").font(.caption).foregroundStyle(.secondary) }
                    if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
                    if stale { Text("项目已更新，请返回原页重新打开，当前草稿不会覆盖新资料。").foregroundStyle(.orange) }
                }
            }.navigationTitle("继续前处理摆放")
                .toolbar { Button("返回编辑") { changingTool=false } }
                .background {
                    #if DEBUG
                    DebugRoomWorkflowDecisionCapture(changedCount:draft.changedCount,canSave:previewMatches && !stale,roomID:room.id)
                    #endif
                }
        }.presentationDetents([.medium,.large])
    }
    private var workflowTools:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Button("添加家具 / 灯具",systemImage:"plus.circle") { requestTool(.add) }
                Button("导入 USDZ",systemImage:"square.and.arrow.down") { requestTool(.importModel) }
            }
            if !groupMode,let item=selectedItem {
                HStack {
                    Text("所选："+item.record.title).font(.caption)
                    Button("调整 / 修形") { requestTool(.refine(item.record.id)) }
                    Button("参考取色") { requestTool(.color(item.record.id)) }
                }
            }
            Text("工具关闭后返回本房间总览并选中新增或原家具；未保存摆放会先询问如何处理。").font(.caption).foregroundStyle(.secondary)
        }.buttonStyle(.bordered).disabled(stale || dragStart != nil || comparing)
    }
    private func requestTool(_ tool:RoomModelingTool) {
        switch RoomModelingTransition.evaluate(changed:draft.hasChanges,stale:stale,dragging:dragStart != nil,comparing:comparing) {
        case .blocked:return
        case .confirmChanges:pendingTool=tool;approvedTool=false;changingTool=true
        case .open:onTool(tool,selected)
        }
    }
    private func openPendingTool() {
        guard let pendingTool,!stale,dragStart==nil,!comparing else { error="项目已变化，请返回总览重新选择。";return }
        self.pendingTool=nil;onTool(pendingTool,selected)
    }
    private var planActions:some View {
        HStack {
            Button("适应房间") { fit() }
            Button("放大") { zoom(0.7) };Button("缩小") { zoom(1.4) }
            Button("撤销") { draft.undo();ready=false }.disabled(comparing || stale || !draft.canUndo || dragStart != nil)
            Button("重做") { draft.redo();ready=false }.disabled(comparing || stale || !draft.canRedo || dragStart != nil)
        }.buttonStyle(.bordered)
    }
    private var targets:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("已摆放 \(original.count) 件 · 已选 \(selection.count) 件 · 已调整 \(draft.changedCount) 件").font(.headline)
            Toggle("多选 / 整体调整",isOn:$groupMode).disabled(dragStart != nil)
            if groupMode {
                HStack {
                    Button("全选") { groupIDs=Set(original.map { $0.record.objectID });if selected==nil { selected=original.first?.record.objectID };focusRequest=UUID() }
                    Button("清空选择") { groupIDs=[];selected=nil }
                }.buttonStyle(.bordered).disabled(dragStart != nil)
                Text("先点选图上家具或在列表勾选，再从任一已选件内拖动整组。橙色基准用于对齐和网格吸附；列表可更换基准。选择不会建立永久分组。").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("家具列表 · \(selectedItem?.record.title ?? "点图上编号选择")") {
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading) {
                    ForEach(Array(original.enumerated()),id:\.element.record.id) { index,item in
                        HStack {
                            Button { choose(item.record.objectID) } label:{
                                HStack { Image(systemName:selection.contains(item.record.objectID) ? "checkmark.circle.fill":"circle");Text("\(index+1)").monospacedDigit();Text(item.record.title).lineLimit(1) }
                            }.buttonStyle(.bordered)
                            if groupMode,groupIDs.contains(item.record.objectID) {
                                Button(item.record.objectID==selected ? "基准":"设为基准") { selected=item.record.objectID;focusRequest=UUID() }.buttonStyle(.bordered)
                            }
                        }.disabled(dragStart != nil)
                    }
                }
            }
        }
    }
    private var groupControls:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("整体调整 · \(selection.count) 件").font(.headline)
            Picker("移动步长",selection:$step) { Text("1厘米").tag(0.01);Text("5厘米").tag(0.05);Text("10厘米").tag(0.1) }.pickerStyle(.segmented)
            Toggle("拖动时将基准吸附到网格",isOn:$snap)
            HStack {
                Button("← −X") { groupMove(dx:-step,dz:0) };Button("→ +X") { groupMove(dx:step,dz:0) }
                Button("↑ −Z") { groupMove(dx:0,dz:-step) };Button("↓ +Z") { groupMove(dx:0,dz:step) }
            }.buttonStyle(.bordered)
            HStack {
                Button("整组左转1°") { groupTurn(-1) };TextField("整体旋转增量（度）",text:$groupAngle).textFieldStyle(.roundedBorder)
                Button("应用整体旋转") { groupTurn(Double(groupAngle) ?? .nan) };Button("整组右转1°") { groupTurn(1) }
            }.buttonStyle(.bordered)
            Text("整体旋转以虚线框中心为轴，家具位置和朝向一起转，高度保持。一次操作可整组撤销。").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("对齐与间距") {
                Text("以橙色基准的可见外框为准，基准保持原位。平面左右为X，上下为Z，与当前三维视角无关。").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible()),GridItem(.flexible())]) {
                    ForEach(FurnitureGroupAlignment.allCases,id:\.self) { alignment in
                        Button(alignment.title) { groupAlign(alignment) }.buttonStyle(.bordered)
                    }
                }.disabled(selection.count<2)
                HStack {
                    Button("X方向等间距") { groupDistribute(.x) };Button("Z方向等间距") { groupDistribute(.z) }
                }.buttonStyle(.bordered).disabled(selection.count<3)
                Text("等间距按可见中心排序，固定两端，只移动中间件；基准若在中间也会移动。放不下时保留原位。").font(.caption).foregroundStyle(.secondary)
                HStack { Text("指定边缘间距（米）");TextField("0–5",value:$groupGap,format:.number).textFieldStyle(.roundedBorder) }
                HStack { Button("从基准向右排开 +X") { groupArrange(.x) };Button("从基准向下排开 +Z") { groupArrange(.z) } }
                    .buttonStyle(.bordered).disabled(selection.count<2)
                Text("顺排固定基准，其余按当前中心顺序向正轴排开，另一轴和高度不变；可先中心对齐再排成一行。操作后请查看摆放检查，预览后再保存。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("三维聚焦整组") { focusRequest=UUID() }
                Button("还原所选件本次调整") { changeBatch(draft.original.filter { selection.contains($0.objectID) }) }
            }.buttonStyle(.bordered)
        }.disabled(selection.isEmpty || comparing || stale || dragStart != nil || !previewMatches)
    }
    private func choose(_ id:UUID?) {
        guard dragStart==nil else { return }
        if groupMode {
            guard let id else { return }
            if groupIDs.contains(id) { groupIDs.remove(id);if selected==id { selected=original.first(where:{ groupIDs.contains($0.record.objectID) })?.record.objectID } }
            else { groupIDs.insert(id);if selected==nil { selected=id } }
        } else { selected=id }
        error=nil
    }
    private func changeBatch(_ values:[FurniturePlacement]) {
        guard !stale,!comparing else { return }
        error=nil
        if draft.setBatch(values) { ready=false }
    }
    private func groupOperation(_ action:(FurnitureGroupLayout)throws->[FurniturePlacement]) {
        guard previewMatches,!stale,!comparing,dragStart==nil else { return }
        do { changeBatch(try action(group())) } catch { self.error=error.localizedDescription }
    }
    private func groupMove(dx:Double,dz:Double) { groupOperation { try $0.translated(dx:dx,dz:dz) } }
    private func groupTurn(_ degrees:Double) { groupOperation { try $0.rotated(degrees:degrees) } }
    private func groupAlign(_ alignment:FurnitureGroupAlignment) { guard let selected else { return };groupOperation { try $0.aligned(alignment,anchor:selected) } }
    private func groupDistribute(_ axis:FurnitureGroupAxis) { groupOperation { try $0.equalGaps(axis:axis) } }
    private func groupArrange(_ axis:FurnitureGroupAxis) { guard let selected else { return };groupOperation { try $0.arranged(axis:axis,gap:groupGap,anchor:selected) } }
    private func editControls(_ pose:FurniturePlacement,item:FurnitureRenderItem)->some View {
        VStack(alignment:.leading,spacing:10) {
            Text(item.record.title).font(.headline)
            Picker("移动步长",selection:$step) { Text("1厘米").tag(0.01);Text("5厘米").tag(0.05);Text("10厘米").tag(0.1) }.pickerStyle(.segmented)
            Toggle("拖动时吸附到此网格",isOn:$snap)
            HStack {
                Button("← −X") { nudge(dx:-step,dz:0) };Button("→ +X") { nudge(dx:step,dz:0) }
                Button("↑ −Z") { nudge(dx:0,dz:-step) };Button("↓ +Z") { nudge(dx:0,dz:step) }
            }.buttonStyle(.bordered)
            HStack {
                Button("左转1°") { rotate(pose.heading-1) }
                TextField("朝向（度）",value:field(\.heading),format:.number).textFieldStyle(.roundedBorder)
                Button("右转1°") { rotate(pose.heading+1) }
            }.buttonStyle(.bordered)
            HStack {
                Button("放到估算地面") { if let next=FurnitureLayoutAssist.onFloor(pose,footprint:footprint(item),scene:scene.document) { change(next) } else { error="此位置没有唯一可用的水平地面，请在精细位置中手调高度。" } }
                    .disabled(!previewMatches)
                Button("三维聚焦这件") { focusRequest=UUID() }
                Button("还原此件本次调整") { if let initial=draft.original.first(where:{ $0.objectID==selected }) { change(initial) } }
            }.buttonStyle(.bordered)
            DisclosureGroup("靠墙辅助（可选）") {
                Picker("选择墙段",selection:$wallID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(Array(walls.enumerated()),id:\.element.id) { index,wall in Text("墙段 \(index+1) · \(String(format:"%.2f",wall.width))米").tag(Optional(wall.id)) }
                }
                HStack { Text("离墙距离（米）");TextField("0–0.5",value:$gap,format:.number).textFieldStyle(.roundedBorder) }
                Button("平行并靠近这段墙") { alignWall() }.buttonStyle(.bordered).disabled(wallID==nil || !previewMatches)
                Text("保持当前所在一侧，以模型宽边平行直墙；外框放不下或紧贴墙中线时不应用。蓝线便于核对墙段，不会判断室内方向、门窗或碰撞。").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("精细位置（可选）") {
                HStack { number("X",\.x);number("底部基点Y",\.y);number("Z",\.z) }
                Text("坐标单位为米，原点来自房间；清理后可见底面可能高于模型基点，贴地按当前可见外框计算。").font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(comparing || stale || dragStart != nil)
    }
    private func number(_ name:String,_ key:WritableKeyPath<FurniturePlacement,Double>)->some View {
        VStack(alignment:.leading) { Text(name).font(.caption);TextField(name,value:field(key),format:.number).textFieldStyle(.roundedBorder) }
    }
    private var probeReady:Bool {
        #if DEBUG
        return !CommandLine.arguments.contains("--group-layout-probe") || groupProbePhase==2
        #else
        return true
        #endif
    }
    private var preview:SceneModelPreview {
        if groupMode,selection.count>1,let group=try? group(placements:comparing ? draft.original:poses) {
            let b=group.bounds
            var minY=Double.infinity,maxY = -Double.infinity
            for item in group.members { minY=min(minY,item.pose.y+item.footprint.bounds.min[1]*item.pose.scale);maxY=max(maxY,item.pose.y+item.footprint.bounds.max[1]*item.pose.scale) }
            let center=SIMD3<Float>(Float(b.center.x),Float((minY+maxY)/2),Float(b.center.y)),distance=Float(max(1.8,max(b.maxX-b.minX,max(b.maxZ-b.minZ,maxY-minY))*2.3))
            return SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),onReady:{ ready=$0 },furniture:items,
                renderStyle:project.document.renderStyle ?? .original,focusPoint:center,focusDistance:distance,onVisibleGeometry:{ geometry=$0 },focusRequest:focusRequest,cutawayWalls:cutaway,probeReady:probeReady)
        }
        let item=selectedItem,pose=selectedPose,bounds=item.map { footprint($0).bounds }
        let center:SIMD3<Float>?=pose.flatMap { value in bounds.map { raw in
            let q=FurniturePlanFootprint(bounds:raw).center(value)
            return [Float(q.x),Float(value.y+(raw.min[1]+raw.max[1])/2*value.scale),Float(q.y)]
        } }
        let distance=Float(max(1.8,(bounds?.size.max() ?? 1)*(pose?.scale ?? 1)*2.3))
        return SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),onReady:{ ready=$0 },furniture:items,
            renderStyle:project.document.renderStyle ?? .original,focusPoint:center,focusDistance:distance,
            onVisibleGeometry:{ geometry=$0 },focusRequest:focusRequest,cutawayWalls:cutaway,probeReady:probeReady)
    }
    private func field(_ key:WritableKeyPath<FurniturePlacement,Double>)->Binding<Double> {
        Binding(get:{ selectedPose?[keyPath:key] ?? 0 },set:{ number in
            guard var pose=selectedPose else { return };if key == \FurniturePlacement.heading { rotate(number) } else { pose[keyPath:key]=number;change(pose) }
        })
    }
    private func change(_ value:FurniturePlacement) { guard !stale,!comparing,value.isValid else { return };let before=draft.placements;draft.set(value);if before != draft.placements { ready=false;error=nil } }
    private func nudge(dx:Double,dz:Double) { guard var pose=selectedPose else { return };pose.x += dx;pose.z += dz;change(pose) }
    private func rotate(_ degrees:Double) { guard let pose=selectedPose,let item=selectedItem,let next=footprint(item).rotated(pose,to:degrees) else { return };change(next) }
    private func alignWall() {
        guard let pose=selectedPose,let item=selectedItem,let wall=walls.first(where:{ $0.id==wallID }),
              let next=FurnitureLayoutAssist.againstWall(pose,footprint:footprint(item),wall:wall,scene:scene.document,gap:gap) else {
            error="无法靠墙：检查离墙距离、模型宽度，并先将模型拖到墙的一侧。曲墙暂不支持。";return
        };change(next);focusRequest=UUID()
    }
    private func chooseNearestWall() {
        guard !groupMode,let pose=selectedPose,let item=selectedItem else { wallID=nil;return }
        let point=footprint(item).center(pose)
        wallID=walls.min { a,b in
            hypot(point.x-(a.startX+a.endX)/2,point.y-(a.startZ+a.endZ)/2)<hypot(point.x-(b.startX+b.endX)/2,point.y-(b.startZ+b.endZ)/2)
        }?.id
    }
    @discardableResult private func save(close:Bool=true)->Bool {
        do {
            guard previewMatches,!comparing,!stale,dragStart==nil else { return false }
            let proposal=try FurnitureLayoutProposal.prepare(scene:scene.document,room:sourceRoom,placements:draft.placements)
            guard project.saveFurnitureLayout(proposal,expectedRevision:revision) else { return false }
            revision=project.document.revision
            if close { dismiss() }
            return true
        } catch { self.error=error.localizedDescription;return false }
    }
    private func configure() {
        #if DEBUG
        if CommandLine.arguments.contains("--group-layout-probe") { groupMode=true }
        if CommandLine.arguments.contains("--quick-layout-edit-probe") {
            for (i,value) in draft.placements.prefix(2).enumerated() {
                var next=value;next.x += 0.25+Double(i)*0.1;next.z -= 0.15;next.heading=HomeRoomPose.normalizedHeading(value.heading+13.7);draft.set(next)
            }
            DebugPreviewTrace.write("Quick layout draft changed=\(draft.changedCount); no commit")
        }
        #endif
        chooseNearestWall()
    }
    private func writeProbe() {
        #if DEBUG
        let args=CommandLine.arguments
        if args.contains("--workflow-confirmation-probe"),args.contains("--furniture-placement-probe"),previewMatches,!decisionProbeTriggered {
            decisionProbeTriggered=true;requestTool(.add)
        }
        guard !wroteProbe,previewMatches,args.contains("--quick-layout-probe"),args.contains("--furniture-placement-probe"),
              let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1) else { return }
        if args.contains("--group-layout-probe"),groupProbePhase==0 {
            groupProbePhase=1
            do {
                let operation=args.firstIndex(of:"--group-layout-operation").flatMap { args.indices.contains($0+1) ? args[$0+1]:nil } ?? "rotate"
                var probeIDs=Array(original.prefix(3).map { $0.record.objectID })
                if let imported=original.first(where:{ $0.record.importOrientation != nil }),!probeIDs.isEmpty,!probeIDs.contains(imported.record.objectID) { probeIDs[probeIDs.count-1]=imported.record.objectID }
                groupIDs=Set(probeIDs);selected=original.first?.record.objectID
                let current=try group()
                let values:[FurniturePlacement]
                switch operation {
                case "align":values=try current.aligned(.minZ,anchor:selected!)
                case "gap":values=try current.arranged(axis:.x,gap:0.12,anchor:selected!)
                case "drag":
                    dragStart=draft.placements.filter { selection.contains($0.objectID) };dragTranslation=CGSize(width:0.35,height:-0.2);values=try dragging();dragStart=nil;dragTranslation = .zero
                default:values=try current.rotated(degrees:37.2)
                }
                changeBatch(values);groupProbePhase=2;focusRequest=UUID();fit()
                DebugPreviewTrace.write("Group layout probe operation=\(operation) selected=\(groupIDs.count) changed=\(draft.changedCount); no save")
            } catch { groupProbePhase=2;self.error=error.localizedDescription;DebugPreviewTrace.write("Group probe failed: \(error.localizedDescription)") }
            return
        }
        guard !args.contains("--group-layout-probe") || groupProbePhase==2 else { return }
        wroteProbe=true
        let directory=URL(fileURLWithPath:args[i+1]),renderer=ImageRenderer(content:plan.frame(width:680,height:300).background(Color.white).environment(\.colorScheme,.light))
        renderer.scale=2
        let image=renderer.uiImage?.pngData();try? image?.write(to:directory.appendingPathComponent("plan.png"))
        if args.contains("--furniture-safety-layout-probe") { writeSafetyProbe(directory:directory) }
        let state:[String:Any]=["roomID":room.id.uuidString,"name":room.name,"models":original.count,"changed":draft.changedCount,
            "groupMode":groupMode,"selection":selection.map(\.uuidString).sorted(),"primary":selected?.uuidString ?? "none",
            "dirty":draft.hasChanges,"stale":stale,"previewMatches":previewMatches,"revision":revision,
            "viewport":[viewport.minX,viewport.minY,viewport.width,viewport.height],"planPNG":image != nil,
            "poses":draft.placements.map { ["objectID":$0.objectID.uuidString,"position":[$0.x,$0.y,$0.z],"heading":$0.heading,"scale":$0.scale] as [String:Any] }]
        if let data=try? JSONSerialization.data(withJSONObject:state,options:[.prettyPrinted,.sortedKeys]) { try? data.write(to:directory.appendingPathComponent("quick-layout-state.json")) }
        DebugPreviewTrace.write("Quick layout ready room=\(room.name) models=\(original.count) changed=\(draft.changedCount) planPNG=\(image != nil)")
        #endif
    }
    #if DEBUG
    private func writeSafetyProbe(directory:URL) {
        let moving=safetyMoving,context=safetyContext
        var state:[String:Any] = ["enabled":safetyEnabled,"selected":moving.count,"obstacles":context.obstacles.count,"boundary":context.boundary?.count ?? 0,"notes":context.notes,"saved":false]
        state["issues"]=FurniturePlacementSafety.inspect(moving:moving,context:context).map { $0.message }
        let before=draft.placements,current=draft,selectionGroup=try? group()
        Task { @MainActor in
            let result=await Task.detached(priority:.userInitiated) { Result { try FurniturePlacementSafety.suggest(moving:moving,context:context) } }.value
            switch result {
            case .success(let offset):
                do {
                    guard let selectionGroup else { throw FurnitureGroupLayout.Failure.selection }
                    let updates=try selectionGroup.translated(dx:offset.x,dz:offset.y)
                    var check=current;_=check.setBatch(updates)
                    state["offset"]=[offset.x,offset.y];state["poseOnly"]=zip(before,check.placements).allSatisfy { FurnitureQuickLayoutDraft.isPoseOnly($0.1,from:$0.0) }
                    let adopted=check.placements
                    if adopted != before { check.undo() };state["undoRestored"]=check.placements==before
                    if adopted != before { check.redo() };state["redoRestored"]=check.placements==adopted
                } catch { state["suggestionError"]=error.localizedDescription }
            case .failure(let error):state["suggestionError"]=error.localizedDescription
            }
            if let data=try? JSONSerialization.data(withJSONObject:state,options:[.prettyPrinted,.sortedKeys]) { try? data.write(to:directory.appendingPathComponent("safety-layout.json")) }
        }
    }
    #endif
    private func fit() {
        var points=(scene.document.geometry?.surfaces ?? []).flatMap { [SIMD2($0.startX,$0.startZ),SIMD2($0.endX,$0.endZ)] }
        for item in original { if let pose=poses.first(where:{ $0.objectID==item.record.objectID }) { points += footprint(item).corners(pose) } }
        let minX=points.map(\.x).min() ?? -2,maxX=points.map(\.x).max() ?? 2,minZ=points.map(\.y).min() ?? -2,maxZ=points.map(\.y).max() ?? 2
        viewport=CGRect(x:minX-0.5,y:minZ-0.5,width:max(2,maxX-minX+1),height:max(2,maxZ-minZ+1))
    }
    private func zoom(_ factor:Double) { let w=min(200,max(0.2,viewport.width*factor)),h=min(200,max(0.2,viewport.height*factor));viewport=CGRect(x:viewport.midX-w/2,y:viewport.midY-h/2,width:w,height:h) }
    private func dragging()throws->[FurniturePlacement] {
        guard let start=dragStart,let anchor=start.first(where:{ $0.objectID==selected }) else { throw FurnitureGroupLayout.Failure.selection }
        var dx=Double(dragTranslation.width),dz=Double(dragTranslation.height)
        if snap { dx=FurnitureLayoutAssist.snapped(anchor.x+dx,step:step)-anchor.x;dz=FurnitureLayoutAssist.snapped(anchor.z+dz,step:step)-anchor.z }
        return try group(placements:start).translated(dx:dx,dz:dz)
    }
    private var plan:some View {
        GeometryReader { proxy in
            let scale=min(proxy.size.width/viewport.width,proxy.size.height/viewport.height)
            let origin=CGPoint(x:(proxy.size.width-viewport.width*scale)/2-viewport.minX*scale,y:(proxy.size.height-viewport.height*scale)/2-viewport.minY*scale)
            Canvas { context,_ in draw(&context,origin:origin,scale:scale) }
                .background(Color.secondary.opacity(0.08)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:3).onChanged { event in
                    guard !comparing,!stale else { return }
                    guard scale>0,previewMatches || dragStart != nil else { return }
                    if dragStart==nil {
                        let point=SIMD2(Double((event.startLocation.x-origin.x)/scale),Double((event.startLocation.y-origin.y)/scale))
                        guard let id=hit(point,tolerance:10/scale) else { return }
                        if groupMode,!groupIDs.contains(id) { error="请先点选或勾选家具，再从已选件内拖动整组。";return }
                        if !groupMode || selected==nil { selected=id }
                        dragStart=draft.placements.filter { selection.contains($0.objectID) };dragTranslation = .zero
                    }
                    dragTranslation=CGSize(width:event.translation.width/scale,height:event.translation.height/scale)
                }.onEnded { _ in
                    if dragStart != nil {
                        do { changeBatch(try dragging()) } catch { self.error=error.localizedDescription }
                    };dragStart=nil;dragTranslation = .zero
                })
                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                    guard dragStart==nil,scale>0 else { return };let point=SIMD2(Double((event.location.x-origin.x)/scale),Double((event.location.y-origin.y)/scale))
                    choose(hit(point,tolerance:10/scale))
                })
        }
    }
    private func hit(_ point:SIMD2<Double>,tolerance:Double)->UUID? {
        let candidates=original.compactMap { item -> (UUID,Double,Double)? in
            guard let pose=(comparing ? draft.original:poses).first(where:{ $0.objectID==item.record.objectID }) else { return nil }
            let shape=footprint(item),distance=shape.distance(to:point,pose:pose),area=shape.bounds.size[0]*shape.bounds.size[2]*pose.scale*pose.scale
            return distance<=tolerance ? (item.record.objectID,distance,area):nil
        }
        return candidates.sorted { a,b in a.1==b.1 ? a.2<b.2:a.1<b.1 }.first?.0
    }
    private func draw(_ context:inout GraphicsContext,origin:CGPoint,scale:Double) {
        func point(_ p:SIMD2<Double>)->CGPoint { CGPoint(x:origin.x+p.x*scale,y:origin.y+p.y*scale) }
        for surface in scene.document.geometry?.surfaces ?? [] {
            var path=Path();path.move(to:point([surface.startX,surface.startZ]));path.addLine(to:point([surface.endX,surface.endZ]))
            context.stroke(path,with:.color(surface.id==wallID ? .blue:surface.kind == .wall ? .secondary:.green),lineWidth:surface.kind == .wall ? 3:1)
        }
        if groupMode,selection.count>1,let group=try? group(placements:comparing ? draft.original:poses) {
            let b=group.bounds,p=point([b.minX,b.minZ]),q=point([b.maxX,b.maxZ])
            context.stroke(Path(CGRect(x:p.x,y:p.y,width:q.x-p.x,height:q.y-p.y)),with:.color(.cyan),style:StrokeStyle(lineWidth:1.5,dash:[5,4]))
        }
        for (index,item) in original.enumerated() {
            guard let pose=(comparing ? draft.original:poses).first(where:{ $0.objectID==item.record.objectID }) else { continue }
            let shape=footprint(item),color:Color=item.record.objectID==selected ? .orange:selection.contains(item.record.objectID) ? .cyan:.gray
            var path=Path();for (i,corner) in shape.corners(pose).enumerated() { if i==0 { path.move(to:point(corner)) } else { path.addLine(to:point(corner)) } };path.closeSubpath()
            context.fill(path,with:.color(color.opacity(0.2)));context.stroke(path,with:.color(color),lineWidth:item.record.objectID==selected ? 2.5:1)
            context.draw(Text("\(index+1)").font(.caption.bold()).foregroundColor(.primary),at:point(shape.center(pose)))
        }
    }
}

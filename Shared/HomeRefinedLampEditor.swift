import SwiftUI
import HomeKit

struct HomeRefinedLampEditor:View {
    let files:HomeRefinedModelFiles
    let initial:HomeRefinedModelFiles.Loaded
    let sourceSceneID:UUID?
    let onSave:()->Void
    @EnvironmentObject private var home:HomeStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera=ViewerCameraControls()
    @State private var lamps:[HomeRefinedLamp]=[]
    @State private var selected:UUID?
    @State private var control:ControlID?
    @State private var kind=HomeRefinedLamp.Kind.ceiling
    @State private var stripLevel=HomeRefinedLamp.StripLevel.ceiling
    @State private var confirmCircuit:DeviceControl?
    @State private var loading=true
    @State private var framed=false
    @State private var saving=false
    @State private var dirty=false
    @State private var discard=false
    @State private var error:String?
    @State private var initialized=false
    private var candidates:[DeviceControl] {
        home.controls.filter{FurnitureLampPolicy.homeKit.isCandidate($0) && [HMServiceTypeLightbulb,HMServiceTypeSwitch].contains($0.serviceType)}
    }
    private var selectedLamp:HomeRefinedLamp? { lamps.first{$0.id==selected} }
    private var guide:HomeRefinedLampGuide? {
        guard let lamp=selectedLamp,let room=initial.layout.rooms.first(where:{$0.id==lamp.roomID}),let floor=HomeDesignGeometry.floorElevation(room) else { return nil }
        return .init(lampID:lamp.id,floorY:floor)
    }
    private var instruction:String {
        guard control != nil else { return "先选灯具，再点模型上希望放置的位置。" }
        if kind == .strip { return selectedLamp?.stripPath == nil ? "点灯带起点，再点终点；可继续点拐角。":"继续点终点或拐角，蓝圈表示地面对应位置。" }
        return "点哪里，灯具就放在哪里；蓝圈表示地面对应位置。"
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:14) {
                header
                if kind == .strip { stripOptions }
                stage
                Text(instruction).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2).frame(height:44)
                lampList.opacity(lamps.isEmpty ? 0:1).accessibilityHidden(lamps.isEmpty)
                Text("放置和预览不会开关实体灯。保存后，在首页点击灯具控制。")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(20).background(HomeShellStyle.canvas).navigationTitle("放置灯具").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { if dirty { discard=true } else { dismiss() } }.disabled(saving) }
                    ToolbarItem(placement:.confirmationAction) { Button("保存") { Task { await save() } }.disabled(!dirty || saving || loading || !lamps.allSatisfy(\.complete)) }
                }
                .onAppear { if !initialized { lamps=initial.state.lamps.filter{$0.contextID==home.bindingContextID};initialized=true } }
                .onChange(of:kind) { _,_ in if control != nil { error="点一下模型，应用所选样式。" } }
                .onChange(of:stripLevel) { _,_ in if control != nil { error="重新点起点和终点，应用灯带位置。" } }
                .interactiveDismissDisabled(dirty || saving)
                .confirmationDialog("放弃灯位调整？",isPresented:$discard,titleVisibility:.visible) { Button("放弃调整",role:.destructive) { dismiss() } }
                .confirmationDialog("确认这个开关控制灯具？",isPresented:Binding(get:{confirmCircuit != nil},set:{if !$0 { confirmCircuit=nil }}),titleVisibility:.visible) {
                    Button("确认是照明开关") { if let item=confirmCircuit { choose(item) };confirmCircuit=nil }
                    Button("取消",role:.cancel) { confirmCircuit=nil }
                }
        }
    }
    private var header:some View {
        HStack {
            deviceMenu
            Spacer()
            Picker("灯具样式",selection:$kind) { ForEach(HomeRefinedLamp.Kind.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu)
        }.disabled(saving)
    }
    private var selectedName:String {
        guard let control,let item=home.controls.first(where:{$0.id==control}) else { return "选择灯具" }
        return displayName(item.name)
    }
    private var deviceMenu:some View {
        Menu {
            if !home.authorized { Text("请先允许家庭访问") }
            ForEach(Array(Set(candidates.map{$0.homeName+" · "+$0.room})).sorted(),id:\.self) { group in
                Section(group) {
                    ForEach(candidates.filter{$0.homeName+" · "+$0.room==group}) { item in
                        Button(displayName(item.name)) { if item.serviceType==HMServiceTypeSwitch { confirmCircuit=item } else { choose(item) } }
                    }
                }
            }
            if candidates.isEmpty { Text("暂未找到可读写的灯具") }
        } label:{ Label(selectedName,systemImage:"lightbulb") }.lineLimit(1)
    }
    private var stripOptions:some View {
        HStack {
            Picker("灯带位置",selection:$stripLevel) { ForEach(HomeRefinedLamp.StripLevel.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu)
            Spacer()
            Button("撤销一点") { undoStripPoint() }.disabled(selectedLamp?.stripPath==nil || saving)
            Button("重画") { if let selected { lamps.removeAll{$0.id==selected};dirty=true;error=nil } }.disabled(selectedLamp==nil || saving)
        }.font(.callout)
    }
    private var stage:some View {
        ZStack {
            RoomViewer(modelURL:initial.url,points:[],controls:home.controls,busy:home.busy,onTap:{_ in},onError:{ error=$0 },catalog:initial.state.candidate.catalog,cameraControls:camera,onLoading:{ busy,message in
                loading=busy;if let message { error=message };if !busy,message==nil,!framed { framed=true;camera.send(.frame(nil,.top)) }
            },renderStyle:.original,cutawayWalls:true,initialCameraPose:camera.retainedPose,lampPolicy:.homeKit,lampAuthorized:home.authorized,lampErrors:home.controlErrors,
               backgroundOverride:UIColor(HomeShellStyle.stage),miniatureStudio:true,wallObjectNames:initial.state.candidate.wallNames,refinedLamps:lamps,editingRefinedLamps:true,onPlaceRefinedLamp:place,refinedLampGuide:guide)
            if loading { ProgressView("正在打开小屋…") }
        }.frame(minHeight:250,maxHeight:.infinity).background(HomeShellStyle.stage).clipShape(RoundedRectangle(cornerRadius:24))
            .overlay(alignment:.top) {
                if let error { Text(error).font(.caption).padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)).padding(8).allowsHitTesting(false) }
            }
    }
    private var lampList:some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(lamps) { lamp in
                    Button { selected=lamp.id;control=lamp.control;kind=lamp.kind;stripLevel=lamp.stripLevel ?? .ceiling } label:{
                        Label(lamp.name,systemImage:"lightbulb").lineLimit(1).padding(10).background(selected==lamp.id ? HomeShellStyle.accent.opacity(0.14):Color.white,in:Capsule())
                    }.contextMenu { Button("移除这个灯位",role:.destructive) { lamps.removeAll{$0.id==lamp.id};if selected==lamp.id { selected=nil;control=nil };dirty=true } }
                }
            }
        }.frame(height:48)
    }
    private func displayName(_ name:String)->String {
        let parts=name.components(separatedBy:" · ")
        return parts.count>=3 ? parts.dropFirst().dropLast().joined(separator:" · "):name
    }
    private func choose(_ item:DeviceControl) { control=item.id;selected=UUID();error=nil }
    private func place(_ origin:SIMD3<Float>,_ direction:SIMD3<Float>) {
        guard !saving,let control,let item=candidates.first(where:{$0.id==control}) else { error="请先选择一盏灯。";return }
        let ray=FurnitureLampRay(origin:SIMD3<Double>(origin),direction:SIMD3<Double>(direction))
        guard let (room,position)=HomeRefinedLamp.place(ray:ray,kind:kind,layout:initial.layout,stripLevel:stripLevel) else { error="请点房间范围内的位置，必要时转到俯视再放置。";return }
        let id=selected ?? UUID()
        var path:[[Double]]?
        if kind == .strip {
            if let old=selectedLamp,old.kind == .strip,old.roomID==room,old.stripLevel==stripLevel,let previous=old.stripPath { path=previous+[position] }
            else { path=[position] }
        }
        let lamp=HomeRefinedLamp(id:id,roomID:room,contextID:home.bindingContextID,control:control,name:displayName(item.name),kind:kind,position:path?.first ?? position,circuitConfirmed:item.serviceType==HMServiceTypeSwitch,stripPath:path,stripLevel:kind == .strip ? stripLevel:nil)
        if lamp.complete,!HomeRefinedLamp.valid([lamp],layout:initial.layout) { error="灯带需要留在房间内，相邻点至少相隔 8 厘米。";return }
        lamps.removeAll{$0.id==id};lamps.append(lamp);selected=id;dirty=true;error=nil
    }
    private func undoStripPoint() {
        guard let old=selectedLamp,var path=old.stripPath else { return }
        path.removeLast();lamps.removeAll{$0.id==old.id}
        if let start=path.first { lamps.append(.init(id:old.id,roomID:old.roomID,contextID:old.contextID,control:old.control,name:old.name,kind:.strip,position:start,circuitConfirmed:old.circuitConfirmed,stripPath:path,stripLevel:old.stripLevel)) }
        dirty=true;error=nil
    }
    private func save()async {
        guard !saving else { return };saving=true
        let lamps=lamps,context=home.bindingContextID
        do {
            _=try await Task.detached { try files.save(lamps:lamps,contextID:context,expected:initial,sourceSceneID:sourceSceneID) }.value
            onSave();dismiss()
        } catch { self.error=error.localizedDescription }
        saving=false
    }
}

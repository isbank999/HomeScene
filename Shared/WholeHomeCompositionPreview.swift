import SwiftUI

/// Direct read-only entry; loading a project never creates or saves a layout.
struct WholeHomeOverviewScreen:View {
    @ObservedObject var project:WholeHomeStore
    @State private var snapshot:HomeOverviewSnapshot?
    @State private var error:String?
    @State private var reload=UUID()
    @Environment(\.dismiss) private var dismiss
    private var current:Bool { snapshot?.projectID==project.document.id && snapshot?.revision==project.document.revision }
    var body:some View {
        Group {
            if let snapshot,current {
                WholeHomeCompositionPreview(rooms:snapshot.rooms,layout:snapshot.layout,directory:project.directory,renderStyle:SceneRealityPresentation.style,presentationLighting:.original,context:snapshot.temporaryRoomIDs.isEmpty ? "使用已保存布局；仅查看，不保存位置。":"含临时初排房间；位置尚未保存，请按实物核对。",reloadProject:{ self.snapshot=nil;reload=UUID() },preserveScanAppearance:true)
            } else {
                NavigationStack {
                    VStack(spacing:14) {
                        if project.document.rooms.isEmpty { Text("先收录房间，再查看全屋。") }
                        else if let error { Text(error).foregroundStyle(.orange);Button("重新读取") { self.error=nil;reload=UUID() } }
                        else if snapshot != nil { Text("项目已变化，请重新读取后查看。");Button("重新读取") { snapshot=nil;reload=UUID() } }
                        else { ProgressView("正在校验并读取全屋房间…") }
                    }.padding().navigationTitle("全屋总览").toolbar { Button("关闭") { dismiss() } }
                }
            }
        }.task(id:reload) {
            guard !project.document.rooms.isEmpty else { return }
            let document=project.document,directory=project.directory
            let worker=Task.detached(priority:.userInitiated) { try HomeOverviewSnapshot.load(project:document,directory:directory) }
            do {
                let value=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                guard !Task.isCancelled else { return }
                guard document.id==project.document.id,document.revision==project.document.revision else { throw ScenePackage.Failure.changed }
                snapshot=value;error=nil
            } catch { if !Task.isCancelled { self.error=error is ScenePackage.Failure ? "项目或资源已变化，请返回项目重新打开后再试。":error.localizedDescription } }
        }
    }
}
struct WholeHomeCompositionPreview:View {
    let rooms:[HomeLayoutRoom]
    let layout:WholeHomeLayout
    let directory:URL
    var renderStyle:SceneRenderStyle = .original
    var presentationLighting:ScenePresentationLighting = .original
    var context="本次布局预览；关闭后返回编辑，保存仍在原页面确认。"
    var reloadProject:(()->Void)?=nil
    var preserveScanAppearance=false
    @State private var selection=HomeOverviewSelection()
    @State private var exporting=false
    @StateObject private var camera=ViewerCameraControls()
    @State private var loading=true
    @State private var error:String?
    @State private var reload=UUID()
    @State private var cutaway=true
    @State private var resumePose:ViewerCameraPose?
    @State private var probeStarted=false
    @State private var probeNarrow=false
    @Environment(\.dismiss) private var dismiss
    private var ids:[UUID] { rooms.map { $0.record.id } }
    private var visible:[HomeLayoutRoom] { let visible=Set(selection.visibleIDs(ids));return rooms.filter { visible.contains($0.record.id) } }
    private var sources:[RoomCompositionSource] { visible.compactMap { room in layout.poses.first { $0.roomID == room.record.id }.map { pose in
        let items=FurnitureRenderItem.items(room:room.record,document:room.document,directory:directory)
        return RoomCompositionSource(room:room,pose:pose,furniture:preserveScanAppearance ? SceneRealityPresentation.furniture(items,preserveSolidScan:room.document.captureRepresentation == .solidMesh):items,renderStyle:renderStyle,preserveScanAppearance:preserveScanAppearance)
    } } }
    private var selectedRoom:HomeLayoutRoom? { rooms.first { $0.record.id==selection.selected } }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                    if !exporting {
                        RoomViewer(modelURL:nil,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ error=$0 },cameraControls:camera,reloadID:reload,onLoading:loaded,composition:sources,cutawayWalls:cutaway,presentationLighting:presentationLighting,initialCameraPose:resumePose)
                            .frame(width:probeNarrow ? 340:nil,height:probeNarrow ? 560:360).clipped()
                    }
                    if loading { ProgressView("正在加载可见房间…") }
                    if let error { Text(error).foregroundStyle(.orange);Button("重新加载模型") { loading=true;self.error=nil;reload=UUID() } }
                    cameraButtons.disabled(loading)
                    Picker("选择房间并聚焦",selection:$selection.selected) {
                        Text("全屋").tag(UUID?.none)
                        ForEach(rooms,id:\.record.id) { Text($0.record.name).tag(Optional($0.record.id)) }
                    }
                    HStack {
                        Toggle("只看选中房间",isOn:$selection.isolated).disabled(selection.selected==nil)
                        Button("返回全屋") { selection.showAll() }.buttonStyle(.bordered)
                    }
                    if let selectedRoom {
                        Text("\(selectedRoom.record.name) · 墙段 \(selectedRoom.document.geometry?.walls.count ?? 0) · 门洞／通道 \(selectedRoom.openings.count)").font(.caption)
                        if layout.poses.first(where:{ $0.roomID==selectedRoom.record.id })?.sourceScanDigest != selectedRoom.document.assets?.scan {
                            Text("此房间结构已更新，布局位置待核对；可返回房间对齐调整。").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
                    DisclosureGroup("平面定位 · 点房间名选择") {
                        HomeOverviewPlan(rooms:rooms,layout:layout,selected:selection.selected) { selection.select($0,among:ids) }.frame(height:240)
                        Text("蓝色为选中房间，橙色为门洞／通道。这里只选择房间，不移动布局。").font(.caption).foregroundStyle(.secondary)
                    }
                    Button(selection.isolated ? "导出当前单间展示图":"导出全屋展示图") {
                        resumePose=camera.currentPose?();exporting=true
                    }.buttonStyle(.bordered).disabled(loading || error != nil || sources.isEmpty)
                    Text("拖动旋转、双指缩放；选择房间只聚焦，开启“只看选中房间”可移开其他房间的遮挡。实测尺寸可稍后补充，预览不控制设备。").font(.caption).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("全屋总览 / 组合预览").toolbar { if let reloadProject { Button("重新读取",action:reloadProject) };Button("关闭") { dismiss() } }
        }
        .sheet(isPresented:$exporting) { SceneShowcaseScreen(sources:sources,style:renderStyle,lighting:presentationLighting) }
        .onChange(of:selection) { old,new in
            if old.visibleIDs(ids) != new.visibleIDs(ids) { loading=true;error=nil }
            else if !loading { camera.send(.frame(new.selected,nil)) }
        }
        #if DEBUG
        .background { DebugHomeOverviewCapture(camera:camera,loading:loading,error:error,selected:selection.selected,visible:visible.map { $0.record.id }) }
        #endif
    }
    private var cameraButtons:some View {
        ViewThatFits(in:.horizontal) {
            HStack { directions;orbit }
            VStack(alignment:.leading) { HStack { directions };HStack { orbit } }
        }.buttonStyle(.bordered)
    }
    @ViewBuilder private var directions:some View {
        ForEach(ViewerFrameDirection.allCases,id:\.self) { direction in Button(direction.title) { camera.send(.frame(selection.selected,direction)) } }
        Button("适应画面") { camera.send(.frame(selection.selected,nil)) }
    }
    @ViewBuilder private var orbit:some View {
        Button("左转") { camera.send(.rotate(-0.3,0)) };Button("右转") { camera.send(.rotate(0.3,0)) }
        Button("放大") { camera.send(.zoom(0.8)) };Button("缩小") { camera.send(.zoom(1.25)) }
    }
    private func loaded(_ busy:Bool,_ message:String?) {
        loading=busy;error=message
        guard !busy,message==nil else { return }
        if let resumePose { camera.send(.pose(resumePose));self.resumePose=nil }
        else { camera.send(.frame(selection.selected,nil)) }
        #if DEBUG
        guard CommandLine.arguments.contains("--home-overview-probe"),!probeStarted else { return }
        probeStarted=true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:350_000_000)
            let args=CommandLine.arguments
            if args.contains("--overview-select-probe"),let id=rooms.last?.record.id { selection.select(id,among:ids) }
            if args.contains("--overview-isolate-probe") { selection.isolated=true }
            if args.contains("--overview-top-probe") { camera.send(.frame(selection.selected,.top)) }
            if args.contains("--overview-resize-probe") { probeNarrow=true }
            if args.contains("--overview-orbit-probe") {
                // Wait for the selection's SwiftUI change handler before testing later camera actions.
                try? await Task.sleep(nanoseconds:350_000_000);guard !Task.isCancelled else { return }
                camera.send(.rotate(0.2,0.1));camera.send(.zoom(0.9))
                if args.contains("--overview-manual-resize-probe") { probeNarrow=true }
            }
            if args.contains("--overview-export-probe") {
                try? await Task.sleep(nanoseconds:800_000_000);guard !Task.isCancelled else { return }
                resumePose=camera.currentPose?();exporting=true
            }
        }
        #endif
    }
}
private struct HomeOverviewPlan:View {
    let rooms:[HomeLayoutRoom]
    let layout:WholeHomeLayout
    let selected:UUID?
    let select:(UUID)->Void
    private struct Segment { let id=UUID();let a:CGPoint;let b:CGPoint;let opening:Bool }
    private struct Room:Identifiable { let id:UUID;let name:String;let segments:[Segment];let center:CGPoint }
    private var plan:[Room] {
        rooms.compactMap { room in
            guard let pose=layout.poses.first(where:{ $0.roomID==room.record.id }) else { return nil }
            let lines=room.surfaces.map { surface ->Segment in
                let a=pose.world(x:surface.startX,z:surface.startZ),b=pose.world(x:surface.endX,z:surface.endZ)
                return Segment(a:CGPoint(x:a.0,y:a.1),b:CGPoint(x:b.0,y:b.1),opening:surface.kind == .door || surface.kind == .opening)
            }
            let xs=lines.flatMap { [$0.a.x,$0.b.x] },zs=lines.flatMap { [$0.a.y,$0.b.y] }
            return Room(id:room.record.id,name:room.record.name,segments:lines,center:CGPoint(x:((xs.min() ?? 0)+(xs.max() ?? 0))/2,y:((zs.min() ?? 0)+(zs.max() ?? 0))/2))
        }
    }
    var body:some View {
        GeometryReader { proxy in
            let values=plan,points=values.flatMap { $0.segments.flatMap { [$0.a,$0.b] } }
            let minX=points.map(\.x).min() ?? -2,maxX=points.map(\.x).max() ?? 2,minZ=points.map(\.y).min() ?? -2,maxZ=points.map(\.y).max() ?? 2
            let scale=max(0.01,min((proxy.size.width-70)/max(1,maxX-minX),(proxy.size.height-60)/max(1,maxZ-minZ)))
            let point:(CGPoint)->CGPoint={ CGPoint(x:proxy.size.width/2+($0.x-(minX+maxX)/2)*scale,y:proxy.size.height/2+($0.y-(minZ+maxZ)/2)*scale) }
            ZStack {
                Color(white:0.96)
                ForEach(values) { room in
                    ForEach(room.segments,id:\.id) { line in
                        Path { $0.move(to:point(line.a));$0.addLine(to:point(line.b)) }.stroke(line.opening ? Color.orange:room.id==selected ? Color.blue:Color.gray,lineWidth:line.opening ? 5:3).allowsHitTesting(false)
                    }
                    Button(room.name) { select(room.id) }.font(.caption).padding(5).background(.regularMaterial,in:RoundedRectangle(cornerRadius:6)).position(point(room.center))
                }
            }.clipShape(RoundedRectangle(cornerRadius:8))
        }
    }
}

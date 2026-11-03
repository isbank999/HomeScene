#if DEBUG
import SwiftUI
enum DebugPreviewTrace {
    static func write(_ message:String) {
        let args=CommandLine.arguments
        guard args.contains("--furniture-placement-probe"),let index=args.firstIndex(of:"--probe-directory"),args.indices.contains(index+1) else { return }
        let url=URL(fileURLWithPath:args[index+1]).appendingPathComponent("progress.log")
        let data=Data(("\(Date().timeIntervalSince1970) "+message+"\n").utf8)
        if let handle=try? FileHandle(forWritingTo:url) { defer { try? handle.close() };_=try? handle.seekToEnd();try? handle.write(contentsOf:data) }
        else { try? data.write(to:url) }
    }
}
/// Uses a developer-supplied isolated project; never selects the live project implicitly.
struct DebugFurniturePlacementProbe:View {
    @StateObject private var project:WholeHomeStore
    @State private var cuteHomeGeneration=0
    init() {
        let args=CommandLine.arguments
        let path=args.firstIndex(of:"--furniture-probe-project").flatMap { index in args.indices.contains(index+1) ? args[index+1] : nil }
        let directory=path.map { URL(fileURLWithPath:$0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("Missing-Furniture-Probe-"+UUID().uuidString)
        _project=StateObject(wrappedValue:WholeHomeStore(directory:directory))
        DebugPreviewTrace.write("Probe project: "+directory.path)
    }
    var body:some View {
        if CommandLine.arguments.contains("--native-room-rebuild-probe") {
            DebugNativeRoomProbe()
        } else if CommandLine.arguments.contains("--scan-photo-replay-probe") || CommandLine.arguments.contains("--scan-photo-detail-probe") || CommandLine.arguments.contains("--scan-recovery-probe") || CommandLine.arguments.contains("--scan-depth-surfaces-probe") || CommandLine.arguments.contains("--scan-depth-filter-probe") {
            DebugScanPhotoReplayProbe()
        } else if CommandLine.arguments.contains("--scan-guidance-probe") {
            DebugScanGuidanceProbe().frame(minWidth:900,minHeight:800)
        } else if CommandLine.arguments.contains("--object-photo-probe"),let room=project.document.rooms.first {
            DebugSceneObjectPhotos(scene:SceneStore(directory:project.roomDirectory(room),createDirectory:false)).frame(minWidth:900,minHeight:800)
        } else if CommandLine.arguments.contains("--object-evidence-probe"),let room=project.document.rooms.first {
            SceneObjectsView(scene:SceneStore(directory:project.roomDirectory(room),createDirectory:false),project:project).frame(minWidth:900,minHeight:800)
        } else if CommandLine.arguments.contains("--cute-home-probe"),let room=project.document.rooms.first {
            CuteHomeScreen(project:project,scene:SceneStore(directory:project.roomDirectory(room),createDirectory:false)).frame(minWidth:900,minHeight:800)
                .id(cuteHomeGeneration)
                .onReceive(NotificationCenter.default.publisher(for:.init("HomeScene.CuteHomeProbeFinished"))) { _ in
                    if CommandLine.arguments.contains("--cute-home-cache-reopen"),cuteHomeGeneration==0 { cuteHomeGeneration=1 }
                }
        } else if CommandLine.arguments.contains("--home-overview-probe") {
            WholeHomeOverviewScreen(project:project).frame(minWidth:1000,minHeight:1000)
        } else if CommandLine.arguments.contains("--manual-edit-probe") {
            DebugManualStructureProbe(project:project)
        } else if CommandLine.arguments.contains("--floor-plan-trace-probe") {
            DebugManualRoomProbe(directory:project.directory.appendingPathComponent("trace-current"))
        } else if CommandLine.arguments.contains("--room-workflow-probe") {
            DebugRoomWorkflowProbe(project:project)
        } else if CommandLine.arguments.contains("--modeling-workspace-probe") {
            DebugModelingWorkspaceProbe(project:project)
        } else if CommandLine.arguments.contains("--control-center-probe") {
            DebugHomeControlCenterProbe()
        } else if CommandLine.arguments.contains("--lamp-preset-probe"),!project.document.rooms.isEmpty {
            DebugLampPresetProbe(project:project)
        } else if CommandLine.arguments.contains("--lamp-control-probe"),!project.document.rooms.isEmpty {
            DebugLampControlProbe(project:project)
        } else if CommandLine.arguments.contains("--manual-plan-probe") {
            if CommandLine.arguments.contains("--manual-plan-existing-scene"),let room=project.document.rooms.last {
                DebugManualRoomProbe(directory:project.roomDirectory(room),previewOnly:true,furniture:project.furnitureItems(for:SceneStore(directory:project.roomDirectory(room)).document))
            } else { DebugManualRoomProbe(directory:project.directory.appendingPathComponent("manual-current")) }
        } else if CommandLine.arguments.contains("--quick-layout-probe") {
            FurnitureQuickLayoutScreen(project:project,initialRoomID:CommandLine.arguments.contains("--quick-layout-last-room") ? project.document.rooms.last?.id:CommandLine.arguments.contains("--quick-layout-second-room") ? project.document.rooms.dropFirst().first?.id:project.document.rooms.first?.id)
        } else if CommandLine.arguments.contains("--free-import-probe"),let room=project.document.rooms.first {
            FurnitureAdditionScreen(project:project,roomID:room.id,startWithImport:true)
        } else if CommandLine.arguments.contains("--showcase-probe"),let room=project.document.rooms.first {
            if CommandLine.arguments.contains("--showcase-whole-home"),let rooms=try? HomeLayoutRoom.load(project:project.document,directory:project.directory) {
                SceneShowcaseScreen(sources:rooms.compactMap { value in project.document.layout?.poses.first(where:{ $0.roomID==value.record.id }).map { RoomCompositionSource(room:value,pose:$0,furniture:project.furnitureItems(for:value.document),renderStyle:project.document.renderStyle ?? .original) } },style:project.document.renderStyle ?? .original,lighting:project.document.presentationLighting ?? .original)
            } else { SceneShowcaseScreen(scene:SceneStore(directory:project.roomDirectory(room)),project:project) }
        } else if CommandLine.arguments.contains("--color-proposal-probe"),let room=project.document.rooms.first {
            FurnitureColorProposalScreen(project:project,roomID:room.id)
        } else if CommandLine.arguments.contains("--furniture-addition-probe"),let room=project.document.rooms.first {
            FurnitureAdditionScreen(project:project,roomID:room.id)
        } else if CommandLine.arguments.contains("--quick-modeling-probe"),let room=project.document.rooms.first {
            FurnitureQuickModelingScreen(project:project,roomID:room.id,document:SceneStore(directory:project.roomDirectory(room)).document)
        } else if let room=project.document.rooms.first(where: { !($0.furniturePlacements ?? []).isEmpty }),
           let id=room.furniturePlacements?.first?.modelID,let record=room.furnitureModels?.first(where: { $0.id == id }) {
            if CommandLine.arguments.contains("--toon-style-probe") {
                HomeRenderStyleScreen(project:project,scene:SceneStore(directory:project.roomDirectory(room)))
            } else if CommandLine.arguments.contains("--reference-color-probe") {
                ReferenceColorPicker(sources:ReferenceColorSource.sources(scene:SceneStore(directory:project.roomDirectory(room)),project:project,roomID:room.id,objectID:record.objectID)) { _ in }
            } else {
                FurniturePlacementScreen(project:project,roomID:room.id,record:record,readOnlyProbe:true)
            }
        } else { Text("隔离项目中没有可预览的家具摆放") }
    }
}
private struct DebugManualRoomProbe:View {
    @StateObject private var scene:SceneStore
    let previewOnly:Bool
    let furniture:[FurnitureRenderItem]
    init(directory:URL,previewOnly:Bool=false,furniture:[FurnitureRenderItem]=[]) { _scene=StateObject(wrappedValue:SceneStore(directory:directory));self.previewOnly=previewOnly;self.furniture=furniture }
    var body:some View {
        if previewOnly {
            SceneModelPreview(scene:scene,points:[],appearance:scene.document.appearance,furniture:furniture,renderStyle:CommandLine.arguments.contains("--manual-plan-toon") ? .toonOutlined:.original,cutawayWalls:CommandLine.arguments.contains("--manual-plan-cutaway"))
                .task {
                    guard let plan=scene.document.origin?.plan,let i=CommandLine.arguments.firstIndex(of:"--probe-directory"),CommandLine.arguments.indices.contains(i+1) else { return }
                    let directory=URL(fileURLWithPath:CommandLine.arguments[i+1]),renderer=ImageRenderer(content:ManualPlanCanvas(plan:plan,selected:plan.vertices.first?.id).frame(width:720,height:340).environment(\.colorScheme,.light));renderer.scale=2
                    try? renderer.uiImage?.pngData()?.write(to:directory.appendingPathComponent("plan.png"));try? JSONEncoder().encode(plan).write(to:directory.appendingPathComponent("manual-plan.json"))
                }
        } else { NewRoomView(scene:scene,assisted:CommandLine.arguments.contains("--floor-plan-trace-probe")) }
    }
}
#endif

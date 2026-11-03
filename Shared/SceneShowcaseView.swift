import SwiftUI
import UniformTypeIdentifiers
import UIKit

private struct ShowcasePNGFile:FileDocument {
    static var readableContentTypes:[UTType] { [.png] }
    let data:Data
    init(_ data:Data) { self.data=data }
    init(configuration:ReadConfiguration)throws {
        guard let bytes=configuration.file.regularFileContents else { throw SceneShowcaseFailure.capture }
        try SceneShowcaseImage.validate(bytes);data=bytes
    }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper { try SceneShowcaseImage.validate(data);return FileWrapper(regularFileWithContents:data) }
}

/// A dedicated one-view export stage renders at the requested pixel size, preserving the camera.
struct SceneShowcaseScreen:View {
    private struct Stage:Identifiable { let id=UUID();let size:SceneShowcaseSize;let pose:ViewerCameraPose }
    private let rooms:[SceneShowcaseRoom]
    private let composition:[RoomCompositionSource]?
    @State private var style:SceneRenderStyle
    @State private var lighting:ScenePresentationLighting
    @State private var size:SceneShowcaseSize = .landscape
    @State private var cutaway=true
    @State private var loading=true
    @State private var error:String?
    @State private var stage:Stage?
    @State private var resumePose:ViewerCameraPose?
    @State private var captureTask:Task<Void,Never>?
    @State private var png:Data?
    @State private var saving=false
    @State private var probeStarted=false
    @StateObject private var camera=ViewerCameraControls()
    @StateObject private var exportCamera=ViewerCameraControls()
    @Environment(\.dismiss) private var dismiss
    init(scene:SceneStore,project:WholeHomeStore,style:SceneRenderStyle?=nil,lighting:ScenePresentationLighting?=nil) {
        let selectedStyle=style ?? SceneRealityPresentation.style
        let preserving=selectedStyle == SceneRealityPresentation.style
        let items=project.furnitureItems(for:scene.document)
        rooms=scene.modelURL.map { [.init(document:scene.document,modelURL:$0,furniture:preserving ? SceneRealityPresentation.furniture(items,preserveSolidScan:scene.document.captureRepresentation == .solidMesh):items,displayAppearance:preserving ? scene.document.appearance:project.displayAppearance(for:scene.document))] } ?? []
        composition=nil;_style=State(initialValue:selectedStyle)
        _lighting=State(initialValue:lighting ?? .original)
    }
    init(sources:[RoomCompositionSource],style:SceneRenderStyle,lighting:ScenePresentationLighting) {
        rooms=sources.map { source in
            .init(document:source.room.document,modelURL:source.room.modelURL,furniture:source.furniture,displayAppearance:source.displayAppearance)
        }
        composition=sources;_style=State(initialValue:style);_lighting=State(initialValue:lighting)
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    configuration.disabled(stage != nil)
                    canvas
                    if stage != nil {
                        HStack { ProgressView("正在生成原尺寸展示图…");Button("取消生成") { cancelCapture() } }
                    } else {
                        cameraButtons.disabled(loading || rooms.isEmpty)
                        Button("生成展示图（\(size.pixels.width) × \(size.pixels.height)）") { beginCapture() }
                            .buttonStyle(.borderedProminent).disabled(loading || rooms.isEmpty)
                    }
                    if loading,stage==nil { ProgressView("正在加载模型…") }
                    if let error { Text(error).foregroundStyle(.red) }
                    if let png,let image=UIImage(data:png) {
                        Text("已生成图片 · 以生成时的视角为准").font(.headline)
                        Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:260)
                        Button("存储 PNG 展示图") { saving=true }.buttonStyle(.borderedProminent)
                    }
                    Text("导出只生成本机图片，不保存展示设置或改动房间。图片不含设备标记与操作按钮；日夜为艺术展示，不代表实际采光或实体灯状态。编辑颜色、材质和家具时继续使用中性展示，便于判断。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("横图支持1600×1200及2048×1536，另有1600×1600方图。生成时用同一视角重新渲染；选定比例后再构图，避免导出时改变画幅。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle(composition==nil ? "房间展示图":"全屋展示图")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { cancelCapture();dismiss() } } }
        }.interactiveDismissDisabled(stage != nil)
        .fileExporter(isPresented:$saving,document:ShowcasePNGFile(png ?? Data()),contentType:.png,defaultFilename:"HomeScene-\(lighting.rawValue)-\(size.pixels.width)x\(size.pixels.height)") { result in
            if case .failure(let failure)=result { error="图片未存储："+failure.localizedDescription }
        }
        .onChange(of:style) { _,_ in png=nil;error=nil;loading=true }
        .onChange(of:lighting) { _,_ in png=nil;error=nil;loading=true }
        .onChange(of:size) { _,_ in png=nil }
        .onChange(of:cutaway) { _,_ in png=nil }
        .onDisappear { captureTask?.cancel() }
        .onAppear {
            #if DEBUG
            let args=CommandLine.arguments
            if args.contains("--showcase-wall-shell") { cutaway=false }
            if let i=args.firstIndex(of:"--showcase-lighting"),args.indices.contains(i+1),let value=ScenePresentationLighting(rawValue:args[i+1]) { lighting=value }
            if let i=args.firstIndex(of:"--showcase-size"),args.indices.contains(i+1),let value=SceneShowcaseSize(rawValue:args[i+1]) { size=value }
            #endif
        }
    }
    private var configuration:some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("展示光线",selection:$lighting) { ForEach(ScenePresentationLighting.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            Picker("材质风格",selection:$style) { ForEach(SceneRenderStyle.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu)
            Picker("图片尺寸",selection:$size) { ForEach(SceneShowcaseSize.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu)
            Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
        }
    }
    private var canvas:some View {
        GeometryReader { proxy in
            if let stage {
                viewer(controls:exportCamera,pose:stage.pose,highResolution:true) { busy,message in
                    if let message { error=message;cancelCapture() }
                    else if !busy { capture(stage) }
                }
                .frame(width:CGFloat(stage.size.pixels.width),height:CGFloat(stage.size.pixels.height))
                .scaleEffect(proxy.size.width/CGFloat(stage.size.pixels.width),anchor:.topLeading)
                .frame(width:proxy.size.width,height:proxy.size.height,alignment:.topLeading)
                .allowsHitTesting(false).id(stage.id)
            } else {
                viewer(controls:camera,pose:resumePose,highResolution:false) { busy,message in
                    loading=busy;error=message
                    #if DEBUG
                    if !busy,message==nil { startProbe() }
                    #endif
                }.frame(width:proxy.size.width,height:proxy.size.height)
            }
        }.aspectRatio(CGFloat(size.pixels.width)/CGFloat(size.pixels.height),contentMode:.fit).clipped()
    }
    private func viewer(controls:ViewerCameraControls,pose:ViewerCameraPose?,highResolution:Bool,onLoading:@escaping(Bool,String?)->Void)->RoomViewer {
        let sources=composition?.map { RoomCompositionSource(room:$0.room,pose:$0.pose,furniture:$0.furniture,renderStyle:style,preserveScanAppearance:$0.preserveScanAppearance) }
        return RoomViewer(modelURL:composition==nil ? rooms.first?.modelURL:nil,points:[],controls:[],busy:[],onTap:{ _ in },onError:{error=$0},catalog:composition==nil ? rooms.first?.document.catalog:nil,
            appearance:composition==nil ? rooms.first?.displayAppearance ?? rooms.first?.document.appearance:nil,cameraControls:controls,onLoading:onLoading,composition:sources,
            furniture:composition==nil ? rooms.first?.furniture ?? []:[],renderStyle:style,cutawayWalls:cutaway,
            presentationLighting:lighting,initialCameraPose:pose,exportPixelScale:highResolution,captureRepresentation:composition==nil ? rooms.first?.document.captureRepresentation:nil)
    }
    private var cameraButtons:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Button("左前立体") { angle(0.65,0.7) };Button("右前立体") { angle(-0.65,0.7) };Button("俯视布局") { angle(0,1.48) }
            }
            HStack {
                Button("左转") { camera.send(.rotate(-0.3,0)) };Button("右转") { camera.send(.rotate(0.3,0)) }
                Button("放大") { camera.send(.zoom(0.8)) };Button("缩小") { camera.send(.zoom(1.25)) };Button("复位") { camera.send(.reset) }
            }
        }.buttonStyle(.bordered)
    }
    private func angle(_ yaw:Double,_ pitch:Double) { if let current=camera.currentPose?() { camera.send(.pose(current.angled(yaw:yaw,pitch:pitch))) } }
    private func beginCapture() {
        guard stage==nil,!loading,let pose=camera.currentPose?(),pose.isValid,!rooms.isEmpty else { error=SceneShowcaseFailure.notReady.localizedDescription;return }
        png=nil;error=nil;resumePose=pose;stage=Stage(size:size,pose:pose)
    }
    private func cancelCapture() { captureTask?.cancel();captureTask=nil;stage=nil;loading=true }
    private func capture(_ request:Stage) {
        guard stage?.id==request.id,captureTask==nil else { return }
        let snapshots=rooms
        captureTask=Task { @MainActor in
            do {
                try await Task.detached(priority:.userInitiated) { for room in snapshots { try room.validate() } }.value
                try await Task.sleep(nanoseconds:600_000_000)
                guard !Task.isCancelled,stage?.id==request.id,let snapshot=exportCamera.capturePNG else { throw SceneShowcaseFailure.notReady }
                #if DEBUG
                if CommandLine.arguments.contains("--showcase-probe") { await exportCamera.snapshotHandler?("export-stage") }
                #endif
                let data=try await snapshot()
                try await Task.detached(priority:.userInitiated) {
                    try SceneShowcaseImage.validate(data,size:request.size);for room in snapshots { try room.validate() }
                }.value
                guard !Task.isCancelled,stage?.id==request.id else { return }
                png=data;stage=nil;captureTask=nil;loading=true
                #if DEBUG
                if CommandLine.arguments.contains("--showcase-probe"),let i=CommandLine.arguments.firstIndex(of:"--probe-directory"),CommandLine.arguments.indices.contains(i+1) {
                    let root=URL(fileURLWithPath:CommandLine.arguments[i+1]);try data.write(to:root.appendingPathComponent("showcase.png"))
                    let report:[String:Any]=["lighting":lighting.rawValue,"style":style.rawValue,"width":request.size.pixels.width,"height":request.size.pixels.height,"rooms":rooms.count,"bytes":data.count,"center":request.pose.center,"distance":request.pose.distance,"yaw":request.pose.yaw,"pitch":request.pose.pitch]
                    try JSONSerialization.data(withJSONObject:report,options:.sortedKeys).write(to:root.appendingPathComponent("showcase.json"))
                }
                #endif
            } catch {
                guard !Task.isCancelled,stage?.id==request.id else { return }
                self.error="展示图未生成："+error.localizedDescription;stage=nil;captureTask=nil;loading=true
                #if DEBUG
                DebugPreviewTrace.write("Showcase error: "+error.localizedDescription)
                #endif
            }
        }
    }
    #if DEBUG
    private func startProbe() {
        guard CommandLine.arguments.contains("--showcase-probe"),!probeStarted else { return };probeStarted=true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:700_000_000)
            if let index=CommandLine.arguments.firstIndex(of:"--showcase-focus"),CommandLine.arguments.indices.contains(index+4),
               let x=Double(CommandLine.arguments[index+1]),let y=Double(CommandLine.arguments[index+2]),let z=Double(CommandLine.arguments[index+3]),let d=Double(CommandLine.arguments[index+4]) {
                let args=CommandLine.arguments
                let angle=args.firstIndex(of:"--showcase-angle")
                let yaw=angle.flatMap { args.indices.contains($0+1) ? Double(args[$0+1]):nil } ?? 0.65
                let pitch=angle.flatMap { args.indices.contains($0+2) ? Double(args[$0+2]):nil } ?? 0.7
                camera.send(.pose(.init(center:[x,y,z],distance:d,yaw:yaw,pitch:pitch)))
            }
            await camera.snapshotHandler?("preview")
            if !Task.isCancelled { beginCapture() }
        }
    }
    #endif
}

import SwiftUI

struct SceneModelPreview: View {
    @ObservedObject var scene: SceneStore
    let points: [BindingPoint]
    let appearance: SceneAppearanceLayer?
    var onReady: ((Bool) -> Void)? = nil
    var doorsAsOpenings=true
    var furniture:[FurnitureRenderItem]=[]
    var renderStyle:SceneRenderStyle = .original
    var focusPoint:SIMD3<Float>?=nil
    var focusDistance:Float=2
    var onCleanupReports:(([UUID:FurnitureCleanupReport])->Void)?=nil
    var cropModelID:UUID?=nil
    var cropOptions:Binding<FurnitureMeshCleanup>?=nil
    var onVisibleGeometry:(([UUID:FurnitureVisibleGeometry])->Void)?=nil
    var focusRequest:UUID?=nil
    var brushModelID:UUID?=nil
    var brush:Binding<FurnitureLocalDeformation>?=nil
    var cutawayWalls=false
    var presentationLighting:ScenePresentationLighting = .original
    var probeReady=true
    @State private var didProbe = false
    @State private var loading = true
    @State private var loadError: String?
    @State private var reloadID = UUID()
    @State private var cropDragging=false
    @State private var framedReload:UUID?
    @StateObject private var cameraControls = ViewerCameraControls()
    var body: some View {
        VStack(spacing:4) {
            ZStack {
                RoomViewer(modelURL:scene.modelURL,points:points,controls:[],busy:[],onTap:{ _ in },onError:{ message in scene.error = message },catalog:scene.document.catalog,appearance:appearance,cameraControls:cameraControls,reloadID:reloadID,onLoading:{ busy, error in
                    loading = busy; loadError = error; onReady?(!busy && error == nil)
                    if !busy,error==nil,focusPoint==nil,cropModelID==nil,brushModelID==nil,framedReload != reloadID {
                        framedReload=reloadID;cameraControls.send(.frame(nil,nil))
                    }
                },doorsAsOpenings:doorsAsOpenings,furniture:furniture,renderStyle:renderStyle,cropRequest:cropRequest,brushRequest:brushRequest,cutawayWalls:cutawayWalls,presentationLighting:presentationLighting,captureRepresentation:scene.document.captureRepresentation).frame(height:cropModelID == nil && brushModelID == nil ? 240 : 320)
                if cropRequest != nil,!loading,loadError == nil,let projection=cameraControls.cropProjection,let cropOptions {
                    FurnitureCropOverlay(projection:projection,options:cropOptions,drag:{ face,options,start,current in
                        cameraControls.cropDragHandler?(face,options,start,current)
                    },editing:{ cropDragging=$0;cameraControls.cropEditingHandler?($0) })
                }
                if brushRequest != nil,!loading,loadError == nil,let projection=cameraControls.brushProjection,let brush {
                    FurnitureBrushOverlay(projection:projection,brush:brush,drag:{ value,start,current in cameraControls.brushDragHandler?(value,start,current) },editing:{ cropDragging=$0;cameraControls.cropEditingHandler?($0) })
                }
                if loading { ProgressView("正在加载模型…").padding().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius:8)) }
                if let loadError {
                    VStack {
                        Text(loadError).font(.caption)
                        Button("重试加载") { loading = true; self.loadError = nil; reloadID = UUID() }
                    }.padding().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius:8))
                }
            }.coordinateSpace(name:"furniture-crop-preview").clipped()
            HStack {
                cameraButton("向左旋转", "arrow.left", .rotate(-0.3,0))
                cameraButton("向右旋转", "arrow.right", .rotate(0.3,0))
                cameraButton("提高视角", "arrow.up", .rotate(0,0.15))
                cameraButton("降低视角", "arrow.down", .rotate(0,-0.15))
                cameraButton("放大", "plus.magnifyingglass", .zoom(0.8))
                cameraButton("缩小", "minus.magnifyingglass", .zoom(1.25))
                cameraButton("适应模型", "arrow.up.left.and.arrow.down.right", .frame(nil,nil))
                cameraButton("复位视角", "arrow.counterclockwise", .reset)
                if let focusPoint { cameraButton("查看这件家具","scope",.focus(focusPoint,focusDistance)) }
            }.disabled(loading || loadError != nil || cropDragging)
            if cameraControls.handledCount > 0 {
                Text("视角按钮已响应 \(cameraControls.handledCount) 次").font(.caption).foregroundStyle(.secondary)
            }
            if renderStyle.usesToonShader,!loading,let warning=SceneToonMaterials.diagnosticMessage {
                Text(warning).font(.caption).foregroundStyle(.orange)
            }
            Text("拖动旋转、双指缩放；也可使用上方按钮调整视角。")
                .font(.caption).foregroundStyle(.secondary)
            if brushModelID != nil {
                Text("紫色圈表示本次推拉范围。拖中心点沿当前视平面移动；深度用中心滑块调整。圈会透过模型显示，不是表面命中或遮挡判断。点添加／更新后才改变模型。").font(.caption).foregroundStyle(.secondary)
                if !loading,loadError==nil,cameraControls.brushProjection==nil { Text("范围中心不在视野内，请查看这件家具或缩小视角。").font(.caption).foregroundStyle(.orange) }
            }
            if cropModelID != nil {
                Text("黄框内为保留范围。拖动彩色面手柄调整；拖空白处旋转。灰暗手柄需先转动视角。范围只改框，点“预览清理”才处理模型。")
                    .font(.caption).foregroundStyle(.secondary)
                if !loading,loadError == nil,cameraControls.cropProjection?.handles.isEmpty != false {
                    Text("范围框不在当前视野内，可点“查看这件家具”或缩小视角；也可直接填写百分比。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .onChange(of:brushModelID) { _,id in if id != nil,!loading,let focusPoint { cameraControls.send(.focus(focusPoint,focusDistance)) } }
        .onChange(of:cropModelID) { _,id in if id != nil,!loading,let focusPoint { cameraControls.send(.focus(focusPoint,focusDistance)) } }
        .onChange(of:loading) { _,busy in if !busy,(cropModelID != nil || brushModelID != nil),let focusPoint { cameraControls.send(.focus(focusPoint,focusDistance)) } }
        .onChange(of:focusRequest) { _,request in if request != nil,!loading,loadError == nil,let focusPoint { cameraControls.send(.focus(focusPoint,focusDistance)) } }
        .task(id:loading || !probeReady) {
            #if DEBUG
            guard probeReady,!loading, loadError == nil, !didProbe, CommandLine.arguments.contains("--preview-probe") else { return }
            guard !CommandLine.arguments.contains("--furniture-placement-probe") || CommandLine.arguments.contains("--manual-plan-probe") || CommandLine.arguments.contains("--quick-layout-probe") || CommandLine.arguments.contains("--toon-style-probe") || CommandLine.arguments.contains("--quick-modeling-probe") || CommandLine.arguments.contains("--furniture-addition-probe") || CommandLine.arguments.contains("--color-proposal-probe") || focusPoint != nil else { return }
            didProbe = true
            DebugPreviewTrace.write("Snapshot driver \(scene.modelURL?.path ?? "none") focus=\(focusPoint != nil)")
            if CommandLine.arguments.contains("--furniture-placement-probe"),let focusPoint { cameraControls.send(.focus(focusPoint,focusDistance)) }
            if CommandLine.arguments.contains("--toon-style-probe"),let index=CommandLine.arguments.firstIndex(of:"--toon-probe-focus"),CommandLine.arguments.indices.contains(index+4),
               let x=Float(CommandLine.arguments[index+1]),let y=Float(CommandLine.arguments[index+2]),let z=Float(CommandLine.arguments[index+3]),let distance=Float(CommandLine.arguments[index+4]),distance>0,x.isFinite,y.isFinite,z.isFinite,distance.isFinite {
                cameraControls.send(.focus([x,y,z],distance))
            }
            try? await Task.sleep(nanoseconds:1_000_000_000)
            guard !Task.isCancelled else { return }
            if CommandLine.arguments.contains("--boundary-repair-probe"),let geometry=cameraControls.visibleGeometry.values.first {
                cameraControls.send(.focus(SIMD3<Float>(geometry.worldCenter),0.5))
                cameraControls.send(.rotate(0,1))
                try? await Task.sleep(nanoseconds:200_000_000)
            }
            await cameraControls.snapshotHandler?("before-orbit")
            let start = Date()
            cameraControls.send(.rotate(0.8,0.1))
            print("HomeScene probe camera handler returned after \(Date().timeIntervalSince(start))s")
            try? await Task.sleep(nanoseconds:500_000_000)
            guard !Task.isCancelled else { return }
            await cameraControls.snapshotHandler?("after-orbit")
            if CommandLine.arguments.contains("--crop-range-probe"),let cropOptions,let next=cameraControls.cropProbeHandler?() {
                cropOptions.wrappedValue=next
                try? await Task.sleep(nanoseconds:300_000_000)
                await cameraControls.snapshotHandler?("after-range-drag")
            }
            if CommandLine.arguments.contains("--precision-tools-probe"),let brush,let next=cameraControls.brushProbeHandler?() {
                brush.wrappedValue=next
                try? await Task.sleep(nanoseconds:250_000_000)
                await cameraControls.snapshotHandler?("after-brush-drag")
            }
            print("HomeScene preview probe complete; no scene data saved")
            #endif
        }
        .onChange(of:cameraControls.cleanupReports) { _,reports in onCleanupReports?(reports) }
        .onChange(of:cameraControls.visibleGeometry) { _,geometry in onVisibleGeometry?(geometry) }
    }
    private var brushRequest:FurnitureBrushRequest? {
        guard let brushModelID,let brush,brush.wrappedValue.isValid else { return nil }
        return .init(modelID:brushModelID,brush:brush.wrappedValue)
    }
    private var cropRequest:FurnitureCropRequest? {
        guard let cropModelID,let cropOptions,cropOptions.wrappedValue.isValid else { return nil }
        return .init(modelID:cropModelID,options:cropOptions.wrappedValue)
    }
    private func cameraButton(_ title: String, _ symbol: String, _ action: ViewerCameraControls.Action) -> some View {
        Button { cameraControls.send(action) } label: { Image(systemName:symbol).frame(minWidth:28,minHeight:28) }
            .buttonStyle(.bordered).accessibilityLabel(title).help(title)
    }
}

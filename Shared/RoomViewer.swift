import SwiftUI
import RealityKit
import UIKit
import HomeKit

@MainActor final class ViewerCameraControls: ObservableObject {
    enum Action { case rotate(Float, Float), zoom(Float), reset, focus(SIMD3<Float>,Float), pose(ViewerCameraPose), frame(UUID?,ViewerFrameDirection?) }
    #if DEBUG
    var snapshotHandler: ((String) async -> Void)?
    var cropProbeHandler:(()->FurnitureMeshCleanup?)?
    var brushProbeHandler:(()->FurnitureLocalDeformation?)?
    var lampProbeHandler:(()->[String:Any])?
    #endif
    var capturePNG:(() async throws->Data)?
    var retainedPose:ViewerCameraPose?
    var currentPose:(()->ViewerCameraPose?)?
    var actionHandler: ((Action) -> Void)?
    @Published private(set) var handledCount = 0
    @Published var cleanupReports:[UUID:FurnitureCleanupReport]=[:]
    @Published var visibleGeometry:[UUID:FurnitureVisibleGeometry]=[:]
    @Published var brushProjection:FurnitureBrushProjection?
    var brushDragHandler:((FurnitureLocalDeformation,CGPoint,CGPoint)->FurnitureLocalDeformation?)?
    @Published var cropProjection:FurnitureCropProjection?
    var cropDragHandler:((FurnitureCropFace,FurnitureMeshCleanup,CGPoint,CGPoint)->FurnitureMeshCleanup?)?
    var cropEditingHandler:((Bool)->Void)?
    func send(_ action: Action) {
        guard let actionHandler else { return }
        actionHandler(action); handledCount += 1
    }
}

// Catalyst mouse drags are delivered as pointer touches, independent of scroll gestures.
final class OrbitARView: ARView {
    var mouseOrbit: ((CGPoint) -> Void)?
    var onLayout:(()->Void)?
    override func layoutSubviews() { super.layoutSubviews();onLayout?() }
    private var previousMousePoint: CGPoint?
    private var mouseStartPoint: CGPoint?
    private(set) var mouseWasDragged = false
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches,with:event)
        #if targetEnvironment(macCatalyst)
        previousMousePoint = touches.first(where: { $0.type == .indirectPointer })?.location(in:self)
        mouseStartPoint = previousMousePoint; mouseWasDragged = false
        #endif
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches,with:event)
        #if targetEnvironment(macCatalyst)
        if let previous = previousMousePoint, let current = touches.first?.location(in:self) {
            if let start = mouseStartPoint, hypot(current.x-start.x,current.y-start.y) > 4 { mouseWasDragged = true }
            if mouseWasDragged { mouseOrbit?(CGPoint(x:current.x-previous.x,y:current.y-previous.y)) }
            previousMousePoint = current
        }
        #endif
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        previousMousePoint = nil; super.touchesEnded(touches,with:event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        previousMousePoint = nil; super.touchesCancelled(touches,with:event)
    }
}

struct RoomCompositionSource:Equatable {
    let room:HomeLayoutRoom
    let pose:HomeRoomPose
    var furniture:[FurnitureRenderItem]=[]
    var renderStyle:SceneRenderStyle = .original
    var preserveScanAppearance=false
    var displayAppearance:SceneAppearanceLayer? { preserveScanAppearance ? room.document.appearance:room.record.displayAppearance(in:room.document) }
    static func ==(lhs:Self,rhs:Self)->Bool { lhs.room.modelURL == rhs.room.modelURL && lhs.pose == rhs.pose && lhs.furniture == rhs.furniture && lhs.renderStyle == rhs.renderStyle && lhs.preserveScanAppearance == rhs.preserveScanAppearance && lhs.displayAppearance?.overrides == rhs.displayAppearance?.overrides }
}
struct RoomViewer: UIViewRepresentable {
    let modelURL: URL?
    let points: [BindingPoint]
    let controls: [DeviceControl]
    let busy: Set<ControlID>
    let onTap: (ControlID) -> Void
    let onError: (String) -> Void
    var catalog: SceneObjectCatalog? = nil
    var appearance: SceneAppearanceLayer? = nil
    var cameraControls: ViewerCameraControls? = nil
    var reloadID: UUID? = nil
    var onLoading: ((Bool, String?) -> Void)? = nil
    var composition:[RoomCompositionSource]? = nil
    var doorsAsOpenings=true
    var furniture:[FurnitureRenderItem]=[]
    var renderStyle:SceneRenderStyle = .original
    var cropRequest:FurnitureCropRequest?=nil
    var brushRequest:FurnitureBrushRequest?=nil
    var cutawayWalls=false
    var presentationLighting:ScenePresentationLighting = .original
    var initialCameraPose:ViewerCameraPose?=nil
    var exportPixelScale:Bool=false
    var lampTargets:[FurnitureLampTarget]=[]
    var lampPolicy:FurnitureLampPolicy?=nil
    var lampAuthorized=false
    var lampErrors:[ControlID:String]=[:]
    var captureRepresentation:SceneCaptureRepresentation?=nil
    var showScanBoundary=false
    var onScanBoundary:((Int?)->Void)?=nil
    /// A screen can match its canvas without recoloring the saved model or lighting.
    var backgroundOverride:UIColor?=nil
    var miniatureStudio=false
    var wallObjectNames:[UUID:String]?=nil
    var refinedLamps:[HomeRefinedLamp]=[]
    var editingRefinedLamps=false
    var onPlaceRefinedLamp:((SIMD3<Float>,SIMD3<Float>)->Void)?=nil
    var refinedLampGuide:HomeRefinedLampGuide?=nil
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ARView {
        let view = OrbitARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        #if DEBUG
        print("HomeScene renderer mounted")
        #endif
        view.environment.background = .color(backgroundOverride ?? presentationLighting.color)
        view.environment.lighting.intensityExponent=miniatureStudio ? HomeMiniatureStudio.ambientExponent:presentationLighting.intensityExponent
        view.renderOptions = [.disableMotionBlur,.disableDepthOfField,.disableCameraGrain,.disableGroundingShadows,.disableHDR]
        if miniatureStudio { view.renderOptions.remove(.disableHDR) }
        #if targetEnvironment(macCatalyst)
        view.contentScaleFactor = 1
        #endif
        if exportPixelScale { view.contentScaleFactor=1 }
        context.coordinator.view = view
        view.onLayout = { [weak coordinator=context.coordinator] in coordinator?.viewportChanged() }
        view.mouseOrbit = { [weak coordinator = context.coordinator] delta in coordinator?.rotate(delta) }

        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        #if !targetEnvironment(macCatalyst)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.orbit(_:)))
        pan.allowedScrollTypesMask = .all
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        #endif
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.zoom(_:)))
        pinch.delegate = context.coordinator
        view.addGestureRecognizer(pinch)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {
        let c = context.coordinator
        let lightingChanged=c.presentationLighting != presentationLighting
        let representationChanged=c.isSolidScan != (captureRepresentation == .solidMesh)
        let solidRefinementChanged=c.isSolidScan && ((c.renderStyle == .original) != (renderStyle == .original))
        c.isSolidScan=captureRepresentation == .solidMesh
        c.miniatureStudio=miniatureStudio
        c.wallObjectNames=wallObjectNames
        c.refinedLamps=refinedLamps;c.editingRefinedLamps=editingRefinedLamps;c.onPlaceRefinedLamp=onPlaceRefinedLamp
        c.refinedLampGuide=refinedLampGuide
        c.presentationLighting=presentationLighting
        view.environment.background = .color(backgroundOverride ?? presentationLighting.color)
        view.environment.lighting.intensityExponent=miniatureStudio ? HomeMiniatureStudio.ambientExponent:presentationLighting.intensityExponent
        if miniatureStudio,let anchor=c.anchor { HomeMiniatureStudio.install(to:anchor) }
        if exportPixelScale { view.contentScaleFactor=1 }
        c.onTap = onTap; c.onError = onError; c.onLoading = onLoading
        c.points = points; c.controls = controls; c.busy = busy
        c.lampTargets=lampTargets;c.lampPolicy=lampPolicy;c.lampAuthorized=lampAuthorized;c.lampErrors=lampErrors
        c.catalog = catalog; c.appearance = appearance; c.doorsAsOpenings=doorsAsOpenings;c.furnitureItems=furniture;c.renderStyle=renderStyle
        c.cropRequest=cropRequest;c.brushRequest=brushRequest;c.cutawayWalls=cutawayWalls
        c.scanBoundaryVisible=showScanBoundary;c.onScanBoundary=onScanBoundary
        if representationChanged || solidRefinementChanged || c.url != modelURL || c.anchor == nil || c.reloadID != reloadID || c.composition != composition || (composition != nil && lightingChanged) {
            c.pendingCameraPose=initialCameraPose ?? (c.url==modelURL && c.anchor != nil ? c.cameraPose:nil)
            c.composition=composition
            c.reloadID = reloadID; c.load(modelURL)
        }
        c.render()
        c.refreshScanBoundary()
        cameraControls?.currentPose = { [weak c] in c?.cameraPose }
        cameraControls?.capturePNG = { [weak c] in
            guard let view=c?.view,c?.isLoading==false else { throw SceneShowcaseFailure.notReady }
            return try await Self.capture(view)
        }
        cameraControls?.actionHandler = { [weak c] action in c?.perform(action) }
        c.cameraControls = cameraControls
        cameraControls?.cropDragHandler = { [weak c] face,options,start,current in c?.cropDrag(face,options:options,start:start,current:current) }
        cameraControls?.brushDragHandler = { [weak c] brush,start,current in c?.brushDrag(brush,start:start,current:current) }
        cameraControls?.cropEditingHandler = { [weak c] in c?.cropDragging=$0 }
        c.refreshCropProjection()
        #if DEBUG
        cameraControls?.cropProbeHandler = { [weak c] in c?.probeCropDrag() }
        cameraControls?.brushProbeHandler = { [weak c] in c?.probeBrushDrag() }
        cameraControls?.lampProbeHandler = { [weak c] in c?.probeLampRays() ?? [:] }
        cameraControls?.snapshotHandler = { [weak c] name in
            guard let view = c?.view,
                  let index = CommandLine.arguments.firstIndex(of:"--probe-directory"),
                  CommandLine.arguments.indices.contains(index+1) else { return }
            let directory = URL(fileURLWithPath:CommandLine.arguments[index+1])
            if let c {
                let displayRenderers=[c.furnitureRenderer]+c.compositionRenderers
                let displayedGeometry=displayRenderers.flatMap { Array($0.visibleGeometry.values) }
                let displayedReports=displayRenderers.flatMap { Array($0.cleanupReports.values) }
                let displayedCount=displayRenderers.reduce(0) { $0+$1.activeCount }
                var toonSurfaces=0,outlineMeshes=0
                @MainActor func inspect(_ node:Entity) {
                    if SceneToonOutlines.isOutline(node) { outlineMeshes += 1 }
                    if let model=node.components[ModelComponent.self] { toonSurfaces += model.materials.filter { SceneToonMaterials.isConverted($0) }.count }
                    for child in node.children { inspect(child) }
                }
                if let room=c.room { inspect(room) }
                var metadata:[String:Any]=["model":c.url?.path ?? "composition","distance":c.distance,"center":[c.center.x,c.center.y,c.center.z],"yaw":c.yaw,"pitch":c.pitch,"furnitureCount":displayedCount,"renderStyle":c.renderStyle.rawValue,"presentationLighting":c.presentationLighting.rawValue,"toonDiagnostic":SceneToonMaterials.diagnosticMessage ?? "ready","toonSurfaces":toonSurfaces,"outlineMeshes":outlineMeshes,"cutawayWalls":c.cutawayWalls,"hiddenWallNodes":c.wallVisibility.hiddenCount+c.compositionVisibility.reduce(0) { $0+$1.0.hiddenCount },"cropCorners":c.cameraControls?.cropProjection?.corners.map { [$0.x,$0.y] } ?? [],"cropHandles":c.cameraControls?.cropProjection?.handles.map { ["face":$0.face.title,"x":$0.point.x,"y":$0.point.y,"draggable":$0.draggable] as [String:Any] } ?? []]
                let stages=[c.miniatureStage]+Array(c.compositionStages.values)
                metadata["solidScan"]=c.isSolidScan
                let refinement=c.room?.components[SolidScanRefinementReport.self]
                metadata["solidRefinedVertices"]=refinement?.movedVertices ?? 0
                metadata["solidRefinedParts"]=refinement?.processedParts ?? 0
                metadata["solidRefinementSkipped"]=refinement?.skippedParts ?? 0
                metadata["hiddenSolidNodes"]=c.solidDisplay.hiddenCount+c.compositionSolids.reduce(0) { $0+$1.0.hiddenCount }
                metadata["cartoonWindows"]=c.windows.windowCount+c.compositionWindows.reduce(0) { $0+$1.0.windowCount }
                metadata["bayWindows"]=c.windows.bayCount+c.compositionWindows.reduce(0) { $0+$1.0.bayCount }
                metadata["miniatureFloors"]=stages.reduce(0) { $0+$1.floorCount }
                metadata["miniatureStudio"]=c.miniatureStudio
                metadata["miniatureShadows"]=stages.reduce(0) { $0+$1.shadowCount }
                metadata["miniatureStages"]=stages.filter(\.isEnabled).count
                metadata["viewport"]=[Double(view.bounds.width),Double(view.bounds.height)]
                if let bounds=c.lastFrameBounds {
                    metadata["frameTarget"]=c.lastFrameRoom?.uuidString ?? "all"
                    metadata["frameProjection"]=bounds.corners.compactMap { corner -> [Double]? in
                        guard let point=view.project(SIMD3<Float>(corner)),point.x.isFinite,point.y.isFinite,view.bounds.width>0,view.bounds.height>0 else { return nil }
                        return [Double(point.x/view.bounds.width),Double(point.y/view.bounds.height)]
                    }
                }

                metadata["lampStates"]=c.lampRenderer.states.map { ["modelID":$0.key.uuidString,"state":$0.value.status.rawValue,"canToggle":$0.value.canToggle] as [String:Any] }
                metadata["lampLights"]=c.lampRenderer.activeLights.count
                metadata["visibleGeometry"]=displayedGeometry.map { geometry in
                    ["modelID":geometry.modelID.uuidString,"dimensions":geometry.dimensions,"min":geometry.localBounds.min,"max":geometry.localBounds.max,
                     "position":[geometry.placement.x,geometry.placement.y,geometry.placement.z],"heading":geometry.placement.heading,"scale":geometry.placement.scale] as [String:Any]
                }
                metadata["deformationReports"]=displayedReports.compactMap { report -> [String:Any]? in
                    guard let d=report.deformation else { return nil }
                    return ["strokes":d.strokes,"affectedVertices":d.affectedVertices,"maximumDisplacement":d.maximumDisplacement,"summary":d.summary]
                }
                if let brush=c.cameraControls?.brushProjection { metadata["brushProjection"]=["center":[brush.center.x,brush.center.y],"rings":brush.rings.count] }
                metadata["partColorCounts"]=displayedGeometry.map { $0.placement.partColors?.count ?? 0 }
                metadata["surfaceColors"]=displayedGeometry.compactMap { $0.placement.surfaceColor?.hex }
                metadata["boundaryReports"]=displayedReports.compactMap { report -> [String:Any]? in
                    guard let boundary=report.boundary else { return nil }
                    return ["summary":boundary.summary,"closedLoops":boundary.closedLoops,"filledLoops":boundary.filledLoops,"addedTriangles":boundary.addedTriangles,"sourceTriangles":report.sourceTriangles,"outputTriangles":report.outputTriangles]
                }
                if let bytes=try? JSONSerialization.data(withJSONObject:metadata,options:[.sortedKeys]) { try? bytes.write(to:directory.appendingPathComponent(name+".json")) }
            }
            let start = Date()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void,Never>) in
                view.snapshot(saveToHDR:false) { image in
                    if let data = image?.pngData() { try? data.write(to:directory.appendingPathComponent(name+".png")) }
                    print("HomeScene probe snapshot \(name) completed after \(Date().timeIntervalSince(start))s")
                    continuation.resume()
                }
            }
            if (CommandLine.arguments.contains("--crop-range-probe") || CommandLine.arguments.contains("--net-size-probe") || CommandLine.arguments.contains("--boundary-repair-probe") || CommandLine.arguments.contains("--furniture-batch-probe") || CommandLine.arguments.contains("--precision-tools-probe")),let window=view.window {
                let image=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                try? image.pngData()?.write(to:directory.appendingPathComponent(name+"-window.png"))
            }
        }
        #endif
    }

    @MainActor private static func capture(_ view:ARView)async throws->Data {
        guard view.window != nil,view.bounds.width>0,view.bounds.height>0 else { throw SceneShowcaseFailure.notReady }
        return try await withCheckedThrowingContinuation { continuation in
            var finished=false
            @MainActor func complete(_ result:Result<Data,Error>) {
                guard !finished else { return };finished=true;continuation.resume(with:result)
            }
            view.snapshot(saveToHDR:false) { image in
                Task { @MainActor in
                    if let data=image?.pngData() { complete(.success(data)) }
                    else { complete(.failure(SceneShowcaseFailure.capture)) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds:10_000_000_000)
                complete(.failure(SceneShowcaseFailure.timeout))
            }
        }
    }

    static func dismantleUIView(_ view: ARView, coordinator: Coordinator) {
        #if DEBUG
        print("HomeScene renderer unmounted")
        #endif
        coordinator.attempt = UUID()
        coordinator.clearScanBoundary()
        coordinator.lampRenderer.clear();coordinator.refinedLampRenderer.clear();coordinator.furnitureRenderer.clear();coordinator.compositionRenderers.forEach { $0.clear() }
        coordinator.solidDisplay.clear();coordinator.compositionSolids.forEach { $0.0.clear() };coordinator.compositionSolids=[]
        coordinator.windows.clear();coordinator.compositionWindows.forEach { $0.0.clear() };coordinator.compositionWindows=[]
        coordinator.miniatureStage.clear();coordinator.compositionStages.values.forEach { $0.clear() }
        coordinator.cameraControls?.actionHandler = nil
        coordinator.cameraControls?.retainedPose=coordinator.cameraPose
        coordinator.cameraControls?.currentPose=nil;coordinator.cameraControls?.capturePNG=nil
        coordinator.cameraControls?.cropDragHandler=nil;coordinator.cameraControls?.cropEditingHandler=nil
        coordinator.cameraControls?.cropProjection=nil
        coordinator.cameraControls?.brushProjection=nil;coordinator.cameraControls?.brushDragHandler=nil
        #if DEBUG
        coordinator.cameraControls?.snapshotHandler = nil
        coordinator.cameraControls?.cropProbeHandler=nil;coordinator.cameraControls?.brushProbeHandler=nil
        coordinator.cameraControls?.lampProbeHandler=nil
        #endif
        (view as? OrbitARView)?.mouseOrbit = nil
        (view as? OrbitARView)?.onLayout=nil
        coordinator.onLoading = nil; coordinator.onError = nil; coordinator.onTap = nil;coordinator.onPlaceRefinedLamp=nil
        view.scene.anchors.removeAll()
        // A representable may reuse its coordinator when a covered preview
        // returns. Detached anchors must never count as an already loaded view.
        coordinator.wallVisibility.restore()
        coordinator.room=nil;coordinator.anchor=nil;coordinator.camera=nil
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var view: ARView?
        var room: Entity?
        var composition:[RoomCompositionSource]?
        let materials = SceneMaterialRenderer()
        let doorways=SceneDoorwayRenderer()
        let windows=CartoonWindowsRenderer()
        let solidDisplay=SolidScanDisplayRenderer()
        var isSolidScan=false
        var scanBoundaryVisible=false
        var onScanBoundary:((Int?)->Void)?
        private var boundaryURL:URL?
        private var boundaryTask:Task<Void,Never>?
        private var boundaryOverlay:Entity?
        func clearScanBoundary() {
            boundaryTask?.cancel();boundaryTask=nil;boundaryURL=nil
            boundaryOverlay?.removeFromParent();boundaryOverlay=nil
        }
        func refreshScanBoundary() {
            guard scanBoundaryVisible,isSolidScan,composition==nil,let url,room != nil,let root=anchor else { clearScanBoundary();return }
            guard boundaryURL != url else { return };boundaryURL=url
            let ticket=attempt
            boundaryTask=Task { [weak self] in
                let worker=Task.detached(priority:.utility) { try NativeRoomBoundary.read(url) }
                do {
                    let boundary=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                    guard let self,!Task.isCancelled,self.attempt==ticket,self.scanBoundaryVisible else { return }
                    if let entity=try NativeRoomBoundaryRenderer.make(boundary) { root.addChild(entity);self.boundaryOverlay=entity }
                    self.onScanBoundary?(boundary.totalEdges)
                } catch { if let self,!Task.isCancelled,self.attempt==ticket { self.onScanBoundary?(nil) } }
            }
        }
        var compositionSolids:[(SolidScanDisplayRenderer,Entity)]=[]
        var compositionWindows:[(CartoonWindowsRenderer,SceneDoorwayRenderer,Entity)]=[]
        let furnitureRenderer=FurnitureSceneRenderer()
        let miniatureStage=MiniatureStageRenderer()
        var compositionStages:[UUID:MiniatureStageRenderer]=[:]
        let lampRenderer=FurnitureLampRenderer()
        let refinedLampRenderer=HomeRefinedLampRenderer()
        var refinedLamps:[HomeRefinedLamp]=[]
        var editingRefinedLamps=false
        var onPlaceRefinedLamp:((SIMD3<Float>,SIMD3<Float>)->Void)?
        var refinedLampGuide:HomeRefinedLampGuide?
        var lampTargets:[FurnitureLampTarget]=[]
        var lampPolicy:FurnitureLampPolicy?
        var lampAuthorized=false
        var lampErrors:[ControlID:String]=[:]
        func refreshLampControls() {
            if composition==nil,let room {
                lampRenderer.apply(targets:lampTargets,controls:controls,authorized:lampAuthorized,busy:busy,errors:lampErrors,policy:lampPolicy,furniture:furnitureRenderer,to:room)
                refinedLampRenderer.apply(refinedLamps,controls:controls,authorized:lampAuthorized,busy:busy,errors:lampErrors,policy:lampPolicy,to:room,guide:editingRefinedLamps ? refinedLampGuide:nil)
            } else { lampRenderer.clear();refinedLampRenderer.clear() }
        }
        let wallVisibility=SceneWallVisibilityRenderer()
        var wallObjectNames:[UUID:String]?
        var cutawayWalls=false
        var compositionVisibility:[(SceneWallVisibilityRenderer,Entity,SceneObjectCatalog?)]=[]
        func refreshWallVisibility() {
            guard let camera else { return }
            if composition == nil,let room {
                let p=camera.position(relativeTo:room)
                if isSolidScan { solidDisplay.apply(style:renderStyle,camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls) }
                wallVisibility.apply(catalog:isSolidScan ? nil:catalog,camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls,names:wallObjectNames)
                windows.updateVisibility(camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls)
                doorways.refreshProxyVisibility()
            }
            for (renderer,root) in compositionSolids {
                let p=camera.position(relativeTo:root)
                renderer.apply(style:renderStyle,camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls)
            }
            for (windows,doors,root) in compositionWindows {
                let p=camera.position(relativeTo:root)
                windows.updateVisibility(camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls)
                doors.refreshProxyVisibility()
            }
            for (renderer,root,catalog) in compositionVisibility {
                let p=camera.position(relativeTo:root)
                renderer.apply(catalog:catalog,camera:[Double(p.x),Double(p.y),Double(p.z)],cutaway:cutawayWalls)
            }
            compositionWindows.forEach { $0.1.refreshProxyVisibility() }
        }
        var compositionRenderers:[FurnitureSceneRenderer]=[]
        var compositionEntities:[UUID:Entity]=[:]
        #if DEBUG
        fileprivate var lastFrameBounds:ViewerFrameBounds?
        fileprivate var lastFrameRoom:UUID?
        #endif
        private struct AutoFrame { let roomID:UUID? }
        private var autoFrame:AutoFrame?
        private var lastViewport=CGSize.zero
        func viewportChanged() {
            refreshCropProjection()
            guard let view,view.bounds.size != lastViewport else { return };lastViewport=view.bounds.size
            if let autoFrame,!isLoading { fit(roomID:autoFrame.roomID,direction:nil) }
        }
        func fit(roomID:UUID?,direction:ViewerFrameDirection?) {
            guard !isLoading,let view,let anchor,let camera,view.bounds.width>0,view.bounds.height>0,
                  let target=roomID.flatMap({ compositionEntities[$0] }) ?? (roomID==nil ? room:nil) else { return }
            wallVisibility.restore();compositionVisibility.forEach { $0.0.restore() }
            solidDisplay.restore();compositionSolids.forEach { $0.0.restore() }
            defer { refreshWallVisibility() }
            let box=target.visualBounds(relativeTo:anchor,excludeInactive:true)
            let bounds=ViewerFrameBounds(min:SIMD3<Double>(box.min),max:SIMD3<Double>(box.max))
            do {
                let angles=direction?.angles
                let value=try ViewerFraming.pose(bounds:bounds,width:view.bounds.width,height:view.bounds.height,yaw:angles?.yaw ?? Double(yaw),pitch:angles?.pitch ?? Double(pitch),verticalFOV:Double(camera.camera.fieldOfViewInDegrees))
                center=SIMD3<Float>(value.center.map(Float.init));distance=Float(value.distance);yaw=Float(value.yaw);pitch=Float(value.pitch)
                autoFrame=AutoFrame(roomID:roomID);positionCamera()
                #if DEBUG
                lastFrameBounds=bounds;lastFrameRoom=roomID
                #endif
            } catch { onError?(error.localizedDescription) }
        }
        var furnitureItems:[FurnitureRenderItem]=[]
        var renderStyle:SceneRenderStyle = .original
        var presentationLighting:ScenePresentationLighting = .original
        var miniatureStudio=false
        var pendingCameraPose:ViewerCameraPose?
        var isLoading=true
        var cameraPose:ViewerCameraPose { .init(center:[Double(center.x),Double(center.y),Double(center.z)],distance:Double(distance),yaw:Double(yaw),pitch:Double(pitch)) }
        func applyPendingPose() {
            if let pose=pendingCameraPose,pose.isValid {
                center=SIMD3<Float>(pose.center.map(Float.init));distance=Float(pose.distance);yaw=Float(pose.yaw);pitch=Float(pose.pitch)
            }
            pendingCameraPose=nil;positionCamera()
        }
        private var lastToonWarning:String?
        private func reportToonWarning(_ style:SceneRenderStyle) {
            guard style.usesToonShader,let warning=SceneToonMaterials.diagnosticMessage else { lastToonWarning=nil;return }
            guard lastToonWarning != warning else { return }
            lastToonWarning=warning
            Task { @MainActor [weak self] in self?.onError?(warning) }
        }
        var cropRequest:FurnitureCropRequest?
        var brushRequest:FurnitureBrushRequest?
        var cropDragging=false
        private var cropRevision=0
        var doorsAsOpenings=true
        var lastMissing = 0
        var anchor: AnchorEntity?
        var camera: PerspectiveCamera?
        var center = SIMD3<Float>.zero
        var initialCenter=SIMD3<Float>.zero
        var distance: Float = 6
        var initialDistance: Float = 6
        var yaw: Float = 0.65
        var pitch: Float = 0.6
        var url: URL?
        var attempt = UUID()
        var loadingRevision = 0
        var reloadID: UUID?
        weak var cameraControls: ViewerCameraControls?
        var points: [BindingPoint] = []
        var controls: [DeviceControl] = []
        var busy: Set<ControlID> = []
        var catalog: SceneObjectCatalog?
        var appearance: SceneAppearanceLayer?
        var onLoading: ((Bool, String?) -> Void)?
        var onTap: ((ControlID) -> Void)?
        var onError: ((String) -> Void)?
        var keys: [String: ControlID] = [:]
        var markers: [UUID: ModelEntity] = [:]
        var lights: [UUID: PointLight] = [:]
        func reportLoading(_ loading: Bool, _ message: String? = nil) {
            isLoading=loading || message != nil
            #if DEBUG
            DebugPreviewTrace.write("Loading \(loading) \(url?.path ?? "composition") \(message ?? "")")
            #endif
            let attempt = self.attempt
            loadingRevision += 1; let revision = loadingRevision
            Task { @MainActor [weak self] in
                guard let self, self.attempt == attempt, self.loadingRevision == revision else { return }
                self.onLoading?(loading,message)
                self.cameraControls?.cleanupReports=self.furnitureRenderer.cleanupReports
                self.cameraControls?.visibleGeometry=self.furnitureRenderer.visibleGeometry
                self.refreshLampControls();self.update(self.points,controls:self.controls,busy:self.busy)
                self.refreshCropProjection()
                if let message { self.onError?(message) }
            }
        }
        func load(_ url: URL?) {
            clearScanBoundary()
            wallVisibility.restore();compositionVisibility.forEach { $0.0.restore() };compositionVisibility=[]
            lampRenderer.clear();refinedLampRenderer.clear();furnitureRenderer.clear();compositionRenderers.forEach { $0.clear() };compositionRenderers=[]
            solidDisplay.clear();compositionSolids.forEach { $0.0.clear() };compositionSolids=[]
            windows.clear();compositionWindows.forEach { $0.0.clear() };compositionWindows=[]
            miniatureStage.clear();compositionStages.values.forEach { $0.clear() };compositionStages=[:]
            self.url = url; attempt = UUID();compositionEntities=[:];autoFrame=nil
            room = nil; lastMissing = 0
            view?.scene.anchors.removeAll(); markers.removeAll(); lights.removeAll(); keys.removeAll()
            let root = AnchorEntity(world:.zero); anchor = root
            if miniatureStudio { HomeMiniatureStudio.install(to:root) }
            view?.scene.addAnchor(root)
            let camera = PerspectiveCamera();camera.camera.fieldOfViewInDegrees=60; root.addChild(camera); self.camera = camera
            center = .zero;initialCenter = .zero;initialDistance = 6; distance = 6; yaw = 0.65; pitch = 0.6
            positionCamera()
            if let composition,!composition.isEmpty { loadComposition(composition,root:root);return }
            guard let url else {
                root.addChild(ModelEntity(mesh:.generateBox(size:SIMD3<Float>(6,0.05,6)),materials:[SimpleMaterial(color:.lightGray,isMetallic:false)]))
                reportLoading(false); return
            }
            reportLoading(true)
            let ticket = attempt
            RoomModelCache.shared.load(url,refineSolid:isSolidScan && renderStyle != .original) { [weak self] result in
                guard let self, self.attempt == ticket, let root = self.anchor else { return }
                switch result {
                case .success(let loaded):
                    if self.miniatureStudio { HomeMiniatureStudio.removeAuthoredLights(from:loaded) }
                    // Blender may put its export axis transform on the asset root.
                    // Candidate wall metadata uses the source Y-up world frame.
                    let room:Entity
                    if self.wallObjectNames != nil { room=Entity();room.addChild(loaded) }
                    else { room=loaded }
                    if self.isSolidScan { self.solidDisplay.capture(room) }
                    root.addChild(room); self.room = room; self.materials.capture(room);self.doorways.capture(room);self.furnitureRenderer.capture(room);self.wallVisibility.capture(room);self.windows.capture(room,catalog:self.isSolidScan ? nil:self.catalog)
                    self.miniatureStage.capture(room,catalog:self.isSolidScan ? nil:self.catalog)
                    let bounds = room.visualBounds(relativeTo:root)
                    self.center = bounds.center
                    self.initialCenter=bounds.center
                    self.initialDistance = max(length(bounds.extents),3)*1.4
                    self.distance = self.initialDistance
                    self.applyPendingPose(); self.render()
                    self.refreshScanBoundary()
                case .failure(let error): self.reportLoading(false,"模型加载失败：\(error.localizedDescription)")
                }
            }
        }
        private func loadComposition(_ sources:[RoomCompositionSource],root:AnchorEntity) {
            reportLoading(true)
            let ticket=attempt,combined=Entity();root.addChild(combined)
            var remaining=sources.count,failed=false,finished:Set<UUID>=[],messages:[String]=[]
            for source in sources {
                RoomModelCache.shared.load(source.room.modelURL,refineSolid:source.room.document.captureRepresentation == .solidMesh && source.renderStyle != .original) { [weak self] result in
                    guard let self,self.attempt == ticket,!failed else { return }
                    switch result {
                    case .success(let model):
                        let solid=source.room.document.captureRepresentation == .solidMesh
                        if solid { let display=SolidScanDisplayRenderer();display.capture(model);self.compositionSolids.append((display,model)) }
                        let materials=SceneMaterialRenderer();materials.capture(model)
                        let doorways=SceneDoorwayRenderer();doorways.capture(model)
                        let windows=CartoonWindowsRenderer();windows.capture(model,catalog:solid ? nil:source.room.document.catalog)
                        self.compositionWindows.append((windows,doorways,model))
                        let furniture=FurnitureSceneRenderer();furniture.capture(model);self.compositionRenderers.append(furniture)
                        let stage=MiniatureStageRenderer();stage.capture(model,catalog:solid ? nil:source.room.document.catalog);self.compositionStages[source.room.record.id]=stage
                        let visibility=SceneWallVisibilityRenderer();visibility.capture(model);self.compositionVisibility.append((visibility,model,solid ? nil:source.room.document.catalog))
                        doorways.apply(catalog:solid ? nil:source.room.document.catalog,to:model,asOpenings:self.doorsAsOpenings,windowsAsOpenings:source.renderStyle.usesToonShader)
                        _=materials.apply(catalog:solid ? nil:source.room.document.catalog,layer:solid ? nil:source.displayAppearance,relativeTo:model,style:source.renderStyle,lighting:self.presentationLighting)
                        materials.refreshSurfaceMapping()
                        if let warning=materials.textureDiagnostic { messages.append(warning) }
                        materials.refreshOutlines(style:source.renderStyle)
                        windows.apply(style:source.renderStyle,to:model,lighting:self.presentationLighting)
                        self.reportToonWarning(source.renderStyle)
                        let wrapper=Entity();wrapper.position=SIMD3<Float>(Float(source.pose.x),Float(source.pose.y),Float(source.pose.z))
                        wrapper.orientation=simd_quatf(angle:Float(-source.pose.heading*Double.pi/180),axis:SIMD3<Float>(0,1,0))
                        wrapper.addChild(model);combined.addChild(wrapper);self.compositionEntities[source.room.record.id]=wrapper
                        furniture.apply(source.furniture,catalog:source.room.document.catalog,to:model,style:source.renderStyle,lighting:self.presentationLighting) { [weak self] busy,message in
                            guard let self,self.attempt == ticket,!failed,!busy,!finished.contains(source.room.record.id) else { return }
                            stage.apply(style:source.renderStyle,to:model,displayParent:root,visibleGeometry:furniture.visibleGeometry,lighting:self.presentationLighting)
                            finished.insert(source.room.record.id);remaining -= 1;if let message { messages.append(message) }
                            if remaining == 0 {
                                self.room=combined
                                let bounds=combined.visualBounds(relativeTo:root)
                                self.center=bounds.center;self.initialCenter=bounds.center;self.initialDistance=max(length(bounds.extents),3)*1.4;self.distance=self.initialDistance
                                self.applyPendingPose();self.reportLoading(false,messages.first)
                            }
                        }
                    case .failure(let error):
                        failed=true;combined.removeFromParent();self.room=nil
                        self.compositionStages.values.forEach { $0.clear() };self.compositionStages=[:]
                        self.reportLoading(false,"全屋模型加载失败："+error.localizedDescription)
                    }
                }
            }
        }
        func render() {
            update(points,controls:controls,busy:busy)
            if let room,composition == nil {
                let missing = materials.apply(catalog:isSolidScan ? nil:catalog,layer:isSolidScan ? nil:appearance,relativeTo:room,style:renderStyle,lighting:presentationLighting)
                if missing > 0 && lastMissing != missing {
                    let message = "有 \(missing) 个外观对象无法唯一对应模型，已保留原始外观"
                    Task { @MainActor [weak self] in self?.onError?(message) }
                }
                doorways.apply(catalog:isSolidScan ? nil:catalog,to:room,asOpenings:doorsAsOpenings,windowsAsOpenings:renderStyle.usesToonShader)
                materials.refreshSurfaceMapping()
                if let warning=materials.textureDiagnostic { Task { @MainActor [weak self] in self?.onError?(warning) } }
                materials.refreshOutlines(style:renderStyle)
                windows.apply(style:renderStyle,to:room,lighting:presentationLighting)
                reportToonWarning(renderStyle)
                furnitureRenderer.apply(furnitureItems,catalog:catalog,to:room,style:renderStyle,lighting:presentationLighting) { [weak self] busy,message in
                    guard let self,self.room === room else { return }
                    if !busy,let anchor=self.anchor {
                        self.miniatureStage.apply(style:self.renderStyle,to:room,displayParent:anchor,visibleGeometry:self.furnitureRenderer.visibleGeometry,lighting:self.presentationLighting,force:self.miniatureStudio)
                    }
                    self.reportLoading(busy,message)
                }
                lastMissing = missing
            }
            refreshLampControls();update(points,controls:controls,busy:busy)
            refreshWallVisibility()
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        func update(_ points: [BindingPoint], controls: [DeviceControl], busy: Set<ControlID>) {
            guard let anchor else { return }
            let ids = Set(points.map(\.id))
            for id in Array(markers.keys) where !ids.contains(id) {
                markers.removeValue(forKey: id)?.removeFromParent()
                lights.removeValue(forKey: id)?.removeFromParent()
            }
            keys.removeAll()
            for p in points {
                let device = controls.first { $0.id == p.control }
                let known = device?.reachable == true && device?.value != nil
                let isOn = known && device?.value?.boolValue == true
                let marker: ModelEntity
                if let existing = markers[p.id] { marker = existing }
                else {
                    marker = ModelEntity(mesh: .generateSphere(radius: 0.16), materials: [])
                    marker.generateCollisionShapes(recursive: false)
                    marker.name = p.id.uuidString
                    anchor.addChild(marker); markers[p.id] = marker
                    let light = PointLight(); anchor.addChild(light); lights[p.id] = light
                }
                marker.position = [p.x, p.y, p.z]
                let color: UIColor = !known ? .gray : (isOn ? .systemYellow : .systemBlue)
                marker.model?.materials = [UnlitMaterial(color: color)]
                if device?.reachable == true && device?.readable == true && device?.writable == true && !busy.contains(where:{ $0.sameService(as:p.control) }) {
                    keys[marker.name] = p.control
                }
                let light = lights[p.id]
                light?.position = marker.position
                // Only power-state lamp bindings emit light. Socket/AC do not illuminate.
                let isLamp = device?.type == HMCharacteristicTypePowerState && device?.serviceType == HMServiceTypeLightbulb
                light?.light.intensity = isOn && isLamp && !lampRenderer.activeLights.contains(p.control) ? 700 : 0
                light?.light.attenuationRadius = 5
            }
        }
        func perform(_ action: ViewerCameraControls.Action) {
            guard !cropDragging else { return }
            if case .frame = action {} else { autoFrame=nil }
            switch action {
            case .frame(let roomID,let direction): fit(roomID:roomID,direction:direction);return
            case .pose(let value):
                guard value.isValid else { return };center=SIMD3<Float>(value.center.map(Float.init));distance=Float(value.distance);yaw=Float(value.yaw);pitch=Float(value.pitch)
            case .rotate(let x,let y): yaw += x; pitch = min(max(pitch+y,0.05),1.5)
            case .zoom(let factor): distance = min(max(distance*factor,0.5),100)
            case .reset: center=initialCenter;yaw = 0.65; pitch = 0.6; distance = initialDistance
            case .focus(let target,let radius):
                guard target.x.isFinite,target.y.isFinite,target.z.isFinite,radius.isFinite else { return }
                center=target;distance=min(max(radius,0.5),100);pitch=max(pitch,0.8)
            }
            positionCamera()
        }
        func rotate(_ delta: CGPoint) {
            guard !cropDragging else { return };autoFrame=nil
            yaw -= Float(delta.x)*0.008
            pitch = min(max(pitch+Float(delta.y)*0.008,0.05),1.5)
            positionCamera()
        }
        func positionCamera() {
            guard let anchor, let camera else { return }
            let offset = SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * distance
            camera.look(at: center, from: center + offset, relativeTo: anchor)
            refreshWallVisibility()
            refreshCropProjection()
        }
        func refreshCropProjection() {
            cropRevision += 1;let revision=cropRevision
            Task { @MainActor [weak self] in
                guard let self,self.cropRevision == revision else { return }
                var projection:FurnitureCropProjection?
                if let view=self.view,view.bounds.width>0,view.bounds.height>0,
                   let request=self.cropRequest,request.options.isValid,let frame=self.furnitureRenderer.cropFrames[request.modelID] {
                    @MainActor func project(_ p:SIMD3<Double>)->CGPoint? {
                        guard let point=view.project(SIMD3<Float>(p)),point.x.isFinite,point.y.isFinite,abs(point.x)<100000,abs(point.y)<100000 else { return nil }
                        return point
                    }
                    let corners=frame.corners(request.options).compactMap { project($0) }
                    if corners.count == 8 {
                        let handles=FurnitureCropFace.allCases.compactMap { face ->FurnitureCropProjection.Handle? in
                            let (a,b)=frame.axisLine(face,options:request.options)
                            guard let point=project(a+(b-a)*face.fraction(in:request.options)),view.bounds.insetBy(dx:22,dy:22).contains(point) else { return nil }
                            let distance:CGFloat
                            if let start=project(a),let end=project(b) { distance=hypot(end.x-start.x,end.y-start.y) } else { distance=0 }
                            return .init(face:face,point:point,anchor:point,draggable:distance>=24)
                        }
                        projection=FurnitureCropProjection(corners:corners,handles:handles).spaced(in:view.bounds)
                    }
                }
                if self.cameraControls?.cropProjection != projection { self.cameraControls?.cropProjection=projection }
                var brushProjection:FurnitureBrushProjection?
                if let view=self.view,let request=self.brushRequest,request.brush.isValid,
                   let frame=self.furnitureRenderer.cropFrames[request.modelID],
                   let center=view.project(SIMD3<Float>(FurnitureBrushGeometry.center(request.brush,frame:frame))),view.bounds.insetBy(dx:22,dy:22).contains(center) {
                    let rings=FurnitureBrushGeometry.rings(request.brush,frame:frame).compactMap { points -> [CGPoint]? in
                        let screen=points.compactMap { view.project(SIMD3<Float>($0)) }
                        guard screen.count==points.count,screen.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x)<100000 && abs($0.y)<100000 }) else { return nil };return screen
                    }
                    brushProjection=FurnitureBrushProjection(center:center,rings:rings)
                }
                if self.cameraControls?.brushProjection != brushProjection { self.cameraControls?.brushProjection=brushProjection }
            }
        }
        func brushDrag(_ brush:FurnitureLocalDeformation,start:CGPoint,current:CGPoint)->FurnitureLocalDeformation? {
            guard let view,let request=brushRequest,let frame=furnitureRenderer.cropFrames[request.modelID],
                  let a=view.ray(through:start),let b=view.ray(through:current) else { return nil }
            return FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:SIMD3<Double>(a.origin),startDirection:SIMD3<Double>(a.direction),origin:SIMD3<Double>(b.origin),direction:SIMD3<Double>(b.direction))
        }
        func cropDrag(_ face:FurnitureCropFace,options:FurnitureMeshCleanup,start:CGPoint,current:CGPoint)->FurnitureMeshCleanup? {
            guard let view,let request=cropRequest,let frame=furnitureRenderer.cropFrames[request.modelID],
                  let first=view.ray(through:start),let ray=view.ray(through:current) else { return nil }
            return frame.dragged(face,options:options,startOrigin:SIMD3<Double>(first.origin),startDirection:SIMD3<Double>(first.direction),origin:SIMD3<Double>(ray.origin),direction:SIMD3<Double>(ray.direction))
        }
        #if DEBUG
        func probeBrushDrag()->FurnitureLocalDeformation? {
            guard CommandLine.arguments.contains("--precision-tools-probe"),let view,let request=brushRequest,
                  let frame=furnitureRenderer.cropFrames[request.modelID],let point=view.project(SIMD3<Float>(FurnitureBrushGeometry.center(request.brush,frame:frame))),
                  let next=brushDrag(request.brush,start:CGPoint(x:point.x+4,y:point.y),current:CGPoint(x:point.x+16,y:point.y)),
                  let index=CommandLine.arguments.firstIndex(of:"--probe-directory"),CommandLine.arguments.indices.contains(index+1) else { return nil }
            let oldYaw=yaw,oldPitch=pitch;cropDragging=true;perform(.rotate(0.3,0.2));cropDragging=false
            let changed=simd_distance(SIMD3<Double>(next.center),SIMD3<Double>(request.brush.center))
            let payload:[String:Any]=["initialCenter":request.brush.center,"draggedCenter":next.center,"valid":next.isValid,"moved":changed>0.00001,"cameraFrozen":yaw==oldYaw && pitch==oldPitch,"scope":"Same projected-ray callback as handle drag; no native gesture or project save"]
            let url=URL(fileURLWithPath:CommandLine.arguments[index+1]).appendingPathComponent("brush-drag-probe.json")
            if let data=try? JSONSerialization.data(withJSONObject:payload,options:[.prettyPrinted,.sortedKeys]) { try? data.write(to:url) }
            return next
        }
        /// Exercises the same projected ray path as handle drags, only in an explicitly requested isolated probe.
        func probeCropDrag()->FurnitureMeshCleanup? {
            guard CommandLine.arguments.contains("--crop-range-probe"),let request=cropRequest,let view,
                  let frame=furnitureRenderer.cropFrames[request.modelID],let index=CommandLine.arguments.firstIndex(of:"--probe-directory"),CommandLine.arguments.indices.contains(index+1) else { return nil }
            let directory=URL(fileURLWithPath:CommandLine.arguments[index+1])
            var checks:[[String:Any]]=[],result:FurnitureMeshCleanup?
            for face in FurnitureCropFace.allCases {
                let (a,b)=frame.axisLine(face,options:request.options),value=face.fraction(in:request.options),offset=face.upper ? -0.1 : 0.1
                guard let start=view.project(SIMD3<Float>(a+(b-a)*(value+0.02))),let end=view.project(SIMD3<Float>(a+(b-a)*(value+0.02+offset))),
                      let next=cropDrag(face,options:request.options,start:start,current:end) else { checks.append(["face":face.title,"pass":false]);continue }
                let expected=face.setting(value+offset,in:request.options)!,actual=face.fraction(in:next)
                checks.append(["face":face.title,"expected":face.fraction(in:expected),"actual":actual,"pass":abs(actual-face.fraction(in:expected))<0.001])
                if face == .xEnd { result=next }
            }
            let payload:[String:Any]=["checks":checks,"furnitureCount":furnitureRenderer.activeCount,"yaw":yaw,"pitch":pitch,"scope":"Projected ray/handle callback only; no native mouse/touch gesture or project save"]
            if let bytes=try? JSONSerialization.data(withJSONObject:payload,options:[.prettyPrinted,.sortedKeys]) { try? bytes.write(to:directory.appendingPathComponent("crop-drag-probe.json")) }
            return result
        }
        #endif
        @objc func orbit(_ recognizer: UIPanGestureRecognizer) {
            let delta = recognizer.translation(in: view)
            recognizer.setTranslation(.zero,in:view)
            rotate(delta)
        }
        @objc func zoom(_ recognizer: UIPinchGestureRecognizer) {
            guard !cropDragging else { recognizer.scale=1;return }
            autoFrame=nil;distance = min(max(distance / Float(recognizer.scale), 0.5), 100)
            recognizer.scale = 1
            positionCamera()
        }
        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let view,(view as? OrbitARView)?.mouseWasDragged != true else { return }
            let point=recognizer.location(in:view)
            if editingRefinedLamps {
                if !isLoading,let ray=view.ray(through:point) { onPlaceRefinedLamp?(ray.origin,ray.direction) };return
            }
            if !refinedLamps.isEmpty {
                guard !isLoading,let room else { return }
                do {
                    let target=try refinedLampRenderer.tapped(at:[Double(point.x),Double(point.y)],root:room,project:{ position in
                        guard let p=view.project(position),view.bounds.insetBy(dx:-24,dy:-24).contains(p) else { return nil }
                        return [Double(p.x),Double(p.y)]
                    },ray:{ position in
                        guard let r=view.ray(through:CGPoint(x:position.x,y:position.y)) else { return nil }
                        return .init(origin:SIMD3<Double>(r.origin),direction:SIMD3<Double>(r.direction))
                    })
                    if let target { onTap?(target.control) }
                } catch { onError?(error.localizedDescription) }
                return
            }
            let entity=view.entity(at:point)
            guard !lampTargets.isEmpty else { if let entity,let key=keys[entity.name] { onTap?(key) };return }
            guard !isLoading,composition==nil,let room,let raw=view.ray(through:point) else { return }
            let ray=FurnitureLampRay(origin:SIMD3<Double>(raw.origin),direction:SIMD3<Double>(raw.direction))
            do {
                let hit=try lampRenderer.raycaster.hit(ray:ray,root:room,models:furnitureRenderer.displayEntities,excluding:lampRenderer.excludedEntities)
                if let entity,markers.values.contains(where:{ $0 === entity }),FurnitureLampRay.prefersMarker(distance:ray.sphere(center:SIMD3<Double>(entity.position(relativeTo:nil)),radius:0.16),surface:hit?.distance) {
                    if let key=keys[entity.name] { onTap?(key) };return
                }
                if let id=hit?.modelID,let key=lampRenderer.control(for:id) { onTap?(key) }
            } catch { onError?(error.localizedDescription) }
        }
        func resolveLampTap(at point:CGPoint)throws->ControlID? {
            guard !isLoading,composition==nil,let room,let view,let ray=view.ray(through:point) else { return nil }
            return try lampRenderer.tapped(ray:.init(origin:SIMD3<Double>(ray.origin),direction:SIMD3<Double>(ray.direction)),root:room,furniture:furnitureRenderer)
        }
        #if DEBUG
        func probeLampRays()->[String:Any] {
            guard let view else { return [:] };var checks:[[String:Any]]=[]
            for target in lampTargets {
                guard let wrapper=furnitureRenderer.displayEntities[target.modelID] else { continue }
                var candidates:[SIMD3<Float>]=[]
                func visit(_ node:Entity) {
                    guard node.isEnabled,candidates.count<128 else { return }
                    if let model=node.components[ModelComponent.self],!model.materials.allSatisfy(SceneToonMaterials.isOutline) {
                        for mesh in model.mesh.contents.models { for part in mesh.parts {
                            guard let faces=part.triangleIndices else { continue };let vertices=Array(part.positions),indices=Array(faces),matrix=node.transformMatrix(relativeTo:nil)
                            for i in stride(from:0,to:indices.count,by:3) where candidates.count<128 {
                                let p=(vertices[Int(indices[i])]+vertices[Int(indices[i+1])]+vertices[Int(indices[i+2])])/3,v=matrix*SIMD4<Float>(p,1);candidates.append([v.x,v.y,v.z])
                            }
                        } }
                    }
                    for child in node.children { visit(child) }
                };visit(wrapper)
                let allowed=lampRenderer.control(for:target.modelID) != nil;var found:ControlID?,tested=0,failure:String?
                for candidate in candidates {
                    guard let p=view.project(candidate),p.x>=0,p.y>=0,p.x<view.bounds.width,p.y<view.bounds.height else { continue }
                    tested += 1
                    do { let value=try resolveLampTap(at:p);if value==target.control { found=value;break };if !allowed,value != nil { failure="unexpected command";break } }
                    catch { failure=error.localizedDescription;break }
                    if !allowed { break }
                }
                if let found { onTap?(found) }
                checks.append(["modelID":target.modelID.uuidString,"expectedAllowed":allowed,"found":found==target.control,"testedRays":tested,"failure":failure ?? "none"])
            }
            return ["checks":checks,"scope":"Projected triangle-ray and mock callback only; no native gesture, no HomeKit writes"]
        }
        #endif
    }
}

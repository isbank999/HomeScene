#if !targetEnvironment(macCatalyst)
import SwiftUI
import ARKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct HomePhotoRecoveryResources:@unchecked Sendable {
    let point:HomeCaptureCheckpoint
    let map:ARWorldMap
    let reference:Data?
    static func load(files:HomeStructureDraftFiles,draft:HomeStructureDraft)throws->Self {
        let storage=HomeCaptureCheckpointFiles(capture:files)
        guard let point=try storage.load(draft:draft),
              let map=try NSKeyedUnarchiver.unarchivedObject(ofClass:ARWorldMap.self,from:files.read(storage.worldMapURL(point),limit:25_000_000)),
              map.anchors.count<=10_000,map.anchors.contains(where:{ $0.identifier==point.anchorID && $0.name==point.anchorName }) else { throw HomeFloorPlan.Failure.source }
        return .init(point:point,map:map,reference:try storage.referenceURL(point).map { try files.read($0,limit:500_000) })
    }
}

@MainActor final class HomePhotoPositioning:ObservableObject {
    enum Phase:Equatable { case idle,loading,recovering,ready,unavailable }
    @Published private(set) var phase=Phase.idle
    @Published private(set) var session:ARSession?
    @Published private(set) var reference:UIImage?
    @Published private(set) var hint="可以直接拍照，方位会在可用时自动记录。"
    private var generation:UUID?
    private var draft:HomeStructureDraft?
    private var ownsSession=false
    private var ownedSession:ARSession?
    private var recovery=HomePhotoCoordinateRecovery()
    private var delegate:HomePhotoPositioningDelegate?
    var isTracking:Bool { phase == .ready }
    deinit { ownedSession?.pause() }
    func authorizes(_ value:ARSession,draft:HomeStructureDraft)->Bool {
        phase == .ready && self.draft==draft && session===value && (!ownsSession || recovery.permits(draft))
    }
    func stop() {
        generation=nil;recovery.invalidate()
        if ownsSession { session?.pause();session?.delegate=nil }
        session=nil;ownedSession=nil;delegate=nil;ownsSession=false;phase = .idle
    }
    func interrupted(_ value:ARSession) {
        guard session===value,ownsSession else { return }
        generation=nil;recovery.invalidate();session?.pause();phase = .unavailable
        hint="可以继续拍照，暂不记录方位。"
    }
    func borrowedSessionEnded() { if !ownsSession,session != nil { stop() } }
    func begin(files:HomeStructureDraftFiles,draft:HomeStructureDraft,continuous:ARSession?,force:Bool=false)async {
        if !force,let session,authorizes(session,draft:draft) { return }
        stop();reference=nil;self.draft=draft
        let token=UUID();generation=token;phase = .loading
        defer { if Task.isCancelled,generation==token { stop() } }
        do {
            guard UIApplication.shared.applicationState != .background else { throw CancellationError() }
            if let continuous { session=continuous;ownsSession=false }
            else {
                guard ARWorldTrackingConfiguration.isSupported else { throw HomeFloorPlan.Failure.source }
                let current=ARSession(),configuration=ARWorldTrackingConfiguration()
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics.insert(.sceneDepth) }
                let delegate=HomePhotoPositioningDelegate(owner:self);self.delegate=delegate;current.delegate=delegate
                session=current;ownedSession=current;ownsSession=true
                current.run(configuration)
            }
            guard try await Task.detached(priority:.userInitiated,operation:{ try files.load(draft.id)==draft }).value else { throw HomeFloorPlan.Failure.source }
            guard !Task.isCancelled,generation==token else { return }
            if continuous != nil { phase = .ready;return }
            let resources=try await Task.detached(priority:.userInitiated) { try HomePhotoRecoveryResources.load(files:files,draft:draft) }.value
            guard !Task.isCancelled,generation==token,UIApplication.shared.applicationState != .background else { return }
            let point=resources.point
            guard let attempt=recovery.begin(point:point,draft:draft) else { throw HomeFloorPlan.Failure.source }
            if let bytes=resources.reference,let cg=UIImage(data:bytes)?.cgImage {
                reference=UIImage(cgImage:cg,scale:1,orientation:point.displayRotation==90 ? .right:point.displayRotation==180 ? .down:point.displayRotation==270 ? .left:.up)
            }
            guard let current=session else { return }
            let configuration=ARWorldTrackingConfiguration();configuration.initialWorldMap=resources.map
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics.insert(.sceneDepth) }
            phase = .recovering
            hint="可以直接拍照，方位正在后台识别。"
            current.run(configuration,options:[.resetTracking,.removeExistingAnchors])
            let started=ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled,generation==token,ProcessInfo.processInfo.systemUptime-started<8 {
                if let frame=current.currentFrame {
                    let tracking:HomeRelocalizationGate.Tracking
                    switch frame.camera.trackingState { case .normal:tracking = .normal;case .limited(.relocalizing):tracking = .relocalizing;default:tracking = .limited }
                    let marker=frame.anchors.first { $0.identifier==point.anchorID && $0.name==point.anchorName }
                    if recovery.observe(attempt:attempt,timestamp:frame.timestamp,now:ProcessInfo.processInfo.systemUptime,tracking:tracking,anchorID:marker?.identifier,anchorName:marker?.name) {
                        phase = .ready;hint="已找回拍摄位置。";return
                    }
                }
                try await Task.sleep(nanoseconds:200_000_000)
            }
            guard !Task.isCancelled,generation==token else { return }
            throw HomeFloorPlan.Failure.source
        } catch {
            guard !Task.isCancelled,generation==token else { return }
            recovery.invalidate();phase = .unavailable
            hint="可以直接拍照，暂不记录方位。"
            if ownsSession,let session {
                // End relocalization promptly; continue a live camera without
                // treating its new local coordinate frame as the saved map.
                session.run(ARWorldTrackingConfiguration(),options:[.resetTracking,.removeExistingAnchors])
            }
        }
    }
}
private final class HomePhotoPositioningDelegate:NSObject,ARSessionDelegate {
    weak var owner:HomePhotoPositioning?
    init(owner:HomePhotoPositioning) { self.owner=owner }
    func sessionWasInterrupted(_ session:ARSession) { Task { @MainActor [weak owner] in owner?.interrupted(session) } }
    func session(_ session:ARSession,didFailWithError error:Error) { Task { @MainActor [weak owner] in owner?.interrupted(session) } }
}

struct HomeRoomCameraFlow:View {
    let files:HomeStructureDraftFiles,draft:HomeStructureDraft
    let continuous:ARSession?
    @ObservedObject var positioning:HomePhotoPositioning
    let save:(Data,HomePhotoPose?)async->String?
    let referenceOnly:()->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var recoveryRequest=UUID()
    @State private var retained:(Data,HomePhotoPose?)?
    @State private var savedCount=0
    var body:some View {
        Group {
            if let session=positioning.session {
                HomePositionedPhotoCapture(session:session,coordinateID:draft.coordinateSessionID,authorized:{ positioning.authorizes(session,draft:draft) },retained:$retained,savedCount:$savedCount,save:save,fallback:referenceOnly)
                    .id(ObjectIdentifier(session))
            } else {
                NavigationStack {
                    VStack(spacing:18) {
                        ProgressView("正在打开相机…")
                        Button("使用系统相机",action:referenceOnly).buttonStyle(.bordered)
                        Spacer(minLength:0)
                    }.padding(24).background(HomeShellStyle.canvas).navigationTitle("拍房间照片").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { positioning.stop();dismiss() } } }
                }
            }
        }.task(id:recoveryRequest) {
            await positioning.begin(files:files,draft:draft,continuous:continuous)
            if positioning.session==nil,positioning.phase == .unavailable { referenceOnly() }
        }
            .onChange(of:scenePhase) { _,phase in
                if phase == .background { positioning.stop() }
                else if phase == .active,positioning.phase == .idle {
                    recoveryRequest=UUID()
                }
            }
            .onDisappear { positioning.stop() }
    }
}

@MainActor private final class HomePositionedCamera:ObservableObject {
    @Published var ready=false
    @Published var hint="拍清主要家具和墙面即可。"
    @Published var busy=false
    var interrupted=false
    let session:ARSession
    let coordinateID:UUID
    let authorized:()->Bool
    private var clock=HomePhotoFrameClock()
    init(session:ARSession,coordinateID:UUID,authorized:@escaping()->Bool) { self.session=session;self.coordinateID=coordinateID;self.authorized=authorized }
    func update(frame:ARFrame?=nil) {
        guard !interrupted else { ready=false;hint="相机已暂停，返回前台后继续。";return }
        guard let frame=frame ?? session.currentFrame else { ready=false;return }
        let fresh=clock.sample(timestamp:frame.timestamp,now:Date.timeIntervalSinceReferenceDate)
        guard fresh else { ready=false;hint="正在打开相机…";return }
        let forward=frame.camera.transform.columns.2
        let matrix=frame.camera.transform,orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation
        let rotation=orientation == .portrait ? 90:orientation == .portraitUpsideDown ? 270:orientation == .landscapeLeft ? 180:0
        let transform=(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } }
        if let roll=ScanReferenceFrame.levelingDegrees(transform:transform,rotation:rotation),abs(roll)>15 { hint="手机有些倾斜，请扶正后再拍。" }
        else if abs(forward.y)>0.7 { hint="尽量平视拍到家具和墙面，少朝地板拍。" }
        else { hint=authorized() ? "拍摄方位会自动记录。":"可以直接拍照，无需等待定位。" }
        ready=true
    }
    func take()async throws->(Data,HomePhotoPose?) {
        guard let frame=session.currentFrame else { throw HomeFloorPlan.Failure.source }
        update(frame:frame)
        guard ready,!busy else { throw HomeFloorPlan.Failure.source }
        busy=true;defer { busy=false }
        let transform=frame.camera.transform,intrinsics=frame.camera.intrinsics
        let orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation
        let rotation:Int=orientation == .portrait ? 90:orientation == .portraitUpsideDown ? 270:orientation == .landscapeLeft ? 180:0
        var metadata=HomePhotoPose(coordinateSessionID:coordinateID,timestamp:frame.timestamp,transform:(0..<4).flatMap { c in (0..<4).map { Double(transform[c][$0]) } },intrinsics:(0..<3).flatMap { c in (0..<3).map { Double(intrinsics[c][$0]) } },displayRotation:rotation)
        let positioned:Bool
        if case .normal=frame.camera.trackingState { positioned=authorized() } else { positioned=false }
        if positioned { metadata.depth=ScanFrameEncoder.referenceDepth(depth:frame.sceneDepth?.depthMap,confidence:frame.sceneDepth?.confidenceMap,maximumDimension:256) }
        let input=ScanFrameInput(buffer:frame.capturedImage,timestamp:frame.timestamp,transform:metadata.transform,intrinsics:metadata.intrinsics,rotation:rotation,temperature:nil)
        let data=try await Task.detached(priority:.userInitiated) {
            var image=CIImage(cvPixelBuffer:input.buffer)
            if !positioned { image=image.oriented(rotation==90 ? .right:rotation==180 ? .down:rotation==270 ? .left:.up) }
            let context=CIContext(options:[.cacheIntermediates:false])
            guard let cg=context.createCGImage(image,from:image.extent) else { throw HomeFloorPlan.Failure.invalid }
            for quality in [0.92,0.8] {
                let bytes=NSMutableData()
                guard let output=CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil) else { continue }
                CGImageDestinationAddImage(output,cg,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
                if CGImageDestinationFinalize(output),bytes.length<=6_000_000 { return bytes as Data }
            }
            throw HomeFloorPlan.Failure.invalid
        }.value
        return (data,positioned ? metadata:nil)
    }
}
struct HomePositionedPhotoCapture:View {
    let save:(Data,HomePhotoPose?)async->String?
    let fallback:()->Void
    @StateObject private var camera:HomePositionedCamera
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var error:String?
    @State private var saving=false
    @Binding private var retained:(Data,HomePhotoPose?)?
    @Binding private var savedCount:Int
    init(session:ARSession,coordinateID:UUID,authorized:@escaping()->Bool,retained:Binding<(Data,HomePhotoPose?)?>,savedCount:Binding<Int>,save:@escaping(Data,HomePhotoPose?)async->String?,fallback:@escaping()->Void) {
        _camera=StateObject(wrappedValue:.init(session:session,coordinateID:coordinateID,authorized:authorized));self.save=save
        _retained=retained;_savedCount=savedCount;self.fallback=fallback
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:18) {
                HomeLiveFrameView(session:camera.session).frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:24))
                Text(camera.hint).font(.callout).foregroundStyle(.secondary)
                if savedCount>0 { Label("本次已保存 \(savedCount) 张，换个位置继续拍。",systemImage:"checkmark.circle").font(.callout).foregroundStyle(.secondary) }
                if let error { Text(error).font(.callout).foregroundStyle(.orange) }
                Button(saving ? "正在保存…":retained==nil ? "拍摄并保存":"重试保存这张照片") {
                    Task {
                        saving=true;defer { saving=false }
                        do {
                            let photo: (Data,HomePhotoPose?)
                            if let retained { photo=retained } else { photo=try await camera.take();retained=photo }
                            guard !Task.isCancelled else { return }
                            if let message=await save(photo.0,photo.1) { error=message } else { retained=nil;savedCount += 1;error=nil }
                        } catch { self.error=error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(saving || (retained==nil && !camera.ready))
            }.padding(20).background(HomeShellStyle.canvas.ignoresSafeArea()).navigationTitle("拍房间照片").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button(savedCount>0 ? "完成本房间":"取消") { dismiss() }.disabled(saving) } }
                .task {
                    var lastReady=ProcessInfo.processInfo.systemUptime
                    while !Task.isCancelled {
                        camera.update()
                        if camera.ready || saving || retained != nil { lastReady=ProcessInfo.processInfo.systemUptime }
                        else if UIApplication.shared.applicationState == .active,ProcessInfo.processInfo.systemUptime-lastReady>4 { fallback();return }
                        do { try await Task.sleep(nanoseconds:200_000_000) } catch { return }
                    }
                }
                .onChange(of:scenePhase) { _,phase in if phase == .background { camera.interrupted=true;camera.update() } }
                .interactiveDismissDisabled(saving)
        }.preferredColorScheme(.light)
    }
}
#if DEBUG
/// Exercise the real camera readiness path without pressing its shutter or
/// storing a residential image. Outputs only readiness and timing metadata.
struct DebugHomePhotoCameraProbe:View {
    @StateObject private var positioning=HomePhotoPositioning()
    @State private var message="正在检查相机是否能直接拍摄…"
    var body:some View {
        Text(message).padding().task {
            let args=CommandLine.arguments
            guard let i=args.firstIndex(of:"--photo-camera-draft"),args.indices.contains(i+1),let id=UUID(uuidString:args[i+1]) else { return }
            let output=FileManager.default.temporaryDirectory.appendingPathComponent("HomePhotoCameraProbe")
            do {
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                let files=HomeStructureDraftFiles(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/CreationDrafts")),draft=try files.load(id)
                let started=ProcessInfo.processInfo.systemUptime
                let recovery=Task { await positioning.begin(files:files,draft:draft,continuous:nil) }
                defer { recovery.cancel();positioning.stop() }
                var camera:HomePositionedCamera?
                while !Task.isCancelled,ProcessInfo.processInfo.systemUptime-started<12 {
                    if let session=positioning.session,let frame=session.currentFrame {
                        if camera==nil { camera=HomePositionedCamera(session:session,coordinateID:draft.coordinateSessionID,authorized:{ positioning.authorizes(session,draft:draft) }) }
                        camera?.update(frame:frame)
                        if camera?.ready==true {
                            let report:[String:Any]=["cameraFrameReady":true,"locationVerified":positioning.authorizes(session,draft:draft),"shutterWaitedForPosition":false,"seconds":ProcessInfo.processInfo.systemUptime-started,"sceneDepthAvailable":frame.sceneDepth != nil,"photosSaved":0,"homeKitWrites":0,"aiRequests":0]
                            try JSONSerialization.data(withJSONObject:report).write(to:output.appendingPathComponent("result.json"),options:.atomic)
                            message="相机已就绪，没有拍照或保存图像。";return
                        }
                    }
                    try await Task.sleep(nanoseconds:200_000_000)
                }
                throw HomeFloorPlan.Failure.source
            } catch {
                let report:[String:Any]=["cameraFrameReady":false,"domain":(error as NSError).domain,"code":(error as NSError).code,"photosSaved":0,"homeKitWrites":0,"aiRequests":0]
                try? JSONSerialization.data(withJSONObject:report).write(to:output.appendingPathComponent("result.json"),options:.atomic)
                message="相机检查未完成，已有照片保持。"
            }
        }
    }
}
private struct HomePhotoMapProbeFailure:Error { let stage:String;let domain:String;let code:Int }
/// Reads the exact saved-map loader used by the camera without starting ARKit.
struct DebugHomePhotoMapProbe:View {
    @State private var message="正在只读检查已保存的拍摄定位…"
    var body:some View {
        Text(message).padding().task {
            let args=CommandLine.arguments
            guard let index=args.firstIndex(of:"--photo-map-draft"),args.indices.contains(index+1),let id=UUID(uuidString:args[index+1]) else { message="缺少草稿编号";return }
            let output=FileManager.default.temporaryDirectory.appendingPathComponent("HomePhotoMapProbe")
            do {
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                let files=HomeStructureDraftFiles(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/CreationDrafts"))
                let draft=try files.load(id)
                let report=try await Task.detached(priority:.userInitiated) { ()throws->Data in
                    func inventory()throws->[String:String] {
                        let root=files.directory(id);var values=[String:String]()
                        guard let enumerator=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw HomeFloorPlan.Failure.source }
                        for case let url as URL in enumerator {
                            let attributes=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                            guard attributes.isSymbolicLink != true else { throw HomeFloorPlan.Failure.source }
                            if attributes.isRegularFile==true {
                                let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
                                let bytes=size==0 ? Data():try files.read(url,limit:200_000_000)
                                values[String(url.path.dropFirst(root.path.count+1))]=HomeStructureDraft.digest(bytes)
                            }
                        }
                        return values
                    }
                    var stage="source_before"
                    do {
                        let before=try inventory();stage="world_map"
                        let resource=try HomePhotoRecoveryResources.load(files:files,draft:draft);stage="photos"
                        let references=try HomeRoomPhotoFiles(capture:files).load(draft:draft);stage="source_after"
                        let after=try inventory();guard before==after else { throw HomeFloorPlan.Failure.source }
                        let value:[String:Any]=["complete":true,"draftID":id.uuidString,"sourceFilesUnchanged":true,"sourceFileCount":before.count,
                            "worldMapDecoded":true,"mapMarkerMatches":true,"mappedRooms":resource.point.rooms.count,
                            "draftRooms":draft.rooms.count,"photoCount":references.photos.count,"positionedPhotoCount":references.photos.filter { $0.pose != nil }.count,
                            "referenceAvailable":resource.reference != nil,"cameraSessionsStarted":0,"aiRequests":0,"homeKitWrites":0,"liveRelocalizationTested":false]
                        return try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys])
                    } catch { throw HomePhotoMapProbeFailure(stage:stage,domain:(error as NSError).domain,code:(error as NSError).code) }
                }.value
                try report.write(to:output.appendingPathComponent("result.json"),options:.atomic)
                message="定位地图与标记检查通过，未启动相机或改写原资料。"
            } catch {
                let issue=error as? HomePhotoMapProbeFailure
                let report:[String:Any]=["complete":false,"stage":issue?.stage ?? "draft_or_output","domain":issue?.domain ?? (error as NSError).domain,"code":issue?.code ?? (error as NSError).code,"cameraSessionsStarted":0,"aiRequests":0,"homeKitWrites":0]
                try? JSONSerialization.data(withJSONObject:report).write(to:output.appendingPathComponent("result.json"),options:.atomic)
                message="只读检查未通过，原资料保持。"
            }
        }
    }
}
#endif
#endif

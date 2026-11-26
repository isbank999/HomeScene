#if !targetEnvironment(macCatalyst)
import SwiftUI
import RoomPlan
import ARKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

enum HomeStructureFloorGeometryBuilder {
    /// Shared by every floor-review entry, including drafts saved before this fix.
    static func prepare(files:HomeFloorPlanFiles,draft:HomeStructureDraft)async throws {
        let rooms:[CapturedRoom]?=try await Task.detached(priority:.userInitiated) {
            if try files.hasConfirmedCurrentLayout(draft:draft) { return nil }
            if try files.geometry(draft:draft) != nil { return nil }
            return try draft.rooms.map { try JSONDecoder().decode(CapturedRoom.self,from:files.capture.read(files.capture.directory(draft.id).appendingPathComponent($0.filename),limit:20_000_000)) }
        }.value
        guard let rooms else { return }
        try Task.checkCancellation()
        let structure=try await StructureBuilder(options:.beautifyObjects).capturedStructure(from:rooms)
        try Task.checkCancellation()
        try await Task.detached(priority:.userInitiated) {
            try files.saveGeometry(JSONEncoder().encode(structure),draft:draft)
        }.value
    }
}

#if DEBUG
/// Explicit offline diagnostic. Reads a saved draft and writes only temporary
/// output; it never starts a capture session or modifies the source draft.
struct DebugHomeStructureGeometryProbe:View {
    @State private var status="正在核对已保存的结构…"
    var body:some View {
        Text(status).padding().task {
            let args=CommandLine.arguments
            guard let index=args.firstIndex(of:"--geometry-draft"),args.indices.contains(index+1),let id=UUID(uuidString:args[index+1]) else { status="缺少指定草稿";return }
            let output=FileManager.default.temporaryDirectory.appendingPathComponent("HomeSceneGeometryProbe")
            do {
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                let files=HomeStructureDraftFiles(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/CreationDrafts"))
                let draft=try files.load(id)
                let temporaryRoot=output.appendingPathComponent("checked-"+UUID().uuidString)
                try FileManager.default.createDirectory(at:temporaryRoot,withIntermediateDirectories:false)
                try FileManager.default.copyItem(at:files.directory(id),to:temporaryRoot.appendingPathComponent(id.uuidString))
                let copy=HomeStructureDraftFiles(root:temporaryRoot),floorFiles=HomeFloorPlanFiles(capture:copy)
                let review=HomeFloorReviewModel(files:copy,draft:draft)
                await review.load()
                guard let plan=review.edit?.value else { throw HomeStructureDraftFiles.Failure.invalid }
                _=try plan.validated()
                guard let confirmed=await review.confirm(),let data=try floorFiles.geometry(draft:draft) else { throw HomeStructureDraftFiles.Failure.invalid }
                let image=UIGraphicsImageRenderer(size:.init(width:64,height:48)).jpegData(withCompressionQuality:0.8) { context in
                    UIColor.gray.setFill();context.fill(.init(x:0,y:0,width:64,height:48))
                }
                let photos=try HomeRoomPhotoFiles(capture:copy).add(image,pose:nil,roomID:confirmed.rooms[0].id,layout:confirmed,draft:draft,expectedRevision:0)
                guard try files.load(id)==draft else { throw HomeStructureDraftFiles.Failure.changed }
                try data.write(to:output.appendingPathComponent("structure.json"),options:.atomic)
                try JSONEncoder().encode(plan).write(to:output.appendingPathComponent("plan.json"),options:.atomic)
                let proof:[String:Any]=["complete":true,"draftID":id.uuidString,"sourceDigest":try HomeFloorPlan.sourceDigest(draft),"inputRooms":draft.rooms.count,"outputRooms":plan.rooms.count,"outputBytes":data.count,"roomFurnitureCounts":plan.rooms.map { $0.furniture.count },"totalFloorArea":plan.rooms.reduce(0) { $0+abs($1.plan.signedArea) },"layoutValidationPassed":true,"temporaryLayoutConfirmed":confirmed.acceptedAt != nil,"temporaryPhotoSaved":photos.photos.count==1,"cameraSessionsStarted":0,"homeKitWrites":0,"sourceDraftModified":false]
                try JSONSerialization.data(withJSONObject:proof).write(to:output.appendingPathComponent("result.json"),options:.atomic)
                status="结构核对已保存，原草稿保持。"
            } catch {
                let proof:[String:Any]=["complete":false,"domain":(error as NSError).domain,"code":(error as NSError).code,"cameraSessionsStarted":0,"homeKitWrites":0,"sourceDraftModified":false]
                try? JSONSerialization.data(withJSONObject:proof).write(to:output.appendingPathComponent("result.json"),options:.atomic)
                status="未完成核对，原草稿保持。"
            }
        }
    }
}
#endif

/// Structure capture uses Apple's native coverage UI, not a textured scene mesh.
@MainActor final class HomeStructureCapture:ObservableObject {
    enum Phase:Equatable { case idle,starting,scanning,processing,betweenRooms,review,recovering,ended }
    @Published private(set) var phase=Phase.idle
    @Published private(set) var draft:HomeStructureDraft?
    @Published private(set) var recent:[HomeStructureDraft]=[]
    @Published private(set) var captureView:RoomCaptureView?
    @Published private(set) var modelURL:URL?
    @Published private(set) var error:String?
    @Published private(set) var checkpoint:HomeCaptureCheckpoint?
    @Published private(set) var checkpointHint:String?
    @Published private(set) var automaticPhotoCount=0
    @Published private(set) var keyframeCount=0
    @Published private(set) var startupHint="正在启动相机并建立空间追踪…"
    @Published private(set) var photoHint="扫描时会自动留下不同方向的关键帧与深度。"
    @Published private(set) var photoCoverage=[HomeScanCoverageTile]()
    private var id=UUID(),coordinateID=UUID(),session=ARSession()
    private var rooms=[CapturedRoom]()
    private var delegate:HomeStructureCaptureDelegate?
    private var job:Task<Void,Never>?
    private var deadline:Task<Void,Never>?
    private var attempt:UUID?
    private var trackingActive=false
    private var livePreviewActive=false
    private var captureViewMounted=false
    private var roomCaptureRunning=false
    private var recoveryTask:Task<Void,Never>?
    private var mapJob:Task<Void,Never>?
    private var mapRetry:Task<Void,Never>?
    private var mapToken:UUID?
    private var photoSampling:Task<Void,Never>?
    private var coverageSampling:Task<Void,Never>?
    private var automaticPhotos=HomeAutomaticPhotoBuffer()
    private var keyframeRecorder:HomeKeyframeRecorder?
    private var holdsScreen=false,previousIdleTimer=false
    let files=HomeStructureDraftFiles(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/CreationDrafts"))
    var busy:Bool { phase == .starting || phase == .processing }
    var canPreview:Bool { !rooms.isEmpty && draft?.id==id && draft?.coordinateSessionID==coordinateID }
    var livePreviewSession:ARSession? {
        if phase == .starting && livePreviewActive { return session }
        if phase == .scanning && !roomCaptureRunning && livePreviewActive { return session }
        return nil
    }
    var recoverySession:ARSession? { phase == .recovering || (phase == .betweenRooms && captureView==nil && trackingActive) ? session:nil }
    var canRecover:Bool { !trackingActive && checkpoint != nil && (phase == .review || phase == .ended) }
    var checkpointFiles:HomeCaptureCheckpointFiles { .init(capture:files) }
    var sessionForPhotos:ARSession? { trackingActive && phase == .review && draft?.id==id ? session:nil }
    deinit { job?.cancel();deadline?.cancel();recoveryTask?.cancel();mapJob?.cancel();mapRetry?.cancel();photoSampling?.cancel();coverageSampling?.cancel();keyframeRecorder?.discard();session.pause() }
    func stopPhotoTracking() { trackingActive=false;mapRetry?.cancel();session.pause() }
    func readRecent() { do { recent=try files.recent() } catch { self.error=error.localizedDescription } }
    func start() {
        guard phase == .idle || phase == .betweenRooms else { return }
        guard RoomCaptureSession.isSupported else { error="请使用支持 LiDAR 的 iPhone 或 iPad 扫描。";return }
        if !rooms.isEmpty {
            guard trackingActive else { error="请先恢复扫描定位，再继续下一间。";return }
            guard let frame=session.currentFrame,case .normal=frame.camera.trackingState else {
                error="请保持相机朝向刚扫过的门口，等待定位稳定后再继续。";return
            }
        }
        holdScreen();phase = .starting;error=nil;modelURL=nil;startupHint="正在启动相机并建立空间追踪…"
        let isFirstRoom=rooms.isEmpty
        job=Task { [weak self] in
            let allowed=await AVCaptureDevice.requestAccess(for:.video)
            guard let self,!Task.isCancelled,self.phase == .starting else { return }
            guard allowed else { self.error="请在系统设置中允许相机访问。";self.phase = isFirstRoom ? .idle:.betweenRooms;self.releaseScreen();return }
            guard UIApplication.shared.applicationState != .background else { self.endSession();return }
            // ARKit-first startup: establish live camera frames and normal tracking
            // with .sceneDepth before creating or running RoomCaptureView so the
            // viewfinder never stalls on a black screen.
            if isFirstRoom {
                let configuration=ARWorldTrackingConfiguration()
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                    configuration.frameSemantics.insert(.sceneDepth)
                }
                self.session.run(configuration)
                self.livePreviewActive=true
                let startedAt=ProcessInfo.processInfo.systemUptime
                var sawFrame=false
                while !Task.isCancelled,self.phase == .starting {
                    if let frame=self.session.currentFrame {
                        if !sawFrame {
                            sawFrame=true
                            self.startupHint="相机已有画面，正在建立空间追踪。请对准光线充足、有纹理的区域并缓慢移动。"
                        }
                        if case .normal=frame.camera.trackingState { break }
                    }
                    if ProcessInfo.processInfo.systemUptime-startedAt >= 20 {
                        self.session.pause()
                        self.livePreviewActive=false
                        self.error = sawFrame
                            ? "未取得可扫描的空间追踪。请对准光线充足、有纹理的区域，缓慢移动后重试。"
                            : "相机没有返回画面。请结束占用相机的操作后重试。"
                        self.phase = .idle
                        self.releaseScreen()
                        return
                    }
                    do { try await Task.sleep(nanoseconds:100_000_000) } catch { return }
                }
                guard !Task.isCancelled,self.phase == .starting else { return }
            }
            let attempt=UUID()
            self.attempt=attempt
            let current=HomeStructureCaptureDelegate(owner:self,attempt:attempt);self.delegate=current
            let view:RoomCaptureView
            let alreadyMounted:Bool
            if let previous=self.captureView {
                view=previous
                alreadyMounted=self.captureViewMounted
            } else {
                view=RoomCaptureView(frame:.zero,arSession:self.session)
                self.captureView=view
                self.captureViewMounted=false
                alreadyMounted=false
            }
            // The live camera and coverage grid need the whole viewport. The
            // default floating miniature obscures furniture while walking.
            view.isModelEnabled=false
            view.captureSession.delegate=current
            self.trackingActive=true
            self.roomCaptureRunning=false
            self.phase = .scanning
            if alreadyMounted {
                self.runMountedRoomCapture(view)
            }
        }
    }
    func runMountedRoomCapture(_ mountedView:RoomCaptureView) {
        guard phase == .scanning,captureView === mountedView,!roomCaptureRunning,let attempt else { return }
        captureViewMounted=true
        roomCaptureRunning=true
        mountedView.captureSession.run(configuration:RoomCaptureSession.Configuration())
        startKeyframeSampling(attempt:attempt)
    }
    func startFreshAfterInterruption() {
        guard phase == .ended,rooms.isEmpty,draft==nil else { return }
        id=UUID();coordinateID=UUID();session=ARSession();phase = .idle;start()
    }
    func finishRoom() {
        guard phase == .scanning else { return }
        phase = .processing
        photoSampling?.cancel();photoSampling=nil
        coverageSampling?.cancel();coverageSampling=nil
        roomCaptureRunning=false
        captureView?.captureSession.stop(pauseARSession:false)
        deadline=Task { [weak self] in
            do { try await Task.sleep(nanoseconds:60_000_000_000) } catch { return }
            guard let self,self.phase == .processing else { return }
            self.error="本次处理未及时完成，已完成的房间草稿继续保留。";self.endSession()
        }
    }
    fileprivate func ended(attempt:UUID,data:CapturedRoomData,error:Error?) {
        guard self.attempt==attempt else { return }
        guard phase == .processing else {
            if phase == .scanning { self.error=error?.localizedDescription ?? "扫描已中断，已保存的房间仍可查看。";endSession() };return
        }
        if let error { self.error=error.localizedDescription;endSession();return }
        let recorder=self.keyframeRecorder;self.keyframeRecorder=nil
        job=Task { [weak self] in
            do {
                let room=try await RoomBuilder(options:.beautifyObjects).capturedRoom(from:data)
                guard let self,!Task.isCancelled,self.phase == .processing else { recorder?.discard();return }
                guard !room.walls.isEmpty else { recorder?.discard();throw HomeStructureDraftFiles.Failure.invalid }
                let bytes=try JSONEncoder().encode(room)
                self.draft=try self.files.append(data:bytes,to:self.draft,id:self.id,sessionID:self.coordinateID,name:"房间 \(self.rooms.count+1)")
                if let draft=self.draft,let record=draft.rooms.last {
                    let files=self.files
                    if let recorder {
                        do {
                            let records=try await recorder.finish()
                            if !records.isEmpty {
                                _=try await Task.detached(priority:.utility) {
                                    try HomeKeyframeFiles(capture:files).commit(stagingDirectory:recorder.stagingDirectory,records:records,room:record,draft:draft)
                                }.value
                            } else { recorder.discard() }
                        } catch {
                            recorder.discard()
                            self.photoHint="户型已保存，深度关键帧保存未完成；可继续查看原资料。"
                        }
                    }
                    do {
                        let frames=self.automaticPhotos.frames
                        try await Task.detached(priority:.utility) { try HomeAutomaticPhotoFiles(capture:files).save(frames,room:record,draft:draft) }.value
                    } catch { self.photoHint="户型已保存，自动照片保存未完成；可继续查看原资料。" }
                    guard !Task.isCancelled,self.phase == .processing else { return }
                } else {
                    recorder?.discard()
                }
                self.rooms.append(room);self.deadline?.cancel();self.phase = .betweenRooms;self.readRecent();self.scheduleCheckpoint()
            } catch {
                recorder?.discard()
                guard let self,!Task.isCancelled else { return }
                self.error=error.localizedDescription;self.endSession()
            }
        }
    }
    private func startKeyframeSampling(attempt:UUID) {
        photoSampling?.cancel();coverageSampling?.cancel()
        keyframeRecorder?.discard()
        automaticPhotos=HomeAutomaticPhotoBuffer();automaticPhotoCount=0;keyframeCount=0;photoCoverage=[]
        photoHint="慢慢走动，带过门窗、家具和墙画。"
        let recorder=try? HomeKeyframeRecorder()
        self.keyframeRecorder=recorder
        photoSampling=Task { [weak self] in
            while !Task.isCancelled {
                guard let self,self.phase == .scanning,self.attempt==attempt else { return }
                if let frame=self.session.currentFrame,case .normal=frame.camera.trackingState {
                    let t=frame.camera.transform,k=frame.camera.intrinsics
                    let transform=(0..<4).flatMap { c in (0..<4).map { Double(t[c][$0]) } }
                    let hasDepth = frame.sceneDepth?.depthMap != nil && frame.sceneDepth?.confidenceMap != nil
                    let orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation
                    let rotation=orientation == .portrait ? 90:orientation == .portraitUpsideDown ? 270:orientation == .landscapeLeft ? 180:0
                    let intrinsics=(0..<3).flatMap { c in (0..<3).map { Double(k[c][$0]) } }
                    if let recorder,recorder.shouldSample(timestamp:frame.timestamp,transform:transform,hasDepth:hasDepth) {
                        let input=ScanFrameInput(buffer:frame.capturedImage,timestamp:frame.timestamp,transform:transform,
                            intrinsics:intrinsics,rotation:rotation,
                            temperature:frame.lightEstimate.map { Double($0.ambientColorTemperature) },
                            depth:frame.sceneDepth?.depthMap,confidence:frame.sceneDepth?.confidenceMap)
                        recorder.submit(input) { [weak self] total,encodedFrame in
                            Task { @MainActor [weak self] in
                                guard let self,self.phase == .scanning,self.attempt==attempt else { return }
                                self.keyframeCount=total
                                if self.automaticPhotos.shouldSample(timestamp:encodedFrame.timestamp,transform:encodedFrame.cameraTransform) {
                                    self.automaticPhotos.append(encodedFrame)
                                    self.automaticPhotoCount=self.automaticPhotos.frames.count
                                }
                            }
                        }
                    } else if !hasDepth,self.automaticPhotos.shouldSample(timestamp:frame.timestamp,transform:transform) {
                        let input=ScanFrameInput(buffer:frame.capturedImage,timestamp:frame.timestamp,transform:transform,
                            intrinsics:intrinsics,rotation:rotation,
                            temperature:frame.lightEstimate.map { Double($0.ambientColorTemperature) },
                            depth:frame.sceneDepth?.depthMap,confidence:frame.sceneDepth?.confidenceMap)
                        let encoded=await Task.detached(priority:.utility) { ScanFrameEncoder.encode(input,textureDetail:true) }.value
                        guard !Task.isCancelled,self.phase == .scanning,self.attempt==attempt else { return }
                        if let encoded { self.automaticPhotos.append(encoded);self.automaticPhotoCount=self.automaticPhotos.frames.count }
                    }
                }
                do { try await Task.sleep(nanoseconds:100_000_000) } catch { return }
            }
        }
        coverageSampling=Task { [weak self] in
            while !Task.isCancelled {
                guard let self,self.phase == .scanning,self.attempt==attempt else { return }
                if let frame=self.session.currentFrame,case .normal=frame.camera.trackingState {
                    let viewport=self.captureView?.bounds.size ?? .zero
                    if viewport.width>0,viewport.height>0 {
                        let t=frame.camera.transform,k=frame.camera.intrinsics
                        let transform=(0..<4).flatMap { c in (0..<4).map { Double(t[c][$0]) } }
                        let orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation ?? .portrait
                        let display=frame.displayTransform(for:orientation,viewportSize:viewport).inverted()
                        let photos=self.automaticPhotos.frames
                        let input=ScanFrameInput(buffer:frame.capturedImage,timestamp:frame.timestamp,transform:transform,intrinsics:(0..<3).flatMap { c in (0..<3).map { Double(k[c][$0]) } },rotation:0,temperature:nil,depth:frame.sceneDepth?.depthMap,confidence:frame.sceneDepth?.confidenceMap)
                        let columns=min(40,max(1,Int(viewport.width/16))),rows=min(80,max(1,Int(viewport.height/16)))
                        let tiles=await Task.detached(priority:.utility) {
                            guard let depth=ScanFrameEncoder.referenceDepth(depth:input.depth,confidence:input.confidence) else { return [HomeScanCoverageTile]() }
                            return HomeScanPhotoCoverage.tiles(depth:depth,transform:input.transform,intrinsics:input.intrinsics,nativeWidth:CVPixelBufferGetWidth(input.buffer),nativeHeight:CVPixelBufferGetHeight(input.buffer),displayToImage:display,columns:columns,rows:rows,photos:photos)
                        }.value
                        guard !Task.isCancelled,self.phase == .scanning,self.attempt==attempt else { return }
                        self.photoCoverage=tiles
                    }
                } else { self.photoCoverage=[] }
                do { try await Task.sleep(nanoseconds:600_000_000) } catch { return }
            }
        }
    }
    fileprivate func guide(_ instruction:String?,attempt:UUID) {
        guard self.attempt==attempt,phase == .scanning else { return }
        photoHint=instruction ?? "慢慢走动，带过门窗、家具和墙画。"
    }
    func preview() {
        guard canPreview,let draft,!busy,phase != .scanning else { return }
        if draft.modelDigest != nil { modelURL=files.directory(draft.id).appendingPathComponent("structure.usdz");phase = .review;return }
        phase = .processing;error=nil
        let rooms=self.rooms,files=self.files
        job=Task { [weak self] in
            let temporary=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".usdz")
            defer { try? FileManager.default.removeItem(at:temporary) }
            do {
                let structure=try await StructureBuilder(options:.beautifyObjects).capturedStructure(from:rooms)
                let (bytes,geometry)=try await Task.detached(priority:.userInitiated) {
                    try structure.export(to:temporary,exportOptions:.parametric)
                    return try (Data(contentsOf:temporary),JSONEncoder().encode(structure))
                }.value
                guard let self,!Task.isCancelled,self.phase == .processing else { return }
                let saved=try await Task.detached(priority:.userInitiated) {
                    try files.saveModel(bytes,draft:draft,mergedStructure:geometry)
                }.value
                guard !Task.isCancelled,self.phase == .processing else { return }
                self.draft=saved
                // Keep the stopped RoomPlan view/session alive while photos reuse its coordinates.
                self.captureView?.captureSession.delegate=nil;self.delegate=nil
                self.modelURL=files.directory(draft.id).appendingPathComponent("structure.usdz");self.phase = .review;self.releaseScreen();self.readRecent()
            } catch {
                guard let self,!Task.isCancelled else { return }
                self.error=error.localizedDescription;self.endSession()
            }
        }
    }
    func open(_ value:HomeStructureDraft) {
        guard phase == .idle || phase == .ended || phase == .review else { return }
        endSession();rooms=[];draft=nil;modelURL=nil;checkpoint=nil;checkpointHint=nil;phase = .processing;error=nil
        let files=self.files
        job=Task { [weak self] in
            do {
                let (verified,loaded,point)=try await Task.detached(priority:.userInitiated) {
                    let verified=try files.load(value.id)
                    let loaded=try verified.rooms.map { try JSONDecoder().decode(CapturedRoom.self,from:files.read(files.directory(value.id).appendingPathComponent($0.filename),limit:20_000_000)) }
                    // A broken optional map must not hide independently saved room data.
                    let point=try? HomeCaptureCheckpointFiles(capture:files).load(draft:verified)
                    return (verified,loaded,point)
                }.value
                guard let self,!Task.isCancelled else { return }
                self.id=verified.id;self.coordinateID=verified.coordinateSessionID;self.rooms=loaded;self.draft=verified;self.checkpoint=point
                self.modelURL=verified.modelDigest==nil ? nil:files.directory(value.id).appendingPathComponent("structure.usdz");self.phase = .review
                if point==nil { self.checkpointHint="这份草稿没有可验证的定位恢复点，仍可核对户型和补充外观参考。" }
            } catch { guard let self,!Task.isCancelled else { return };self.error=error.localizedDescription;self.phase = .ended }
        }
    }
    private func scheduleCheckpoint() {
        mapRetry?.cancel()
        mapRetry=Task { [weak self] in
            for _ in 0..<6 {
                guard let self,!Task.isCancelled,self.trackingActive,let draft=self.draft else { return }
                if self.checkpoint?.rooms==draft.rooms { return }
                self.saveCheckpoint()
                do { try await Task.sleep(nanoseconds:5_000_000_000) } catch { return }
            }
        }
    }
    private func saveCheckpoint() {
        guard mapToken==nil,trackingActive,let draft,let frame=session.currentFrame,
              case .normal=frame.camera.trackingState,
              frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending else {
            if checkpoint==nil { checkpointHint="房间已保存。定位资料充足后会自动留下恢复点，当前可继续下一间。" };return
        }
        let token=UUID(),date=Date(),files=self.files
        mapToken=token
        let orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation
        let rotation=orientation == .portrait ? 90:orientation == .portraitUpsideDown ? 270:orientation == .landscapeLeft ? 180:0
        let reference=HomeCaptureReferenceInput(buffer:frame.capturedImage)
        session.getCurrentWorldMap { [weak self] map,error in
            Task { @MainActor [weak self] in
                guard let self,self.mapToken==token else { return }
                guard error==nil,let map else { self.mapToken=nil;self.checkpointHint="房间已保存，定位恢复点暂未生成。";return }
                let anchor=ARAnchor(name:"HomeSceneRecovery/"+draft.id.uuidString+"/"+draft.coordinateSessionID.uuidString,transform:matrix_identity_float4x4)
                map.anchors.removeAll { $0.name?.hasPrefix("HomeSceneRecovery/")==true };map.anchors.append(anchor)
                self.mapJob=Task { [weak self] in
                    do {
                        let package=HomeCaptureMapPackage(map:map,buffer:reference.buffer)
                        let (data,image)=try await Task.detached(priority:.utility) {
                            let data=try NSKeyedArchiver.archivedData(withRootObject:package.map,requiringSecureCoding:true)
                            return (data,package.referenceJPEG())
                        }.value
                        guard let self,!Task.isCancelled,self.mapToken==token else { return }
                        let point=try await Task.detached(priority:.utility) { try HomeCaptureCheckpointFiles(capture:files).save(map:data,reference:image,draft:draft,anchorID:anchor.identifier,rotation:rotation,createdAt:date) }.value
                        guard !Task.isCancelled,self.mapToken==token else { return }
                        self.checkpoint=point;self.mapToken=nil;self.checkpointHint="已保存定位恢复点，下次可对准这里继续。"
                    } catch { guard let self,self.mapToken==token else { return };self.mapToken=nil;self.checkpointHint="房间已保存，定位恢复点暂未生成。原资料保持。" }
                }
            }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds:8_000_000_000)
            guard let self,self.mapToken==token else { return }
            self.mapToken=nil;self.checkpointHint="定位恢复点保存超时，已完成的房间仍保留。"
        }
    }
    func recover() {
        guard canRecover,let draft else { return }
        recoveryTask?.cancel();holdScreen();phase = .starting;error=nil
        recoveryTask=Task { [weak self] in
            do {
                guard await AVCaptureDevice.requestAccess(for:.video) else { throw HomeCaptureRecoveryFailure.camera }
                guard let self,!Task.isCancelled,UIApplication.shared.applicationState != .background else { return }
                let files=self.files
                let (point,data)=try await Task.detached(priority:.userInitiated) {
                    let storage=HomeCaptureCheckpointFiles(capture:files)
                    guard let point=try storage.load(draft:draft) else { throw HomeCaptureRecoveryFailure.map }
                    return (point,try files.read(storage.worldMapURL(point),limit:25_000_000))
                }.value
                guard !Task.isCancelled else { return }
                guard let map=try NSKeyedUnarchiver.unarchivedObject(ofClass:ARWorldMap.self,from:data),map.anchors.count<=10_000,
                      map.anchors.contains(where:{ $0.identifier==point.anchorID && $0.name==point.anchorName }) else { throw HomeCaptureRecoveryFailure.map }
                // RoomCaptureView owns its original session. Never reuse that view with a new map/session.
                self.captureView?.captureSession.delegate=nil;self.captureView?.captureSession.stop(pauseARSession:true)
                self.captureView=nil;self.captureViewMounted=false;self.roomCaptureRunning=false;self.delegate=nil;self.attempt=nil;self.session.pause()
                self.session=ARSession();let configuration=ARWorldTrackingConfiguration();configuration.initialWorldMap=map
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics.insert(.sceneDepth) }
                self.session.run(configuration,options:[.resetTracking,.removeExistingAnchors]);self.phase = .recovering
                var gate=HomeRelocalizationGate();let started=ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled,ProcessInfo.processInfo.systemUptime-started<60 {
                    guard self.phase == .recovering else { return }
                    if let frame=self.session.currentFrame {
                        let tracking:HomeRelocalizationGate.Tracking
                        switch frame.camera.trackingState { case .normal:tracking = .normal;case .limited(.relocalizing):tracking = .relocalizing;default:tracking = .limited }
                        let marker=frame.anchors.contains { $0.identifier==point.anchorID && $0.name==point.anchorName }
                        if gate.observe(timestamp:frame.timestamp,now:ProcessInfo.processInfo.systemUptime,tracking:tracking,markerFound:marker) {
                            self.trackingActive=true;self.phase = .betweenRooms;self.error=nil;self.checkpointHint="已找回原来的位置，可以继续下一间或查看户型。";return
                        }
                    }
                    try await Task.sleep(nanoseconds:200_000_000)
                }
                if !Task.isCancelled { throw HomeCaptureRecoveryFailure.timeout }
            } catch {
                guard let self,!Task.isCancelled else { return }
                self.session.pause();self.trackingActive=false;self.phase = .review;self.releaseScreen();self.error=error.localizedDescription
            }
        }
    }
    func endSession() {
        phase = .ended;job?.cancel();job=nil;deadline?.cancel();deadline=nil
        recoveryTask?.cancel();recoveryTask=nil;mapRetry?.cancel();mapRetry=nil;mapJob?.cancel();mapJob=nil;mapToken=nil
        photoSampling?.cancel();photoSampling=nil;coverageSampling?.cancel();coverageSampling=nil
        keyframeRecorder?.discard();keyframeRecorder=nil
        attempt=nil;trackingActive=false;livePreviewActive=false;captureViewMounted=false;roomCaptureRunning=false
        captureView?.captureSession.delegate=nil;captureView?.captureSession.stop(pauseARSession:true)
        session.pause();captureView=nil;delegate=nil;releaseScreen()
    }
    private func holdScreen() {
        guard !holdsScreen else { return }
        previousIdleTimer=UIApplication.shared.isIdleTimerDisabled;UIApplication.shared.isIdleTimerDisabled=true;holdsScreen=true
    }
    private func releaseScreen() {
        guard holdsScreen else { return }
        UIApplication.shared.isIdleTimerDisabled=previousIdleTimer;holdsScreen=false
    }
}
private enum HomeCaptureRecoveryFailure:LocalizedError {
    case camera,map,timeout
    var errorDescription:String? {
        switch self {
        case .camera:return "请在系统设置允许相机访问，再恢复扫描定位。"
        case .map:return "定位资料无法验证，未把新扫描接入原户型。原房间和照片仍可查看。"
        case .timeout:return "暂时没找回原位置。回到参考图中的房间、保持光线充足后再试；原户型没有改变。"
        }
    }
}
private struct HomeCaptureMapPackage:@unchecked Sendable {
    let map:ARWorldMap
    let buffer:CVPixelBuffer
    func referenceJPEG()->Data? {
        let image=CIImage(cvPixelBuffer:buffer),scale=min(1,640/max(image.extent.width,image.extent.height)),context=CIContext(options:[.cacheIntermediates:false])
        let resized=image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        guard let cg=context.createCGImage(resized,from:resized.extent) else { return nil }
        let data=NSMutableData()
        guard let output=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else { return nil }
        CGImageDestinationAddImage(output,cg,[kCGImageDestinationLossyCompressionQuality:0.75] as CFDictionary)
        return CGImageDestinationFinalize(output) && data.length<=500_000 ? data as Data:nil
    }
}
private struct HomeCaptureReferenceInput:@unchecked Sendable { let buffer:CVPixelBuffer }
private final class HomeStructureCaptureDelegate:NSObject,RoomCaptureSessionDelegate {
    weak var owner:HomeStructureCapture?
    let attempt:UUID
    init(owner:HomeStructureCapture,attempt:UUID) { self.owner=owner;self.attempt=attempt }
    func captureSession(_ session:RoomCaptureSession,didProvide instruction:RoomCaptureSession.Instruction) {
        let hint:String?
        switch instruction {
        case .moveCloseToWall:hint="向墙面靠近一点，慢慢移动。"
        case .moveAwayFromWall:hint="离墙面稍远一点，让门窗进入画面。"
        case .slowDown:hint="移动慢一点，让轮廓和照片更清楚。"
        case .turnOnLight:hint="这里有些暗，请增加照明后继续。"
        case .lowTexture:hint="带过门窗或家具边缘，帮助识别位置。"
        case .normal:hint=nil
        @unknown default:hint=nil
        }
        Task { @MainActor [weak self] in guard let self else { return };self.owner?.guide(hint,attempt:self.attempt) }
    }
    func captureSession(_ session:RoomCaptureSession,didEndWith data:CapturedRoomData,error:Error?) {
        Task { @MainActor [weak self] in guard let self else { return };self.owner?.ended(attempt:self.attempt,data:data,error:error) }
    }
}
private struct HomeStructureCamera:UIViewRepresentable {
    let view:RoomCaptureView
    let onMount:@MainActor () -> Void
    func makeUIView(context:Context)->HomeStructureCameraHost { HomeStructureCameraHost(view:view,onMount:onMount) }
    func updateUIView(_ uiView:HomeStructureCameraHost,context:Context) {}
}
private final class HomeStructureCameraHost:UIView {
    private let captureView:RoomCaptureView
    private var onMount:(@MainActor () -> Void)?
    init(view:RoomCaptureView,onMount:@escaping @MainActor () -> Void) {
        self.captureView=view;self.onMount=onMount
        super.init(frame:.zero)
        captureView.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        addSubview(captureView)
    }
    required init?(coder:NSCoder) { fatalError("Use init(view:onMount:)") }
    override func layoutSubviews() {
        super.layoutSubviews()
        captureView.frame=bounds
        guard window != nil,!bounds.isEmpty,let onMount else { return }
        self.onMount=nil
        Task { @MainActor in onMount() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}
private struct HomeScanPhotoCoverageGrid:View {
    let tiles:[HomeScanCoverageTile]
    var body:some View {
        Canvas { context,size in
            var paths=[Path(),Path(),Path()]
            for tile in tiles { paths[tile.state].addRect(.init(x:tile.x*size.width,y:tile.y*size.height,width:tile.width*size.width,height:tile.height*size.height)) }
            for (index,color) in [Color.orange,Color.cyan,Color.green].enumerated() { context.stroke(paths[index],with:.color(color.opacity(0.6)),lineWidth:0.5) }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
struct HomeStructureCaptureScreen:View {
    var onModelAdopted:(()->Void)?=nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var capture=HomeStructureCapture()
    @StateObject private var camera=ViewerCameraControls()
    @State private var closing=false
    @State private var reviewing:HomeStructureDraft?
    var body:some View {
        NavigationStack {
            VStack(spacing:18) {
                if let view=capture.captureView,capture.phase == .scanning || capture.phase == .processing || capture.phase == .betweenRooms {
                    ZStack {
                        HomeStructureCamera(view:view) { capture.runMountedRoomCapture(view) }
                        if let live=capture.livePreviewSession {
                            HomeLiveFrameView(session:live).allowsHitTesting(false)
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                        .overlay { if capture.phase == .scanning { HomeScanPhotoCoverageGrid(tiles:capture.photoCoverage) } }
                } else if let live=capture.livePreviewSession {
                    HomeLiveFrameView(session:live).frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if let session=capture.recoverySession {
                    HomeLiveFrameView(session:session).frame(maxWidth:.infinity,maxHeight:.infinity)
                        .overlay(alignment:.topLeading) {
                            if capture.phase == .recovering,let point=capture.checkpoint,let url=capture.checkpointFiles.referenceURL(point),let image=UIImage(contentsOfFile:url.path),let cg=image.cgImage {
                                let rotation=point.displayRotation
                                Image(uiImage:UIImage(cgImage:cg,scale:1,orientation:rotation==90 ? .right:rotation==180 ? .down:rotation==270 ? .left:.up)).resizable().scaledToFit().frame(width:150,height:120).padding(8).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)).padding()
                            }
                        }
                } else if let url=capture.modelURL,reviewing==nil {
                    RoomViewer(modelURL:url,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ _ in },cameraControls:camera,onLoading:{ busy,_ in if !busy { camera.send(.frame(nil,.oblique)) } },renderStyle:.original,cutawayWalls:true)
                        .frame(minHeight:300,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:24))
                } else { introduction }
                if let error=capture.error { Text(error).font(.callout).foregroundStyle(.secondary).padding(.horizontal) }
                actions.padding(.horizontal,24).padding(.bottom,16)
            }.background(HomeShellStyle.canvas.ignoresSafeArea()).navigationTitle("扫描户型").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { closing=true } } }
                .confirmationDialog("保留已完成的户型草稿并关闭？",isPresented:$closing,titleVisibility:.visible) {
                    Button("保留草稿并关闭") { capture.endSession();dismiss() }
                    Button("继续当前步骤",role:.cancel) {}
                } message:{ Text("尚未完成的当前房间不会保存。原小屋、照片和设备绑定保持不变。") }
                .interactiveDismissDisabled()
                .sheet(item:$reviewing) { draft in HomeFloorReviewScreen(files:capture.files,draft:draft,photoSession:capture.sessionForPhotos,stopPositioning:capture.stopPhotoTracking,onModelAdopted:onModelAdopted) }
                .task { capture.readRecent() }
                .onChange(of:scenePhase) { _,phase in if phase == .background { capture.endSession() } }
                .onDisappear { if reviewing==nil { capture.endSession() } }
        }
    }
    private var introduction:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                Image(systemName:"viewfinder").font(.system(size:54,weight:.ultraLight)).foregroundStyle(HomeShellStyle.accent)
                Text("先留下家的骨架").font(.largeTitle.bold())
                Text("每次扫描一间房，沿门口走向相邻房间继续。需要暂停时保留草稿，下次对准已保存的位置恢复定位。") .font(.title3)
                Text("扫描同时自动留下实物照片和方位，供 AI 理解颜色与款式。核对户型后即可准备方案，手动拍照是可选补充。") .foregroundStyle(.secondary)
                if !capture.recent.isEmpty {
                    Text("已保存草稿").font(.headline)
                    ForEach(capture.recent) { draft in Button { capture.open(draft) } label:{ HStack { Label("\(draft.rooms.count) 个房间",systemImage:"square.stack.3d.up");Spacer();Text(draft.createdAt,style:.date) } } }
                }
            }.padding(24).frame(maxWidth:700)
        }.frame(maxWidth:.infinity)
    }
    @ViewBuilder private var actions:some View {
        if capture.phase == .recovering {
            ProgressView("正在找回原来的位置…")
            Text("回到上次扫过的房间，对准参考图里的位置，慢慢移动手机。定位成功后才会接着扫描，不会自动保存新房间。") .font(.callout).foregroundStyle(.secondary)
            Button("保留草稿，稍后再试") { capture.endSession() }
        }
        else if capture.busy { ProgressView(capture.phase == .starting ? capture.startupHint:"正在整理户型…") }
        else if capture.phase == .idle { Button("开始扫描",action:capture.start).buttonStyle(.borderedProminent).controlSize(.large) }
        else if capture.phase == .scanning {
            VStack(spacing:10) {
                Text(capture.photoHint).font(.callout)
                Label(capture.keyframeCount>0
                      ? "已留存 \(capture.keyframeCount) 个深度关键帧"
                      : (capture.automaticPhotoCount>=24 ? "已选 24 个视角 · 持续更新":"已留存 \(capture.automaticPhotoCount) 个视角"),
                      systemImage:"camera.fill")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if !capture.photoCoverage.isEmpty {
                    HStack(spacing:16) {
                        Label("待确认",systemImage:"circle.fill").foregroundStyle(.orange)
                        Label("形状",systemImage:"circle.fill").foregroundStyle(.cyan)
                        Label("照片",systemImage:"circle.fill").foregroundStyle(.green)
                    }.font(.caption2).accessibilityElement(children:.combine)
                }
                Button("完成这间房",action:capture.finishRoom).buttonStyle(.borderedProminent).controlSize(.large)
            }
        } else if capture.phase == .betweenRooms {
            Text("已保存 \(capture.draft?.rooms.count ?? 0) 间。前往相邻房间后继续。") .font(.callout)
            if let hint=capture.checkpointHint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            HStack { Button("继续下一间",action:capture.start).buttonStyle(.bordered);Button("查看户型草稿",action:capture.preview).buttonStyle(.borderedProminent) }
        } else if capture.phase == .review {
            Text("这里显示扫描结构。核对户型后，自动采集的照片将用于准备 AI 方案；无需另走一轮拍照。") .font(.callout).foregroundStyle(.secondary)
            Button("核对户型，准备方案") { reviewing=capture.draft }.buttonStyle(.borderedProminent).controlSize(.large)
            if capture.canRecover { Button("恢复扫描定位",action:capture.recover) }
            if let hint=capture.checkpointHint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            Button("保留并关闭") { capture.endSession();dismiss() }
        } else {
            Text("扫描已暂停，已完成的房间保留。恢复定位后可以接着扫相邻房间；也可以先查看已有户型。") .font(.callout).foregroundStyle(.secondary)
            if capture.canRecover { Button("恢复扫描定位",action:capture.recover).buttonStyle(.borderedProminent) }
            if capture.canPreview { Button("整理已保存房间",action:capture.preview).buttonStyle(.borderedProminent) }
            if capture.draft==nil { Button("重新开始扫描",action:capture.startFreshAfterInterruption).buttonStyle(.borderedProminent) }
        }
    }
}
#endif

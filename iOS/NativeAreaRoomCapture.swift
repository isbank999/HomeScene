#if os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI
import RealityKit
import AVFoundation

@MainActor enum NativeAreaRoomControllerSupported {
    static var value:Bool { if #available(iOS 18.0,*) { return ObjectCaptureSession.isSupported && SystemNativeRoomEngine.supported };return false }
}

@available(iOS 18.0,*)
@MainActor final class NativeAreaRoomController:ObservableObject {
    @Published var capture:ObjectCaptureSession?
    @Published var job:NativeAreaCaptureJob?
    @Published var draft:SceneStore?
    @Published var busy=false
    @Published var progress=0.0
    @Published var count=0
    @Published var status="缓慢换位置，采集家具、墙画和地面"
    @Published var error:String?
    @Published var feedbackRevision=0
    @Published var viewpoints:NativeAreaViewpointSummary?
    @Published var baselineDraft:SceneStore?
    @Published var preparingSupplement=false
    private var viewpointSamples=NativeAreaViewpoints()
    private let root:URL,scene:SceneStore,replacing:Bool
    private var captureTask:Task<Void,Never>?,shotsTask:Task<Void,Never>?,processingTask:Task<Void,Never>?
    private var feedbackTask:Task<Void,Never>?,trackingTask:Task<Void,Never>?
    private var startupTask:Task<Void,Never>?
    private var startupGate=NativeAreaStartupGate()
    private var previewMounted=false
    private var autoReconstruct=true,closed=false,discardRequested=false
    private var idleBefore=false,idleHeld=false
    private var backgroundToken:UIBackgroundTaskIdentifier = .invalid
    static let emptySceneID=UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
    var supported:Bool { ObjectCaptureSession.isSupported && SystemNativeRoomEngine.supported }
    var hasDraft:Bool { draft?.modelURL != nil }
    var canSupplement:Bool { hasDraft && !busy && capture==nil && job?.phase == .ready && job?.supplement==nil && (6...112).contains(count) }
    var captureHint:String {
        if job?.supplement != nil,count<8 { return "先扫一段原先清楚的椅面和地板，再放低手机扫椅底；保持物品位置不变" }
        return viewpoints?.needsSideViews==true ? NativeAreaViewpointSummary.captureHint:"缓慢换位置，先扫家具正面，再放低手机扫椅底、桌下和地面"
    }
    init(scene:SceneStore,replacing:Bool) {
        self.scene=scene;self.replacing=replacing
        root=scene.directory.appendingPathComponent(".area-captures")
        let id=scene.modelURL==nil ? Self.emptySceneID:scene.document.id
        if let saved=NativeAreaCaptureJob.latest(in:root,sceneID:id,replacing:replacing) {
            job=saved;count=saved.imageCount;viewpoints=saved.viewpointSummary
            if saved.supplement != nil { baselineDraft=SceneStore(directory:saved.directory(in:root).appendingPathComponent("baseline"),createDirectory:false) }
            let store=SceneStore(directory:saved.directory(in:root).appendingPathComponent("draft"),createDirectory:false)
            if saved.phase == .ready,store.modelURL != nil { draft=store;status=saved.detailFallback==true ? "基础模型已保留；细节增强暂未完成，请先检查结果":"上次生成的草稿已保留" }
            else { status="上次采集已保留，可以继续生成" }
        }
    }
    func start(supplementing:Bool=false)async {
        guard supported,!busy,capture==nil,(job==nil || supplementing && canSupplement) else { return }
        let parent=supplementing ? job:nil
        busy=true;preparingSupplement=parent != nil;error=nil
        defer { preparingSupplement=false;if capture==nil { busy=false } }
        if parent != nil { status="正在保留原稿，准备补扫…" }
        guard await AVCaptureDevice.requestAccess(for:.video) else { error="请在系统设置中允许 HomeScene 使用相机";return }
        guard !Task.isCancelled,!closed,UIApplication.shared.applicationState != .background else { return }
        do {
            let capacity=try root.deletingLastPathComponent().resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            guard capacity.map({ $0>=1_200_000_000 }) ?? true else { error="可用储存空间不足，请先留出约1.2GB再扫描；已有房间和采集保留。";return }
            let id=scene.modelURL==nil ? Self.emptySceneID:scene.document.id
            let job:NativeAreaCaptureJob
            if let parent {
                let root=self.root
                let worker=Task.detached { try NativeAreaSupplementSeed.create(from:parent,in:root) }
                job=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                guard !closed,!Task.isCancelled,UIApplication.shared.applicationState == .active else { try? FileManager.default.removeItem(at:job.directory(in:root));throw CancellationError() }
                baselineDraft=SceneStore(directory:job.directory(in:root).appendingPathComponent("baseline"),createDirectory:false)
            } else { baselineDraft=nil;job=try NativeAreaCaptureJob.create(in:root,sceneID:id,revision:scene.modelURL==nil ? nil:scene.rescanRevision,replacing:replacing) }
            draft=nil
            self.job=job;count=0;viewpoints=nil;viewpointSamples=NativeAreaViewpoints();autoReconstruct=true;startupGate=NativeAreaStartupGate();previewMounted=false
            startupTrace("session-created")
            let session=ObjectCaptureSession();capture=session;holdScreen()
            var config=ObjectCaptureSession.Configuration();config.isOverCaptureEnabled=false
            config.checkpointDirectory=job.directory(in:root).appendingPathComponent("checkpoints")
            captureTask=Task { [self,session] in
                for await state in session.stateUpdates {
                    switch state {
                    case .initializing:status="正在启动相机…"
                    case .ready:
                        guard !closed else { session.cancel();continue }
                        status="相机正在准备，请缓慢移动并等待画面稳定"
                        startupTrace("session-ready")
                        waitForReadyPreview(session)
                    case .capturing:startupTrace("capture-confirmed");startupTask?.cancel();startupTask=nil;busy=false;status="缓慢换位置，按覆盖提示补扫；不要只站在原地转圈"
                    case .finishing:busy=true;status="正在保留本次原始采集…"
                    case .completed:
                        count=session.numberOfShotsTaken;capture=nil;shotsTask?.cancel();shotsTask=nil;feedbackTask?.cancel();trackingTask?.cancel();busy=false
                        setPhase(.captured);releaseScreen();endBackgroundGrace()
                        if autoReconstruct,!closed,UIApplication.shared.applicationState != .background { generate() }
                        else { status="采集已保留，返回后可以继续生成";removeIfDiscarded() }
                        return
                    case .failed(let failure):
                        startupGate.cancel();startupTask?.cancel();startupTask=nil
                        capture=nil;shotsTask?.cancel();shotsTask=nil;feedbackTask?.cancel();trackingTask?.cancel();busy=false;setPhase(.interrupted)
                        error="采集已停止，已有资料保留："+failure.localizedDescription;releaseScreen();endBackgroundGrace();removeIfDiscarded();return
                    default:break
                    }
                }
            }
            shotsTask=Task { [self,session] in
                for await shots in session.numberOfShotsTakenUpdates {
                    guard !Task.isCancelled else { return };count=shots;self.job?.imageCount=shots
                    if shots%5==0 { try? self.job?.save(in:root) }
                    // Check every photo. Reserve three maximum-sized photos for
                    // the SDK writer instead of stopping after only ~16 shots.
                    if let job=self.job {
                        let images=job.directory(in:root).appendingPathComponent("images")
                        let previous=viewpointSamples
                        let worker=Task.detached {
                            (bytes:Self.imageBytes(images),views:try? NativeAreaViewpoints.read(images:images,previous:previous,maximumNewSamples:3))
                        }
                        let measurement=await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
                        guard !Task.isCancelled,self.capture === session else { return }
                        if let views=measurement.views { viewpointSamples=views;viewpoints=views.summary }
                        let oldCount=job.supplement?.imageCount ?? 0,oldBytes=job.supplement?.rawBytes ?? 0
                        if NativeAreaCaptureBudget.mustStop(shots:shots+oldCount,sdkMaximum:session.maximumNumberOfInputImages,rawBytes:measurement.bytes+oldBytes),session.state == .capturing {
                            self.job?.stopReason = .resourceLimit
                            status="达到本次采集容量，正在保留资料；这不代表房间已扫完整"
                            startupTrace("resource-limit shots=\(shots) bytes=\(measurement.bytes)")
                            session.finish()
                        }
                    }
                }
            }
            feedbackTask=Task { [self,session] in
                for await _ in session.feedbackUpdates { if Task.isCancelled { return };feedbackRevision+=1 }
            }
            trackingTask=Task { [self,session] in
                for await _ in session.cameraTrackingUpdates { if Task.isCancelled { return };feedbackRevision+=1 }
            }
            session.start(imagesDirectory:job.directory(in:root).appendingPathComponent("images"),configuration:config)
        } catch { self.error=error.localizedDescription;releaseScreen() }
    }
    func previewAttachment(_ attached:Bool,for session:ObjectCaptureSession) {
        guard capture === session else { return }
        previewMounted=attached
        startupTrace(attached ? "preview-attached":"preview-detached")
        if attached,session.state == .ready { waitForReadyPreview(session) }
    }
    private func waitForReadyPreview(_ session:ObjectCaptureSession) {
        guard startupTask==nil,!closed,!startupGate.issued,!startupGate.cancelled else { return }
        startupTask=Task { [self,session] in
            let began=ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled,capture === session,!closed {
                let state:NativeAreaStartupGate.State
                switch session.state { case .ready:state = .ready;case .initializing:state = .initializing;case .capturing:state = .capturing;default:state = .terminal }
                let now=ProcessInfo.processInfo.systemUptime
                if startupGate.sample(state:state,previewAttached:previewMounted,trackingNormal:session.cameraTracking == .normal,
                                      foreground:UIApplication.shared.applicationState == .active,now:now) {
                    // Re-read current SDK state; never act on a queued .ready event.
                    guard capture === session,session.state == .ready,!closed else { return }
                    startupTrace("start-capturing view=attached tracking=normal")
                    session.startCapturing();return
                }
                if state == .terminal || state == .capturing { return }
                if now-began>20 {
                    startupGate.cancel();startupTrace("startup-timeout")
                    error="相机跟踪暂未就绪，请关闭后重新开始；原房间保留。"
                    session.cancel();return
                }
                try? await Task.sleep(nanoseconds:100_000_000)
            }
        }
    }
    private func startupTrace(_ event:String) {
        guard let job else { return }
        let line=Data(("\(Date().timeIntervalSince1970) \(event)\n").utf8)
        let file=job.directory(in:root).appendingPathComponent("startup.log")
        if let handle=try? FileHandle(forWritingTo:file) { defer { try? handle.close() };_=try? handle.seekToEnd();try? handle.write(contentsOf:line) }
        else { try? line.write(to:file,options:.atomic) }
    }
    nonisolated private static func imageBytes(_ images:URL)->Int {
        let files=(try? FileManager.default.contentsOfDirectory(at:images,includingPropertiesForKeys:[.fileSizeKey],options:[])) ?? []
        return files.reduce(0) { $0+((try? $1.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) }
    }
    func inspectRetainedViews()async {
        guard let job,capture==nil,!busy,!closed else { return }
        if job.phase == .ready,let summary=job.viewpointSummary { viewpoints=summary;return }
        let id=job.id,images=job.directory(in:root).appendingPathComponent("images")
        let worker=Task.detached { try NativeAreaViewpoints.read(images:images) }
        let result=try? await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
        guard !Task.isCancelled,!closed,self.job?.id==id,capture==nil else { return }
        if let result { viewpointSamples=result;viewpoints=result.summary }
    }
    func finish() { guard capture?.state == .capturing,count>=12 else { return };job?.stopReason = .user;capture?.finish() }
    func generate() {
        guard !busy,capture==nil,let job,!closed else { return }
        busy=true;progress=0;error=nil;status="正在手机本机生成实景模型…";setPhase(.reconstructing);holdScreen()
        let directory=job.directory(in:root),draftDirectory=directory.appendingPathComponent("draft")
        processingTask=Task { [self] in
            defer { busy=false;releaseScreen();removeIfDiscarded() }
            do {
                let update:@Sendable (Double)->Void={ [weak self] value in
                    Task { @MainActor [weak self] in if self?.closed==false,value.isFinite { self?.progress=max(self?.progress ?? 0,min(1,value)) } }
                }
                let result:NativeAreaReconstructionResult
                if let seed=job.supplement {
                    result=try await NativeAreaReconstruction.supplement(baseModel:directory.appendingPathComponent("baseline").appendingPathComponent(seed.modelFile),expectedDigest:seed.modelDigest,added:directory.appendingPathComponent("images"),directory:draftDirectory,progress:update)
                } else { result=try await NativeAreaReconstruction.generate(images:directory.appendingPathComponent("images"),directory:draftDirectory,progress:update) }
                guard !Task.isCancelled,!closed else { result.export.discard();throw CancellationError() }
                let store=SceneStore(directory:draftDirectory)
                try store.installScan(modelFile:result.export.modelFile,captureRepresentation:.solidMesh)
                draft=store;count=result.inputViews;viewpoints=result.viewpoints;self.job?.viewpointSummary=result.viewpoints;self.job?.detailFallback=result.texture==nil || result.tiles?.status == .fallback;setPhase(.ready)
                status=self.job?.detailFallback==true ? "已生成基础模型；细节增强暂未完成，请先检查结果":"先转动检查模型，确认后才更新房间"
            } catch is CancellationError { setPhase(.interrupted);status="生成已停止，原始采集保留，可继续生成" }
            catch { setPhase(.interrupted);self.error=job.supplement != nil ? "补扫尚未与原稿可靠连接，原稿保留。请先重叠扫一段原先清楚的桌椅和地面，再降低手机补拍。\n"+error.localizedDescription:"未能完成生成："+error.localizedDescription+"。原始采集与原房间均保留。" }
        }
    }
    func stopGeneration() { processingTask?.cancel() }
    /// Finish the sensor writer, then keep its files. Never delete a directory
    /// while Object Capture or Photogrammetry may still be writing into it.
    func suspend(closing:Bool=false) {
        if closing { closed=true };autoReconstruct=false;processingTask?.cancel()
        startupGate.cancel();startupTask?.cancel();startupTask=nil
        if let session=capture {
            if session.state == .capturing { if job?.stopReason==nil { job?.stopReason = .background };beginBackgroundGrace();session.finish() }
            else if session.state != .finishing { session.cancel() }
        } else if busy,!preparingSupplement { setPhase(.interrupted) }
        releaseScreen()
    }
    func discard() {
        // During seeding, `job` still points at the parent. The async start
        // cleans up its own copied child when it notices `closed`.
        if preparingSupplement { closed=true;autoReconstruct=false;releaseScreen();return }
        discardRequested=true;suspend(closing:true)
        if capture==nil,!busy { removeIfDiscarded() }
    }
    func reset() {
        guard capture==nil,!busy,let job else { return }
        try? FileManager.default.removeItem(at:job.directory(in:root));self.job=nil;draft=nil;baselineDraft=nil;viewpoints=nil;viewpointSamples=NativeAreaViewpoints();count=0;error=nil;closed=false;discardRequested=false;previewMounted=false
    }
    func restart()async {
        guard capture==nil,!busy,let previous=job else { return }
        if previous.supplement != nil {
            do {
                let parent=try NativeAreaSupplementSeed.parent(of:previous,in:root)
                reset();job=parent;count=parent.imageCount
                draft=SceneStore(directory:parent.directory(in:root).appendingPathComponent("draft"),createDirectory:false)
                await start(supplementing:true)
            } catch { self.error="补扫前草稿暂不可用，本次采集保留："+error.localizedDescription }
        } else { reset();await start() }
    }
    func commit()throws {
        guard let job,let draft,!busy else { throw NativeRoomFailure.failed }
        try NativeAreaSceneCommit.apply(draft:draft,to:scene,job:job)
        // The verified committed USDZ now contains every original sensor image.
        discardRequested=true;closed=true;removeIfDiscarded()
    }
    private func setPhase(_ phase:NativeAreaCaptureJob.Phase) {
        job?.phase=phase;job?.imageCount=count
        do { try job?.save(in:root) } catch { self.error="采集记录未能写入，原始文件仍保留："+error.localizedDescription }
    }
    private func removeIfDiscarded() {
        guard discardRequested,capture==nil,!busy,let job else { return }
        try? FileManager.default.removeItem(at:job.directory(in:root))
    }
    private func holdScreen() { if !idleHeld { idleBefore=UIApplication.shared.isIdleTimerDisabled;UIApplication.shared.isIdleTimerDisabled=true;idleHeld=true } }
    private func releaseScreen() { if idleHeld { UIApplication.shared.isIdleTimerDisabled=idleBefore;idleHeld=false } }
    private func beginBackgroundGrace() {
        guard backgroundToken == .invalid else { return }
        backgroundToken=UIApplication.shared.beginBackgroundTask(withName:"FinishAreaCapture") { [weak self] in
            Task { @MainActor in self?.capture?.cancel();self?.endBackgroundGrace() }
        }
    }
    private func endBackgroundGrace() { if backgroundToken != .invalid { UIApplication.shared.endBackgroundTask(backgroundToken);backgroundToken = .invalid } }
}

@available(iOS 18.0,*)
struct NativeAreaRoomCaptureScreen:View {
    @ObservedObject var scene:SceneStore
    let replacing:Bool
    let onSaved:()->Void
    @StateObject private var model:NativeAreaRoomController
    @StateObject private var camera=ViewerCameraControls()
    @State private var original=false
    @State private var ready=false
    @State private var boundaryEdges:Int?
    @State private var closing=false
    @State private var restarting=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    init(scene:SceneStore,replacing:Bool,onSaved:@escaping ()->Void) {
        self.scene=scene;self.replacing=replacing;self.onSaved=onSaved
        _model=StateObject(wrappedValue:NativeAreaRoomController(scene:scene,replacing:replacing))
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:14) {
                if let draft=model.draft,draft.modelURL != nil {
                    let displayed=original ? (model.baselineDraft ?? scene):draft
                    RoomViewer(modelURL:displayed.modelURL,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ model.error=$0 },cameraControls:camera,onLoading:{ loading,failure in
                        ready = !loading && failure==nil && !original
                        if !loading,failure==nil { camera.send(.frame(nil,.oblique)) }
                    },renderStyle:.original,cutawayWalls:false,presentationLighting:.original,captureRepresentation:.solidMesh,showScanBoundary:!original,onScanBoundary:{ boundaryEdges=$0 })
                        .id(displayed.modelURL).clipShape(RoundedRectangle(cornerRadius:24))
                    if model.baselineDraft?.modelURL != nil || scene.modelURL != nil { Picker("对比",selection:$original) { Text(model.baselineDraft==nil ? "新实景模型":"补扫结果").tag(false);Text(model.baselineDraft==nil ? "原房间":"补扫前草稿").tag(true) }.pickerStyle(.segmented) }
                    if !original,(boundaryEdges ?? 0)>0 {
                        Label("橙线标出模型的开放边缘，请转动检查是否缺失。正常门洞也可能有边缘，不会自动封补。",systemImage:"viewfinder")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(model.viewpoints?.needsSideViews==true ? NativeAreaViewpointSummary.draftHint:(replacing ? "先查看家具、墙画和缺面。确认后备份并更新房间，设备位置需要复核。":"先转动检查结果，确认后才保存新房间。"))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.job?.stopReason == .resourceLimit {
                        Label("本次达到采集容量后停止，可能尚未覆盖整个房间。请检查缺面后再决定是否使用。",systemImage:"exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    Button("使用这个模型") { save() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || !ready || original)
                    if model.busy { ProgressView().controlSize(.small) }
                    if model.canSupplement { Button("补扫缺失处") { original=false;Task { await model.start(supplementing:true) } }.buttonStyle(.bordered).disabled(!ready || original) }
                } else if let capture=model.capture {
                    let _=model.feedbackRevision
                    ObjectCaptureView(session:capture).hideObjectReticle().clipShape(RoundedRectangle(cornerRadius:24))
                        .background(NativeAreaPreviewAttachment { attached in model.previewAttachment(attached,for:capture) })
                    Text("已采集 \(model.count) 张 · 不代表覆盖完整").font(.headline)
                    Text(feedback(capture)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("完成扫描") { model.finish() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || model.count<12)
                } else if model.busy {
                    Spacer();ProgressView(value:model.progress).frame(maxWidth:300)
                    Text("正在本机生成实景模型").font(.title3.bold())
                    Text("请保持应用在前台，完成后先查看草稿。\n停止后仍可用本次采集继续生成。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("停止生成") { model.stopGeneration() }.buttonStyle(.bordered);Spacer()
                } else {
                    Spacer();Image(systemName:"viewfinder").font(.system(size:64,weight:.light)).foregroundStyle(.tint)
                    Text(model.job==nil ? "把房间扫成实景":"上次采集已保留").font(.title2.bold())
                    Text(model.job?.supplement != nil ? "补扫和原稿保存在一起。先拍原来清楚的桌椅与地面，再放低手机补拍；原稿在确认采用前保留。":"约离表面 1–2 米，沿房间缓慢走动，让相邻画面重叠。先扫正面，再把手机放低，从侧面扫椅底、桌下和墙角。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.job != nil {
                        Button("继续生成") { model.generate() }.buttonStyle(.borderedProminent).controlSize(.large)
                        Button("重新扫描") { restarting=true }.buttonStyle(.bordered)
                    } else {
                        Button("开始扫描") { Task { await model.start() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.supported)
                    }
                    if !model.supported { Text("本机不支持原生区域扫描").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                }
                if let error=model.error { Text(error).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center) }
                Text(model.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(18).frame(minWidth:320,minHeight:450).navigationTitle("实景扫描")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { if model.job != nil { closing=true } else { dismiss() } } } }
            .confirmationDialog("关闭本次扫描？",isPresented:$closing,titleVisibility:.visible) {
                Button("保留采集，稍后继续") { model.suspend(closing:true);dismiss() }
                Button(model.job?.supplement != nil || model.preparingSupplement ? "放弃本次补扫":"放弃本次采集",role:.destructive) { model.discard();dismiss() }
                Button("继续查看",role:.cancel) {}
            } message: { Text(model.job?.supplement != nil || model.preparingSupplement ? "只处理本次补扫；补扫前草稿、当前房间和设备绑定保留。":"当前房间和设备绑定保持不变。") }
            .confirmationDialog("重新扫描这个区域？",isPresented:$restarting,titleVisibility:.visible) {
                Button(model.job?.supplement != nil ? "放弃本次补扫并重新补扫":"放弃本次采集并重新扫描",role:.destructive) { Task { await model.restart() } }
                Button("保留本次采集",role:.cancel) {}
            }
        }.interactiveDismissDisabled(model.job != nil || model.busy)
            .task { await model.inspectRetainedViews() }
            .onDisappear { model.suspend(closing:true) }
            .onChange(of:phase) { _,p in if p == .background { model.suspend() } }
    }
    private func feedback(_ session:ObjectCaptureSession)->String {
        if session.feedback.contains(.movingTooFast) { return "移动慢一点，让相邻画面充分重叠" }
        if session.feedback.contains(.environmentTooDark) || session.feedback.contains(.environmentLowLight) { return "请增加照明，避免阴影变化" }
        if session.feedback.contains(.objectTooClose) { return "退后一点，按画面提示调整距离" }
        if session.feedback.contains(.objectTooFar) { return "靠近要扫描的表面一些" }
        if session.feedback.contains(.overCapturing) { return "这个角度已经充分采集，换位置补扫" }
        switch session.cameraTracking {
        case .notAvailable:return "正在恢复跟踪，请缓慢移动"
        case .limited:return "跟踪暂不稳定，放慢并对准有纹理的表面"
        case .normal:return model.captureHint
        @unknown default:return "跟踪信息正在更新，请按画面提示缓慢移动"
        }
    }
    private func save() {
        guard ready,!original else { return }
        do { try model.commit();onSaved();dismiss() }
        catch { model.error="尚未更新，原房间保留："+error.localizedDescription }
    }
}
/// Reports actual window attachment and nonzero layout, after the SwiftUI
/// update finishes. The capture SDK owns the camera view itself.
private struct NativeAreaPreviewAttachment:UIViewRepresentable {
    let changed:(Bool)->Void
    func makeUIView(context:Context)->AttachmentView { let view=AttachmentView();view.isUserInteractionEnabled=false;view.changed=changed;return view }
    func updateUIView(_ view:AttachmentView,context:Context) { view.changed=changed;view.report() }
    final class AttachmentView:UIView {
        var changed:((Bool)->Void)?
        private var last:Bool?
        override func didMoveToWindow() { super.didMoveToWindow();report() }
        override func layoutSubviews() { super.layoutSubviews();report() }
        func report() {
            let attached=window != nil && bounds.width>1 && bounds.height>1
            guard last != attached else { return };last=attached
            DispatchQueue.main.async { [weak self] in self?.changed?(attached) }
        }
    }
}
#endif

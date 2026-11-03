#if !targetEnvironment(macCatalyst)
import SwiftUI
import RoomPlan
import AVFoundation
import ARKit

@MainActor
final class ScanController: ObservableObject {
    @Published private(set) var lifecycle = ScanLifecycle()
    @Published private(set) var view: UIView?
    @Published private(set) var solidTriangleCount=0
    @Published private(set) var solidColoredCount=0
    @Published private(set) var scanOverlayError:String?
    @Published private(set) var trackingStable=false
    private var live:LiveSolidSceneCapture?
    private var captureSession:RoomCaptureSession?
    private var arSession:ARSession?
    private var stoppedFrame:ARFrame?
    private var processing:Task<Void,Never>?
    private var lastQualitySample:Double = -100
    @Published var captureAppearance=true
    @Published private(set) var referenceFrameCount=0
    @Published private(set) var referenceHint="等待扫描开始"
    @Published private(set) var guidance="建议距墙面/家具约 0.5–3 米，先约 1–2 米开始；按系统提示调整。"
    @Published private(set) var systemGuidance=""
    @Published private(set) var quality=ScanQualityObservations()
    private var lastWarningTime:Double = -100
    private var references=ScanReferenceBuffer()
    private var textureFrames=ScanTextureBuffer()
    private var frameLoop:Task<Void,Never>?
    private var frameJob:Task<Void,Never>?
    private var encodingFrame=false
    private var delegate: ScanDelegate?
    private var deadline: Task<Void, Never>?
    let store: SceneStore
    init(store: SceneStore) { self.store = store }

    func start() {
        guard let attempt = lifecycle.begin(supported: RoomCaptureSession.isSupported && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) && (ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) || ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh))) else { return }
        Task { @MainActor [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.lifecycle.permit(attempt, allowed: allowed) else { return }
            guard UIApplication.shared.applicationState != .background else { self.interrupt(); return }
            self.discardView()
            let session=ARSession(),configuration=ARWorldTrackingConfiguration()
            configuration.sceneReconstruction=ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) ? .meshWithClassification:.mesh
            configuration.frameSemantics.insert(.sceneDepth)
            session.run(configuration)
            let live=LiveSolidSceneCapture(session:session)
            let capture=RoomCaptureSession(arSession:session)
            let delegate=ScanDelegate(owner:self,attempt:attempt)
            self.arSession=session;self.live=live;self.view=live.view;self.captureSession=capture;self.delegate=delegate
            self.solidTriangleCount=0;self.solidColoredCount=0;self.lastQualitySample = -100;self.scanOverlayError=nil;self.trackingStable=false
            capture.delegate=delegate
            capture.run(configuration:RoomCaptureSession.Configuration())
            self.references=ScanReferenceBuffer();self.referenceFrameCount=0;self.quality=ScanQualityObservations();self.systemGuidance="";self.lastWarningTime = -100
            self.startReferenceSampling(attempt)
        }
    }
    func stop() {
        guard let attempt = lifecycle.stop() else { return }
        stoppedFrame=arSession?.currentFrame
        stopReferenceSampling(clear:false)
        scheduleDeadline(attempt, seconds: 60)
        captureSession?.stop()
    }
    func cancel() {
        guard let attempt = lifecycle.attempt else { return }
        if lifecycle.fail(attempt, message: "本次扫描已取消") { deadline?.cancel(); discardView() }
    }
    func interrupt() {
        if lifecycle.interrupt() { deadline?.cancel(); discardView() }
    }
    func shutdown() {
        _ = lifecycle.interrupt()
        deadline?.cancel()
        discardView()
    }
    fileprivate func sessionEnded(_ attempt:UUID,data:CapturedRoomData,error:Error?) {
        guard lifecycle.attempt==attempt else { return }
        guard lifecycle.phase == .processing else { fail(attempt,"扫描提前结束，请重新扫描");return }
        if error != nil { finish(nil,attempt:attempt);return }
        processing=Task { @MainActor [weak self] in
            do {
                let room=try await RoomBuilder(options:.beautifyObjects).capturedRoom(from:data)
                guard !Task.isCancelled else { return }
                self?.finish(room,attempt:attempt)
            } catch { if !Task.isCancelled { self?.finish(nil,attempt:attempt) } }
        }
    }
    fileprivate func fail(_ attempt: UUID, _ message: String) {
        if lifecycle.fail(attempt, message: message) { deadline?.cancel(); discardView() }
    }
    private func discardView() {
        stopReferenceSampling(clear:true)
        processing?.cancel();processing=nil
        captureSession?.delegate=nil;captureSession?.stop();captureSession=nil
        arSession?.pause();arSession=nil
        stoppedFrame=nil
        live?.clear();live=nil
        view=nil;delegate=nil

    }
    private func stopReferenceSampling(clear:Bool) {
        frameLoop?.cancel();frameLoop=nil;frameJob?.cancel();frameJob=nil;encodingFrame=false
        if clear { references=ScanReferenceBuffer();textureFrames=ScanTextureBuffer();referenceFrameCount=0;referenceHint="本次临时参考已清空" }
        else { referenceHint="本次保留 \(references.frames.count) 张参考" }
    }
    private func startReferenceSampling(_ attempt:UUID) {
        // Poll currentFrame; never replace RoomPlan's ARSession delegate.
        frameLoop=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:250_000_000) } catch { return }
                guard let self,self.lifecycle.attempt == attempt,self.lifecycle.phase == .scanning else { return }
                self.sampleReference(attempt)
            }
        }
    }
    private func sampleReference(_ attempt:UUID) {
        guard let frame=arSession?.currentFrame else { referenceHint="等待相机画面";return }

        guard let configuration=arSession?.configuration as? ARWorldTrackingConfiguration,configuration.sceneReconstruction != [],configuration.frameSemantics.contains(.sceneDepth) else {
            fail(attempt,"实体表面或颜色采集未能启动，请重新开始扫描");return
        }
        if case .normal=frame.camera.trackingState { trackingStable=true } else { trackingStable=false }
        live?.update(frame:frame)
        solidTriangleCount=live?.triangleCount ?? 0;solidColoredCount=live?.coloredFaces ?? 0
        scanOverlayError=live?.displayError
        guard frame.timestamp-lastQualitySample>=0.9 else { return };lastQualitySample=frame.timestamp
        let matrix=frame.camera.transform
        let transform=(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } }

        let intrinsics=frame.camera.intrinsics
        let orientation=(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation
        let rotation:Int
        switch orientation { case .portrait:rotation=90;case .portraitUpsideDown:rotation=270;case .landscapeRight:rotation=180;default:rotation=0 }
        let tracking:Bool
        if case .normal=frame.camera.trackingState { tracking=true } else { tracking=false }
        let roll=ScanReferenceFrame.levelingDegrees(transform:transform,rotation:rotation)
        var distance:Double?
        if tracking,let session=arSession {
            let origin=SIMD3<Float>(matrix.columns.3.x,matrix.columns.3.y,matrix.columns.3.z)
            let forward = -SIMD3<Float>(matrix.columns.2.x,matrix.columns.2.y,matrix.columns.2.z)
            let query=ARRaycastQuery(origin:origin,direction:forward,allowing:.estimatedPlane,alignment:.any)
            if let hit=session.raycast(query).first {
                let p=hit.worldTransform.columns.3
                distance=Double(simd_distance(origin,SIMD3<Float>(p.x,p.y,p.z)))
            }
        }
        quality.observe(tracking:tracking,roll:roll,distance:distance)
        var issues:[String]=[]
        if !tracking { issues.append("跟踪不稳定，请放慢并对准有纹理、光线充足的区域") }
        if let roll,abs(roll) > 15 { issues.append("手机侧倾较大，请扶正；可正常仰俯扫地面/天花板") }
        if let distance {
            if distance < 0.5 { issues.append("距离过近，请适当后退") }
            if distance > 3 { issues.append("距离较远，请在安全范围内靠近") }
            guidance=String(format:"中心表面估算 %.1f 米 · 建议约 0.5–3 米",distance)
        } else { guidance="中心表面距离暂不可用 · 建议约 0.5–3 米，按系统提示调整" }
        if let roll { guidance += String(format:" · 侧倾 %.0f°",abs(roll)) }
        if !issues.isEmpty {
            guidance += "\n"+issues.joined(separator:"；")
            if frame.timestamp-lastWarningTime >= 8 {
                UINotificationFeedbackGenerator().notificationOccurred(.warning);lastWarningTime=frame.timestamp
            }
        }
        guard captureAppearance,!encodingFrame else { return }
        guard tracking else { referenceHint="等待跟踪稳定，请缓慢移动";return }
        let sampleReference=references.shouldSample(timestamp:frame.timestamp,transform:transform)
        let sampleTexture=textureFrames.shouldSample(timestamp:frame.timestamp,transform:transform)
        guard sampleReference || sampleTexture else { referenceHint="已记录此视角，请继续缓慢扫描";return }
        let input=ScanFrameInput(buffer:frame.capturedImage,timestamp:frame.timestamp,transform:transform,intrinsics:(0..<3).flatMap { c in (0..<3).map { Double(intrinsics[c][$0]) } },rotation:rotation,temperature:frame.lightEstimate.map { Double($0.ambientColorTemperature) },depth:frame.sceneDepth?.depthMap,confidence:frame.sceneDepth?.confidenceMap)
        encodingFrame=true;referenceHint="正在采集外观参考"
        frameJob=Task { @MainActor [weak self] in
            let result=await Task.detached(priority:.utility) {
                (reference:sampleReference ? ScanFrameEncoder.encode(input):nil,
                 texture:sampleTexture ? ScanFrameEncoder.encode(input,textureDetail:true):nil)
            }.value
            guard !Task.isCancelled,let self,self.lifecycle.attempt == attempt,self.lifecycle.phase == .scanning else { return }
            self.encodingFrame=false
            if let texture=result.texture { self.textureFrames.append(texture) }
            if let reference=result.reference {
                self.references.append(reference);self.referenceFrameCount=self.references.frames.count
                self.referenceHint=self.references.frames.last?.id == reference.id ? "已保留 \(self.referenceFrameCount) 张参考" : "参考校验未通过，将继续尝试"
            } else if result.texture != nil { self.referenceHint="已记录实物细节，请继续缓慢换位置" }
            else { self.referenceHint="本帧未能处理，将继续尝试" }
        }
    }
    fileprivate func instruction(_ instruction:RoomCaptureSession.Instruction,attempt:UUID) {
        guard lifecycle.attempt == attempt,lifecycle.phase == .scanning else { return }
        switch instruction {
        case .moveCloseToWall:systemGuidance="系统提示：请靠近墙面"
        case .moveAwayFromWall:systemGuidance="系统提示：请远离墙面"
        case .slowDown:systemGuidance="系统提示：移动过快，请放慢"
        case .turnOnLight:systemGuidance="系统提示：光线不足，请开灯"
        case .lowTexture:systemGuidance="系统提示：纹理不足，请对准有细节的区域"
        case .normal:systemGuidance=""
        @unknown default:systemGuidance="请按扫描画面中的系统引导调整"
        }
    }
    fileprivate func updateStructure(_ room:CapturedRoom,attempt:UUID) {
        guard lifecycle.attempt==attempt,lifecycle.phase == .scanning else { return }
        let surfaces=Array((room.walls+room.doors+room.windows+room.openings).prefix(128))
        let lines=surfaces.flatMap { ScanGuidanceGeometry.rectangle(transform:$0.transform,width:$0.dimensions.x,height:$0.dimensions.y) }
        live?.updateStructure(lines)
    }
    private func scheduleDeadline(_ attempt: UUID, seconds: Double) {
        deadline?.cancel()
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            guard let self,self.lifecycle.attempt==attempt else { return }
            if self.lifecycle.phase == .processing {
                self.processing?.cancel()
                self.finish(nil,attempt:attempt)
            } else { self.fail(attempt,"导出超时，请重试") }
        }
    }
    fileprivate func finish(_ room: CapturedRoom?, attempt: UUID) {
        guard lifecycle.beginExport(attempt) else { return }
        scheduleDeadline(attempt, seconds: 90)
        stopReferenceSampling(clear:false)
        let capture=captureAppearance ? ScanAppearanceCapture(sessionID:attempt,frames:references.frames) : nil
        let textures=captureAppearance ? textureFrames.frames:[]
        let geometry=room.map { ScanGeometry(room:$0) }
        let semanticRoom=geometry?.isValid == true ? room:nil
        let directory=store.directory
        processing=Task { @MainActor [weak self] in
            do {
                guard let self,self.lifecycle.attempt==attempt,let live=self.live else { return }
                let snapshot=try await live.freeze(frame:self.stoppedFrame)
                self.stoppedFrame=nil
                guard !Task.isCancelled,self.lifecycle.attempt==attempt,self.lifecycle.phase == .exporting else { return }
                guard let snapshot,snapshot.statistics.triangleCount>0 else { throw SolidScanCaptureFailure.noMesh }
                let export=Task.detached(priority:.userInitiated) {
                    try Task.checkCancellation()
                    let semantic=try semanticRoom.map { try JSONEncoder().encode($0) }
                    return try SolidScanExport.prepare(snapshot:snapshot,semanticJSON:semantic,directory:directory,referenceFrames:capture?.frames ?? [],textureFrames:textures)
                }
                let result=try await withTaskCancellationHandler {
                    try await export.value
                } onCancel: { export.cancel() }
                var installed=false
                defer { if !installed { result.discard() } }
                guard !Task.isCancelled,self.lifecycle.attempt == attempt, self.lifecycle.phase == .exporting else {
                    return
                }
                try self.store.installScan(modelFile:result.modelFile,geometry:result.hasSemanticRoom ? geometry:nil,scanCapture:capture,captureRepresentation:.solidMesh)
                installed=true
                self.deadline?.cancel()
                _ = self.lifecycle.saved(attempt,semanticRoom:result.hasSemanticRoom)
            } catch {
                if !Task.isCancelled { self?.fail(attempt, "导出或保存失败：\(error.localizedDescription)") }
            }
        }
    }
}

private enum SolidScanCaptureFailure:LocalizedError {
    case noMesh
    var errorDescription:String? { "没有获得有效实体表面，请移动到房间不同位置后重新扫描；原场景保留" }
}

/// A fresh proxy for each attempt identifies callbacks from retired sessions.
@objc(HomeSceneScanDelegate)
private final class ScanDelegate: NSObject, RoomCaptureSessionDelegate {
    private weak var owner: ScanController?
    private let attempt: UUID
    init(owner: ScanController, attempt: UUID) { self.owner = owner; self.attempt = attempt; super.init() }
    required init?(coder: NSCoder) { return nil }
    func encode(with coder: NSCoder) {}
    func captureSession(_ session:RoomCaptureSession,didProvide instruction:RoomCaptureSession.Instruction) {
        Task { @MainActor [weak owner,attempt] in owner?.instruction(instruction,attempt:attempt) }
    }
    func captureSession(_ session:RoomCaptureSession,didUpdate room:CapturedRoom) {
        Task { @MainActor [weak owner,attempt] in owner?.updateStructure(room,attempt:attempt) }
    }
    func captureSession(_ session:RoomCaptureSession,didAdd room:CapturedRoom) {
        Task { @MainActor [weak owner,attempt] in owner?.updateStructure(room,attempt:attempt) }
    }
    func captureSession(_ session:RoomCaptureSession,didChange room:CapturedRoom) {
        Task { @MainActor [weak owner,attempt] in owner?.updateStructure(room,attempt:attempt) }
    }
    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        Task { @MainActor [weak owner, attempt] in owner?.sessionEnded(attempt,data:data,error:error) }
    }
}
struct CaptureSurface: UIViewRepresentable {
    let captureView: UIView?
    func makeUIView(context: Context) -> UIView { UIView(frame: .zero) }
    func updateUIView(_ container: UIView, context: Context) {
        guard container.subviews.first !== captureView else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        if let captureView {
            captureView.frame = container.bounds
            captureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(captureView)
        }
    }
}
struct ScanScreen: View {
    @StateObject private var scanner: ScanController
    private let onSaved:(()->Void)?
    @State private var confirmingSave=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    init(store: SceneStore,onSaved:(()->Void)? = nil) { _scanner = StateObject(wrappedValue: ScanController(store: store));self.onSaved=onSaved }
    var body: some View {
        VStack(spacing:12) {
            HStack {
                Text("扫描你的家").font(.title2.bold())
                Spacer()
                Button(scanner.lifecycle.isBusy ? "取消":"关闭") {
                    if scanner.lifecycle.isBusy { scanner.cancel() }
                    else { dismiss() }
                }
            }.padding(.horizontal).padding(.top)
            VStack(spacing:8) {
                if scanner.view != nil { CaptureSurface(captureView:scanner.view).clipShape(RoundedRectangle(cornerRadius:22)) }
                else { ContentUnavailableView("把房间扫进来",systemImage:"viewfinder",description:Text("缓慢换位置，依次扫过家具、墙面和地面。")) }
                VStack(spacing:6) {
                    if scanner.solidTriangleCount>0 {
                        Text("已记录表面的采色：\(min(100,scanner.solidColoredCount*100/max(1,scanner.solidTriangleCount)))%").font(.subheadline.bold())
                    } else { Text(scanner.lifecycle.status).font(.subheadline.bold()) }
                    Text(scanner.systemGuidance.isEmpty ? scanner.guidance:scanner.systemGuidance)
                        .font(.caption).multilineTextAlignment(.center)
                    HStack(spacing:12) {
                        Label("已采色",systemImage:"circle.fill").foregroundStyle(.green)
                        Label("待补颜色",systemImage:"circle.fill").foregroundStyle(.orange)
                        Label("结构边线",systemImage:"line.diagonal").foregroundStyle(.cyan)
                    }.font(.caption2)
                    Text(scanner.lifecycle.phase == .scanning && !scanner.trackingStable ? "跟踪恢复中，网格暂时隐藏；请放慢并保持手机平稳。":"细网格仅作采集提示；没网格、背面与细杆需换位置检查。")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let error=scanner.scanOverlayError { Text(error).font(.caption).foregroundStyle(.orange) }
                }.padding(.horizontal,10).padding(.vertical,6).frame(maxWidth:.infinity)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            if scanner.lifecycle.needsSettings {
                Button("打开相机权限设置") { if let url=URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            }
            if scanner.lifecycle.canStart {
                Button(scanner.lifecycle.phase == .failed ? "重新扫描":"开始扫描") { scanner.start() }.buttonStyle(.borderedProminent).controlSize(.large)
            } else if scanner.lifecycle.phase == .scanning {
                Button("完成扫描") {
                    if scanner.solidColoredCount*2<scanner.solidTriangleCount { confirmingSave=true }
                    else { scanner.stop() }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(scanner.solidTriangleCount==0)
            } else if scanner.lifecycle.phase == .saved {
                Button("完成") { dismiss() }.buttonStyle(.borderedProminent).controlSize(.large)
                Text(scanner.lifecycle.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if scanner.lifecycle.isBusy { ProgressView(scanner.lifecycle.status) }
            if scanner.lifecycle.phase == .failed { Text(scanner.lifecycle.status).font(.caption).foregroundStyle(.orange).padding(.horizontal) }
            Text("扫到的形状和颜色一起保存；看不到的背面需要绕过去补扫。")
                .font(.caption).foregroundStyle(.secondary).padding(.bottom)
        }.padding(.horizontal,12)
        .alert("还有表面没采到颜色",isPresented:$confirmingSave) {
            Button("继续补扫",role:.cancel) {}
            Button("保留现有扫描") { scanner.stop() }
        } message: { Text("缓慢换位置并照亮房间，已扫到的模型会保留。") }
        .interactiveDismissDisabled(scanner.lifecycle.isBusy)
        .onChange(of: scenePhase) { _, phase in if phase == .background { scanner.interrupt() } }
        .onChange(of: scanner.lifecycle.phase) { _,phase in
            if phase == .saved,let onSaved { onSaved();dismiss() }
        }
        .onDisappear { scanner.shutdown() }
    }
}

/// Owns a private draft so cancellation or export failure cannot replace the current room.
struct RescanRoomView:View {
    @ObservedObject var scene:SceneStore
    let onSaved:()->Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft:SceneStore
    @State private var revision:String?
    @State private var scanning=false
    @State private var showOriginal=false
    @State private var previewReady=false
    @State private var discard=false
    @State private var error:String?
    @StateObject private var camera=ViewerCameraControls()
    init(scene:SceneStore,onSaved:@escaping ()->Void) {
        self.scene=scene;self.onSaved=onSaved
        _draft=StateObject(wrappedValue:SceneStore(directory:scene.directory.appendingPathComponent(".rescan-"+UUID().uuidString)))
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                if draft.modelURL != nil {
                    let selected=showOriginal ? scene:draft
                    RoomViewer(modelURL:selected.modelURL,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ error=$0 },
                        catalog:selected.document.catalog,appearance:selected.document.appearance,cameraControls:camera,
                        onLoading:{ loading,failure in
                            previewReady = !loading && failure==nil && !showOriginal
                            if !loading,failure==nil { camera.send(.frame(nil,.oblique)) }
                        },renderStyle:.softCartoon,cutawayWalls:true,presentationLighting:.original,captureRepresentation:selected.document.captureRepresentation)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).frame(minHeight:240)
                        .clipShape(RoundedRectangle(cornerRadius:24))
                    Picker("对比",selection:$showOriginal) { Text("新实景扫描").tag(false);Text("原房间").tag(true) }
                        .pickerStyle(.segmented).frame(maxWidth:300)
                    Text("先转动检查新模型。确认使用后才更新房间，旧版本会自动备份。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("使用这个扫描",action:apply).buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!previewReady || showOriginal)
                    Text("设备绑定保留；新扫描的设备位置需要重新核对。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Spacer()
                    Image(systemName:"viewfinder").font(.system(size:72,weight:.light)).foregroundStyle(.tint)
                    Text("把当前房间扫成实景").font(.title2.bold())
                    Text("缓慢换位置，扫过家具、墙画和地面。\n形状和颜色会一起保存，先预览再确认。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("开始扫描") { revision=scene.rescanRevision;scanning=true }.buttonStyle(.borderedProminent).controlSize(.large)
                    Text("确认前，原房间和设备绑定保持不变。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                if let error { Text(error).foregroundStyle(.orange).font(.callout) }
            }.padding(20).navigationTitle("实景扫描")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { if draft.modelURL != nil { discard=true } else { dismiss() } } } }
            .sheet(isPresented:$scanning) { ScanScreen(store:draft,onSaved:{ scanning=false }) }
            .confirmationDialog("放弃重扫草稿？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃草稿",role:.destructive) { dismiss() }
                Button("继续查看",role:.cancel) {}
            }
        }.interactiveDismissDisabled(draft.modelURL != nil)
        .onDisappear { if !scanning { try? FileManager.default.removeItem(at:draft.directory) } }
    }
    private func apply() {
        do {
            guard let revision,previewReady,!showOriginal,draft.document.captureRepresentation == .solidMesh else { throw SceneTransferError.invalidManifest }
            try scene.replaceWithRescan(draft,expectedRevision:revision)
            onSaved();dismiss()
        } catch { self.error="更新失败或房间已变化，原场景保留："+error.localizedDescription }
    }
}
#endif

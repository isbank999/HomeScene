#if os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI
import RealityKit
import AVFoundation
import Combine

@MainActor private enum FurnitureCaptureWorkspace {
    // Initialize once per process, before any capture starts. Old process work is unpublished.
    static let root:URL = {
        let root=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("FurnitureCapture")
        try? FileManager.default.removeItem(at:root)
        return root.appendingPathComponent(UUID().uuidString)
    }()
}

@MainActor final class FurnitureCaptureController:ObservableObject {
    @Published var capture:ObjectCaptureSession?
    @Published var preparing=false
    @Published var reconstructing=false
    @Published var progress=0.0
    @Published var status="准备单独扫描这件家具"
    @Published var error:String?
    @Published var modelURL:URL?
    @Published var imageCount=0
    @Published var interrupted=false
    private var workspace:URL?
    private var imagesReady=false
    private var generation=UUID()
    private var captureTask:Task<Void,Never>?
    private var processingTask:Task<Void,Never>?
    private var processing:PhotogrammetrySession?
    private var previousIdleTimer=false
    private var holdsIdleTimer=false
    var supported:Bool { ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported }
    var hasImages:Bool { imagesReady && workspace != nil && imageCount > 0 && capture == nil }
    func start() async {
        stop();let ticket=generation
        preparing=true;error=nil;interrupted=false;modelURL=nil;imageCount=0;workspace=nil;imagesReady=false
        defer { if generation == ticket { preparing=false } }
        guard supported else { error="此设备不支持家具精扫，请使用支持 Object Capture 的 iPhone 或 iPad";return }
        guard await AVCaptureDevice.requestAccess(for:.video) else { if generation == ticket { error="请在系统设置中允许 HomeScene 使用相机" };return }
        guard generation == ticket,!Task.isCancelled else { return }
        do {
            let directory=FurnitureCaptureWorkspace.root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:directory.appendingPathComponent("images"),withIntermediateDirectories:true)
            workspace=directory
            let session=ObjectCaptureSession();capture=session;holdScreen()
            var config=ObjectCaptureSession.Configuration();config.checkpointDirectory=directory.appendingPathComponent("checkpoints")
            config.isOverCaptureEnabled=false
            captureTask=Task { [weak self,session] in
                for await state in session.stateUpdates {
                    guard !Task.isCancelled,let self,self.generation == ticket else { return }
                    switch state {
                    case .initializing:self.status="正在启动相机…"
                    case .ready:self.status="让整件家具进入画面，再点识别家具"
                    case .detecting:self.status="检查并调整框选范围，再开始环绕采集"
                    case .capturing:self.status="缓慢换位置环绕家具，按画面引导补齐覆盖"
                    case .finishing:self.status="正在保存本次采集…"
                    case .completed:
                        self.imageCount=session.numberOfShotsTaken;self.imagesReady=true;self.capture=nil
                        guard self.imageCount > 0 else { self.error="没有取得可重建的画面，请重新扫描";self.releaseScreen();return }
                        self.reconstruct();return
                    case .failed(let failure):
                        self.error=failure.localizedDescription;self.capture=nil;self.releaseScreen();return
                    @unknown default:self.error="扫描状态暂不可用，请重试";self.capture=nil;self.releaseScreen();return
                    }
                }
            }
            session.start(imagesDirectory:directory.appendingPathComponent("images"),configuration:config)
        } catch { self.error=error.localizedDescription;releaseScreen() }
    }
    func detect() { if capture?.startDetecting() != true { error="暂未识别到家具，请移动手机让整件家具进入画面后重试" } else { error=nil } }
    func reconstruct() {
        guard let workspace,hasImages,!reconstructing else { return }
        let ticket=generation
        guard PhotogrammetrySession.isSupported else { error="本机不支持模型重建";releaseScreen();return }
        progress=0;error=nil;reconstructing=true;status="正在本机重建模型…";holdScreen()
        processingTask=Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == ticket { self.processing=nil;self.reconstructing=false;self.releaseScreen() } }
            do {
                let output=workspace.appendingPathComponent("furniture-"+UUID().uuidString+".usdz")
                var config=PhotogrammetrySession.Configuration();config.checkpointDirectory=workspace.appendingPathComponent("checkpoints")
                let session=try PhotogrammetrySession(input:workspace.appendingPathComponent("images"),configuration:config)
                self.processing=session
                try session.process(requests:[.modelFile(url:output,detail:.reduced)])
                var completedURL:URL?
                for try await event in session.outputs {
                    guard !Task.isCancelled,self.generation == ticket else { return }
                    switch event {
                    case .requestProgress(_,let fraction):if fraction.isFinite { self.progress=max(0,min(1,fraction)) }
                    case .requestComplete(_,let result):if case .modelFile(let url)=result { completedURL=url }
                    case .requestError(_,let failure):throw failure
                    case .processingComplete:
                        guard let url=completedURL else { throw SceneTransferError.invalidModel }
                        try FurnitureModelFiles.validate(url)
                        self.modelURL=url;self.progress=1;self.status="模型草稿已生成，请转动检查后保存";return
                    case .processingCancelled:self.error="重建已中断，可用本次采集重试";return
                    case .invalidSample:self.status="部分采集画面不可用，正在尝试重建其余画面…"
                    default:break
                    }
                }
                if self.modelURL == nil { self.error="未生成可用模型，可重试重建或重新扫描" }
            } catch { if !Task.isCancelled,self.generation == ticket { self.error="重建未完成：\(error.localizedDescription)。可重试重建或重新扫描" } }
        }
    }
    func background() {
        guard capture != nil || preparing || reconstructing else { return }
        let processingWasActive=reconstructing
        stop();interrupted=true
        error=processingWasActive ? "重建因切到后台而中断，返回后可重试重建；原房间保留" : "家具扫描已中断，请重新开始；原房间保留"
    }
    func stop() {
        generation=UUID();captureTask?.cancel();captureTask=nil;processingTask?.cancel();processingTask=nil
        capture?.cancel();capture=nil;processing?.cancel();processing=nil;preparing=false;reconstructing=false;releaseScreen()
        // Unpublished capture images/checkpoints remain in Caches; never delete files while the system may still be writing.
    }
    private func holdScreen() {
        guard !holdsIdleTimer else { return };previousIdleTimer=UIApplication.shared.isIdleTimerDisabled;UIApplication.shared.isIdleTimerDisabled=true;holdsIdleTimer=true
    }
    private func releaseScreen() { if holdsIdleTimer { UIApplication.shared.isIdleTimerDisabled=previousIdleTimer;holdsIdleTimer=false } }
}

struct FurnitureCaptureView:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let object:SceneObject
    let scanDigest:String
    let title:String
    let issue:FurnitureScanIssue
    @StateObject private var controller=FurnitureCaptureController()
    @State private var previewReady=false
    @State private var discard=false
    @State private var saving=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("\(title) · \(issue.title)").font(.headline)
                    if let url=controller.modelURL {
                        FurnitureModelPreview(url:url,onReady:{ previewReady=$0 })
                        Text("这是独立精扫草稿，尚未替换房间里的家具。先检查形状、颜色与缺失面，再保存到全屋项目。")
                        Button("保存家具草稿") { save(url) }.buttonStyle(.borderedProminent).disabled(!previewReady || saving)
                    } else if let session=controller.capture {
                        ObjectCaptureView(session:session).frame(height:360).clipShape(RoundedRectangle(cornerRadius:12))
                        Text("已采集 \(session.numberOfShotsTaken) 张 · 按画面引导调整距离和速度")
                        if !session.feedback.isEmpty { Text(session.feedback.map(feedbackTitle).sorted().joined(separator:"；")).foregroundStyle(.orange) }
                        switch session.state {
                        case .ready:Button("识别家具") { controller.detect() }.buttonStyle(.borderedProminent)
                        case .detecting:
                            Button("框选正确，开始环绕采集") { session.startCapturing() }.buttonStyle(.borderedProminent)
                            Button("重新识别范围") { _=session.resetDetection() }
                        case .capturing:
                            if session.isPaused { Button("继续采集") { session.resume() } } else { Button("暂停采集") { session.pause() } }
                            if session.userCompletedScanPass { Text("这一圈已覆盖，可改变拍摄高度继续补扫。无需翻转大型家具。") }
                            Button("换高度再扫一圈") { session.beginNewScanPass() }
                            Button("结束采集并重建") { controller.imageCount=session.numberOfShotsTaken;session.finish() }.buttonStyle(.borderedProminent).disabled(session.numberOfShotsTaken == 0)
                        default:ProgressView()
                        }
                    } else if controller.reconstructing {
                        ProgressView(value:controller.progress)
                        Text("\(Int(controller.progress*100))% · 请保持前台，完成后显示草稿")
                    } else {
                        Text("先选容易绕行的小家具，例如椅子或边桌。让整件物体进入画面，调整框选后缓慢换位置环绕，必要时换高度补扫；不要只站在原地转手机。")
                        Text("靠墙的大柜、镜面、透明或纯色表面可能难以完整重建。先约离物体 1–2 米，实际距离按画面提示调整。")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("本机处理；保存后保留 USDZ 模型草稿，原始精扫画面为临时资料，重启后不保留未保存采集。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button(controller.interrupted ? "重新开始家具扫描" : "启动家具精扫") { Task { await controller.start() } }.buttonStyle(.borderedProminent).disabled(controller.preparing || !controller.supported)
                        if controller.hasImages { Button("用本次采集重试重建") { controller.reconstruct() } }
                        if controller.preparing { ProgressView("正在准备…") }
                        if !controller.supported { Text("本机不支持家具精扫，可在支持的 iPhone 上采集后传入全屋项目。") }
                    }
                    Text(controller.status).font(.caption).foregroundStyle(.secondary)
                    if let error=controller.error ?? project.error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("家具精扫草稿")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { discard=true }.disabled(saving) } }
            .confirmationDialog("放弃本次未保存的家具扫描？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃草稿",role:.destructive) { controller.stop();dismiss() };Button("继续",role:.cancel) {}
            } message: { Text("已保存的房间、设备绑定和家具草稿保留。") }
        }.interactiveDismissDisabled().onDisappear { controller.stop() }
        .onChange(of:scenePhase) { _,phase in if phase == .background { controller.background() } }
    }
    private func feedbackTitle(_ value:ObjectCaptureSession.Feedback)->String {
        switch value {
        case .objectTooClose:return "退后一点"
        case .objectTooFar:return "靠近一点"
        case .movingTooFast:return "移动慢一点"
        case .environmentLowLight,.environmentTooDark:return "增加照明"
        case .outOfFieldOfView:return "保持家具在画面内"
        case .objectNotFlippable:return "无需翻转家具，换高度补扫"
        case .overCapturing:return "此角度已充分采集，换位置补扫"
        default:return "按画面提示调整"
        }
    }
    private func save(_ url:URL) {
        guard previewReady,!saving else { return };saving=true
        Task { @MainActor in
            defer { saving=false }
            do {
                let digest=try await Task.detached(priority:.userInitiated) { try SceneAssetDigests.hash(url) }.value
                let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:scanDigest,title:title,issue:issue,digest:digest,sourceDimensions:object.dimensions,imageCount:controller.imageCount,createdAt:Date())
                if project.saveFurnitureModel(record,from:url,roomID:roomID) { controller.stop();dismiss() }
            } catch { controller.error="家具草稿未保存：\(error.localizedDescription)" }
        }
    }
}
#endif

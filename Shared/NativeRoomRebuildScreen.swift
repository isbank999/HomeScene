import SwiftUI

@MainActor private final class NativeRoomRebuildModel:ObservableObject {
    struct Source:Identifiable {
        let id:URL,title:String,document:SceneDocument,native:Bool
        init(id:URL,title:String,document:SceneDocument) {
            self.id=id;self.title=title;self.document=document
            let prefix=try? SolidScanStoredArchive.rootLayerPrefix(id.appendingPathComponent(document.modelFile),maximumBytes:256000)
            let text=prefix.flatMap { String(data:$0,encoding:.utf8) } ?? ""
            native=[NativeAreaCapturePayload.key,NativeAreaSensorArchive.key,NativeAreaCompositeArchive.key].contains { text.contains("string \($0) = ") }
        }
    }
    @Published var sources:[Source]=[]
    @Published var selected=0
    @Published var running=false
    @Published var progress=0.0
    @Published var error:String?
    @Published var record:NativeRoomRecord?
    @Published var detailFallback=false
    @Published var viewpoints:NativeAreaViewpointSummary?
    let draft:SceneStore
    let revision:String?
    private var job:Task<Void,Never>?
    private var closed=false
    init(scene:SceneStore) {
        revision=scene.rescanRevision
        draft=SceneStore(directory:scene.directory.appendingPathComponent(".native-draft-"+UUID().uuidString))
        sources=[.init(id:scene.directory,title:"当前房间",document:scene.document)]
        let children=(try? FileManager.default.contentsOfDirectory(at:scene.directory,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.contentModificationDateKey],options:[])) ?? []
        let candidates=children.filter { url in
            let a=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            return url.lastPathComponent.hasPrefix(".rescan-") && UUID(uuidString:String(url.lastPathComponent.dropFirst(8))) != nil && a?.isDirectory==true && a?.isSymbolicLink != true
        }.sorted { $0.lastPathComponent<$1.lastPathComponent }.prefix(6)
        for url in candidates {
            let store=SceneStore(directory:url,createDirectory:false)
            guard store.modelURL != nil,store.document.captureRepresentation == .solidMesh,store.document.scanCapture?.frames.count ?? 0>=6 else { continue }
            sources.append(.init(id:url,title:"未使用的扫描 \(sources.count)",document:store.document))
        }
        let area=scene.directory.appendingPathComponent(".area-captures")
        for replacing in [true,false] {
            guard let job=NativeAreaCaptureJob.latest(in:area,sceneID:scene.document.id,replacing:replacing),job.phase == .ready else { continue }
            let url=job.directory(in:area).appendingPathComponent("draft"),store=SceneStore(directory:url,createDirectory:false)
            guard store.modelURL != nil,store.document.captureRepresentation == .solidMesh else { continue }
            sources.append(.init(id:url,title:"上次原生扫描草稿",document:store.document))
        }
    }
    func generate() {
        guard !running,!closed,sources.indices.contains(selected),let assets=sources[selected].document.assets else { return }
        let source=sources[selected],model=source.id.appendingPathComponent(source.document.modelFile)
        running=true;error=nil;progress=0;detailFallback=false;viewpoints=nil
        job=Task {
            do {
                let inspection=Task.detached { try SolidScanStoredArchive.rootLayerPrefix(model,maximumBytes:256000) }
                let prefix=try await withTaskCancellationHandler(operation:{ try await inspection.value },onCancel:{ inspection.cancel() })
                let area=[NativeAreaCapturePayload.key,NativeAreaSensorArchive.key,NativeAreaCompositeArchive.key].contains { String(data:prefix,encoding:.utf8)?.contains("string \($0) = ")==true }
                let export:SolidScanExport
                let update:@Sendable (Double)->Void={ [weak self] value in
                    Task { @MainActor [weak self] in if self?.closed==false,value.isFinite { self?.progress=max(self?.progress ?? 0,value) } }
                }
                if area {
                    export=try await NativeAreaReconstruction.enhanceExisting(model:model,expectedDigest:assets.model,directory:draft.directory,onViewpoints:{ [weak self] summary in
                        Task { @MainActor [weak self] in if self?.closed==false { self?.viewpoints=summary } }
                    })
                } else {
                    let result=try await NativeRoomReconstruction.generate(source:.init(model:model,scan:model.appendingPathExtension("json"),expectedModelDigest:assets.model,expectedScanDigest:assets.scan,frames:source.document.scanCapture?.frames ?? []),directory:draft.directory,progress:update)
                    export=result.export;record=result.record;detailFallback=result.record.tiles?.status == .fallback
                }
                guard !Task.isCancelled,!closed else { export.discard();throw CancellationError() }
                try draft.installScan(modelFile:export.modelFile,scanCapture:area ? nil:source.document.scanCapture,captureRepresentation:.solidMesh)
            } catch is CancellationError { if !closed { error="已停止生成，原扫描保留。" } }
            catch { if !closed { self.error=error.localizedDescription } }
            running=false
            if closed { try? FileManager.default.removeItem(at:draft.directory) }
        }
    }
    func cancelGeneration() { job?.cancel() }
    func close() {
        closed=true;job?.cancel()
        if !running { try? FileManager.default.removeItem(at:draft.directory) }
    }
}

struct NativeRoomRebuildScreen:View {
    @ObservedObject var scene:SceneStore
    let onSaved:()->Void
    @StateObject private var model:NativeRoomRebuildModel
    @StateObject private var camera=ViewerCameraControls()
    @State private var original=false
    @State private var ready=false
    @State private var boundaryEdges:Int?
    @State private var discard=false
    @Environment(\.dismiss) private var dismiss
    init(scene:SceneStore,onSaved:@escaping ()->Void) {
        self.scene=scene;self.onSaved=onSaved;_model=StateObject(wrappedValue:NativeRoomRebuildModel(scene:scene))
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                if model.draft.modelURL != nil {
                    viewer(model:original ? sourceURL:model.draft.modelURL,document:original ? selected.document:model.draft.document)
                    Picker("对比",selection:$original) { Text("新实景模型").tag(false);Text("扫描原稿").tag(true) }.pickerStyle(.segmented).frame(maxWidth:320)
                    if !original,(boundaryEdges ?? 0)>0 {
                        Label("橙线标出开放边缘，转动检查是否缺失；正常开口不会自动封补。",systemImage:"viewfinder").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(model.viewpoints?.needsSideViews==true ? NativeAreaViewpointSummary.draftHint:"转动检查家具、墙画与缺面。确认后自动备份原房间；设备绑定保留，位置需要复核。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("使用这个模型",action:save).buttonStyle(.borderedProminent).controlSize(.large).disabled(!ready || original)
                } else {
                    viewer(model:sourceURL,document:selected.document)
                    if model.sources.count>1 {
                        Picker("扫描来源",selection:$model.selected) { ForEach(model.sources.indices,id:\.self) { i in Text(model.sources[i].title).tag(i) } }
                            .disabled(model.running)
                    }
                    Text(selected.native ? (model.running ? "正在本机增强纹理，请保持应用在前台。":"沿用这份扫描的形状和位置，用原始照片补充纹理细节。先对比，再决定是否更新房间。"):(model.running ? "正在本机生成连续表面和纹理，保持应用在前台。":"用已保存的照片重新生成，保留原来的形状和颜色。先查看结果，再决定是否更新当前房间。"))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.running {
                        if selected.native { ProgressView() } else { ProgressView(value:model.progress).frame(maxWidth:320) }
                        Button("停止生成") { model.cancelGeneration() }.buttonStyle(.bordered)
                    } else {
                        Button(selected.native ? "增强现有纹理":"重新生成实景") { model.generate() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!SystemNativeRoomEngine.supported)
                    }
                    if !SystemNativeRoomEngine.supported { Text(NativeRoomFailure.unsupported.localizedDescription).font(.caption).foregroundStyle(.secondary) }
                }
                if let error=model.error { Text(error).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center) }
                if model.detailFallback { Text("已生成基础模型；细节增强暂未完成，请先检查结果。").font(.caption).foregroundStyle(.secondary) }
            }.padding(20).frame(minWidth:320,minHeight:500).navigationTitle("重新生成实景")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { if model.running || model.draft.modelURL != nil { discard=true } else { dismiss() } } } }
                .confirmationDialog("放弃本次生成？",isPresented:$discard,titleVisibility:.visible) {
                    Button("放弃生成",role:.destructive) { model.close();dismiss() }
                    Button("继续查看",role:.cancel) {}
                } message: { Text("原扫描、照片和设备绑定会保留。") }
        }.interactiveDismissDisabled(model.running || model.draft.modelURL != nil).onDisappear { model.close() }
    }
    private var selected:NativeRoomRebuildModel.Source { model.sources[model.selected] }
    private var sourceURL:URL { selected.id.appendingPathComponent(selected.document.modelFile) }
    private func viewer(model url:URL?,document:SceneDocument)->some View {
        RoomViewer(modelURL:url,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ model.error=$0 },catalog:document.catalog,cameraControls:camera,onLoading:{ busy,failure in
            ready = !busy && failure==nil && !original
            if !busy,failure==nil { camera.send(.frame(nil,.oblique)) }
        },renderStyle:.original,cutawayWalls:false,presentationLighting:.original,captureRepresentation:document.captureRepresentation,showScanBoundary:model.draft.modelURL != nil && !original,onScanBoundary:{ boundaryEdges=$0 })
            .id(url).frame(maxWidth:.infinity,maxHeight:.infinity).frame(minHeight:260).clipShape(RoundedRectangle(cornerRadius:24))
    }
    private func save() {
        do {
            guard ready,!original,let revision=model.revision else { throw NativeRoomFailure.changed }
            try scene.replaceWithRescan(model.draft,expectedRevision:revision);onSaved();dismiss()
        } catch { model.error="更新未完成，原房间保留："+error.localizedDescription }
    }
}

import SwiftUI
import UIKit

@MainActor final class HomeDesignPreviewModel:ObservableObject {
    let files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan
    @Published var connection:HomeGeneratorConnection?
    @Published var capability:HomeGeneratorCapability?
    @Published var snapshot:HomeDesignSubmission?
    @Published var estimate:HomeDesignEstimate?
    @Published var run:HomeDesignRun?
    @Published var image:Data?
    @Published var unplacedArtworkCount=0
    @Published var simplifiedObjectCount=0
    @Published var rejectedImage:Data?
    @Published var rejectedAppearanceImage:Data?
    @Published var generatedURL:URL?
    @Published var generatedStage=""
    @Published var busy=false
    @Published var stage=""
    @Published var error:String?
    private var expected:String?
    private var client:HomeDesignClient?
    private var observing:Task<Void,Never>?
    private var modelObserving:Task<Void,Never>?
    private let providedConnection:HomeGeneratorConnection?
    var developmentReadOnly:Bool {
        #if DEBUG
        HomeDesignProbePolicy.readOnly(arguments:CommandLine.arguments)
        #else
        false
        #endif
    }
    var storage:HomeDesignRunFiles { .init(capture:files,draft:draft) }
    var retiredPreview:Bool { !developmentReadOnly && run.map { !HomeRoomAppearanceContract.supports($0.estimate) } == true }
    var outdatedMiniaturePreview:Bool { run.map { $0.estimate.generationMode==HomeMiniaturePreviewContract.mode && $0.estimate.sceneReferenceVersion != HomeMiniaturePreviewContract.referenceVersion } == true }
    var canQuote:Bool {
        developmentReadOnly ? capability?.configured == true : capability?.canGenerateInterior == true
    }
    var canResumeLocalRender:Bool {
        guard !developmentReadOnly,!retiredPreview,!outdatedMiniaturePreview,let run else { return false }
        return run.canResumeLocalRender == true && ["failed","needs_review"].contains(run.status) &&
            run.model == nil && run.servicePin == connection?.certificatePin && run.workflow.inputs == snapshot?.inputs
    }
    var hasCurrentInteriorRun:Bool {
        guard let run, let connection, let snapshot else { return false }
        return HomeRoomAppearanceContract.supports(run.estimate) && run.servicePin == connection.certificatePin &&
            run.workflow.inputs == snapshot.inputs && !["failed","cancelled","superseded","needs_review","not_started"].contains(run.status)
    }
    init(files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan,connection:HomeGeneratorConnection?=nil) { self.files=files;self.draft=draft;self.layout=layout;self.providedConnection=connection }
    func fresh()async throws->HomeDesignSubmission {
        let files=self.files,draft=self.draft,layout=self.layout
        return try await Task.detached(priority:.userInitiated) { try HomeDesignSubmission.make(files:files,draft:draft,layout:layout) }.value
    }
    func load()async {
        guard !busy else { return };busy=true;defer { busy=false;modelProbe("loaded") }
        observing?.cancel();modelObserving?.cancel();client?.close();client=nil
        capability=nil;snapshot=nil;estimate=nil;generatedURL=nil;unplacedArtworkCount=0;simplifiedObjectCount=0;error=nil
        do {
            snapshot=try await fresh()
            if let (value,digest)=try storage.load() {
                if let review=value.photoReview,let snapshot,value.workflow.inputs==snapshot.inputs { try review.validate(snapshot:snapshot,request:value.request) }
                run=value;expected=digest;image=storage.image(value);rejectedImage=storage.rejectedImage(value);rejectedAppearanceImage=storage.rejectedAppearanceImage(value)
                unplacedArtworkCount=storage.unplacedArtworkCount(value)
                simplifiedObjectCount=storage.simplifiedObjectCount(value)
            }
            connection=providedConnection ?? HomeGeneratorConnection.load();guard let connection else { return }
            let client=HomeDesignClient(connection);self.client=client
            capability=try await client.json(HomeGeneratorCapability.self,"v1/capabilities")
            guard capability?.styleDigest==HomeDesignSubmission.styleDigest else { throw HomeDesignServiceFailure.message("生成服务风格版本已变化，请更新后再试。") }
            if let run {
                guard run.servicePin==connection.certificatePin,run.workflow.inputs==snapshot?.inputs else { error="此任务对应另一份资料或生成服务。原记录已保留；可重新确认当前资料的费用。";return }
                guard !retiredPreview else { error="之前的预览已保留，可以直接用现有资料创作整体小屋。";return }
                guard !outdatedMiniaturePreview else { error="这张小屋图已保留。新的创作会更明确保留床的朝向和门窗位置。";return }
                if let snapshot,let model=run.model,model.status=="done" {
                    let status=try await client.json(HomeGeneratedStatus.self,"v1/models/"+model.request.id.uuidString)
                    try status.validate(run:run);guard status.status=="done" else { throw HomeDesignServiceFailure.stale }
                    if let model=try storage.storedModel(run,snapshot:snapshot) {
                        try await HomeGeneratedRealityAudit.inspect(model.url,manifest:model.manifest,layout:snapshot.layout)
                        guard try await fresh().inputs==snapshot.inputs else { throw HomeDesignServiceFailure.stale }
                        generatedURL=model.url
                    }
                }
                if run.model==nil { observe() }
                else if run.model?.status != "done" { observeModel() }
            }
            error=nil
        } catch { self.error=error.localizedDescription }
    }
    func prepareInterior() async {
        await load()
        if canQuote && !hasCurrentInteriorRun && (run == nil || retiredPreview || outdatedMiniaturePreview || run?.workflow.inputs != snapshot?.inputs) { await quote() }
    }
    func quote()async {
        guard !busy,let client,canQuote else { return };busy=true;defer { busy=false }
        if let run,["failed","needs_review","cancelled","superseded","done","not_started"].contains(run.status) { observing?.cancel();observing=nil }
        estimate=nil;error=nil
        do {
            let snapshot=try await fresh(),quote=try await client.json(HomeDesignEstimate.self,"v1/estimates",method:"POST",object:snapshot.estimateBody())
            try quote.validate(snapshot:snapshot)
            guard developmentReadOnly || HomeRoomAppearanceContract.supports(quote) else {
                throw HomeDesignServiceFailure.message("此报价不适用于固定户型的室内样式生成。")
            }
            self.snapshot=snapshot;estimate=quote;error=nil
        }
        catch { self.error=error.localizedDescription }
    }
    private func persist(_ value:HomeDesignRun)throws { expected=try storage.save(value,expected:expected);run=value }
    func start()async {
        guard !developmentReadOnly else { return }
        guard !busy,canQuote,let estimate,HomeRoomAppearanceContract.supports(estimate),let client,let connection else { return };busy=true;defer { busy=false }
        modelObserving?.cancel()
        do {
            let current=try await fresh();guard current.inputs.digest==estimate.inputDigest else { throw HomeDesignServiceFailure.stale }
            var workflow=try HomeDesignWorkflow(inputs:current.inputs);let request=try workflow.beginPreview()
            let body=try current.jobBody(request:request,estimate:estimate)
            let next=HomeDesignRun(workflow:workflow,request:request,estimate:estimate,servicePin:connection.certificatePin)
            try persist(next);image=nil;unplacedArtworkCount=0;simplifiedObjectCount=0;rejectedImage=nil;rejectedAppearanceImage=nil;generatedURL=nil;self.estimate=nil;snapshot=current
            _ = try await client.json(HomeDesignServiceStatus.self,"v1/jobs",method:"POST",body:body)
            try await upload(current,run:next);observe()
        } catch { self.error=error.localizedDescription }
    }
    private func upload(_ snapshot:HomeDesignSubmission,run:HomeDesignRun)async throws {
        guard let client else { throw HomeDesignServiceFailure.connection }
        struct Stored:Decodable { let stored:Bool }
        for (i,photo) in snapshot.photos.enumerated() {
            try Task.checkCancellation();stage="上传照片 \(i+1)/\(snapshot.photos.count)"
            guard let path=snapshot.paths[photo.id] else { throw HomeDesignServiceFailure.invalid }
            let data=try files.read(path,limit:6_000_000);guard HomeStructureDraft.digest(data)==photo.digest else { throw HomeDesignServiceFailure.stale }
            _ = try await client.data("v1/jobs/\(run.request.id.uuidString)/photos/\(photo.id.uuidString)",method:"PUT",body:data,contentType:"image/jpeg")
        }
        let current=try await fresh();guard current.inputs==snapshot.inputs else { throw HomeDesignServiceFailure.stale }
        _ = try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(run.request.id.uuidString)/commit",method:"POST",object:[:])
    }
    func resumeLocalRender()async {
        guard !busy,canResumeLocalRender,let client,var next=run else { return }
        busy=true;defer { busy=false };observing?.cancel();estimate=nil;error=nil
        do {
            let current=try await fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
            let status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(next.request.id.uuidString)/resume-local-render",method:"POST",object:["localOnly":true])
            guard status.id==next.request.id,status.inputDigest==current.inputs.digest,["queued","working","done"].contains(status.status),self.run?.request.id==next.request.id else { throw HomeDesignServiceFailure.invalid }
            next.status=status.status;next.canResumeLocalRender=false;next.photoReview=nil
            try persist(next);snapshot=current;observe()
        } catch { self.error=error.localizedDescription;observe() }
    }
    func observe(resumeUpload:Bool=false) {
        observing?.cancel()
        observing=Task { [weak self] in
            guard let self,!self.retiredPreview,!self.outdatedMiniaturePreview,let client=self.client,let run=self.run,run.model==nil,run.servicePin==self.connection?.certificatePin else { return }
            do {
                var status:HomeDesignServiceStatus
                do { status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(run.request.id.uuidString)") }
                catch HomeDesignServiceFailure.notFound {
                    var next=run;next.status="not_started";try self.persist(next)
                    self.error="服务没有此任务记录。原资料已保留，请重新确认费用；不会自动补发生成。";return
                }
                if status.status=="uploading" {
                    guard !self.developmentReadOnly,resumeUpload else {
                        self.stage="照片尚未传完"
                        self.error=self.developmentReadOnly ? "只读核对不会上传照片或续发任务。" : "点「继续上传并生成」可续接已确认的任务。"
                        return
                    }
                    self.busy=true;defer { self.busy=false };let current=try await self.fresh()
                    guard current.inputs==run.workflow.inputs else { throw HomeDesignServiceFailure.stale };try await self.upload(current,run:run)
                    }
                while !Task.isCancelled {
                    status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(run.request.id.uuidString)")
                    guard !Task.isCancelled,self.run?.request.id==run.request.id else { return }
                    guard status.id==run.request.id,status.inputDigest==run.workflow.inputs.digest else { throw HomeDesignServiceFailure.invalid }
                    self.stage=status.stage;var next=self.run ?? run;next.status=status.status;next.canResumeLocalRender=status.canResumeLocalRender
                    if status.status=="done",let result=status.result {
                        guard status.appearanceReview==nil,status.photoReview==nil else { throw HomeDesignServiceFailure.invalid }
                        next.photoReview=nil
                        let current=try await self.fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
                        if next.workflow.preview==nil {
                            let image=try await client.data("v1/jobs/\(run.request.id.uuidString)/preview.png"),design=try await client.data("v1/jobs/\(run.request.id.uuidString)/design.json")
                            guard !Task.isCancelled,self.run?.request.id==run.request.id else { return }
                            let latest=try await self.fresh();guard latest.inputs==current.inputs else { throw HomeDesignServiceFailure.stale }
                            self.snapshot=latest
                            try self.storage.storeArtifacts(image:image,design:design,result:result,snapshot:latest,request:run.request,estimate:run.estimate)
                            guard next.workflow.receivePreview(request:run.request,previewID:result.id,imageDigest:result.imageDigest,designDigest:result.designDigest) else { throw HomeDesignServiceFailure.stale }
                            self.image=image
                            self.unplacedArtworkCount=HomeDesignRunFiles.unplacedArtworkCount(in:design)
                            self.simplifiedObjectCount=HomeDesignRunFiles.simplifiedObjectCount(in:design)
                        }
                        guard !Task.isCancelled,self.run?.model==nil else { return };try self.persist(next);self.error=nil;return
                    }
                    if ["failed","needs_review","cancelled","superseded"].contains(status.status),let review=status.review,
                       next.workflow.inputs==self.snapshot?.inputs,next.rejectedCandidate != review || self.rejectedImage==nil {
                        let current=try await self.fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
                        let image=try await client.data("v1/jobs/\(run.request.id.uuidString)/review.png")
                        guard !Task.isCancelled,self.run?.request.id==run.request.id else { return }
                        let latest=try await self.fresh();guard latest.inputs==current.inputs else { throw HomeDesignServiceFailure.stale }
                        try self.storage.storeRejectedReview(image:image,review:review,snapshot:latest,request:run.request)
                        next.rejectedCandidate=review;self.rejectedImage=image;self.snapshot=latest
                    }
                    if ["failed","needs_review","cancelled","superseded"].contains(status.status),let review=status.appearanceReview,
                       next.workflow.inputs==self.snapshot?.inputs,next.rejectedAppearanceCandidate != review || self.rejectedAppearanceImage==nil {
                        let current=try await self.fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
                        try review.validate(snapshot:current,request:run.request)
                        let image=try await client.data("v1/jobs/\(run.request.id.uuidString)/appearance-review.png")
                        guard !Task.isCancelled,self.run?.request.id==run.request.id else { return }
                        let latest=try await self.fresh()
                        guard latest.inputs==current.inputs,self.run?.request.id==run.request.id else { throw HomeDesignServiceFailure.stale }
                        try self.storage.storeRejectedAppearance(image:image,review:review,snapshot:latest,request:run.request)
                        next.rejectedAppearanceCandidate=review;self.rejectedAppearanceImage=image;self.snapshot=latest
                    }
                    if let review=status.photoReview {
                        guard ["failed","needs_review","superseded"].contains(status.status),status.result==nil else { throw HomeDesignServiceFailure.invalid }
                        let current=try await self.fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
                        try review.validate(snapshot:current,request:run.request);next.photoReview=review;self.snapshot=current
                    }
                    guard !Task.isCancelled,self.run?.model==nil else { return };try self.persist(next)
                    if ["failed","needs_review","cancelled","superseded"].contains(status.status) {
                        self.error=status.error?.code=="geometry_review_required" ? "上次有部分家具尚未确定，可以直接用现有照片继续准备；补拍为可选。":
                            status.error?.message ?? (status.status=="superseded" ? "已有更新的方案任务，当前结果只供历史查看。":nil)
                        return
                    }
                    try await Task.sleep(nanoseconds:2_000_000_000)
                }
            } catch { if !Task.isCancelled { self.error=error.localizedDescription } }
        }
    }
    func approve()async {
        guard !developmentReadOnly else { return }
        guard !busy,!retiredPreview,!outdatedMiniaturePreview,var next=run,next.status=="done",next.rejectedCandidate==nil,next.rejectedAppearanceCandidate==nil,let preview=next.workflow.preview,let image,HomeStructureDraft.digest(image)==preview.imageDigest,let client else { return };busy=true;defer { busy=false }
        do {
            let current=try await fresh();guard current.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
            struct Reply:Decodable { let approvalID:UUID;let threeDConfigured:Bool }
            let response=try await client.json(Reply.self,"v1/jobs/\(next.request.id.uuidString)/approval",method:"POST",object:["id":preview.id.uuidString,"imageDigest":preview.imageDigest,"designDigest":preview.designDigest,"inputDigest":next.workflow.inputs.digest,"explicitConfirmation":true])
            _ = try next.workflow.approve(previewID:preview.id);next.serverApprovalID=response.approvalID;try persist(next);error=nil
        } catch { self.error=error.localizedDescription }
    }
    func approveInteriorAndBuild() async {
        guard let run, HomeRoomAppearanceContract.supports(run.estimate), capability?.threeDConfigured == true else { return }
        let requestID = run.request.id
        await approve()
        guard self.run?.request.id == requestID, self.run?.serverApprovalID != nil, error == nil else { return }
        await startModel()
    }
    func cancel()async {
        guard !developmentReadOnly else { return }
        guard let run,let client else { return }
        do { let status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(run.request.id.uuidString)/cancel",method:"POST",object:[:]);var next=run;next.status=status.status;try persist(next);observing?.cancel();stage="已停止后续步骤" }
        catch { self.error=error.localizedDescription }
    }
    func startModel()async {
        guard !developmentReadOnly,!busy,var next=run,HomeRoomAppearanceContract.supports(next.estimate),next.status=="done",let client,let approval=next.workflow.approval,
              let serverApproval=next.serverApprovalID,capability?.threeDConfigured==true else { return }
        busy=true;defer { busy=false }
        do {
            let snapshot=try await fresh();guard snapshot.inputs==next.workflow.inputs else { throw HomeDesignServiceFailure.stale }
            _ = try storage.modelContext(next)
            observing?.cancel()
            let retry=["failed","cancelled","needs_review"].contains(next.model?.status ?? "")
            let request=try retry ? next.workflow.retryGeneration():next.workflow.beginGeneration(approvalID:approval.id)
            next.model=HomeGeneratedRun(request:request);try persist(next);generatedURL=nil;generatedStage="正在准备三维小屋";error=nil
            let status=try await client.json(HomeGeneratedStatus.self,"v1/jobs/"+next.request.id.uuidString+"/models",method:"POST",
                object:["id":request.id.uuidString,"approvalID":serverApproval.uuidString,"explicitGeneration":true])
            try status.validate(run:next);observeModel()
        } catch { self.error=error.localizedDescription }
    }
    func observeModel() {
        modelObserving?.cancel()
        modelObserving=Task { [weak self] in
            guard let self,let initial=self.run,let request=initial.model?.request,let client=self.client else { return }
            do {
                while !Task.isCancelled {
                    guard var next=self.run,next.model?.request==request else { return }
                    let status:HomeGeneratedStatus
                    do { status=try await client.json(HomeGeneratedStatus.self,"v1/models/"+request.id.uuidString) }
                    catch HomeDesignServiceFailure.notFound {
                        next.model?.status="not_started";try self.persist(next)
                        self.error="服务尚未收到此三维任务。可以再次开始，不会重新调用AI。";return
                    }
                    try status.validate(run:next)
                    guard !Task.isCancelled,self.run?.model?.request==request else { return }
                    self.generatedStage=status.stage;next.model?.status=status.status;self.modelProbe("received_status")
                    if status.status=="done" {
                        let current=try await self.fresh();guard current.inputs==next.workflow.inputs,let manifest=status.result,let asset=manifest.files["model.usdz"] else { throw HomeDesignServiceFailure.stale }
                        try manifest.validate(run:next,snapshot:current,context:self.storage.modelContext(next))
                        let bytes=try await client.data("v1/models/"+request.id.uuidString+"/manifest.json")
                        let downloaded=try JSONDecoder().decode(HomeGeneratedManifest.self,from:bytes)
                        try downloaded.validate(run:next,snapshot:current,context:self.storage.modelContext(next))
                        guard downloaded.files==manifest.files else { throw HomeDesignServiceFailure.invalid }
                        let cacheID=UUID(),folder=self.storage.directory(next.request).appendingPathComponent("models/"+request.id.uuidString+"/downloads/"+cacheID.uuidString,isDirectory:true)
                        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try self.files.checkDirectory(folder)
                        self.generatedStage="正在下载三维小屋";self.modelProbe("validated_manifest")
                        let url=folder.appendingPathComponent("model.usdz")
                        try await client.downloadModel(request.id,to:url,expectedBytes:asset.bytes,expectedDigest:asset.digest)
                        try Task.checkCancellation();self.generatedStage="正在检查模型与房间位置";self.modelProbe("downloaded")
                        try await HomeGeneratedRealityAudit.inspect(url,manifest:downloaded,layout:current.layout)
                        let latest=try await self.fresh();guard !Task.isCancelled,latest.inputs==current.inputs,self.run?.model?.request==request else { throw HomeDesignServiceFailure.stale }
                        // Recheck server authority after download/audit; a newer
                        // preview or revoked approval cannot publish a late asset.
                        let final=try await client.json(HomeGeneratedStatus.self,"v1/models/"+request.id.uuidString)
                        try final.validate(run:next);guard final.status=="done" else { throw HomeDesignServiceFailure.stale }
                        try bytes.write(to:folder.appendingPathComponent("manifest.json"),options:.atomic)
                        next.model?.manifestDigest=HomeStructureDraft.digest(bytes);next.model?.modelDigest=asset.digest;next.model?.cacheID=cacheID
                        if next.workflow.modelDigest != asset.digest {
                            guard next.workflow.receiveModel(request:request,digest:asset.digest) else { throw HomeDesignServiceFailure.stale }
                        }
                        try self.persist(next);self.generatedURL=url;self.generatedStage="三维小屋已保留";self.error=nil;self.modelProbe("stored");return
                    }
                    try self.persist(next)
                    if ["failed","cancelled","needs_review"].contains(status.status) { self.error=status.error?.message;return }
                    try await Task.sleep(nanoseconds:2_000_000_000)
                }
            } catch { if !Task.isCancelled { self.error=error.localizedDescription;self.modelProbe("failed") } }
        }
    }
    func cancelModel()async {
        guard !developmentReadOnly,let current=run,let request=current.model?.request,let client else { return }
        do {
            let status=try await client.json(HomeGeneratedStatus.self,"v1/models/"+request.id.uuidString+"/cancel",method:"POST",object:["explicitCancellation":true])
            try status.validate(run:current)
            guard var next=run,next.model?.request==request else { return };next.model?.status=status.status
            try persist(next);modelObserving?.cancel();generatedStage="三维生成已停止"
        } catch { self.error=error.localizedDescription }
    }
    private func modelProbe(_ step:String) {
        #if DEBUG
        let args=CommandLine.arguments
        guard args.contains("--generated-model-preview"),files.root.path.contains("/lu/work/"),let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1),args[i+1].contains("/lu/work/") else { return }
        let value:[String:Any]=["step":step,"modelStatus":run?.model?.status ?? "none","modelStage":generatedStage,"error":error ?? "",
            "inputMatches":run?.workflow.inputs==snapshot?.inputs,"pinMatches":run?.servicePin==connection?.certificatePin,"hasModelURL":generatedURL != nil,"modelRequests":0,"homeKitWrites":0]
        if let data=try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]) {
            try? data.write(to:URL(fileURLWithPath:args[i+1]).appendingPathComponent("model-flow.json"),options:.atomic)
        }
        #endif
    }
    func close() { observing?.cancel();modelObserving?.cancel();client?.close() }

    func adoptGenerated(sourceSceneID:UUID?)async throws {
        guard !developmentReadOnly,!busy,let run,run.model?.status=="done",let generatedURL else { throw HomeDesignServiceFailure.stale }
        busy=true;defer{busy=false}
        let current=try await fresh()
        guard current.inputs==run.workflow.inputs,let stored=try storage.storedModel(run,snapshot:current),stored.url==generatedURL,
              let digest=run.model?.modelDigest else { throw HomeDesignServiceFailure.stale }
        try await HomeGeneratedRealityAudit.inspect(stored.url,manifest:stored.manifest,layout:current.layout)
        try await HomeGeneratedPresentation.inspectGroups(stored.url,layout:current.layout)
        guard try await fresh().inputs==current.inputs else { throw HomeDesignServiceFailure.stale }
        let catalog=try HomeGeneratedPresentation.catalog(layout:current.layout,modelDigest:digest)
        let names=HomeGeneratedPresentation.wallNames(layout:current.layout)
        let target=HomeRefinedModelFiles(root:HomeRefinedModelFiles.application.root,capture:files)
        let title=String(current.layout.rooms.map(\.name).joined(separator:" · ").prefix(80))
        _=try await Task.detached(priority:.userInitiated) {
            return try target.install(source:stored.url,expectedModelDigest:digest,title:title,draftID:current.inputs.projectID,
                expectedLayoutDigest:current.layout.digest,sourceSceneID:sourceSceneID,catalog:catalog,wallNames:names,activate:true)
        }.value
    }

}

struct HomeDesignPreviewScreen:View {
    let files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan
    var retainingCamera=false
    var onBeginGeneration:(()->Void)?=nil
    var onModelAdopted:(()->Void)?=nil
    @StateObject private var model:HomeDesignPreviewModel
    @State private var connecting=false
    @State private var supplementPhotos=false
    @State private var quoteAfterPhotos=false
    @State private var probeGeneratedPreview=false
    @State private var showAI=true
    @EnvironmentObject private var scene:SceneStore
    @Environment(\.dismiss) private var dismiss
    init(files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan,retainingCamera:Bool=false,onBeginGeneration:(()->Void)?=nil,connection:HomeGeneratorConnection?=nil,onModelAdopted:(()->Void)?=nil) {
        self.files=files;self.draft=draft;self.layout=layout;self.retainingCamera=retainingCamera;self.onBeginGeneration=onBeginGeneration;_model=StateObject(wrappedValue:.init(files:files,draft:draft,layout:layout,connection:connection))
        self.onModelAdopted=onModelAdopted
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    Text("生成你家的小屋").font(.largeTitle.bold())
                    Text("墙体、门窗和摆放以确认户型为准。颜色、材质和款式来自你家的照片。") .foregroundStyle(.secondary)
                    DisclosureGroup("已确认的户型") {
                        HomeFloorPlanCanvas(plan:layout,selectedRoom:nil,editing:false,selection:nil,onSelect:{ _ in },onChange:{ _ in })
                            .frame(height:320).clipShape(RoundedRectangle(cornerRadius:16))
                        Text("户型保存在本机，包含扫描识别的隔墙与门窗。这里核对布局。室内效果需另行确认。")
                            .font(.caption).foregroundStyle(.secondary)
                        NavigationLink("查看三维结构核对稿") { HomeLocalMiniatureScreen(files:files,draft:draft,layout:layout) }
                    }
                    if showAI {
                    generationConsent
                    if model.estimate==nil,let data=model.image,!model.retiredPreview { HomeDesignImageComparison(data:data,layout:layout,current:model.run?.workflow.inputs==model.snapshot?.inputs,fixedLayout:model.run?.estimate.generationMode=="experimental-geometry-recipe",miniatureScene:model.run?.estimate.generationMode==HomeMiniaturePreviewContract.mode,obliqueFixedLayout:model.run?.estimate.rendererVersion==HomeRoomAppearanceContract.rendererVersion) }
                    if model.unplacedArtworkCount>0,!model.retiredPreview,model.run?.workflow.inputs==model.snapshot?.inputs {
                        Text("有 \(model.unplacedArtworkCount) 处墙面装饰暂未定位，原图已保留。可以先看整体效果，无需补拍。") .font(.callout).foregroundStyle(.secondary)
                    }
                    if model.simplifiedObjectCount>0,!model.retiredPreview,model.run?.workflow.inputs==model.snapshot?.inputs {
                        Text("有 \(model.simplifiedObjectCount) 件设施采用简化外观，位置仍按户型保留，可直接继续。") .font(.callout).foregroundStyle(.secondary)
                    }
                    if model.estimate==nil,let data=model.rejectedImage,let review=model.run?.rejectedCandidate,!model.retiredPreview {
                        VStack(alignment:.leading,spacing:12) {
                            Text("保留的房间候选").font(.title2.bold())
                            Text(review.summary).foregroundStyle(.secondary)
                            HomeDesignImageComparison(data:data,layout:layout,current:model.run?.workflow.inputs==model.snapshot?.inputs,review:review)
                            Text("已保留供比较，尚不能确认为二维方案。原小屋和灯位保持。") .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if model.estimate==nil,let data=model.rejectedAppearanceImage,let review=model.run?.rejectedAppearanceCandidate,!model.retiredPreview {
                        VStack(alignment:.leading,spacing:12) {
                            Text("已返回的家具外观").font(.title2.bold())
                            Text(review.summary).foregroundStyle(.secondary)
                            HomeDesignImageComparison(data:data,layout:layout,current:model.run?.workflow.inputs==model.snapshot?.inputs,appearanceOnly:true)
                            Text("这是生成过程中的外观候选，尚未组合成全屋方案。原房间和灯位保持。") .font(.caption).foregroundStyle(.secondary)
                            if model.run?.estimate.atlasCameraVersion != HomeDesignGeometry.cameraVersion {
                                Text("绘制视角已改进，可用现有照片重新准备方案；查看范围与额度后再决定生成。") .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !model.retiredPreview,model.estimate==nil,let review=model.run?.photoReview,model.run?.workflow.inputs==model.snapshot?.inputs {
                        HomePhotoNeedsCard(layout:layout,review:review)
                        if model.estimate==nil {
                            Text("可以直接用现有照片继续。服务会优先核对可沿用的房间理解，补拍为可选。") .font(.callout).foregroundStyle(.secondary)
                            Button("用现有照片继续准备") { Task { await model.quote() } }
                                .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || !model.canQuote)
                            Button("可选：补充照片",systemImage:"camera") { supplementPhotos=true }
                                .buttonStyle(.bordered).controlSize(.large).disabled(model.busy || model.developmentReadOnly)
                        }
                    }
                    if let error=model.error { Text(error).font(.callout).foregroundStyle(.orange) }
                    if let run=model.run {
                        if model.canResumeLocalRender {
                            Text("外观分析已保留，可直接继续生成，不会再次调用 AI。").font(.callout).foregroundStyle(.secondary)
                            Button("继续生成") { Task { await model.resumeLocalRender() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy)
                        }
                        if model.retiredPreview || model.outdatedMiniaturePreview,model.estimate==nil,model.canQuote {
                            Button("用现有资料创作小屋") { Task { await model.quote() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy)
                        }
                        if !model.retiredPreview,!model.outdatedMiniaturePreview,["uploading","queued","working"].contains(run.status),run.servicePin==model.connection?.certificatePin,run.workflow.inputs==model.snapshot?.inputs {
                            if run.status == "uploading", !model.busy, !model.developmentReadOnly {
                                Button("继续上传并生成") { model.observe(resumeUpload:true) }
                            } else {
                                ProgressView(model.stage.isEmpty ? "正在准备任务…" : model.stage)
                            }
                            Button("停止后续生成") { Task { await model.cancel() } }.disabled(model.busy || model.developmentReadOnly)
                            if model.error != nil, run.status != "uploading" {
                                Button("重新查询此任务") { model.observe() }
                            }
                        }
                        if run.workflow.preview != nil,run.workflow.inputs != model.snapshot?.inputs { Text("上图来自旧版户型或照片，仅作历史参考，不能确认为当前方案。") .font(.caption).foregroundStyle(.secondary) }
                        if !model.retiredPreview,!model.outdatedMiniaturePreview,run.workflow.preview != nil,run.rejectedCandidate==nil,run.rejectedAppearanceCandidate==nil,run.status=="done",run.workflow.inputs==model.snapshot?.inputs,run.servicePin==model.connection?.certificatePin {
                            if run.serverApprovalID==nil {
                                Text("请对照家里的照片，确认主要家具款式、墙地材质和配色符合你家，再生成三维。").font(.callout).foregroundStyle(.secondary)
                                Button("确认外观并生成三维") { Task { await model.approveInteriorAndBuild() } }
                                    .buttonStyle(.borderedProminent).controlSize(.large)
                                    .disabled(model.image == nil || model.busy || model.developmentReadOnly || model.capability?.threeDConfigured != true)
                            } else if run.estimate.generationMode=="experimental-geometry-recipe",model.capability?.threeDConfigured==true {
                                if let generated=model.generatedURL {
                                    NavigationLink("查看并使用三维小屋") {
                                        HomeGeneratedPreview(url:generated,
                                            catalog:model.snapshot.flatMap{try? HomeGeneratedPresentation.catalog(layout:$0.layout,modelDigest:run.model?.modelDigest ?? "")},
                                            wallNames:model.snapshot.map{HomeGeneratedPresentation.wallNames(layout:$0.layout)},onUse:{
                                                try await model.adoptGenerated(sourceSceneID:scene.modelURL==nil ? nil:scene.document.id)
                                                if let onModelAdopted { onModelAdopted() } else { dismiss() }
                                            })
                                    }.buttonStyle(.borderedProminent).controlSize(.large)
                                } else if run.model?.status=="done" {
                                    Button("重新下载并检查模型") { model.observeModel() }.buttonStyle(.borderedProminent).disabled(model.busy)
                                } else if ["queued","working"].contains(run.model?.status ?? "") {
                                    ProgressView(model.generatedStage.isEmpty ? "正在制作三维小屋…":model.generatedStage)
                                    Button("停止三维生成") { Task { await model.cancelModel() } }.disabled(model.developmentReadOnly)
                                    if model.error != nil { Button("重新查询") { model.observeModel() } }
                                } else {
                                    Button(run.model==nil ? "生成三维小屋":"重新准备三维小屋") { Task { await model.startModel() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || model.developmentReadOnly)
                                }
                                Text("沿用已确认的外观，不再调用AI；下载后先旋转查看，原小屋和灯位保留。") .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("二维方案已确认。三维服务尚未接入，当前小屋和灯位保留。") .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !model.canResumeLocalRender,!model.retiredPreview,(run.photoReview==nil || run.workflow.inputs != model.snapshot?.inputs),["failed","needs_review","cancelled","superseded","done","not_started"].contains(run.status) || run.servicePin != model.connection?.certificatePin || run.workflow.inputs != model.snapshot?.inputs { Button("准备另一份方案与费用") { Task { await model.quote() } }.disabled(model.busy || !model.canQuote) }
                    }
                    if model.connection==nil { Button("连接生成服务") { connecting=true }.buttonStyle(.borderedProminent) }
                    else {
                        Text("生成服务：\(model.connection?.url.host ?? "")").font(.caption).foregroundStyle(.secondary)
                        if let capability=model.capability,!capability.configured { Text(capability.message).foregroundStyle(.secondary) }
                        if let capability=model.capability,capability.configured,!model.canQuote {
                            Text("生成服务需要支持实拍材质与同源三维交付，请更新服务后继续。现有扫描和照片保留。").foregroundStyle(.secondary)
                        }
                        Button("更换或检查连接") { connecting=true }.font(.callout)
                    }
                    if model.busy { ProgressView() }
                    }
                }.padding(24).frame(maxWidth:850)
                    .onChange(of:showAI) { _,expanded in
                        if expanded {
                            if !model.developmentReadOnly { Task { await model.prepareInterior() } }
                        } else { model.close() }
                    }
            }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea()).navigationTitle("小屋预览").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("保留并关闭") { dismiss() }.disabled(model.busy) } }
                .task {
                    if !model.developmentReadOnly { await model.prepareInterior() }
                    #if DEBUG
                    let args=CommandLine.arguments
                    if files.root.path.contains("/lu/work/"),args.contains("--analysis-quote-only") || args.contains("--analysis-resume-page") {
                        showAI=true;await model.load()
                    }
                    if files.root.path.contains("/lu/work/"),args.contains("--analysis-quote-only") {
                        await model.quote()
                        if let quote=model.estimate,let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1),args[i+1].contains("/lu/work/") {
                            try? JSONEncoder().encode(quote).write(to:URL(fileURLWithPath:args[i+1]).appendingPathComponent("native-quote.json"))
                        }
                    }
                    #endif
                }.onDisappear { model.close() }
                #if DEBUG
                .onChange(of:model.generatedURL) { _,url in
                    if url != nil,files.root.path.contains("/lu/work/"),CommandLine.arguments.contains("--analysis-resume-page"),CommandLine.arguments.contains("--generated-model-preview") { probeGeneratedPreview=true }
                }
                .sheet(isPresented:$probeGeneratedPreview) {
                    if let url=model.generatedURL { NavigationStack { HomeGeneratedPreview(url:url) } }
                }
                #endif
                .background {
                    #if DEBUG
                    DebugSimpleHomeCapture(name:"analysis-quote",ready:files.root.path.contains("/lu/work/") && CommandLine.arguments.contains("--analysis-quote-only") && model.estimate != nil,
                                           details:["quoteValidated":model.estimate != nil,"reusedRooms":model.estimate?.analysisReuses?.count ?? 0,"maximumCalls":model.estimate?.maximumProviderCalls ?? -1,"photosUploaded":0,"modelRequests":0])
                    #endif
                }
                .sheet(isPresented:$connecting,onDismiss:{ Task { await model.prepareInterior() } }) { HomeGeneratorConnectionView(allowCamera:!retainingCamera) }
                .sheet(isPresented:$supplementPhotos,onDismiss:{ Task {
                    await model.load()
                    if quoteAfterPhotos { quoteAfterPhotos=false;await model.quote() }
                } }) {
                    HomeRoomPhotosScreen(files:files,draft:draft,layout:layout,initialRoomID:model.run?.photoReview?.rooms.first?.roomID,photoReview:model.run?.photoReview,onReadyForDesign:{ quoteAfterPhotos=true;supplementPhotos=false })
                }
        }.tint(HomeShellStyle.accent).preferredColorScheme(.light)
    }
    @ViewBuilder private var generationConsent: some View {
        if let quote=model.estimate {
            VStack(alignment:.leading,spacing:14) {
                if let amount=quote.estimatedUSD { Text("本次预计 US$\(amount.formatted(.number.precision(.fractionLength(2))))").font(.title2.bold()) }
                else { Text("将使用本机代理账户额度").font(.title2.bold()) }
                if quote.generationMode=="experimental-geometry-recipe" { Text("按家的布局整理外观").font(.headline);Text("一起整理家具、颜色和墙面装饰，保留户型与摆放，适度简化比例。先看预览，再决定是否继续。") .font(.callout).foregroundStyle(.secondary) }
                if quote.generationMode=="experimental-geometry-recipe" {
                    Text("照片分析：\(quote.visionModel) · 预览由程序渲染，本次不调用图像生成模型。") .font(.caption).foregroundStyle(.secondary)
                } else if quote.generationMode==HomeMiniaturePreviewContract.mode {
                    Text("图像生成：\(quote.imageModel)") .font(.caption).foregroundStyle(.secondary)
                }
                if quote.generationMode==HomeMiniaturePreviewContract.mode { Text("整体创作我的小屋").font(.headline);Text("保留大体布局与家的特点，整理杂物，生成一张可以先看效果的小屋图片。") .font(.callout).foregroundStyle(.secondary) }
                if let reuses=quote.analysisReuses,!reuses.isEmpty { Text("沿用 \(reuses.count) 个房间已完成的颜色与款式理解，减少重复分析。") .font(.callout) }
                if quote.generationMode==HomeMiniaturePreviewContract.mode {
                    Text("将使用 \(quote.roomCount) 个房间的户型与 \(quote.photoCount) 张已有照片，通过已连接的服务整体创作一次；无需逐件制作家具。原资料和灯位保留。") .font(.callout)
                } else {
                    Text("将发送 \(quote.roomCount) 个房间的户型与机位资料、\(quote.objectCount) 件主要家具记录，以及 \(quote.photoCount) 张照片（\(ByteCountFormatter.string(fromByteCount:Int64(quote.photoBytes),countStyle:.file))）至已连接的生成服务，再由 OpenAI 处理。服务另会使用开发阶段已确认的风格参考图。") .font(.callout)
                }
                if quote.billingMode=="proxy_unpriced",let count=quote.maximumProviderCalls {
                    Text("本次最多 \(count) 次接口请求。实际扣费尚未核实，不代表免费，也没有金额封顶；代理自身可能重试。") .font(.callout)
                }
                Text(quote.disclosure).font(.caption).foregroundStyle(.secondary)
                Text("生成时会结束本次相机定位，已保存的照片和机位仍保留。") .font(.caption).foregroundStyle(.secondary)
                Button(quote.billingMode=="proxy_unpriced" ? "同意使用代理额度并生成样式":"同意并生成室内样式") {
                    if quote.expiresAt<=Date().timeIntervalSince1970 { Task { await model.quote() } }
                    else { onBeginGeneration?();Task { await model.start() } }
                }.buttonStyle(.borderedProminent).disabled(model.busy || model.developmentReadOnly)
                Button("更新费用估算") { Task { await model.quote() } }.font(.callout).disabled(model.busy)
            }.padding(20).background(.white,in:RoundedRectangle(cornerRadius:22))
        } else if model.run==nil,model.canQuote { Button("查看生成范围与费用") { Task { await model.quote() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy) }
    }

}

/// Same coordinate mapping as the server compositor; never an editable floor plan.
struct HomeDesignImageComparison:View {
    let data:Data,layout:HomeFloorPlan,current:Bool
    let review:HomeDesignReview?
    let appearanceOnly:Bool
    let fixedLayout:Bool
    let miniatureScene:Bool
    let obliqueFixedLayout:Bool
    @State private var comparing:Bool
    @State private var expanded=false
    @State private var zoom:CGFloat=1
    @State private var zoomBase:CGFloat=1
    init(data:Data,layout:HomeFloorPlan,current:Bool,review:HomeDesignReview?=nil,appearanceOnly:Bool=false,fixedLayout:Bool=false,miniatureScene:Bool=false,obliqueFixedLayout:Bool=false) {
        self.data=data;self.layout=layout;self.current=current;self.review=review
        self.appearanceOnly=appearanceOnly
        self.fixedLayout=fixedLayout
        self.miniatureScene=miniatureScene
        self.obliqueFixedLayout=obliqueFixedLayout
        _comparing=State(initialValue:review != nil)
    }
    private var rooms:[HomeFloorRoom] { review.map { proof in layout.rooms.filter { $0.id==proof.roomID } } ?? layout.rooms }
    var body:some View {
        if let image=UIImage(data:data) {
            VStack(alignment:.leading,spacing:10) {
                artwork(image).clipShape(RoundedRectangle(cornerRadius:22)).onTapGesture { zoom=1;zoomBase=1;expanded=true }
                if current,!appearanceOnly,!miniatureScene { Toggle(obliqueFixedLayout ? "对照原户型":"对照户型与家具位置",isOn:$comparing).font(.callout) }
                else if !current { Text("这是旧版资料的候选，仅作历史查看。") .font(.caption).foregroundStyle(.secondary) }
                Text(obliqueFixedLayout ? "近侧墙降低显示，方便看清家具；可对照原户型查看完整墙线。点开图片可放大。":"点开图片可放大查看。") .font(.caption).foregroundStyle(.secondary)
            }
            .sheet(isPresented:$expanded) {
                NavigationStack {
                    VStack {
                        if current,!appearanceOnly,!miniatureScene { Toggle(obliqueFixedLayout ? "对照原户型":"对照户型与家具位置",isOn:$comparing).padding(.horizontal) }
                        GeometryReader { geometry in
                            let base=min(geometry.size.width/image.size.width,geometry.size.height/image.size.height)
                            ScrollView([.horizontal,.vertical]) {
                                artwork(image).frame(width:image.size.width*base*zoom,height:image.size.height*base*zoom)
                                    .frame(minWidth:geometry.size.width,minHeight:geometry.size.height)
                            }.simultaneousGesture(MagnificationGesture().onChanged { zoom=min(5,max(1,zoomBase*$0)) }.onEnded { _ in zoomBase=zoom })
                        }
                    }.background(HomeShellStyle.canvas).navigationTitle(miniatureScene ? "小屋外观":appearanceOnly ? "家具外观候选":review==nil ? "二维方案":"保留的房间候选").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { expanded=false } }
                }
            }
        }
    }
    private func artwork(_ image:UIImage)->some View {
        Image(uiImage:image).resizable().aspectRatio(image.size,contentMode:.fit)
            .opacity(obliqueFixedLayout && comparing && current ? 0:1)
            .overlay {
                if comparing,current,!appearanceOnly,!miniatureScene {
                    if obliqueFixedLayout {
                        HomeFloorPlanCanvas(plan:layout,selectedRoom:nil,editing:false,selection:nil,onSelect:{ _ in },onChange:{ _ in })
                            .background(HomeShellStyle.canvas).allowsHitTesting(false)
                    } else {
                    GeometryReader { geometry in
                        Canvas { context,_ in
                            let vertices=layout.rooms.flatMap { $0.plan.vertices }
                            let minX=vertices.map(\.x).min() ?? 0,maxX=vertices.map(\.x).max() ?? 1
                            let minZ=vertices.map(\.z).min() ?? 0,maxZ=vertices.map(\.z).max() ?? 1
                            let scale=min(3800/max(1,maxX-minX),3800/max(1,maxZ-minZ))
                            let width=Double(max(512,Int((maxX-minX)*scale)+140)),height=Double(max(512,Int((maxZ-minZ)*scale)+140))
                            func point(_ x:Double,_ z:Double)->CGPoint {
                                if let f=review?.frame { return .init(x:(x-f.originX)*f.scale/1024*geometry.size.width,y:(z-f.originZ)*f.scale/1024*geometry.size.height) }
                                if fixedLayout {
                                    let span=max(maxX-minX,maxZ-minZ,1)*1.13
                                    return .init(x:(0.5+(x-(minX+maxX)/2)/span)*geometry.size.width,y:(0.5+(z-(minZ+maxZ)/2)/span)*geometry.size.height)
                                }
                                return .init(x:((x-minX)*scale+70)/width*geometry.size.width,y:((z-minZ)*scale+70)/height*geometry.size.height)
                            }
                            for room in rooms {
                                var outline=Path()
                                if let first=room.plan.vertices.first {
                                    outline.move(to:point(first.x,first.z))
                                    for vertex in room.plan.vertices.dropFirst() { outline.addLine(to:point(vertex.x,vertex.z)) };outline.closeSubpath()
                                }
                                context.stroke(outline,with:.color(.white.opacity(0.9)),lineWidth:5)
                                context.stroke(outline,with:.color(HomeShellStyle.accent),style:.init(lineWidth:2,dash:[7,4]))
                                for item in room.furniture {
                                    let t=item.transform,w=item.dimensions[0]/2,d=item.dimensions[2]/2
                                    let corners=[(-w,-d),(w,-d),(w,d),(-w,d)].map { x,z in point(t[12]+t[0]*x+t[8]*z,t[14]+t[2]*x+t[10]*z) }
                                    var footprint=Path();footprint.move(to:corners[0]);for corner in corners.dropFirst() { footprint.addLine(to:corner) };footprint.closeSubpath()
                                    context.stroke(footprint,with:.color(.white.opacity(0.9)),lineWidth:4)
                                    context.stroke(footprint,with:.color(HomeShellStyle.accent),style:.init(lineWidth:2,dash:[5,3]))
                                }
                                for opening in room.plan.openings {
                                    if let (a,b)=room.plan.edge(opening.wallID) {
                                        let half=opening.width/room.plan.length(opening.wallID)/2
                                        var line=Path();line.move(to:point(a.x+(b.x-a.x)*(opening.position-half),a.z+(b.z-a.z)*(opening.position-half)))
                                        line.addLine(to:point(a.x+(b.x-a.x)*(opening.position+half),a.z+(b.z-a.z)*(opening.position+half)))
                                        context.stroke(line,with:.color(opening.kind == .window ? .cyan:.orange),lineWidth:5)
                                    }
                                }
                            }
                        }
                    }.allowsHitTesting(false)
                    }
                }
            }
    }
}

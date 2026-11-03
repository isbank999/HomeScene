#if DEBUG
import SwiftUI

struct DebugHomeGeneratorProbe:View {
    private struct Fixture:Decodable { let captureRoot:URL;let draftID:UUID;let layoutID:UUID }
    @State private var files:HomeStructureDraftFiles?
    @State private var draft:HomeStructureDraft?
    @State private var layout:HomeFloorPlan?
    @State private var connection:HomeGeneratorConnection?
    @State private var proofDone=false
    @State private var problem:String?
    @State private var comparisonImage:Data?
    @State private var comparisonLayout:HomeFloorPlan?
    @State private var comparisonReview:HomeDesignReview?
    @State private var appearanceImage:Data?
    @State private var appearanceReview:HomeDesignAppearanceReview?
    @State private var photoReview:HomeDesignPhotoReview?
    private var retainedProbe:Bool { CommandLine.arguments.contains("--analysis-quote-only") || CommandLine.arguments.contains("--analysis-resume-page") }
    var body:some View {
        Group {
            if let photoReview,let layout {
                NavigationStack {
                    ScrollView { HomePhotoNeedsCard(layout:layout,review:photoReview).padding(24).frame(maxWidth:850) }
                        .frame(maxWidth:.infinity).background(HomeShellStyle.canvas).navigationTitle("需要补充的参考")
                }
            }
            else if let appearanceImage,let layout,let appearanceReview {
                NavigationStack {
                    ScrollView { VStack(alignment:.leading,spacing:16) {
                        Text("已返回的家具外观").font(.title.bold())
                        Text(appearanceReview.summary).foregroundStyle(.secondary)
                        HomeDesignImageComparison(data:appearanceImage,layout:layout,current:true,appearanceOnly:true)
                        Text("只读核对：没有新增 AI 调用，不能批准为全屋方案。") .font(.caption).foregroundStyle(.secondary)
                    }.padding(24).frame(maxWidth:850) }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas)
                }
            }
            else if let comparisonImage,let comparisonLayout,let comparisonReview {
                NavigationStack {
                    ScrollView { VStack(alignment:.leading,spacing:16) {
                        Text("保留的房间候选").font(.title.bold())
                        Text(comparisonReview.summary).foregroundStyle(.secondary)
                        HomeDesignImageComparison(data:comparisonImage,layout:comparisonLayout,current:true,review:comparisonReview)
                        Text("开发核对：只读候选，本次未调用 AI").font(.caption).foregroundStyle(.secondary)
                    }.padding(24).frame(maxWidth:850) }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas)
                }
            }
            else if let files,let draft,let layout,let connection { HomeDesignPreviewScreen(files:files,draft:draft,layout:layout,connection:connection).safeAreaInset(edge:.top) { Text(retainedProbe ? "开发核对：留存资料副本 · 未调用 AI":"开发联调：受控资料，未调用 AI").font(.caption).padding(8) } }
            else if let problem { Text(problem).padding() }
            else { ProgressView("正在核对 HTTPS 联调…") }
        }.background(DebugSimpleHomeCapture(name:"design-service",ready:proofDone,details:["pinnedTLS":proofDone,"wrongPinRejected":proofDone,"fixtureOnly":appearanceImage == nil && photoReview == nil && !retainedProbe,"sourceCopyOnly":appearanceImage != nil || photoReview != nil || retainedProbe,"aiRequests":0,"comparisonLoaded":comparisonImage != nil,"appearanceLoaded":appearanceImage != nil,"photoNeedsLoaded":photoReview != nil]))
            .task {
                let args=CommandLine.arguments
                guard let a=args.firstIndex(of:"--design-fixture"),args.indices.contains(a+1),let b=args.firstIndex(of:"--design-connection"),args.indices.contains(b+1),let c=args.firstIndex(of:"--probe-directory"),args.indices.contains(c+1) else { return }
                let directory=URL(fileURLWithPath:args[c+1])
                var step="read_fixture"
                var networkClient:HomeDesignClient?
                do {
                    let fixture=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:URL(fileURLWithPath:args[a+1])))
                    let connection=try HomeGeneratorConnection.decode(Data(contentsOf:URL(fileURLWithPath:args[b+1])))
                    let client=HomeDesignClient(connection);defer { client.close() }
                    networkClient=client
                    step="https_capability"
                    let capability=try await client.json(HomeGeneratorCapability.self,"v1/capabilities")
                    step="configuration_guard"
                    guard !capability.configured || args.contains("--appearance-task") || args.contains("--photo-task") || args.contains("--analysis-quote-only") || args.contains("--analysis-resume-page") else { throw HomeDesignServiceFailure.invalid }
                    let wrong=HomeDesignClient(.init(url:connection.url,certificatePin:String(repeating:"a",count:64),token:connection.token));defer { wrong.close() }
                    step="wrong_pin"
                    var refused=false
                    do { _ = try await wrong.json(HomeGeneratorCapability.self,"v1/capabilities") } catch { refused=true }
                    guard refused else { throw HomeDesignServiceFailure.invalid }
                    step="load_fixture_layout"
                    let files=HomeStructureDraftFiles(root:fixture.captureRoot),draft=try files.load(fixture.draftID),layout=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
                    guard layout.id==fixture.layoutID else { throw HomeDesignServiceFailure.stale }
                    if (args.contains("--analysis-quote-only") || args.contains("--analysis-resume-page")),files.root.path.contains("/lu/work/") {
                        self.files=files;self.draft=draft;self.layout=layout;self.connection=connection;proofDone=true;return
                    }
                    if let taskIndex=args.firstIndex(of:"--photo-task"),args.indices.contains(taskIndex+1),let id=UUID(uuidString:args[taskIndex+1]) {
                        step="photo_needs_status"
                        let snapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:layout),storage=HomeDesignRunFiles(capture:files,draft:draft)
                        guard let run=try storage.load()?.0,run.request.id==id,run.workflow.inputs==snapshot.inputs else { throw HomeDesignServiceFailure.invalid }
                        let status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(id.uuidString)")
                        guard ["failed","needs_review","superseded"].contains(status.status),status.result==nil,let review=status.photoReview else { throw HomeDesignServiceFailure.invalid }
                        try review.validate(snapshot:snapshot,request:run.request)
                        self.layout=layout;photoReview=review;proofDone=true;return
                    }
                    if let taskIndex=args.firstIndex(of:"--appearance-task"),args.indices.contains(taskIndex+1),let id=UUID(uuidString:args[taskIndex+1]) {
                        step="appearance_status"
                        let snapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:layout),storage=HomeDesignRunFiles(capture:files,draft:draft)
                        guard let run=try storage.load()?.0,run.request.id==id,run.workflow.inputs==snapshot.inputs else { throw HomeDesignServiceFailure.invalid }
                        let status=try await client.json(HomeDesignServiceStatus.self,"v1/jobs/\(id.uuidString)")
                        guard status.status=="failed",let review=status.appearanceReview,status.result==nil else { throw HomeDesignServiceFailure.invalid }
                        step="appearance_download"
                        let image=try await client.data("v1/jobs/\(id.uuidString)/appearance-review.png")
                        try storage.storeRejectedAppearance(image:image,review:review,snapshot:snapshot,request:run.request)
                        self.files=files;self.draft=draft;self.layout=layout;appearanceImage=image;appearanceReview=review;proofDone=true
                        return
                    }
                    if let imageIndex=args.firstIndex(of:"--comparison-image"),args.indices.contains(imageIndex+1),
                       let layoutIndex=args.firstIndex(of:"--comparison-layout"),args.indices.contains(layoutIndex+1),
                       let reviewIndex=args.firstIndex(of:"--comparison-review"),args.indices.contains(reviewIndex+1) {
                        step="read_comparison_copy"
                        let image=try Data(contentsOf:URL(fileURLWithPath:args[imageIndex+1]))
                        let layoutData=try Data(contentsOf:URL(fileURLWithPath:args[layoutIndex+1]))
                        let compared=try JSONDecoder().decode(HomeFloorPlan.self,from:layoutData).validated()
                        let review=try JSONDecoder().decode(HomeDesignReview.self,from:Data(contentsOf:URL(fileURLWithPath:args[reviewIndex+1])))
                        guard HomeStructureDraft.digest(image)==review.imageDigest,HomeStructureDraft.digest(layoutData)==review.layoutDigest,
                              compared.rooms.contains(where:{ $0.id==review.roomID }) else { throw HomeDesignServiceFailure.invalid }
                        comparisonImage=image;comparisonLayout=compared;comparisonReview=review
                    }
                    self.files=files;self.draft=draft;self.layout=layout;self.connection=connection;proofDone=true
                } catch {
                    problem="HTTPS 联调未通过，未提交素材或生成。"
                    let safe:[String:Any]=["passed":false,"stage":step,"domain":(error as NSError).domain,"code":(error as NSError).code,"transport":networkClient?.debugTransportState ?? "not_started"]
                    try? JSONSerialization.data(withJSONObject:safe).write(to:directory.appendingPathComponent("design-service-error.json"))
                }
            }
    }
}
#endif

import SwiftUI
import HomeKit
import UniformTypeIdentifiers

/// D2: a local browsing/control shell. It has no AI requests or simulated generation.
struct HomeShellView:View {
    @EnvironmentObject private var home:HomeStore
    @EnvironmentObject private var scene:SceneStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var project:WholeHomeStore
    @StateObject private var camera=ViewerCameraControls()
    @State private var inventory:HomeShellInventory?
    @State private var scope=HomeShellScope.current
    @State private var route:HomeShellRoute?
    @State private var importing=false
    @State private var deferred:(()->Void)?
    @State private var received:URL?
    @State private var incoming:URL?
    @State private var loading=true
    @State private var loadError:String?
    @State private var inventoryError:String?
    @State private var creationError:String?
    @State private var reload=UUID()
    @State private var framedKey=""
    @State private var creation:HomeCreationResume?
    @State private var refined:HomeRefinedModelFiles.Loaded?
    @State private var refinedError:String?
    private var usesRefined:Bool { scope == .current && refined?.state.active==true }
    private var refinedLamps:[HomeRefinedLamp] { usesRefined ? (refined?.state.lamps.filter{$0.contextID==home.bindingContextID} ?? []):[] }
    private var creationFiles:HomeStructureDraftFiles { .init(root:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/CreationDrafts")) }
    @AppStorage("HomeScene.NewHomeIntroductionShown") private var introduced=false
    init(featureAccess:any FeatureAccessProviding=AllowAllFeatureAccess()) {
        _project=StateObject(wrappedValue:WholeHomeStore(featureAccess:featureAccess))
    }
    private var contextKey:String { "\(project.document.id)-\(project.document.revision)-\(scene.document.id)-\(scene.document.modelFile)-\(scene.document.assets?.model ?? "")-\(reload)" }
    private var room:HomeLayoutRoom? {
        if case .room(let id)=scope { return inventory?.rooms.first { $0.record.id==id } };return nil
    }
    private var document:SceneDocument { room?.document ?? scene.document }
    private var modelURL:URL? { usesRefined ? refined?.url:room?.modelURL ?? scene.modelURL }
    private var name:String {
        if usesRefined { return refined?.state.candidate.title ?? "精修小屋" }
        if scope == .wholeHome { return "全屋" }
        return room?.record.name ?? project.document.rooms.first(where:{ $0.sceneID==scene.document.id })?.name ?? scene.document.origin?.name ?? "当前房间"
    }
    private var points:[BindingPoint] { usesRefined ? []:inventory?.points(scope:scope,current:scene.document,contextID:home.bindingContextID) ?? scene.document.resolvedPoints(contextID:home.bindingContextID) }
    private var controls:[DeviceControl] {
        HomeShellDevices.controls(home.controls,bound:usesRefined || (modelURL==nil && sources==nil) ? nil:points.map(\.control),policy:.homeKit)
    }
    private var sources:[RoomCompositionSource]? {
        guard scope == .wholeHome,let inventory,inventory.canShowWholeHome,let layout=inventory.layout else { return nil }
        return inventory.rooms.compactMap { room in
            guard let pose=layout.poses.first(where:{ $0.roomID==room.record.id }) else { return nil }
            return .init(room:room,pose:pose,furniture:SceneRealityPresentation.furniture(FurnitureRenderItem.items(room:room.record,document:room.document,directory:project.directory),preserveSolidScan:room.document.captureRepresentation == .solidMesh),renderStyle:.original,preserveScanAppearance:true)
        }
    }
    var body:some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment:.leading,spacing:24) {
                        header
                        if refined != nil { refinedCard }
                        else if let creation { creationCard(creation) }
                        if modelURL != nil || sources != nil {
                            stage.frame(height:max(310,min(geometry.size.height*0.58,600)))
                            deviceSection
                        } else { emptyHome.frame(minHeight:max(360,geometry.size.height*0.66));deviceSection }
                        if let message=scene.error ?? project.error ?? inventoryError { notice(message) }
                        if let creationError { notice(creationError) }
                        if let refinedError { notice(refinedError) }
                    }.padding(.horizontal,20).padding(.top,12).padding(.bottom,30)
                }.background(HomeShellStyle.canvas.ignoresSafeArea())
            }
            .toolbar(.hidden,for:.navigationBar)
            .tint(HomeShellStyle.accent)
            .task(id:contextKey) { await readInventory();await readCreation();await readRefined() }
            .task {
                #if DEBUG
                if CommandLine.arguments.contains("--simple-home-capture") { return }
                #endif
                if !introduced,route==nil,scene.pendingImport==nil,project.pendingProjectImport==nil { introduced=true;route = .guide }
            }
            .onChange(of:phase) { _,value in if value == .active { home.refresh();if route==nil { Task { await readCreation();await readRefined() } } } }
            .onChange(of:scope) { _,_ in loading=true;loadError=nil;framedKey="" }
            .sheet(item:$route,onDismiss:runDeferred) { destination in sheet(destination) }
            .sheet(item:$scene.pendingImport,onDismiss:{ scene.discardImport() }) { SceneImportView(scene:scene,home:home,prepared:$0) }
            .sheet(item:$project.pendingProjectImport,onDismiss:{ project.discardProjectImport() }) { WholeHomeImportView(project:project,prepared:$0) }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.homeScenePackage,.json,.usdz],allowsMultipleSelection:true) { result in
                switch result { case .success(let files):Task { await prepareImport(files) };case .failure(let error):scene.error=error.localizedDescription }
            }
            .onOpenURL { url in
                // An incoming package must not dismiss a live scan or unsaved legacy editor.
                if route == .create || route == .existing || route?.isCreationResume==true {
                    if incoming==nil { incoming=url } else { scene.error="已有文件等候导入，请先完成当前步骤。" }
                } else { presentAfterDismiss { Task { await prepareImport([url]) } } }
            }
            .background {
                #if DEBUG
                DebugSimpleHomeCapture(name:"new-home",ready:route==nil && (modelURL==nil || !loading),details:["newShell":true,"room":name,"wholeHome":scope == .wholeHome,"visibleDevices":controls.count,"hasScene":modelURL != nil,"aiRequests":0])
                #endif
            }
        }
        .preferredColorScheme(.light)
    }
    private var header:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("我的小屋").font(.largeTitle.bold())
                Spacer()
                Button { route = .create } label:{ Image(systemName:"plus").frame(width:44,height:44) }.accessibilityLabel("创建或导入小屋")
                Button { route = .settings } label:{ Image(systemName:"ellipsis").frame(width:44,height:44) }.accessibilityLabel("小屋设置与资料")
            }
            HStack {
                Menu {
                    Button("当前房间") { scope = .current }
                    if let inventory {
                        if inventory.canShowWholeHome { Button("全屋") { scope = .wholeHome } }
                        ForEach(inventory.rooms,id:\.record.id) { room in Button(room.record.name) { scope = .room(room.record.id) } }
                    }
                } label:{ Label(name,systemImage:"chevron.down").font(.headline).padding(.horizontal,14).padding(.vertical,10).background(.white.opacity(0.75),in:Capsule()) }
                Spacer()
                if !home.ready { ProgressView().controlSize(.small);Text("正在连接家庭").font(.caption).foregroundStyle(.secondary) }
                else if !home.authorized { Button("家庭访问") { route = .devices }.font(.callout) }
            }
        }
    }
    private func creationCard(_ value:HomeCreationResume)->some View {
        Button { route = .resume(value) } label:{
            HStack(spacing:14) {
                Image(systemName:"house.and.flag").font(.title2).foregroundStyle(HomeShellStyle.accent)
                VStack(alignment:.leading,spacing:5) {
                    Text(value.title).font(.headline).foregroundStyle(.primary)
                    Text(value.summary).font(.subheadline).foregroundStyle(.secondary)
                    Text(value.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer();Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(.white,in:RoundedRectangle(cornerRadius:22))
        }.buttonStyle(.plain)
    }
    private var refinedCard:some View {
        Button { route = .refined } label:{
            HStack(spacing:14) {
                Image(systemName:"house.fill").font(.title2).foregroundStyle(HomeShellStyle.accent)
                VStack(alignment:.leading,spacing:5) {
                    Text("精修小屋").font(.headline).foregroundStyle(.primary)
                    Text(refined?.state.active==true ? "正在使用 · 查看或恢复原小屋":"模型已准备好 · 旋转查看并采用").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer();Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:22))
        }.buttonStyle(.plain)
    }
    private func readRefined()async {
        let files=HomeRefinedModelFiles.application,id=scene.modelURL == nil ? nil:scene.document.id
        do {
            let value=try await Task.detached(priority:.utility) { try files.load(sourceSceneID:id) }.value
            guard !Task.isCancelled,id==(scene.modelURL == nil ? nil:scene.document.id) else { return }
            let changed=refined?.state.active != value?.state.active || refined?.state.candidate.id != value?.state.candidate.id
            refined=value;refinedError=nil
            if changed { framedKey="";camera.retainedPose=nil;loading=true;loadError=nil }
        } catch { refined=nil;refinedError=error.localizedDescription }
        #if DEBUG
        if CommandLine.arguments.contains("--show-refined-model"),refined != nil,route==nil { route = .refined }
        #endif
    }
    private func readCreation()async {
        let files=creationFiles
        do {
            let value=try await Task.detached(priority:.utility) { try HomeCreationResume.latest(files:files) }.value
            guard !Task.isCancelled else { return };creation=value;creationError=nil
        } catch {
            guard !Task.isCancelled else { return }
            creationError="创建草稿暂时无法读取，资料仍保留。请稍后重新打开。"
        }
    }
    private var stage:some View {
        ZStack(alignment:.bottom) {
            if route == nil {
                RoomViewer(modelURL:scope == .wholeHome ? nil:modelURL,points:points,controls:home.controls,busy:home.busy,
                    onTap:{ id in
                        loadError=nil
                        if usesRefined,let lamp=refinedLamps.first(where:{$0.control==id}) { home.toggleLamp(lamp.target) }
                        else { route = .device(id) }
                    },onError:{ loadError=$0 },catalog:usesRefined ? refined?.state.candidate.catalog:scope == .wholeHome ? nil:document.catalog,
                    appearance:usesRefined ? nil:document.appearance,cameraControls:camera,onLoading:{ busy,error in
                        loading=busy;loadError=error
                        if !busy,error==nil,framedKey != "\(scope)-\(contextKey)" {
                            camera.send(.frame(nil,.oblique));framedKey="\(scope)-\(contextKey)"
                        }
                    },composition:sources,furniture:usesRefined || scope == .wholeHome ? []:SceneRealityPresentation.furniture(project.furnitureItems(for:document),preserveSolidScan:document.captureRepresentation == .solidMesh),renderStyle:.original,cutawayWalls:true,
                    initialCameraPose:camera.retainedPose,lampTargets:usesRefined || scope == .wholeHome ? []:project.lampTargets(for:document,contextID:home.bindingContextID),lampPolicy:.homeKit,lampAuthorized:home.authorized,lampErrors:home.controlErrors,captureRepresentation:usesRefined ? nil:document.captureRepresentation,backgroundOverride:UIColor(HomeShellStyle.stage),miniatureStudio:usesRefined,wallObjectNames:usesRefined ? refined?.state.candidate.wallNames:nil,refinedLamps:refinedLamps)
            } else { Color.clear }
            if loading,route==nil { ProgressView("正在打开小屋…").padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)).frame(maxHeight:.infinity) }
            HStack {
                Text("拖动旋转 · 双指缩放").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { camera.send(.frame(nil,.oblique)) } label:{ Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:44,height:44) }.accessibilityLabel("适应画面")
            }.padding(12).background(.regularMaterial,in:Capsule()).padding(10)
        }.background(HomeShellStyle.stage,in:RoundedRectangle(cornerRadius:28)).clipShape(RoundedRectangle(cornerRadius:28))
        .overlay(alignment:.topLeading) { if let loadError { notice(loadError).padding() } }
        .accessibilityElement(children:.contain)
        .accessibilityLabel("\(name)三维模型")
    }
    private var emptyHome:some View {
        VStack(spacing:22) {
            Image(systemName:"house").font(.system(size:72,weight:.ultraLight)).foregroundStyle(HomeShellStyle.accent)
            Text("把家变成小屋").font(.title.bold())
            Text("先留下家的布局，再用照片创造喜欢的样子。").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("创建我的小屋") { route = .create }.buttonStyle(.borderedProminent).controlSize(.large)
            Button("导入已有小屋") { importing=true }.font(.callout)
        }.frame(maxWidth:.infinity).padding(24)
    }
    private var deviceSection:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack { Text(modelURL==nil || usesRefined ? "家庭设备":"房间设备").font(.title2.bold());Spacer();Button("全部设备") { route = .devices }.font(.callout) }
            if controls.isEmpty {
                Text(home.authorized ? "还没有对应到这里的设备，可从全部设备中查看。":"允许家庭访问后，就能在这里控制设备。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical,12)
            } else {
                TimelineView(.periodic(from:.now,by:15)) { timeline in
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:145),spacing:12)],spacing:12) {
                        ForEach(Array(controls.prefix(6))) { control in
                            HomeShellDeviceTile(control:control,status:status(control,now:timeline.date)) { route = .device(control.id) }
                        }
                    }
                }
            }
        }
    }
    private func notice(_ message:String)->some View { Label(message,systemImage:"info.circle").font(.callout).foregroundStyle(.secondary).padding(14).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.75),in:RoundedRectangle(cornerRadius:16)) }
    private func status(_ control:DeviceControl,now:Date=Date())->HomeControlStatus {
        .evaluate(control:control,ready:home.ready,authorized:home.authorized,busy:home.serviceBusy(control.id),reading:home.readingControls.contains(control.id),error:home.controlErrors[control.id],updatedAt:home.statusUpdates[control.id],now:now,policy:.homeKit)
    }
    @ViewBuilder private func sheet(_ destination:HomeShellRoute)->some View {
        switch destination {
        case .device(let id):HomeShellDeviceSheet(home:home,id:id)
        case .devices:HomeShellDeviceList(home:home,onSelect:{ id in presentAfterDismiss { route = .device(id) } })
        case .guide:HomeShellGuide(onCreate:{ presentAfterDismiss { route = .create } })
        case .create:HomeLocalCreationScreen(onImport:{ presentAfterDismiss { importing=true } },onModelAdopted:adoptedGeneratedModel)
        case .existing:ContentView(featureAccess:project.featureAccess).environmentObject(home).environmentObject(scene)
                .safeAreaInset(edge:.top) { HStack { Text("现有资料").font(.headline);Spacer();Button("返回小屋") { route=nil } }.padding().background(.bar) }
                .onDisappear { project.reloadSavedDocument();reload=UUID() }
        case .receive:SceneQRReceiveView(onReceive:{ file in received=file;route=nil })
        case .exportScene:ScenePackageExportView(scene:scene)
        case .exportProject:ScenePackageExportView(scene:scene,project:project)
        case .settings:settings
        case .refined:HomeRefinedModelView(files:.application,sourceSceneID:scene.modelURL == nil ? nil:scene.document.id,onSelection:{ reload=UUID() })
        case .generator(let initial):HomeGeneratorConnectionView(initial:initial)
        case .resume(let value):
            if let layout=value.layout {
                if value.readyForDesign { HomeDesignPreviewScreen(files:creationFiles,draft:value.draft,layout:layout,onModelAdopted:adoptedGeneratedModel) }
                else { HomeRoomPhotosScreen(files:creationFiles,draft:value.draft,layout:layout,onModelAdopted:adoptedGeneratedModel) }
            } else { HomeFloorReviewScreen(files:creationFiles,draft:value.draft,onModelAdopted:adoptedGeneratedModel) }
        }
    }
    private func adoptedGeneratedModel() { route=nil;reload=UUID() }
    private var settings:some View {
        NavigationStack {
            List {
                Section("小屋资料") {
                    if refined != nil { Button("精修小屋",systemImage:"house.fill") { presentAfterDismiss { route = .refined } } }
                    Button("导入小屋文件",systemImage:"square.and.arrow.down") { presentAfterDismiss { importing=true } }
                    Button("二维码接收",systemImage:"qrcode") { presentAfterDismiss { route = .receive } }
                    if scene.modelURL != nil,!usesRefined { Button("分享当前房间",systemImage:"square.and.arrow.up") { presentAfterDismiss { route = .exportScene } } }
                    if !project.document.rooms.isEmpty { Button("分享全屋项目",systemImage:"house") { presentAfterDismiss { route = .exportProject } } }
                    Text("已保存 \(project.document.rooms.count) 个房间。原扫描、照片与绑定继续保留。").font(.caption).foregroundStyle(.secondary)
                }
                Section("帮助") { Button("使用指南",systemImage:"hand.draw") { presentAfterDismiss { route = .guide } };Button("刷新家庭设备",systemImage:"arrow.clockwise") { home.refresh() } }
                Section { Button("连接生成服务",systemImage:"network") { presentAfterDismiss { route = .generator(nil) } } }
                Section { Button("现有资料与工具",systemImage:"folder") { presentAfterDismiss { route = .existing } } } footer:{ Text("过渡期间保留原有房间、照片和编辑工具。") }
                if let error=home.message { Section("家庭连接") { Text(error).foregroundStyle(.secondary) } }
            }.navigationTitle("设置").toolbar { Button("完成") { route=nil } }
        }
    }
    private func presentAfterDismiss(_ action:@escaping()->Void) { if route != nil { deferred=action;route=nil } else { action() } }
    private func runDeferred() {
        Task { await readCreation();await readRefined() }
        if let file=incoming { incoming=nil;deferred=nil;Task { await prepareImport([file]) } }
        else if let file=received { received=nil;Task { await prepareImport([file]);try? FileManager.default.removeItem(at:file) } }
        else { let action=deferred;deferred=nil;action?() }
    }
    private func prepareImport(_ files:[URL])async {
        guard scene.pendingImport==nil,project.pendingProjectImport==nil,!scene.packageBusy,!project.transferBusy else { scene.error="另一份小屋资料正在处理，请先完成当前操作。";return }
        if files.count==1,let url=files.first {
            do {
                if url.scheme=="homescene-generator" {
                    if url.host=="provided",url.query==nil,url.fragment==nil,["","/"].contains(url.path) {
                        guard let connection=try HomeGeneratorConnection.provided() else { throw HomeDesignServiceFailure.invalid }
                        route = .generator(connection)
                    } else { route = .generator(try HomeGeneratorConnection.code(url.absoluteString)) }
                    return
                }
                if url.isFileURL,url.pathExtension.lowercased()=="homescene-generator" {
                    let access=url.startAccessingSecurityScopedResource();defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 9000)<=8192 else { throw HomeDesignServiceFailure.invalid }
                    route = .generator(try HomeGeneratorConnection.decode(Data(contentsOf:url)));return
                }
            } catch { scene.error="生成服务连接码或文件无法验证。";return }
        }
        if files.count==1,let file=files.first {
            let access=file.startAccessingSecurityScopedResource();let isProject=WholeHomePackage.isProject(file);if access { file.stopAccessingSecurityScopedResource() }
            if isProject { await project.prepareProjectPackage(file,contextID:home.bindingContextID);return }
        }
        await scene.prepareSceneInput(files)
    }
    private func readInventory()async {
        let projectDocument=project.document,current=scene.document,folder=project.directory,currentFolder=scene.directory,key=contextKey
        let worker=Task.detached(priority:.userInitiated) { try HomeShellInventory.load(project:projectDocument,directory:folder,current:current,currentDirectory:currentFolder) }
        do {
            let result=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
            guard !Task.isCancelled,key==contextKey else { return }
            inventory=result;inventoryError=result.unavailable.isEmpty ? nil:"有房间资料暂时无法读取，其他房间仍可查看。"
            if case .room(let id)=scope,!result.rooms.contains(where:{ $0.record.id==id }) { scope = .current }
            if scope == .wholeHome,!result.canShowWholeHome { scope = .current;inventoryError="全屋位置需要核对，已保留各房间资料。" }
        } catch { if !Task.isCancelled { inventoryError=error.localizedDescription } }
    }
}

enum HomeShellRoute:Identifiable,Equatable {
    case device(ControlID),devices,settings,create,receive,exportScene,exportProject,guide,existing,refined,generator(HomeGeneratorConnection?),resume(HomeCreationResume)
    var isCreationResume:Bool { if case .resume=self { return true };return false }
    var id:String { switch self { case .device(let id):return "device/"+id.id;case .devices:return "devices";case .settings:return "settings";case .create:return "create";case .receive:return "receive";case .exportScene:return "exportScene";case .exportProject:return "exportProject";case .guide:return "guide";case .existing:return "existing";case .refined:return "refined";case .generator:return "generator";case .resume(let value):return "resume/"+value.id.uuidString } }
}
enum HomeShellStyle {
    static let canvas=Color(red:0.975,green:0.969,blue:0.950)
    static let stage=Color(red:0.955,green:0.948,blue:0.925)
    static let accent=Color(red:0.27,green:0.43,blue:0.60)
}

struct HomeShellDeviceTile:View {
    let control:DeviceControl
    let status:HomeControlStatus
    let select:()->Void
    var body:some View {
        Button(action:select) {
            HStack(spacing:12) {
                Image(systemName:control.serviceType==HMServiceTypeLightbulb ? "lightbulb.fill":"power")
                    .font(.title2).foregroundStyle(status.previousOn==true ? Color.orange:HomeShellStyle.accent)
                    .frame(width:40,height:40).background(.white.opacity(0.8),in:Circle())
                VStack(alignment:.leading,spacing:4) { Text(control.name).font(.headline).lineLimit(2);Text(status.title).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength:0)
            }.padding(14).frame(maxWidth:.infinity,minHeight:82,alignment:.leading)
        }.buttonStyle(.plain).background(status.previousOn==true ? Color(red:1,green:0.94,blue:0.78):Color.white.opacity(0.7),in:RoundedRectangle(cornerRadius:22))
        .accessibilityLabel("\(control.name)，\(status.title)，查看控制")
    }
}

struct HomeShellDeviceList:View {
    @ObservedObject var home:HomeStore
    let onSelect:(ControlID)->Void
    @State private var search=""
    @Environment(\.dismiss) private var dismiss
    private var controls:[DeviceControl] { HomeShellDevices.controls(home.controls,bound:nil,policy:.homeKit).filter { search.isEmpty || ($0.name+$0.room+$0.homeName).localizedCaseInsensitiveContains(search) } }
    private var groups:[String] { Array(Set(controls.map { $0.homeName+" · "+$0.room })).sorted() }
    var body:some View {
        NavigationStack {
            List {
                if !home.ready { ProgressView("正在连接家庭…") }
                else if !home.authorized { Text("请在系统设置中允许家庭访问，然后返回刷新。") }
                ForEach(groups,id:\.self) { group in
                    Section(group) { ForEach(controls.filter { $0.homeName+" · "+$0.room==group }) { control in
                        Button { onSelect(control.id) } label:{ HStack { Label(control.name,systemImage:control.serviceType==HMServiceTypeLightbulb ? "lightbulb":"power");Spacer();Text(HomeControlStatus.evaluate(control:control,ready:home.ready,authorized:home.authorized,busy:home.serviceBusy(control.id),reading:home.readingControls.contains(control.id),error:home.controlErrors[control.id],updatedAt:home.statusUpdates[control.id],now:Date(),policy:.homeKit).title).foregroundStyle(.secondary) } }
                    } }
                }
                if home.ready,home.authorized,controls.isEmpty { Text("没有符合条件的可控设备。") }
                if let message=home.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }.searchable(text:$search,prompt:"搜索设备或房间").navigationTitle("设备")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } };ToolbarItem(placement:.primaryAction) { Button("刷新",systemImage:"arrow.clockwise") { home.refresh() } } }
        }
    }
}

struct HomeShellDeviceSheet:View {
    @ObservedObject var home:HomeStore
    let id:ControlID
    @Environment(\.dismiss) private var dismiss
    private var control:DeviceControl? { home.controls.first { $0.id==id } }
    private var status:HomeControlStatus { .evaluate(control:control,ready:home.ready,authorized:home.authorized,busy:home.serviceBusy(id),reading:home.readingControls.contains(id),error:home.controlErrors[id],updatedAt:home.statusUpdates[id],now:Date(),policy:.homeKit) }
    var body:some View {
        NavigationStack {
            VStack(spacing:24) {
                Image(systemName:control?.serviceType==HMServiceTypeLightbulb ? "lightbulb.fill":"power").font(.system(size:52,weight:.light)).foregroundStyle(status.previousOn==true ? Color.orange:HomeShellStyle.accent)
                Text(control?.name ?? "设备未匹配").font(.title.bold())
                if let control { Text(control.homeName+" · "+control.room).foregroundStyle(.secondary) }
                Text(status.title).font(.headline)
                if let error=home.controlErrors[id] { Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                HStack(spacing:18) {
                    Button("打开") { if let control { home.setPower(.init(control,enabled:true)) } }.buttonStyle(.borderedProminent)
                    Button("关闭") { if let control { home.setPower(.init(control,enabled:false)) } }.buttonStyle(.bordered)
                }.controlSize(.large).disabled(!status.canSet)
                Button("重新读取状态",systemImage:"arrow.clockwise") { home.refreshStatus(id) }.disabled(!status.canRead)
            }.padding(28).frame(maxWidth:.infinity,maxHeight:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea())
                .toolbar { Button("完成") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
}

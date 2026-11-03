import SwiftUI
import HomeKit
import UniformTypeIdentifiers
#if !targetEnvironment(macCatalyst)
import RoomPlan
#endif

struct ContentView: View {
    @EnvironmentObject private var home: HomeStore
    @EnvironmentObject private var scene: SceneStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var wholeHome: WholeHomeStore
    init(featureAccess:any FeatureAccessProviding = AllowAllFeatureAccess()) {
        _wholeHome=StateObject(wrappedValue:WholeHomeStore(featureAccess:featureAccess))
    }
    @State private var showingWholeHome = false
    @State private var showingHomeOverview=false
    @State private var showingWorkspace=false
    @State private var workspaceAction:WorkspaceAction?
    @State private var showingLampBindings=false
    @State private var showingLampControls=false
    @State private var showingControlCenter=false
    @State private var showingRenderStyle=false
    @State private var showingShowcase=false
    @State private var quickModeling=false
    @State private var showingReferences=false
    @State private var addingFurniture=false
    @State private var freeFurnitureImport=false
    @State private var quickFurnitureLayout=false
    @State private var colorProposing=false
    @AppStorage("HomeScene.SimpleCutaway") private var cutawayWalls=true
    @AppStorage("HomeScene.SimpleCartoonDisplay") private var simpleCartoon=true
    @State private var showingAdvancedSettings=false
    @State private var showingCreate=false
    @State private var showingCuteHome=false
    @State private var rebuildingNative=false
    @State private var deferredPresentation:(()->Void)?
    @StateObject private var mainCamera=ViewerCameraControls()
    @State private var roomLoading=true
    @State private var cameraSource:String?
    private var cameraSourceKey:String { scene.document.id.uuidString+scene.document.modelFile+(scene.document.assets?.model ?? "") }
    @State private var projectFiles: [URL]?
    @State private var projectScanRequested = false
    @State private var projectScanStartID: UUID?
    @State private var newRoom: NewRoomRoute?
    @State private var confirmScan = false
    @State private var previewProbe = false
    @State private var furnitureProbe=false
    @State private var scanning = false
    @State private var rescanning = false
    @State private var scanBeforeID:UUID?
    @State private var reviewing = false
    @State private var importing = false
    @State private var exportingPackage = false
    @State private var exportWholeHome=false
    @State private var qrWholeHome=false
    @State private var qrReceiving=false
    @State private var qrSending=false
    @State private var qrReceivedFile:URL?
    @State private var showingObjects = false
    @State private var editingLayout = false
    @State private var remapping: BindingPoint?
    @State private var selected: ControlID?
    @State private var x = "0"
    @State private var y = "1"
    @State private var z = "0"
    private var displayPoints: [BindingPoint] { scene.document.resolvedPoints(contextID: home.bindingContextID) }
    private var viewerCovered: Bool {
        showingAdvancedSettings || showingCreate || showingCuteHome || rebuildingNative || showingHomeOverview || showingWorkspace || showingControlCenter || showingLampControls || showingLampBindings || quickFurnitureLayout || freeFurnitureImport || showingShowcase || colorProposing || addingFurniture || showingReferences || quickModeling || showingRenderStyle || showingWholeHome || newRoom != nil || previewProbe || furnitureProbe || showingObjects || editingLayout || reviewing || importing || exportingPackage || qrReceiving || qrSending || scene.packageBusy || wholeHome.transferBusy || wholeHome.pendingProjectImport != nil || scanning || rescanning || scene.pendingImport != nil || remapping != nil
    }
    var switches: [DeviceControl] {
        home.controls.filter { ($0.type == HMCharacteristicTypePowerState || $0.type == HMCharacteristicTypeActive) && $0.writable && $0.readable }
    }
    private var homeTitle:String {
        wholeHome.document.rooms.first(where:{ $0.sceneID==scene.document.id })?.name ?? scene.document.origin?.name ?? "我的小屋"
    }
    private var statusNotice:String? {
        if scene.packageBusy || wholeHome.transferBusy { return "正在接收你的小屋…" }
        if scene.error != nil || wholeHome.error != nil || home.message != nil { return "有一项需要留意，轻点查看" }
        if home.ready && !home.authorized { return "允许访问家庭后，就能控制家里的设备" }
        if !home.ready { return "正在连接家庭…" }
        return nil
    }
    private var mainContent:some View {
        VStack(spacing:14) {
            if let statusNotice {
                Button { showingAdvancedSettings=true } label: {
                    HStack(spacing:7) {
                        Image(systemName:"info.circle")
                        Text(statusNotice).lineLimit(2)
                        Spacer(minLength:0)
                        Image(systemName:"chevron.right").font(.caption2)
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).padding(.vertical,8)
                }.buttonStyle(.plain).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
            }
            if scene.modelURL == nil {
                emptyHome
            } else {
                mainRoomViewer
                    .clipShape(RoundedRectangle(cornerRadius:24))
                    .overlay(alignment:.topTrailing) {
                        if !viewerCovered {
                            Button { mainCamera.send(.frame(nil,.oblique)) } label: { Image(systemName:"arrow.up.left.and.arrow.down.right").padding(10) }
                                .buttonStyle(.plain).background(.regularMaterial,in:Circle()).padding(12)
                                .accessibilityLabel("适应画面").help("适应画面")
                        }
                    }
                    .overlay(alignment:.bottomLeading) {
                        if !viewerCovered { Text("拖动看看小屋，轻点标记控制设备").font(.caption).foregroundStyle(.secondary).padding(11).background(.regularMaterial,in:Capsule()).padding(12).allowsHitTesting(false) }
                    }
                    .overlay { if roomLoading && !viewerCovered { ProgressView("正在准备小屋…").padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) } }
                if scene.document.captureRepresentation != .solidMesh {
                    Text("当前是早期轮廓模型，重新扫描后才会生成实景表面。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing:10) {
                    Button { showingControlCenter=true } label: { Label("设备",systemImage:"lightbulb").frame(maxWidth:.infinity) }
                        .buttonStyle(.bordered)
                    Button {
                        if scene.document.captureRepresentation == .solidMesh { showingCuteHome=true }
                        else {
                            #if !targetEnvironment(macCatalyst)
                            rescanning=true
                            #else
                            qrReceiving=true
                            #endif
                        }
                    } label: {
                        if scene.document.captureRepresentation == .solidMesh { Label("实景小屋",systemImage:"sparkles").frame(maxWidth:.infinity) }
                        else {
                            #if !targetEnvironment(macCatalyst)
                            Label("扫描成实景",systemImage:"viewfinder").frame(maxWidth:.infinity)
                            #else
                            Label("接收实景",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)
                            #endif
                        }
                    }
                        .buttonStyle(.borderedProminent).tint(Color(red:0.30,green:0.52,blue:0.47))
                    Button { showingHomeOverview=true } label: { Label("全屋",systemImage:"house").frame(maxWidth:.infinity) }
                        .buttonStyle(.bordered).disabled(wholeHome.document.rooms.isEmpty)
                }.controlSize(.large).font(.callout).labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal,16).padding(.bottom,14).padding(.top,8)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(red:0.97,green:0.96,blue:0.93).ignoresSafeArea())
    }
    @ViewBuilder private var mainRoomViewer:some View {
        if viewerCovered {
            ZStack {
                Color(red:0.94,green:0.94,blue:0.90)
                Image(systemName:"house.fill").font(.system(size:64,weight:.light)).foregroundStyle(Color(red:0.59,green:0.70,blue:0.63))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            RoomViewer(modelURL:scene.modelURL,points:displayPoints,controls:home.controls,busy:home.busy,
                onTap:{ id in
                    if let target=wholeHome.lampTargets(for:scene.document,contextID:home.bindingContextID).first(where:{ $0.control==id && ($0.circuitConfirmed || home.controls.first(where:{ $0.id==id })?.serviceType==FurnitureLampPolicy.homeKit.lightServiceType) }) { home.toggleLamp(target) } else { home.toggle(id) }
                },onError:{ scene.error=$0 },catalog:scene.document.catalog,appearance:simpleCartoon ? scene.document.appearance:nil,cameraControls:mainCamera,onLoading:{ loading,error in
                    roomLoading=loading
                    if !loading,error==nil {
                        if cameraSource != cameraSourceKey || mainCamera.retainedPose==nil { mainCamera.send(.frame(nil,.oblique)) }
                        cameraSource=cameraSourceKey
                    }
                },furniture:simpleCartoon ? SceneRealityPresentation.furniture(wholeHome.furnitureItems(for:scene.document),preserveSolidScan:scene.document.captureRepresentation == .solidMesh):[],renderStyle:simpleCartoon ? SceneRealityPresentation.style:.original,cutawayWalls:cutawayWalls,presentationLighting:.original,initialCameraPose:cameraSource==cameraSourceKey ? mainCamera.retainedPose:nil,lampTargets:wholeHome.lampTargets(for:scene.document,contextID:home.bindingContextID),lampPolicy:.homeKit,lampAuthorized:home.authorized,lampErrors:home.controlErrors,captureRepresentation:scene.document.captureRepresentation)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private var emptyHome:some View {
        VStack(spacing:20) {
            Spacer(minLength:12)
            Image(systemName:"house.fill").font(.system(size:84,weight:.light)).foregroundStyle(Color(red:0.48,green:0.67,blue:0.57))
            VStack(spacing:9) {
                Text("把家装进口袋").font(.largeTitle.bold())
                Text("扫描真实的家，保留原来的样子，轻点控制灯光。")
                    .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing:12) {
                #if !targetEnvironment(macCatalyst)
                if RoomCaptureSession.isSupported {
                    Button("扫描我的房间",systemImage:"viewfinder") { requestScan() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Button("创建我的房间",systemImage:"plus") { showingCreate=true }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
                HStack(spacing:20) {
                    Button("使用户型图") { newRoom = .plan }
                    Button("手动创建") { newRoom = .manual }
                }.font(.callout)
                #else
                Button("从 iPhone 接收",systemImage:"qrcode") { qrReceiving=true }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                HStack(spacing:20) {
                    Button("导入小屋") { importing=true }
                    Button("其他创建方式") { showingCreate=true }
                }.font(.callout)
                #endif
            }
            Spacer(minLength:12)
            Button("查看家庭设备",systemImage:"lightbulb") { showingControlCenter=true }
                .buttonStyle(.bordered).controlSize(.large)
        }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var createRoomSheet:some View {
        NavigationStack {
            List {
                Section("创建小屋") { creationButtons }
                Section("已有小屋") {
                    Button("从另一台设备接收",systemImage:"qrcode") { present { qrReceiving=true } }
                    Button("导入小屋文件",systemImage:"square.and.arrow.down") { present { importing=true } }
                }
            }
            .navigationTitle("添加小屋")
            .toolbar { Button("完成") { showingCreate=false } }
        }
    }
    private func present(_ action:@escaping()->Void) {
        if showingAdvancedSettings || showingCreate {
            deferredPresentation=action;showingAdvancedSettings=false;showingCreate=false
        } else { action() }
    }
    private func runDeferredPresentation() {
        let action=deferredPresentation;deferredPresentation=nil;action?()
    }
    var body: some View {
        NavigationStack {
            mainContent.navigationTitle(homeTitle)
            .background {
                #if DEBUG
                DebugSimpleHomeCapture(name:"simple-home",ready:!viewerCovered && (scene.modelURL==nil || !roomLoading),details:["primaryActions":scene.modelURL==nil ? 1:3,"advancedSettings":showingAdvancedSettings,"cartoon":simpleCartoon,"cutaway":cutawayWalls,"hasScene":scene.modelURL != nil])
                #endif
            }
            .task(id:!roomLoading && !viewerCovered) {
                #if DEBUG
                if !roomLoading,!viewerCovered,CommandLine.arguments.contains("--simple-home-capture") {
                    try? await Task.sleep(nanoseconds:1_500_000_000)
                    if !Task.isCancelled { await mainCamera.snapshotHandler?("simple-home-render") }
                }
                #endif
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.homeScenePackage, .json, .usdz], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await prepareTransferInput(urls) }
                case .failure(let error): scene.error = "无法选择场景文件：\(error.localizedDescription)"
                }
            }
            .sheet(isPresented:$qrReceiving,onDismiss:{
                if let file=qrReceivedFile {
                    qrReceivedFile=nil
                    Task { await prepareTransferInput([file]);try? FileManager.default.removeItem(at:file) }
                }
            }) { SceneQRReceiveView(onReceive:{ file in qrReceivedFile=file }) }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented:$qrSending) { SceneQRSendView(scene:scene,project:qrWholeHome ? wholeHome : nil) }
            #endif
            .sheet(isPresented:$exportingPackage) { ScenePackageExportView(scene:scene,project:exportWholeHome ? wholeHome : nil) }
            .sheet(item:$wholeHome.pendingProjectImport,onDismiss:{ wholeHome.discardProjectImport() }) { prepared in
                WholeHomeImportView(project:wholeHome,prepared:prepared)
            }
            .sheet(item: $scene.pendingImport, onDismiss: { scene.discardImport() }) { prepared in
                SceneImportView(scene: scene, home: home, prepared: prepared)
            }
            .sheet(item: $remapping) { point in
                DeviceMappingView(scene: scene, home: home, pointID: point.id)
            }
            .sheet(isPresented:$showingWorkspace,onDismiss:{
                if let files=projectFiles { projectFiles=nil;scene.prepareImport(files) }
                else if let action=workspaceAction { workspaceAction=nil;openWorkspaceAction(action) }
            }) {
                ModelingWorkspaceScreen(project:wholeHome,scene:scene,onOpen:{ files in projectFiles=files;showingWorkspace=false },onAction:{ action in workspaceAction=action;showingWorkspace=false })
            }
            .sheet(isPresented:$showingAdvancedSettings,onDismiss:runDeferredPresentation) { advancedSettings }
            .sheet(isPresented:$showingCreate,onDismiss:runDeferredPresentation) { createRoomSheet }
            .sheet(isPresented:$showingCuteHome,onDismiss:runDeferredPresentation) {
                CuteHomeScreen(project:wholeHome,scene:scene,onCapture:{
                    deferredPresentation={
                        #if !targetEnvironment(macCatalyst)
                        rescanning=true
                        #else
                        qrReceiving=true
                        #endif
                    }
                    showingCuteHome=false
                },onRebuild:{
                    deferredPresentation={ rebuildingNative=true };showingCuteHome=false
                })
            }
            .sheet(isPresented:$rebuildingNative) {
                NativeRoomRebuildScreen(scene:scene,onSaved:{
                    _=wholeHome.collect(scene,name:wholeHome.document.rooms.first(where:{ $0.sceneID==scene.document.id })?.name ?? "我的房间")
                })
            }
            .sheet(isPresented:$showingHomeOverview) { WholeHomeOverviewScreen(project:wholeHome) }
            .sheet(isPresented:$showingWholeHome,onDismiss:{
                if let files=projectFiles { projectFiles=nil; scene.prepareImport(files) }
                else if projectScanRequested { projectScanRequested=false; requestProjectScan() }
            }) {
                WholeHomeView(project:wholeHome,scene:scene,onOpen:{ files in projectFiles=files;showingWholeHome=false },onScan:{ projectScanRequested=true;showingWholeHome=false })
            }
            .sheet(isPresented:$quickModeling) {
                if let room=wholeHome.document.rooms.first(where: { $0.sceneID == scene.document.id }) {
                    FurnitureQuickModelingScreen(project:wholeHome,roomID:room.id,document:SceneStore(directory:wholeHome.roomDirectory(room)).document)
                }
            }
            .sheet(isPresented:$showingRenderStyle) { HomeRenderStyleScreen(project:wholeHome,scene:scene) }
            .sheet(isPresented:$showingShowcase) { SceneShowcaseScreen(scene:scene,project:wholeHome) }
            .sheet(isPresented:$addingFurniture) { FurnitureAdditionEntry(project:wholeHome,scene:scene) }
            .sheet(isPresented:$freeFurnitureImport) { FurnitureAdditionEntry(project:wholeHome,scene:scene,startWithImport:true) }
            .sheet(isPresented:$showingControlCenter) { HomeControlCenterScreen(home:home,project:wholeHome,scene:scene) }
            .sheet(isPresented:$showingLampControls) { FurnitureLampControlScreen(project:wholeHome,scene:scene,home:home) }
            .sheet(isPresented:$showingLampBindings) { FurnitureLampBindingScreen(project:wholeHome,currentScene:scene,home:home) }
            .sheet(isPresented:$quickFurnitureLayout) { FurnitureQuickLayoutScreen(project:wholeHome,currentScene:scene) }
            .sheet(isPresented:$colorProposing) {
                if let room=wholeHome.document.rooms.first(where:{ $0.sceneID==scene.document.id }) {
                    FurnitureColorProposalScreen(project:wholeHome,roomID:room.id)
                }
            }
            .sheet(isPresented:$showingReferences) {
                if let room=wholeHome.document.rooms.first(where: { $0.sceneID==scene.document.id }) {
                    ObjectReferencesScreen(project:wholeHome,scene:scene,roomID:room.id)
                }
            }
            .sheet(item:$newRoom) { route in NewRoomView(scene:scene,assisted:route == .plan) }
            .confirmationDialog("开始新扫描？",isPresented:$confirmScan,titleVisibility:.visible) {
                Button("扫描新房间") { scanning=true }
                Button("重新扫描当前房间") { rescanning=true }
                Button("取消",role:.cancel) { if projectScanStartID != nil { projectScanStartID=nil;showingWholeHome=true } }
            } message: { Text("请选择新增房间，或重扫并更新当前房间。重新扫描会先生成草稿供对比，确认前保留原场景。") }
            .sheet(isPresented:$furnitureProbe) {
                #if DEBUG
                DebugFurniturePlacementProbe()
                #endif
            }
            .sheet(isPresented: $previewProbe) {
                NavigationStack {
                    if let object = scene.document.catalog?.objects.first(where: { $0.kind == .floor }) {
                        SceneAppearanceEditor(scene:scene,objectID:object.id)
                    }
                }
            }
            .sheet(isPresented: $editingLayout) { BindingLayoutView(scene: scene, controls: switches, contextID: home.bindingContextID) }
            .sheet(isPresented: $showingObjects) { SceneObjectsView(scene:scene,project:wholeHome) }
            .sheet(isPresented: $reviewing) { ScanReviewView(store: scene) }
            .toolbar {
                Button { showingCreate=true } label: { Label("添加",systemImage:"plus") }
                Menu {
                    Toggle("实景轻美化",isOn:$simpleCartoon)
                    Toggle("看清房间内部",isOn:$cutawayWalls).disabled(scene.modelURL==nil)
                    Divider()
                    Button("高级编辑",systemImage:"slider.horizontal.3") { showingWorkspace=true }
                    Button("高级设置",systemImage:"gearshape") { showingAdvancedSettings=true }
                } label: { Label("更多",systemImage:"ellipsis.circle") }
            }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented:$rescanning) {
                if #available(iOS 18.0,*),NativeAreaRoomControllerSupported.value {
                    NativeAreaRoomCaptureScreen(scene:scene,replacing:true,onSaved:{
                        let name=wholeHome.document.rooms.first { $0.sceneID==scene.document.id }?.name ?? "我的房间"
                        if !wholeHome.collect(scene,name:name) { scene.error=wholeHome.error }
                    })
                } else {
                RescanRoomView(scene:scene,onSaved:{
                    let name=wholeHome.document.rooms.first { $0.sceneID == scene.document.id }?.name ?? "房间 \(wholeHome.document.rooms.count+1)"
                    if !wholeHome.collect(scene,name:name) { scene.error=wholeHome.error }
                })
                }
            }
            .sheet(isPresented: $scanning, onDismiss: {
                scene.recoverScanGeometry()
                if let start=projectScanStartID {
                    projectScanStartID=nil
                    if scene.document.id != start {
                        _=wholeHome.collect(scene,name:"房间 \(wholeHome.document.rooms.count+1)")
                    }
                    showingWholeHome=true
                } else {
                    if let before=scanBeforeID,scene.document.id != before { _=wholeHome.collect(scene,name:"房间 \(wholeHome.document.rooms.count+1)") }
                    if let before=scanBeforeID,scene.document.id != before,scene.modelURL != nil { showingCuteHome=true }
                }
                scanBeforeID=nil
            }) {
                if #available(iOS 18.0,*),NativeAreaRoomControllerSupported.value {
                    NativeAreaRoomCaptureScreen(scene:scene,replacing:false,onSaved:{ scanning=false })
                } else { ScanScreen(store:scene) }
            }
            .task {
                scene.recoverScanGeometry()
                // Measurement and structural review remain optional advanced tools.
            }
            #endif
            .onChange(of: scene.document.id) { _, _ in
                #if !targetEnvironment(macCatalyst)
                scene.recoverScanGeometry()
                #endif
                scene.recoverObjectCatalog()
            }
            .onChange(of: selected) { _, id in
                if let point = displayPoints.first(where: { $0.control == id }) {
                    x = String(point.x); y = String(point.y); z = String(point.z)
                }
            }
            .task {
                scene.ensureTransferDigests(); scene.recoverObjectCatalog()
                #if DEBUG
                if CommandLine.arguments.contains("--furniture-placement-probe") { furnitureProbe=true }
                else if CommandLine.arguments.contains("--preview-probe") { previewProbe = true }
                #endif
            }
            .onOpenURL { url in
                guard !viewerCovered else { scene.error="请关闭当前场景面板后，再打开场景包";return }
                Task { await prepareTransferInput([url]) }
            }
            .onChange(of: phase) { _, value in if value == .active { home.refresh() } }
        }
    }
    private var advancedSettings:some View {
        NavigationStack {
            Form {
                    if !home.ready { Text("正在加载家庭…") }
                    if home.ready && !home.authorized { Text("请在系统设置中允许访问家庭数据") }
                    if let error = home.message { Text(error).foregroundStyle(.red) }
                    if scene.packageBusy || wholeHome.transferBusy { ProgressView("正在校验场景包…") }
                    if let error=wholeHome.error { Text(error).foregroundStyle(.red) }
                    if let error = scene.error { Text(error).foregroundStyle(.red) }
                    Section("真实设备") {
                        ForEach(switches) { device in
                            Button {
                                home.toggle(device.id)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(device.name)
                                        if let error = home.controlErrors[device.id] { Text(error).font(.caption).foregroundStyle(.red) }
                                    }
                                    Spacer()
                                    Text(home.commandPhases.first(where:{ $0.key.sameService(as:device.id) })?.value.rawValue ?? (!device.reachable ? "离线" : device.value.flatMap { value in value.doubleValue==0 || value.doubleValue==1 ? (value.boolValue ? "开":"关"):nil } ?? "未知"))
                                }
                            }.disabled(!home.authorized || !device.reachable || home.serviceBusy(device.id))
                        }
                        if switches.isEmpty { Text("没有可开关的控制点；检查家庭权限与设备服务") }
                    }
                    if scene.modelURL != nil {
                        if scene.document.previousScanReview != nil || scene.document.previousScanAppearance != nil {
                            Section("结构更新保留资料") {
                                Text("设备坐标待核对；上个房间或项目备份可从建模工作台恢复。")
                                Text("原结构实测记录 \(scene.document.previousScanReview?.measurements.count ?? 0) 项 · 外观覆盖 \(scene.document.previousScanAppearance?.overrides.count ?? 0) 项。未自动应用到新对象。")
                            }
                        }
                        Section("扫描验收") {
                            Text(scene.document.captureRepresentation == .solidMesh ? "实景模型可直接放置设备；结构核对与尺寸校准可选" : (scene.document.review?.acceptedAt == nil ? "请先确认房间户型；尺寸校准可稍后填写" : "户型已确认 · 尺寸校准可选"))
                            Button("查看户型与可选尺寸校准") { present { reviewing = true } }
                        }
                    }
                    Section("绑定到 3D 坐标（单位：米）") {
                        Picker("设备", selection: $selected) {
                            Text("请选择").tag(ControlID?.none)
                            ForEach(switches) { Text($0.name).tag(Optional($0.id)) }
                        }
                        HStack {
                            TextField("X", text: $x)
                            TextField("Y（高度）", text: $y)
                            TextField("Z", text: $z)
                        }.textFieldStyle(.roundedBorder)
                        Button("保存绑定") {
                            guard let selected, let px = Float(x), let py = Float(y), let pz = Float(z),
                                  px.isFinite, py.isFinite, pz.isFinite else { scene.error = "请选择设备并输入有效坐标"; return }
                            scene.bind(selected, x: px, y: py, z: pz, contextID: home.bindingContextID)
                        }.disabled(scene.modelURL != nil && !scene.document.allowsDevicePlacement)
                        ForEach(Array(scene.document.points.enumerated()), id: \.element.id) { index, point in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("标记 \(index + 1) · " + (home.controls.first { $0.id == point.resolvedControl(contextID: home.bindingContextID) }?.name ?? "当前设备未匹配"))
                                    if point.positionNeedsReview == true { Text("重扫后位置待核对 · 暂不显示球形标记").font(.caption).foregroundStyle(.orange) }
                                    Text(String(format: "X %.2f / Y %.2f / Z %.2f m", point.x, point.y, point.z))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Button("匹配当前设备") { present { remapping = point } }
                                        .buttonStyle(.borderless)
                                }
                                Spacer()
                                Button("移除") { scene.delete(point) }.buttonStyle(.borderless)
                            }
                        }
                    }

                Section("工具与传输") {
                    Button("建模工作台",systemImage:"square.grid.2x2") { present { showingWorkspace=true } }
                    Button("全屋项目与实物照片",systemImage:"house") { present { showingWholeHome=true } }
                    Button("房间总览 / 快速摆放",systemImage:"square.grid.2x2") { present { quickFurnitureLayout=true } }.disabled(wholeHome.document.rooms.isEmpty && scene.modelURL==nil)
                    Button("常用控制 / 搜索设备",systemImage:"star.circle") { present { showingControlCenter=true } }
                    Button("灯光快捷控制 / 亮度·色温",systemImage:"slider.horizontal.3") { present { showingLampControls=true } }.disabled(wholeHome.document.rooms.isEmpty)
                    Button("灯具模型绑定 / 控制",systemImage:"lightbulb") { present { showingLampBindings=true } }.disabled(wholeHome.document.rooms.isEmpty && scene.modelURL==nil)
                    Button("添加家具 / 灯具",systemImage:"plus.circle") { present { addingFurniture=true } }.disabled(scene.modelURL==nil)
                    Button("导入家具 USDZ（无需占位）",systemImage:"square.and.arrow.down") { present { freeFurnitureImport=true } }.disabled(scene.modelURL==nil)
                    if wholeHome.document.rooms.contains(where: { $0.sceneID == scene.document.id }) {
                        Button("参考款式 · 批量建模",systemImage:"square.stack.3d.up") { present { quickModeling=true } }
                        Button("对象参考与取色",systemImage:"photo.on.rectangle.angled") { present { showingReferences=true } }
                        Button("参考配色 · 批量提案",systemImage:"paintpalette") { present { colorProposing=true } }
                    }
                    Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutawayWalls).disabled(scene.modelURL == nil)
                    Button("风格 / 日夜展示",systemImage:"paintpalette") { present { showingRenderStyle=true } }.disabled(scene.modelURL == nil)
                    Button("导出立体展示图",systemImage:"photo") { present { showingShowcase=true } }.disabled(scene.modelURL==nil)
                    Divider()
                    creationButtons
                    Divider()
                    if scene.hasPreviousScene { Button("恢复上次切换前房间") { present { scene.preparePreviousScene() } } }
                    Button("二维码接收场景") { present { qrReceiving=true } }
                    #if !targetEnvironment(macCatalyst)
                    if scene.modelURL != nil { Button("扫码发送当前场景") { present { qrWholeHome=false;qrSending=true } } }
                    Button("扫码发送全屋项目") { present { qrWholeHome=true;qrSending=true } }.disabled(wholeHome.document.rooms.isEmpty)
                    #endif
                    Button("导入场景 / 全屋包 / 旧三文件") { present { importing = true } }
                    if !scene.exportFiles.isEmpty {
                        Button("导出场景（单文件）") { present { exportWholeHome=false;exportingPackage=true } }
                        ShareLink(items: scene.exportFiles) { Label("兼容导出（三个文件）", systemImage: "square.and.arrow.up") }
                    }
                    Button("导出全屋项目（单文件）") { present { exportWholeHome=true;exportingPackage=true } }.disabled(wholeHome.document.rooms.isEmpty)
                    if wholeHome.hasPreviousProject { Button("恢复上次全屋项目") { present { Task { await wholeHome.preparePreviousProject(contextID:home.bindingContextID) } } } }
                    if scene.modelURL != nil {
                        Button("扫描验收") { present { reviewing = true } }
                        Button("房间对象") { present { showingObjects = true } }
                        Button("编辑设备位置") { present { editingLayout = true } }
                    }
                    Button("刷新家庭设备") { home.refresh() }
                }
            }
            .navigationTitle("高级设置")
            .toolbar { Button("完成") { showingAdvancedSettings=false } }
        }
    }

    private enum NewRoomRoute: String, Identifiable { case manual, plan; var id:String { rawValue } }
    @ViewBuilder private var creationButtons: some View {
        #if !targetEnvironment(macCatalyst)
        Button("扫描新房间",systemImage:"viewfinder") { present { requestScan() } }.disabled(!RoomCaptureSession.isSupported)
        if scene.modelURL != nil { Button("重新扫描当前房间",systemImage:"arrow.triangle.2.circlepath") { present { rescanning=true } }.disabled(!RoomCaptureSession.isSupported) }
        if !RoomCaptureSession.isSupported { Text("本机不支持 RoomPlan，可选择导图或手动建模") }
        #else
        Text("扫描房间：请使用支持 LiDAR 的 iPhone/iPad")
        #endif
        Button("导入户型图辅助建模",systemImage:"photo.on.rectangle") { present { newRoom = .plan } }
        Button("从零手动建模",systemImage:"square.and.pencil") { present { newRoom = .manual } }
    }
    private func openWorkspaceAction(_ action:WorkspaceAction) {
        switch action {
        case .review: reviewing=true
        case .objects: showingObjects=true
        case .manual: newRoom = .manual
        case .plan: newRoom = .plan
        case .importScene: importing=true
        case .receive: qrReceiving=true
        case .scan: requestScan()
        case .rescan: rescanning=true
        case .recoverScene: scene.preparePreviousScene()
        case .recoverProject: Task { await wholeHome.preparePreviousProject(contextID:home.bindingContextID) }
        case .style: showingRenderStyle=true
        case .showcase: showingShowcase=true
        case .overview: showingHomeOverview=true
        case .project: showingWholeHome=true
        }
    }
    private func prepareTransferInput(_ urls:[URL]) async {
        scene.error=nil;wholeHome.error=nil
        if urls.count == 1,let url=urls.first {
            let access=url.startAccessingSecurityScopedResource()
            let project=WholeHomePackage.isProject(url)
            if access { url.stopAccessingSecurityScopedResource() }
            if project { await wholeHome.prepareProjectPackage(url,contextID:home.bindingContextID);return }
        }
        await scene.prepareSceneInput(urls)
    }
    private func requestProjectScan() {
        #if !targetEnvironment(macCatalyst)
        guard RoomCaptureSession.isSupported else { wholeHome.error="本机不支持 RoomPlan，请使用支持 LiDAR 的 iPhone/iPad";showingWholeHome=true;return }
        projectScanStartID=scene.document.id;scanBeforeID=scene.document.id;scanning=true
        #endif
    }
    private func requestScan() {
        #if !targetEnvironment(macCatalyst)
        guard RoomCaptureSession.isSupported else { scene.error="本机不支持扫描，请使用手动或户型图辅助建模"; return }
        #endif
        scanBeforeID=scene.document.id
        if scene.modelURL != nil { confirmScan=true } else { scanning=true }
    }

}

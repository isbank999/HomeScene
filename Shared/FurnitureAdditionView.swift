import SwiftUI
import UniformTypeIdentifiers

/// The snapshot step is explicit when starting with a new, uncollected room.
struct FurnitureAdditionEntry:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    var startWithImport=false
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        if let room=project.document.rooms.first(where:{ $0.sceneID==scene.document.id }) {
            FurnitureAdditionScreen(project:project,roomID:room.id,startWithImport:startWithImport)
        } else {
            NavigationStack {
                Form {
                    Text("先将当前房间收录到全屋项目，再添加家具和灯具。扫描房间与从零创建的空房都支持。")
                    Button("收录当前房间并继续") {
                        _=project.collect(scene,name:scene.document.origin?.name ?? "房间 \(project.document.rooms.count+1)")
                    }.disabled(scene.modelURL==nil)
                    Text("收录会保留独立快照，不切换当前房间。随后取消家具预览时，这份快照仍会保留。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }.navigationTitle(startWithImport ? "导入家具 USDZ":"添加家具 / 灯具")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
            }
        }
    }
}

struct FurnitureAdditionScreen:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    @StateObject private var scene:SceneStore
    @State private var expectedRevision:Int
    private let onSaved:((FurnitureModelRecord)->Void)?
    private let storedSafetyBoundary:[SIMD2<Double>]?
    private let safetyFixtures:[FurnitureSafetyVolume]?
    @State private var keepAdding=false
    @State private var savedCount=0
    @State private var lastSavedTitle=""
    @State private var configured=false
    @State private var importingModel:Bool
    @State private var picking=false
    @State private var reading=false
    @State private var importAsset:FurnitureImportAsset?
    @State private var inspection:FurnitureImportInspection?
    @State private var importOrientation:FurnitureImportOrientation = .asLoaded
    @State private var importScale:Double=1
    @State private var targetHeight:Double=1
    @State private var importedKind:FurnitureCatalogKind?
    @State private var sourceName="导入家具"
    @State private var sourceTask:Task<Void,Never>?
    @State private var sourceTicket=UUID()
    @State private var planDimensions:[UUID:[Double]]=[:]
    @State private var visibleGeometry:[UUID:FurnitureVisibleGeometry]=[:]
    @State private var kind:FurnitureCatalogKind = .chair
    @State private var palette:FurnitureCatalogPalette = .warmNeutral
    @State private var silhouette:FurnitureCatalogSilhouette = .original
    @State private var title=""
    @State private var width=0.5
    @State private var height=0.85
    @State private var depth=0.5
    @State private var draft:FurnitureAdditionDraft?
    @State private var pose:FurniturePlacementDraft?
    @State private var dragStart:FurniturePlacement?
    @State private var dragDelta=CGSize.zero
    @State private var viewport=CGRect(x:-3,y:-3,width:6,height:6)
    @State private var comparing=false
    @State private var cutaway=true
    @State private var ready=false
    @State private var needsFocus=true
    @State private var focusRequest=UUID()
    @State private var building=false
    @State private var discard=false
    @State private var error:String?
    @State private var buildTask:Task<Void,Never>?
    @State private var ticket=UUID()
    @State private var wroteSafetyProbe=false
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,roomID:UUID,startWithImport:Bool=false,onSaved:((FurnitureModelRecord)->Void)?=nil) {
        self.project=project;self.roomID=roomID;self.onSaved=onSaved;_expectedRevision=State(initialValue:project.document.revision)
        _importingModel=State(initialValue:startWithImport)
        let root=project.room(roomID).map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        let store=SceneStore(directory:root,createDirectory:false)
        storedSafetyBoundary=FurnitureSafetyScene.storedBoundary(scene:store.document,directory:root)
        safetyFixtures=FurnitureSafetyScene.fixtureObstacles(scene:store.document,directory:root)
        _scene=StateObject(wrappedValue:store)
    }
    private var recipe:FurnitureCatalogRecipe { .init(kind:kind,palette:palette,dimensions:[width,height,depth],silhouette:silhouette) }
    private var dimensions:[Double] { importingModel ? (inspection?.dimensions(orientation:importOrientation,scale:importScale) ?? [0.5,1,0.5]):[width,height,depth] }
    private var stale:Bool { project.document.revision != expectedRevision }
    private var canBuild:Bool {
        !building && !reading && !stale && title.count<=80 && (importingModel ? importAsset != nil && inspection?.dimensions(orientation:importOrientation,scale:importScale) != nil:recipe.isValid)
    }
    private var displayed:FurniturePlacement? {
        guard var value=dragStart ?? pose?.value else { return nil }
        if dragStart != nil { value.x += Double(dragDelta.width);value.z += Double(dragDelta.height) }
        return value
    }
    private var items:[FurnitureRenderItem] {
        var items=savedItems
        if !comparing,var draft,let value=displayed { draft.placement=value;items.append(draft.renderItem) }
        return items
    }
    private var savedItems:[FurnitureRenderItem] { project.furnitureItems(for:scene.document) }
    private var safetyEnabled:Bool {
        ready && !stale && !comparing && !building && !reading && dragStart==nil && draft != nil
        && items.allSatisfy { visibleGeometry[$0.record.id]?.matches(record:$0.record,placement:$0.placement)==true }
    }
    private var safetyMoving:[FurnitureSafetyVolume] {
        guard let draft,let value=displayed,let measured=visibleGeometry[draft.record.id],measured.matches(record:draft.record,placement:value),
              let volume=FurnitureSafetyScene.volume(pose:value,footprint:.init(bounds:measured.localBounds),title:draft.record.title) else { return [] }
        return [volume]
    }
    private var safetyContext:FurnitureSafetyContext {
        FurnitureSafetyScene.context(scene:scene.document,items:savedItems,geometry:visibleGeometry,excluding:Set(draft.map { [$0.record.objectID] } ?? []),boundary:storedSafetyBoundary,fixtures:safetyFixtures,fixturesReady:safetyFixtures != nil)
    }
    private var safetyPanel:some View {
        FurnitureSafetyPanel(moving:safetyMoving,context:safetyContext,enabled:safetyEnabled,onApply:applySafetySuggestion)
    }
    var body:some View {
        observed
            .onChange(of:importingModel) { _,_ in invalidate() }
            .onChange(of:importOrientation) { _,_ in invalidate();updateTargetHeight() }
            .onChange(of:importScale) { _,_ in invalidate();updateTargetHeight() }
            .onChange(of:importedKind) { _,_ in invalidate() }
            .onChange(of:kind) { _,_ in setDefaultDimensions();invalidate() }
            .onChange(of:palette) { _,_ in invalidate() }
            .onChange(of:silhouette) { _,_ in invalidate() }
            .onChange(of:title) { _,_ in invalidate() }
            .task { await configureProbe() }
    }
    private var observed:some View {
        navigation
            .interactiveDismissDisabled(draft != nil || building || reading)
            .fileImporter(isPresented:$picking,allowedContentTypes:[.usdz]) { result in
                do { read(try result.get()) }
                catch { if (error as NSError).code != NSUserCancelledError { self.error="未选择模型："+error.localizedDescription } }
            }
            .onChange(of:[width,height,depth]) { _,_ in invalidate() }
            .onChange(of:comparing) { _,_ in ready=false }
            .onAppear { if !configured { configured=true;if draft==nil,!importingModel { setDefaultDimensions() } } }
            .onDisappear { buildTask?.cancel();sourceTask?.cancel();ticket=UUID();sourceTicket=UUID();draft?.discard();importAsset?.discard() }
    }
    private var navigation:some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView { content.padding() }.onChange(of:draft?.record.id) { _,id in
                    if id != nil { withAnimation { scroll.scrollTo("addition-preview",anchor:.top) } }
                }
            }.navigationTitle(importingModel ? "导入家具 · 无需占位":"添加家具 / 灯具")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(savedCount>0 && draft==nil ? "完成":"取消") { if draft != nil || building || reading { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button(keepAdding ? "保存并继续添加":"确认添加") { save() }
                    .disabled(draft==nil || !ready || building || reading || comparing || dragStart != nil || stale) }
            }
            .confirmationDialog("放弃当前未保存的新增模型？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃当前预览",role:.destructive) { dismiss() };Button("继续调整",role:.cancel) {}
            } message: { Text(savedCount>0 ? "本次已保存的 \(savedCount) 件会保留。":"原房间与已保存模型会保留。") }
        }
    }
    private var content:some View {
        VStack(alignment:.leading,spacing:14) {
            if savedCount>0 {
                Label("已保存 \(savedCount) 件 · \(lastSavedTitle)",systemImage:"checkmark.circle").foregroundStyle(.green)
                Text("已保存的模型保留在房间里。可沿用款式或换一款，再生成下一件预览；下一件仍需自行摆放。").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("确认添加后继续添加",isOn:$keepAdding).disabled(building || reading)
            modePicker
            if importingModel { importConfiguration } else { configuration }
            if stale { Text("项目已更新，请关闭后重新打开，避免覆盖新的调整。").foregroundStyle(.orange) }
            if building { ProgressView("正在生成模型…") }
            if let value=displayed { prepared(value) }
            if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
        }
    }
    private func prepared(_ value:FurniturePlacement)->some View {
        VStack(alignment:.leading,spacing:14) {
            plan(value).frame(height:220).id("addition-preview")
            HStack {
                Button("适应平面图") { fitViewport() }
                Button("撤销") { pose?.undo();ready=false }.disabled(pose?.canUndo != true)
                Button("重做") { pose?.redo();ready=false }.disabled(pose?.canRedo != true)
            }.buttonStyle(.bordered)
            Text("拖动橙色范围摆放，点击平面图可放到该位置；这里的操作只调整模型，不控制灯。").font(.caption).foregroundStyle(.secondary)
            placementControls(value)
            safetyPanel
            Toggle("对比添加前",isOn:$comparing)
            Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
            modelPreview(value)
            Text(placementHint).font(.caption).foregroundStyle(.secondary)
        }
    }
    private var placementHint:String {
        let lamp:Bool=importingModel ? (importedKind?.isLight ?? false):kind.isLight
        return lamp ? "灯具仅显示款式，不产生模拟光源；实体设备仍通过原设备标记控制。高度是模型底部所在位置，吊灯请检查下沿与天花的关系。":"橙色范围是模型外框。默认位置和高度来自房间估算，可手动调整；摆放检查按估算外框提示冲突，附近空位建议需自行采用，不保证实际通行或尺寸。"
    }
    private func modelPreview(_ value:FurniturePlacement)->SceneModelPreview {
        let point=SIMD3<Float>(Float(value.x),Float(value.y+dimensions[1]/2),Float(value.z))
        let distance=Float(max(1.5,(dimensions.max() ?? 1)*1.8))
        return SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),onReady:previewReady,
            furniture:items,renderStyle:project.document.renderStyle ?? .original,focusPoint:point,
            focusDistance:distance,onVisibleGeometry:{ geometry in
                visibleGeometry=geometry;planDimensions=geometry.mapValues(\.dimensions);writeSafetyProbe()
            },focusRequest:focusRequest,cutawayWalls:cutaway)
    }
    private func configureProbe()async {
        #if DEBUG
        if CommandLine.arguments.contains("--free-import-probe"),let i=CommandLine.arguments.firstIndex(of:"--free-import-file"),CommandLine.arguments.indices.contains(i+1) {
            importingModel=true;read(URL(fileURLWithPath:CommandLine.arguments[i+1]));return
        }
        guard CommandLine.arguments.contains("--furniture-addition-probe") || CommandLine.arguments.contains("--furniture-safety-addition-probe") else { return }
        if let i=CommandLine.arguments.firstIndex(of:"--addition-kind"),CommandLine.arguments.indices.contains(i+1),let value=FurnitureCatalogKind(rawValue:CommandLine.arguments[i+1]) { kind=value;setDefaultDimensions() }
        if let i=CommandLine.arguments.firstIndex(of:"--catalog-silhouette"),CommandLine.arguments.indices.contains(i+1),let value=FurnitureCatalogSilhouette(rawValue:CommandLine.arguments[i+1]) { silhouette=value }
        try? await Task.sleep(nanoseconds:350_000_000)
        if !Task.isCancelled { build() }
        #endif
    }
    private var modePicker:some View {
        Picker("添加方式",selection:$importingModel) {
            Text("标准家具").tag(false);Text("导入USDZ").tag(true)
        }.pickerStyle(.segmented).disabled(building || reading)
    }
    private var importConfiguration:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("直接导入独立模型，不需要原扫描识别出家具。").font(.headline)
            Text("选择静态USDZ，检查尺寸和朝上方向，再预览摆放。确认前不写入项目；原文件、已有家具和设备绑定保留。")
                .font(.caption).foregroundStyle(.secondary)
            Button(importAsset==nil ? "选择家具 USDZ":"更换模型文件") { picking=true }.buttonStyle(.bordered).disabled(reading || building)
            if reading { ProgressView("正在复制、载入并检查模型…") }
            if let inspection {
                Text(sourceName).font(.headline)
                Text(String(format:"载入外框：%.3f × %.3f × %.3f 米",inspection.nativeBounds.size[0],inspection.nativeBounds.size[1],inspection.nativeBounds.size[2])).font(.caption)
                Picker("朝上方向",selection:$importOrientation) { ForEach(FurnitureImportOrientation.allCases,id:\.self) { Text($0.title).tag($0) } }
                Text("若模型躺倒或侧倒，可试扶正；房间内的朝向在生成预览后调整。").font(.caption).foregroundStyle(.secondary)
                Picker("分类（可选）",selection:$importedKind) {
                    Text("导入家具 · 未分类").tag(FurnitureCatalogKind?.none)
                    ForEach(FurnitureCatalogKind.allCases,id:\.self) { Text($0.title).tag(Optional($0)) }
                }
                HStack {
                    Button("按文件尺寸") { importScale=1 }
                    Button("厘米换算 ×0.01") { importScale=0.01 }
                    Button("毫米换算 ×0.001") { importScale=0.001 }
                }.buttonStyle(.bordered)
                Text("模型通常已包含单位信息，先按载入尺寸查看；只有单位不符时再换算。首次尺寸过大或过小时，暂按最长边约1米适配，可随时改回。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    dimension("目标高度（米）",value:$targetHeight)
                    Button("按此高度等比适配") {
                        if targetHeight.isFinite,(0.001...20).contains(targetHeight),let h=importOrientation.bounds(inspection.nativeBounds)?.size[1],h>0 { importScale=targetHeight/h }
                    }
                }
                HStack { Text("比例");TextField("缩放倍数",value:$importScale,format:.number).textFieldStyle(.roundedBorder) }
                if let dims=inspection.dimensions(orientation:importOrientation,scale:importScale) {
                    Text(String(format:"放入房间：%.3f × %.3f × %.3f 米",dims[0],dims[1],dims[2])).font(.caption)
                } else { Text("比例或外框超出范围，请调整：各边0.001–20米，缩放0.0001–1000倍。").font(.caption).foregroundStyle(.orange) }
                TextField("名称（可选，最多80字）",text:$title).textFieldStyle(.roundedBorder)
                Text("保持模型比例与原始材质。保存后可在家具列表继续调整、隐藏／放回、配色或清理；扶正方向随全屋项目携带，接收端需新版。模型只显示外观，实体设备仍由原标记控制。")
                    .font(.caption).foregroundStyle(.secondary)
                Button(draft==nil ? "预览放入房间":"重新生成预览") { build() }.buttonStyle(.borderedProminent).disabled(!canBuild)
            }
        }.disabled(building || reading && inspection != nil)
    }
    private var configuration:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("直接选择款式，无需先扫描出家具占位。").font(.headline)
            Text("填写大致尺寸即可预览，确认后作为独立模型加入此房间；原扫描、已有家具和设备标记保留。后续可在家具列表调整、配色、隐藏或移除。")
                .font(.caption).foregroundStyle(.secondary)
            Picker("款式",selection:$kind) { ForEach(FurnitureCatalogKind.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu).disabled(building)
            FurnitureReferenceBoard(sources:ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID)).disabled(building)
            FurnitureSilhouettePicker(selection:$silhouette).disabled(building)
            Picker("配色",selection:$palette) { ForEach(FurnitureCatalogPalette.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu).disabled(building)
            TextField("名称（可选，最多80字）",text:$title).textFieldStyle(.roundedBorder).disabled(building)
            HStack {
                dimension("宽（米）",value:$width);dimension("高（米）",value:$height);dimension("深（米）",value:$depth)
            }.disabled(building)
            Text("尺寸为模型外框，可先用默认值；它们是示意款式，未识别实物型号。").font(.caption).foregroundStyle(.secondary)
            Button(draft==nil ? "生成并预览" : "重新生成") { build() }.buttonStyle(.borderedProminent)
                .disabled(!canBuild)
            if !recipe.isValid { Text("宽高深须为 0.05–20 米的有效数值。").font(.caption).foregroundStyle(.orange) }
        }
    }
    private func dimension(_ label:String,value:Binding<Double>)->some View {
        VStack(alignment:.leading) { Text(label).font(.caption);TextField(label,value:value,format:.number).textFieldStyle(.roundedBorder) }
    }
    private func placementControls(_ value:FurniturePlacement)->some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Button("左转 1°") { change { $0.heading=HomeRoomPose.normalizedHeading($0.heading-1) } }
                TextField("朝向（度）",value:field(\.heading),format:.number).textFieldStyle(.roundedBorder)
                Button("右转 1°") { change { $0.heading=HomeRoomPose.normalizedHeading($0.heading+1) } }
            }.buttonStyle(.bordered)
            DisclosureGroup("位置与高度（米）") {
                HStack { dimension("X",value:field(\.x));dimension("底部高度 Y",value:field(\.y));dimension("Z",value:field(\.z)) }
                Text("X/Z 是房间水平坐标，Y 为模型底部高度，原点由房间决定，不一定从地面零点开始。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func field(_ key:WritableKeyPath<FurniturePlacement,Double>)->Binding<Double> {
        Binding(get:{pose?.value[keyPath:key] ?? 0},set:{ number in change { $0[keyPath:key]=key == \FurniturePlacement.heading ? HomeRoomPose.normalizedHeading(number):number } })
    }
    private func change(_ action:(inout FurniturePlacement)->Void) {
        guard var value=pose?.value else { return };action(&value);guard value.isValid else { return };pose?.set(value);ready=false
    }
    private func applySafetySuggestion(_ delta:SIMD2<Double>) {
        guard safetyEnabled,delta.x.isFinite,delta.y.isFinite,var value=pose?.value else { return }
        value.x += delta.x;value.z += delta.y
        guard value.isValid,value != pose?.value else { return }
        pose?.set(value);ready=false;focusRequest=UUID()
    }
    private func setDefaultDimensions() { let d=kind.defaultDimensions;width=d[0];height=d[1];depth=d[2] }
    private func previewReady(_ value:Bool) { ready=value;if value,needsFocus { needsFocus=false;focusRequest=UUID() };writeSafetyProbe() }
    private func invalidate() { guard !building else { return };draft?.discard();draft=nil;pose=nil;ready=false;needsFocus=true;comparing=false;error=nil;visibleGeometry=[:];planDimensions=[:];wroteSafetyProbe=false }
    private func writeSafetyProbe() {
        #if DEBUG
        let args=CommandLine.arguments
        guard !wroteSafetyProbe,safetyEnabled,args.contains("--furniture-safety-addition-probe"),args.contains("--furniture-placement-probe"),
              let initial=pose,let index=args.firstIndex(of:"--probe-directory"),args.indices.contains(index+1) else { return }
        wroteSafetyProbe=true
        let moving=safetyMoving,context=safetyContext,directory=URL(fileURLWithPath:args[index+1]),imported=importingModel
        Task { @MainActor in
            var state:[String:Any]=["enabled":true,"moving":moving.count,"obstacles":context.obstacles.count,"boundary":context.boundary?.count ?? 0,
                                    "notes":context.notes,"imported":imported,"saved":false,"actualGeometry":true]
            state["issues"]=FurniturePlacementSafety.inspect(moving:moving,context:context).map(\.message)
            do {
                let worker=Task.detached(priority:.userInitiated) { try FurniturePlacementSafety.suggest(moving:moving,context:context) }
                let offset=try await worker.value
                var copy=initial,next=initial.value;next.x += offset.x;next.z += offset.y;copy.set(next)
                state["offset"]=[offset.x,offset.y];state["adopted"]=[copy.value.x,copy.value.y,copy.value.z]
                state["poseOnly"]=FurnitureQuickLayoutDraft.isPoseOnly(copy.value,from:initial.value)
                state["undoAvailable"]=copy.canUndo
                copy.undo();state["undoRestored"]=copy.value==initial.value
                copy.redo();state["redoRestored"]=copy.value==next
            } catch { state["suggestionError"]=error.localizedDescription }
            state["originalDraftUnchanged"]=pose?.value==initial.value
            if let data=try? JSONSerialization.data(withJSONObject:state,options:[.prettyPrinted,.sortedKeys]) { try? data.write(to:directory.appendingPathComponent("safety-addition.json")) }
        }
        #endif
    }
    private func build() {
        guard canBuild else { return }
        if importingModel { buildImported();return }
        invalidate();building=true;let token=UUID();ticket=token
        let source=scene.document,choice=recipe,name=title.trimmingCharacters(in:.whitespacesAndNewlines)
        buildTask=Task { @MainActor in
            do {
                let result=try await Task.detached(priority:.userInitiated) {
                    var position=FurnitureAdditionDraft.suggestedPosition(scene:source,kind:choice.kind,dimensions:choice.dimensions)
                    if choice.kind == .pendantLamp {
                        let heights=(source.geometry?.walls.map(\.height) ?? []).filter { $0.isFinite && $0>0 }.sorted()
                        let roomHeight=source.review?.uniformHeight ?? source.origin?.height ?? (heights.isEmpty ? 2.8:heights[heights.count/2])
                        position[1] += max(0,roomHeight-choice.dimensions[1])
                    }
                    return try FurnitureAdditionDraft.prepare(scene:source,recipe:choice,title:name.isEmpty ? choice.kind.title:name,position:position,heading:0)
                }.value
                guard !Task.isCancelled,ticket==token else { result.discard();return }
                draft=result;pose=FurniturePlacementDraft(result.placement);building=false;fitViewport()
            } catch { if !Task.isCancelled,ticket==token { self.error="模型未生成：\(error.localizedDescription)；房间保留";building=false } }
        }
    }
    private func updateTargetHeight() {
        if let h=inspection?.dimensions(orientation:importOrientation,scale:importScale)?[1] { targetHeight=h }
    }
    private func read(_ url:URL) {
        guard !reading,!building else { return };reading=true;error=nil;let token=UUID();sourceTicket=token
        sourceTask=Task { @MainActor in
            let access=url.startAccessingSecurityScopedResource();var staged:FurnitureImportAsset?;var retained=false
            defer { if access { url.stopAccessingSecurityScopedResource() };if !retained { staged?.discard() } }
            do {
                let job=Task.detached(priority:.userInitiated) { try FurnitureImportAsset.stage(url) }
                let asset=try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() });staged=asset
                try Task.checkCancellation();let measured=try await asset.inspect()
                guard !Task.isCancelled,sourceTicket==token else { return }
                invalidate();importAsset?.discard();importAsset=asset;inspection=measured;retained=true
                let name=String(url.deletingPathExtension().lastPathComponent.prefix(80));sourceName=name.isEmpty ? "导入家具":name;importOrientation = .asLoaded
                let current=measured.dimensions(orientation:.asLoaded,scale:1)
                importScale=current==nil ? min(1000,max(0.0001,1/(measured.nativeBounds.size.max() ?? 1))):1
                updateTargetHeight();reading=false
                #if DEBUG
                if CommandLine.arguments.contains("--free-import-probe") {
                    if let i=CommandLine.arguments.firstIndex(of:"--free-import-orientation"),CommandLine.arguments.indices.contains(i+1),let value=FurnitureImportOrientation(rawValue:CommandLine.arguments[i+1]) { importOrientation=value }
                    if let i=CommandLine.arguments.firstIndex(of:"--free-import-scale"),CommandLine.arguments.indices.contains(i+1),let value=Double(CommandLine.arguments[i+1]) { importScale=value }
                    try? await Task.sleep(nanoseconds:200_000_000)
                    if !Task.isCancelled { build() }
                }
                #endif
            } catch { if !Task.isCancelled,sourceTicket==token { reading=false;self.error="模型未导入："+error.localizedDescription } }
        }
    }
    private func buildImported() {
        guard let asset=importAsset,let measured=inspection,canBuild else { return }
        invalidate();building=true;let token=UUID();ticket=token
        let source=scene.document,orientation=importOrientation,scale=importScale,kind=importedKind
        let name=title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? sourceName:title.trimmingCharacters(in:.whitespacesAndNewlines)
        buildTask=Task { @MainActor in
            do {
                let result=try await Task.detached(priority:.userInitiated) {
                    let dims=measured.dimensions(orientation:orientation,scale:scale) ?? [1,1,1]
                    let position=FurnitureAdditionDraft.suggestedPosition(scene:source,kind:kind ?? .chair,dimensions:dims)
                    return try FurnitureAdditionDraft.prepareImported(scene:source,asset:asset,inspection:measured,orientation:orientation,scale:scale,title:name,kind:kind,position:position,heading:0)
                }.value
                guard !Task.isCancelled,ticket==token else { result.discard();return }
                draft=result;pose=FurniturePlacementDraft(result.placement);building=false;fitViewport()
            } catch { if !Task.isCancelled,ticket==token { building=false;self.error="导入预览未生成："+error.localizedDescription } }
        }
    }
    private func save() {
        guard ready,!building,!reading,!comparing,!stale,var draft,let value=pose?.value else { return };draft.placement=value
        if project.saveFurnitureAddition(draft,roomID:roomID,expectedRevision:expectedRevision) {
            expectedRevision=project.document.revision;savedCount += 1;lastSavedTitle=draft.record.title
            onSaved?(draft.record)
            if keepAdding { invalidate() } else { dismiss() }
        }
    }
    private func fitViewport() {
        var xs=scene.document.geometry?.surfaces.flatMap { [$0.startX,$0.endX] } ?? [],zs=scene.document.geometry?.surfaces.flatMap { [$0.startZ,$0.endZ] } ?? []
        if let value=pose?.value { xs += [value.x-dimensions[0]/2,value.x+dimensions[0]/2];zs += [value.z-dimensions[2]/2,value.z+dimensions[2]/2] }
        let minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2,maxZ=zs.max() ?? 2
        viewport=CGRect(x:minX-0.5,y:minZ-0.5,width:max(2,maxX-minX+1),height:max(2,maxZ-minZ+1))
    }
    private func plan(_ value:FurniturePlacement)->some View {
        GeometryReader { proxy in
            let scale=min(proxy.size.width/viewport.width,proxy.size.height/viewport.height)
            let origin=CGPoint(x:(proxy.size.width-viewport.width*scale)/2-viewport.minX*scale,y:(proxy.size.height-viewport.height*scale)/2-viewport.minY*scale)
            Canvas { context,_ in
                func point(_ x:Double,_ z:Double)->CGPoint { CGPoint(x:origin.x+x*scale,y:origin.y+z*scale) }
                for wall in scene.document.geometry?.surfaces ?? [] where wall.kind == .wall {
                    var line=Path();line.move(to:point(wall.startX,wall.startZ));line.addLine(to:point(wall.endX,wall.endZ));context.stroke(line,with:.color(.secondary),lineWidth:2)
                }
                for item in project.furnitureItems(for:scene.document) {
                    let p=item.placement,dims=item.record.sourceDimensions
                    let raw=FurnitureModelBounds(min:[-dims[0]/2,0,-dims[2]/2],max:[dims[0]/2,dims[1],dims[2]/2])
                    if let size=planDimensions[item.record.id] {
                        drawFootprint(context:&context,pose:p,width:size[0],depth:size[2],color:.gray,point:point)
                    } else if let added=item.addedObject {
                        drawFootprint(context:&context,pose:p,width:added.dimensions[0],depth:added.dimensions[2],color:.gray,point:point)
                    } else {
                        let size=(p.shapeCorrection?.bounds(of:raw) ?? raw).size
                        drawFootprint(context:&context,pose:p,width:size[0]*p.scale,depth:size[2]*p.scale,color:.gray,point:point)
                    }
                }
                drawFootprint(context:&context,pose:value,width:dimensions[0],depth:dimensions[2],color:.orange,point:point)
            }.background(Color.secondary.opacity(0.08)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:3).onChanged { gesture in
                    if dragStart==nil { ready=false;dragStart=pose?.value };dragDelta=CGSize(width:gesture.translation.width/scale,height:gesture.translation.height/scale)
                }.onEnded { _ in
                    if let value=displayed { pose?.set(value) };dragStart=nil;dragDelta = .zero
                })
                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                    change { $0.x=Double((event.location.x-origin.x)/scale);$0.z=Double((event.location.y-origin.y)/scale) }
                })
        }
    }
    private func drawFootprint(context:inout GraphicsContext,pose:FurniturePlacement,width:Double,depth:Double,color:Color,point:(Double,Double)->CGPoint) {
        let p=HomeRoomPose(roomID:pose.objectID,sourceScanDigest:pose.sourceScanDigest,x:pose.x,z:pose.z,heading:pose.heading)
        var shape=Path()
        for (i,c) in [(-width/2,-depth/2),(width/2,-depth/2),(width/2,depth/2),(-width/2,depth/2)].enumerated() {
            let q=p.world(x:c.0,z:c.1)
            if i==0 { shape.move(to:point(q.0,q.1)) } else { shape.addLine(to:point(q.0,q.1)) }
        }
        shape.closeSubpath();context.fill(shape,with:.color(color.opacity(0.25)));context.stroke(shape,with:.color(color),lineWidth:2)
    }
}

import SwiftUI

/// Reference-assisted manual choices share one staged preview and one atomic save.
struct FurnitureQuickModelingScreen:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let document:SceneDocument
    @StateObject private var scene:SceneStore
    private let sourceRoom:HomeRoomRecord?
    private let expectedRevision:Int
    @State private var selected:Set<UUID>=[]
    @State private var kinds:[UUID:FurnitureCatalogKind]=[:]
    @State private var silhouette:FurnitureCatalogSilhouette = .original
    @State private var silhouettes:[UUID:FurnitureCatalogSilhouette]=[:]
    @State private var palette:FurnitureCatalogPalette = .warmNeutral
    @State private var preserveColors=true
    @State private var useReferenceColor=false
    @State private var referenceColor="#C4AA86"
    @State private var picking=false
    @State private var draft:FurnitureQuickModelDraft?
    @State private var building=false
    @State private var ready=false
    @State private var needsFocus=true
    @State private var focusRequest=UUID()
    @State private var comparing=false
    @State private var cutaway=true
    @State private var discard=false
    @State private var error:String?
    @State private var ticket=UUID()
    @State private var buildTask:Task<Void,Never>?
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,roomID:UUID,document:SceneDocument) {
        self.project=project;self.roomID=roomID;self.document=document;expectedRevision=project.document.revision
        sourceRoom=project.room(roomID)
        let folder=project.room(roomID).map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        _scene=StateObject(wrappedValue:SceneStore(directory:folder))
    }
    private var objects:[SceneObject] {
        let scanned=document.catalog?.objects.filter { $0.kind == .furniture } ?? []
        let added=(sourceRoom?.addedObjects ?? []).filter { $0.sourceScanDigest==document.assets?.scan && $0.isValid }.map(\.object)
        return scanned+added
    }
    private var placed:Set<UUID> { Set(sourceRoom?.furniturePlacements?.map(\.objectID) ?? []) }
    private var stale:Bool { project.document.revision != expectedRevision }
    private var selections:[FurnitureQuickModelSelection] {
        objects.compactMap { object in
            guard selected.contains(object.id),let kind=kinds[object.id] else { return nil }
            let recipe=FurnitureCatalogRecipe(kind:kind,palette:palette,dimensions:object.dimensions,silhouette:silhouettes[object.id] ?? silhouette)
            let tint=useReferenceColor ? FurnitureSurfaceColor(hex:referenceColor):nil
            return recipe.isValid && (tint?.isValid ?? true) ? .init(objectID:object.id,recipe:recipe,surfaceColor:tint):nil
        }
    }
    private var existing:[FurnitureRenderItem] { sourceRoom.map { FurnitureRenderItem.items(room:$0,document:document,directory:project.directory) } ?? [] }
    private var references:[ReferenceColorSource] { ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID) }
    private var framing:(point:SIMD3<Float>,distance:Float)? {
        guard let draft,!draft.entries.isEmpty else { return nil }
        var lower=[Double](repeating:.infinity,count:3),upper=[Double](repeating:-.infinity,count:3)
        for entry in draft.entries {
            let p=entry.placement,d=entry.record.sourceDimensions,a=p.heading*Double.pi/180
            let halfX=(abs(cos(a))*d[0]+abs(sin(a))*d[2])/2
            let halfZ=(abs(sin(a))*d[0]+abs(cos(a))*d[2])/2
            let lo=[p.x-halfX,p.y,p.z-halfZ],hi=[p.x+halfX,p.y+d[1],p.z+halfZ]
            for axis in 0..<3 { lower[axis]=min(lower[axis],lo[axis]);upper[axis]=max(upper[axis],hi[axis]) }
        }
        let point=SIMD3<Float>(Float((lower[0]+upper[0])/2),Float((lower[1]+upper[1])/2),Float((lower[2]+upper[2])/2))
        let span=(0..<3).map { upper[$0]-lower[$0] }.max() ?? 1
        return (point,Float(max(1.5,span*1.8)))
    }
    var body:some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        configuration.disabled(building)
                        ForEach(Array(objects.enumerated()),id:\.element.id) { index,object in target(object,index:index).disabled(building) }
                        if objects.isEmpty { Text("此房间没有家具外框。请从“添加家具 / 灯具”自由建模，手建空房也支持。").foregroundStyle(.secondary) }
                        Button("生成预览（\(selections.count) 件）") { build() }
                            .buttonStyle(.borderedProminent).disabled(building || selections.isEmpty || selections.count != selected.count || stale)
                        if building { ProgressView("正在生成款式模型…") }
                        if let draft,!picking {
                            Toggle("对比替换前",isOn:$comparing).id("quick-model-preview")
                            Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
                            SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),onReady:previewReady,furniture:comparing ? existing:draft.overriding(existing:existing),renderStyle:project.document.renderStyle ?? .original,focusPoint:framing?.point,focusDistance:framing?.distance ?? 2,focusRequest:focusRequest,cutawayWalls:cutaway)
                            Text("预览 \(draft.entries.count) 件。确认后一次保存；原扫描、旧模型草稿、设备绑定和未选家具保留。模型配色与款式随全屋项目传输。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if stale { Text("项目已更新，请关闭后重开再生成，避免覆盖新的调整。").foregroundStyle(.orange) }
                        if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
                    }.padding()
                }.onChange(of:draft?.entries.first?.record.id) { _,id in
                    if id != nil { withAnimation { proxy.scrollTo("quick-model-preview",anchor:.top) } }
                }
            }.navigationTitle("参考款式 · 批量建模")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if draft != nil || building { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("确认替换") { save() }.disabled(draft == nil || !ready || comparing || building || picking || stale) }
            }
            .confirmationDialog("放弃本次家具款式预览？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃预览",role:.destructive) { dismiss() };Button("继续查看",role:.cancel) {}
            }
        }.interactiveDismissDisabled(draft != nil || building)
        .sheet(isPresented:$picking) {
            ReferencePalettePicker(sources:references) { color in referenceColor=color;useReferenceColor=true;invalidate() }
        }
        .onAppear { if kinds.isEmpty { selectSuggested() } }
        .task {
            #if DEBUG
            guard CommandLine.arguments.contains("--quick-modeling-probe") else { return }
            if let i=CommandLine.arguments.firstIndex(of:"--catalog-silhouette"),CommandLine.arguments.indices.contains(i+1),let value=FurnitureCatalogSilhouette(rawValue:CommandLine.arguments[i+1]) { silhouette=value }
            if CommandLine.arguments.contains("--style-replacement-probe") {
                selected=Set(objects.prefix(2).map(\.id))
                for object in objects.prefix(2) { kinds[object.id]=FurnitureCatalogKind.suggested(for:object.category) ?? FurnitureCatalogKind(rawValue:object.category) ?? .chair }
            }
            try? await Task.sleep(nanoseconds:300_000_000)
            if !Task.isCancelled { build() }
            #endif
        }
        .onChange(of:palette) { _,_ in invalidate() }
        .onChange(of:silhouette) { _,_ in invalidate() }
        .onChange(of:silhouettes) { _,_ in invalidate() }
        .onChange(of:preserveColors) { _,_ in invalidate() }
        .onChange(of:useReferenceColor) { _,_ in invalidate() }
        .onChange(of:referenceColor) { _,_ in invalidate() }
        .onChange(of:selected) { _,_ in invalidate() }
        .onChange(of:kinds) { _,_ in invalidate() }
        .onChange(of:comparing) { _,_ in ready=false }
        .onDisappear { buildTask?.cancel();ticket=UUID();draft?.discard() }
    }
    private var configuration:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("对照参考选款，多件一起预览").font(.headline)
            Text("不必逐件补扫。用现有家具外框生成十二类近似标准款，由你选择轮廓与配色；照片不会自动变成相同型号。")
                .font(.caption).foregroundStyle(.secondary)
            FurnitureReferenceBoard(sources:references)
            FurnitureSilhouettePicker(selection:$silhouette)
            HStack {
                Button("所选统一用此轮廓") { for id in selected { silhouettes[id]=silhouette };invalidate() }.disabled(selected.isEmpty)
                Text("下方可逐件改轮廓").font(.caption).foregroundStyle(.secondary)
            }.buttonStyle(.bordered)
            Picker("模型基础配色",selection:$palette) { ForEach(FurnitureCatalogPalette.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.menu)
            Toggle("保留已有整体配色",isOn:$preserveColors).disabled(useReferenceColor)
            HStack {
                Button("从参考图选候选色") { picking=true }
                if useReferenceColor {
                    TextField("#RRGGBB",text:$referenceColor).textFieldStyle(.roundedBorder)
                    Button("移除参考色") { useReferenceColor=false }
                }
            }.buttonStyle(.bordered)
            if useReferenceColor { Text("本次所选家具统一叠加参考色；仍需检查光照与材质造成的色差。").font(.caption).foregroundStyle(.secondary) }
            if useReferenceColor,!FurnitureSurfaceColor(hex:referenceColor).isValid { Text("参考色请填写 #RRGGBB，例如 #C4AA86。").font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("选中尚未建模的家具") { selectSuggested() }
                Button("全部不选") { selected=[] }
            }.buttonStyle(.bordered)
            Text("已有模型默认不选。明确勾选替换后，保留当前位置与朝向，大小改用对象原始外框；缩放、裁切、修形和分组配色不迁移。原模型草稿仍保留，可从家具列表重新放回。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func target(_ object:SceneObject,index:Int)->some View {
        VStack(alignment:.leading,spacing:6) {
            Toggle("\(object.title) \(index+1)",isOn:Binding(get:{selected.contains(object.id)},set:{ if $0 { selected.insert(object.id) } else { selected.remove(object.id) } }))
                .disabled(kinds[object.id] == nil)
            Picker("类型",selection:Binding<FurnitureCatalogKind?>(get:{ kinds[object.id] },set:{ kinds[object.id]=$0;if $0 == nil { selected.remove(object.id) } })) {
                Text("暂不替换").tag(FurnitureCatalogKind?.none)
                ForEach(FurnitureCatalogKind.allCases,id:\.self) { Text($0.title).tag(Optional($0)) }
            }.pickerStyle(.menu)
            Picker("单件轮廓",selection:Binding(get:{ silhouettes[object.id] ?? silhouette },set:{ silhouettes[object.id]=$0 })) {
                ForEach(FurnitureCatalogSilhouette.allCases,id:\.self) { Text($0.title).tag($0) }
            }.pickerStyle(.menu)
            Text(String(format:"原外框：%.2f × %.2f × %.2f m",object.dimensions[0],object.dimensions[1],object.dimensions[2])).font(.caption).foregroundStyle(.secondary)
            if placed.contains(object.id) { Text("已有模型：勾选后替换，旧草稿保留。").font(.caption).foregroundStyle(.orange) }
            if let kind=kinds[object.id],!FurnitureCatalogRecipe(kind:kind,palette:palette,dimensions:object.dimensions).isValid { Text("尺寸不完整或超出支持范围，此件暂不生成。").font(.caption).foregroundStyle(.orange) }
        }.padding(12).background(.quaternary.opacity(0.3)).clipShape(RoundedRectangle(cornerRadius:10))
    }
    private func selectSuggested() {
        var choices:[UUID:FurnitureCatalogKind]=[:],ids:Set<UUID>=[]
        for object in objects {
            guard let kind=FurnitureCatalogKind.suggested(for:object.category) ?? FurnitureCatalogKind(rawValue:object.category) else { continue }
            choices[object.id]=kind
            if !placed.contains(object.id),FurnitureCatalogRecipe(kind:kind,palette:palette,dimensions:object.dimensions).isValid { ids.insert(object.id) }
        }
        kinds=choices;selected=ids
    }
    private func previewReady(_ value:Bool) {
        ready=value
        if value,needsFocus { needsFocus=false;focusRequest=UUID() }
    }
    private func invalidate() { draft?.discard();draft=nil;ready=false;needsFocus=true;comparing=false;error=nil }
    private func build() {
        guard !building,!selections.isEmpty,selections.count==selected.count,!stale,let room=sourceRoom else { return }
        invalidate();building=true;let token=UUID();ticket=token
        let source=document,choices=selections,approved=selected.intersection(placed),keepColor=preserveColors
        buildTask=Task { @MainActor in
            do {
                let result=try await Task.detached(priority:.userInitiated) {
                    try FurnitureQuickModelDraft.prepare(scene:source,selections:choices,allowReplacing:approved,room:room,preserveExistingColors:keepColor)
                }.value
                guard !Task.isCancelled,ticket==token else { result.discard();return }
                draft=result;building=false
            } catch { if !Task.isCancelled,ticket==token { self.error="款式建模未完成：\(error.localizedDescription)；原房间保留";building=false } }
        }
    }
    private func save() {
        guard let draft,ready,!comparing,!building,!stale else { return }
        if project.saveQuickFurnitureDraft(draft,roomID:roomID,expectedRevision:expectedRevision) { dismiss() }
    }
}

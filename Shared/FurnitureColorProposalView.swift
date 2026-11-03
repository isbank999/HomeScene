import SwiftUI

struct FurnitureColorProposalScreen:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    @StateObject private var scene:SceneStore
    private let sourceRoom:HomeRoomRecord?
    private let revision:Int
    @State private var selected:Set<UUID>=[]
    @State private var colors:[UUID:String]=[:]
    @State private var common="#C4AA86"
    @State private var clearParts=false
    @State private var restoring=false
    @State private var picking=false
    @State private var proposal:FurnitureColorProposal?
    @State private var comparing=false
    @State private var ready=false
    @State private var cutaway=true
    @State private var discard=false
    @State private var error:String?
    @State private var didProbe=false
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,roomID:UUID) {
        let room=project.room(roomID)
        self.project=project;self.roomID=roomID;sourceRoom=room;revision=project.document.revision
        let root=room.map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        _scene=StateObject(wrappedValue:SceneStore(directory:root))
    }
    private var existing:[FurnitureRenderItem] { sourceRoom.map { FurnitureRenderItem.items(room:$0,document:scene.document,directory:project.directory) } ?? [] }
    private var stale:Bool { project.document.revision != revision }
    var body:some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        Text("从参考图选颜色，先预览，再一次保存所选家具。").font(.headline)
                        Text("适用于已摆放的标准家具、精扫／导入模型和自行添加对象。扫描占位需先快速建模；隐藏或旧扫描模型不会自动加入。").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            RoundedRectangle(cornerRadius:5).fill(Color(UIColor.referenceHex(common))).frame(width:38,height:28)
                            Text(common).monospaced()
                            Button("从参考图生成配色候选") { picking=true }
                        }.buttonStyle(.bordered).disabled(restoring)
                        Toggle("恢复选中模型的原有配色",isOn:$restoring)
                        if restoring {
                            Text("确认后清除所选模型的整件与分组配色覆盖，回到原模型颜色与纹理；不恢复之前某次手调颜色。先预览再决定。").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Toggle("同时覆盖已有分组配色",isOn:$clearParts)
                            Text(clearParts ? "保存时会清除所选模型原分组配色，让整件颜色统一。" : "默认保留分组颜色。分组覆盖优先，整件候选色可能只影响模型其余部分。").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("全选已摆放模型") { selected=Set(existing.map { $0.record.objectID }) }
                            Button("全部不选") { selected=[] }
                            Button("所选统一用候选色") { for id in selected { colors[id]=common };invalidate() }.disabled(restoring || selected.isEmpty)
                        }.buttonStyle(.bordered)
                        ForEach(existing,id:\.record.id) { item in target(item) }
                        if existing.isEmpty { Text("当前没有已摆放的独立模型。请先从“添加家具 / 灯具”或“标准家具快速建模”保存模型，再打开此页。") }
                        Button("生成批量配色预览（\(selected.count) 件）") { prepare() }
                            .buttonStyle(.borderedProminent).disabled(selected.isEmpty || stale)
                        if let proposal,!picking {
                            Toggle("对比修改前",isOn:$comparing).id("color-proposal-preview")
                            Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
                            SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),onReady:{ ready=$0 },
                                furniture:comparing ? existing:proposal.preview(existing),renderStyle:project.document.renderStyle ?? .original,cutawayWalls:cutaway)
                            Text(proposal.hasChanges ? "预览不写入项目，也不控制设备；确认后一次保存选中家具的配色。取消保留原样。" : "所选配色与当前相同，无需保存。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if stale { Text("项目已更新，请关闭此页后重开，避免覆盖新的摆放或配色。").foregroundStyle(.orange) }
                        if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
                        Text("这批只改家具颜色，不替换款式或自动识别照片中的物体。位置、大小、原USDZ和设备标记保留；配色随全屋项目传输。").font(.caption).foregroundStyle(.secondary)
                    }.padding()
                }.onChange(of:proposal?.changes.first?.record.id) { _,id in if id != nil { withAnimation { scroll.scrollTo("color-proposal-preview",anchor:.top) } } }
            }.navigationTitle("参考配色 · 批量提案")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if proposal != nil { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("确认配色") {
                    if let proposal,project.saveColorProposal(proposal,expectedRevision:revision) { dismiss() }
                }.disabled(proposal?.hasChanges != true || !ready || comparing || picking || stale) }
            }
            .confirmationDialog("放弃本次配色提案？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃预览",role:.destructive) { dismiss() };Button("继续查看",role:.cancel) {}
            }
        }.interactiveDismissDisabled(proposal != nil)
        .sheet(isPresented:$picking) {
            ReferencePalettePicker(sources:ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID)) { color in
                common=color;for id in selected { colors[id]=color };invalidate()
            }
        }
        .onChange(of:selected) { _,_ in invalidate() }
        .onChange(of:restoring) { _,_ in invalidate() }
        .onChange(of:clearParts) { _,_ in invalidate() }
        .onChange(of:comparing) { _,_ in ready=false }
        .task {
            #if DEBUG
            guard CommandLine.arguments.contains("--color-proposal-probe"),!didProbe else { return };didProbe=true
            if let source=ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID).first {
                let palette=try? await Task.detached(priority:.userInitiated) { try ReferencePalette.extract(source.raster()) }.value
                if let value=palette?.first?.hex { common=value }
            }
            selected=Set(existing.prefix(2).map { $0.record.objectID })
            for id in selected { colors[id]=common }
            // Allow selection invalidation to finish before the one-shot preview.
            try? await Task.sleep(nanoseconds:200_000_000)
            if !Task.isCancelled { prepare();DebugPreviewTrace.write("Color proposal preview count=\(selected.count), hex=\(common)") }
            #endif
        }
    }
    private func target(_ item:FurnitureRenderItem)->some View {
        VStack(alignment:.leading,spacing:7) {
            Toggle(item.record.title,isOn:Binding(get:{ selected.contains(item.record.objectID) },set:{ if $0 { selected.insert(item.record.objectID) } else { selected.remove(item.record.objectID) } }))
            if selected.contains(item.record.objectID),!restoring {
                HStack {
                    RoundedRectangle(cornerRadius:4).fill(Color(UIColor.referenceHex(colors[item.record.objectID] ?? common))).frame(width:28,height:24)
                    TextField("#RRGGBB",text:Binding(get:{ colors[item.record.objectID] ?? common },set:{ colors[item.record.objectID]=$0;invalidate() })).textFieldStyle(.roundedBorder)
                    Text("可单独改色").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !(item.placement.partColors ?? []).isEmpty { Text("已有 \(item.placement.partColors?.count ?? 0) 个分组单独配色").font(.caption).foregroundStyle(.secondary) }
        }.padding(10).background(.quaternary.opacity(0.3)).clipShape(RoundedRectangle(cornerRadius:8))
    }
    private func invalidate() { proposal=nil;ready=false;comparing=false;error=nil }
    private func prepare() {
        do {
            guard let sourceRoom,!stale else { throw FurnitureColorProposal.Failure.changed }
            let assignments=existing.filter { selected.contains($0.record.objectID) }.map { item in
                FurnitureColorAssignment(objectID:item.record.objectID,modelID:item.record.id,
                    color:restoring ? nil:.init(hex:colors[item.record.objectID] ?? common),clearPartColors:restoring || clearParts)
            }
            proposal=try FurnitureColorProposal.prepare(scene:scene.document,room:sourceRoom,assignments:assignments);ready=false;comparing=false;error=nil
        } catch { self.error=error.localizedDescription;proposal=nil }
    }
}

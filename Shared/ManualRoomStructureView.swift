import SwiftUI

struct ManualRoomStructureScreen:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    var scanMode=false
    @Environment(\.dismiss) private var dismiss
    @State private var source:ManualRoomEditSource?
    @State private var repair:ScanOutlineRepairSource?
    @State private var repairChanged=false
    @State private var original:SceneStore?
    @State private var prepared:ManualRoomStructureDraft?
    @State private var preview:SceneStore?
    @State private var traceReference:FloorPlanReference?
    @State private var tracing:FloorPlanTraceRoute?
    @State private var design=ManualRoomDesignDraft(.rectangle())
    @State private var name=""
    @State private var width=""
    @State private var depth=""
    @State private var height=""
    @State private var heightAtOpen=""
    @State private var comparing=false
    @State private var cutaway=true
    @State private var checked=false
    @State private var ready=false
    @State private var busy=false
    @State private var saving=false
    @State private var discard=false
    @State private var error:String?
    @State private var task:Task<Void,Never>?
    @State private var ticket=UUID()
    private var hasChanges:Bool { repairChanged || busy || prepared != nil || design.hasChanges || source.map { name != $0.room.name || number(height) != number(heightAtOpen) || traceReference != $0.scene.origin?.reference } == true }
    var body:some View {
        NavigationStack {
            Group {
                if let source {
                    if let prepared,let preview { previewContent(source:source,prepared:prepared,preview:preview) }
                    else { editor(source) }
                } else if let repair {
                    ScanOutlineRepairScreen(source:repair,changed:{ repairChanged=$0 },finish:{ continueRepair($0,repair) }).disabled(busy)
                        .overlay { if busy { ProgressView("正在核对修补来源…").padding().background(.regularMaterial) } }
                        .safeAreaInset(edge:.bottom) { if let error { Text(error).foregroundStyle(.red).padding().background(.regularMaterial) } }
                } else if let error { ContentUnavailableView("暂时无法编辑此房间",systemImage:"exclamationmark.triangle",description:Text(error)) }
                else { ProgressView("正在检查房间与现有资源…") }
            }.navigationTitle(prepared == nil ? (scanMode ? "调整扫描房间结构":"编辑手建房间结构"):"房间更新预览")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { if hasChanges { discard=true } else { dismiss() } }.disabled(saving) } }
            .confirmationDialog("放弃本次未保存的结构调整？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃草稿",role:.destructive) { clearDraft();dismiss() };Button("继续编辑",role:.cancel) {}
            } message: { Text("原房间、家具、参考和设备绑定会保留。") }
            .background {
                #if DEBUG
                DebugManualStructureCapture(source:source,prepared:prepared,ready:ready,error:error,repair:repair,plan:design.plan)
                #endif
            }
        }.interactiveDismissDisabled(hasChanges || saving)
        .sheet(item:$tracing) { route in
            FloorPlanTracingView(reference:route.reference,plan:route.plan,roomHeight:number(height)) { next,plan in
                guard traceReference==route.reference,design.plan==route.plan else { error=FloorPlanTraceFailure.changed.localizedDescription;return false }
                traceReference=next;design.set(plan);error=nil;return true
            }
        }
        .onChange(of:design.plan) { _,plan in width=String(format:"%.3f",plan.width);depth=String(format:"%.3f",plan.depth) }
        .onChange(of:comparing) { _,_ in ready=false }
        .onDisappear { clearDraft() }
        .task {
            guard source==nil else { return }
            let document=project.document,root=project.directory
            do {
                let allowScan=scanMode
                let value=try await Task.detached(priority:.userInitiated) { () throws -> (ManualRoomEditSource?,ScanOutlineRepairSource?) in
                    let resources=try RoomStructureResources(project:document,roomID:roomID,directory:root)
                    do { return (try ManualRoomEditSource(resources:resources,allowScan:allowScan),nil) }
                    catch let failure as ScanStructureFailure {
                        switch failure {
                        case .outline where allowScan,.opening where allowScan:return (nil,try ScanOutlineRepairSource(resources:resources))
                        default:throw failure
                        }
                    }
                }.value
                guard !Task.isCancelled,project.document.id==document.id,project.document.revision==document.revision else { throw ManualRoomEditSource.Failure.changed }
                if let source=value.0 { install(source) };repair=value.1
            } catch { if !Task.isCancelled { self.error=error.localizedDescription } }
        }
    }
    private func install(_ value:ManualRoomEditSource) {
        source=value;repair=nil;traceReference=value.scene.origin?.reference;design=ManualRoomDesignDraft(value.plan);name=value.room.name
        width=String(format:"%.3f",value.plan.width);depth=String(format:"%.3f",value.plan.depth)
        height=value.scanStructure?.alreadyEdited == false ? String(format:"%.3f",value.height):String(value.height);heightAtOpen=height
        original=SceneStore(directory:project.directory.appendingPathComponent("rooms/"+value.room.folder.uuidString),createDirectory:false)
        #if DEBUG
        if CommandLine.arguments.contains("--opening-fixture-probe") {
            var plan=design.plan
            do {
                if plan.openings.isEmpty {
                    if let door=plan.newOpening(kind:.door,wallID:plan.vertices[0].id,height:value.height) { plan.openings.append(door) }
                    if let window=plan.newOpening(kind:.window,wallID:plan.vertices[1].id,height:value.height) { plan.openings.append(window) }
                }
                for i in plan.openings.indices {
                    let o=plan.openings[i]
                    plan.openings[i].fixture = .init(style:o.kind == .window ? (o.sill>=0.15 ? .windowSill:.windowCross):o.kind == .door ? .doorPanel:.doorFrame,palette:.wood,projection:0.4,doorAngle:40)
                }
                for i in (plan.partitions ?? []).indices { for j in plan.partitions![i].openings.indices {
                    let o=plan.partitions![i].openings[j]
                    plan.partitions![i].openings[j].fixture = .init(style:o.kind == .window ? .windowCross:.doorFrame,palette:.dark)
                } }
                _=try plan.validated(height:value.height);design.set(plan)
                if CommandLine.arguments.contains("--opening-fixture-no-cutaway") { cutaway=false }
                if !CommandLine.arguments.contains("--opening-fixture-editor-only") { build() }
            } catch { self.error=error.localizedDescription }
        }
        else if CommandLine.arguments.contains("--interior-wall-seed-probe") {
            var plan=design.plan
            do {
                if let group=value.scanStructure?.record.retainedWalls?.first {
                    try plan.convertScanWall(group,floorY:value.scanStructure!.record.floorY)
                    for i in plan.partitions!.indices { for j in plan.partitions![i].openings.indices {
                        plan.partitions![i].openings[j].height=min(plan.partitions![i].openings[j].height,plan.partitions![i].height-plan.partitions![i].openings[j].sill-0.051)
                    } }
                }
                if var wall=plan.suggestedPartition(height:2.5) { if let opening=wall.newOpening(.door) { wall.openings.append(opening) };plan.setPartition(wall) }
                design.set(plan)
                if CommandLine.arguments.contains("--interior-wall-ready-probe") { build() }
            } catch { self.error=error.localizedDescription }
        }
        else if CommandLine.arguments.contains("--manual-edit-preview-probe") {
            height=String(value.height+0.1)
            if repairChanged { build() }
            else {
                var plan=design.plan
                if let id=plan.vertices.last?.id,let opening=plan.newOpening(kind:.window,wallID:id,height:number(height)) { plan.openings.append(opening) }
                design.set(plan);build()
            }
        }
        #endif
    }
    private func continueRepair(_ resolution:ScanOutlineResolution,_ repair:ScanOutlineRepairSource) {
        guard !busy else { return };busy=true;error=nil
        task=Task { @MainActor in
            do {
                let value=try await Task.detached(priority:.userInitiated) { try ManualRoomEditSource(resources:repair.resources,allowScan:true,repair:resolution) }.value
                guard !Task.isCancelled else { return };try value.validate(project:project.document)
                busy=false;task=nil;repairChanged=true;install(value)
            } catch { busy=false;task=nil;if !Task.isCancelled { self.error=error.localizedDescription } }
        }
    }
    private var interiorEditorProbe:Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--interior-wall-editor-only-probe")
        #else
        return false
        #endif
    }
    private func editor(_ source:ManualRoomEditSource)->some View {
        Form {
            if interiorEditorProbe {
                InteriorWallEditor(draft:$design,height:number(height),scanLedger:source.scanStructure?.record.retainedWalls ?? [],floorY:source.scanStructure?.record.floorY ?? 0)
            } else {
            Section("此项目房间") {
                LabeledContent("房间名称") { TextField("名称",text:$name).multilineTextAlignment(.trailing).accessibilityLabel("房间名称") }
                LabeledContent("层高（米）") { TextField("1–6",text:$height).multilineTextAlignment(.trailing).accessibilityLabel("层高（米，1–6）") }
                LabeledContent("外接净长（米）") { TextField("净长",text:$width).multilineTextAlignment(.trailing).accessibilityLabel("外接净长（米）") }
                LabeledContent("外接净宽（米）") { TextField("净宽",text:$depth).multilineTextAlignment(.trailing).accessibilityLabel("外接净宽（米）") }
                Button("按长宽缩放轮廓") { do { design.set(try design.plan.resized(width:number(width),depth:number(depth)));error=nil } catch { self.error=error.localizedDescription } }
                Text("调整轮廓不会自动移动或缩放内墙及家具；尺寸可按大致值编辑，保存前再核对整体。").font(.caption).foregroundStyle(.secondary)
                if source.legacyRectangle { Text("旧矩形将按原净长宽转成可编辑轮廓；墙角的拼接方式会调整，墙和地板标识保留。").font(.caption).foregroundStyle(.secondary) }
                if let scan=source.scanStructure {
                    Text("已从扫描墙段提取初始轮廓。层高默认采用已填统一层高（如有），否则采用扫描墙高的中间值；可直接调整，尺寸仍可按估算值。").font(.caption).foregroundStyle(.secondary)
                    Text("外圈墙、地板与门窗将生成规则修正版；\(scan.retainedFurniture) 件扫描家具的原始模型与坐标保留。门显示为门洞，窗为简化框和玻璃；原始结构保留在更新前项目备份中。").font(.caption).foregroundStyle(.secondary)
                    if case let retained=(scan.record.retainedWalls ?? []).filter({ !($0.wallID.map { (design.plan.suppressedScanWalls ?? []).contains($0) } ?? false) }),!retained.isEmpty { Text("另保留 \(retained.count) 面原墙及其门窗；这些墙的原高度与位置保持，调整层高只作用于新外圈；内墙可在下方单独转换编辑。").font(.caption).foregroundStyle(.orange) }
                }
            }.disabled(busy)
            if let traceReference {
                Section("保留的户型图") {
                    Button("按图描墙 / 调整比例") { tracing = .init(reference:traceReference,plan:design.plan) }.disabled(busy)
                    Text("图纸原图保留；采用后的比例与轮廓仍须预览、核对并备份更新此房间。").font(.caption).foregroundStyle(.secondary)
                }
            }
            ManualPlanEditor(draft:$design,height:number(height),underlay:(source.scanStructure?.record.version ?? 0)>=2 ? source.scene.geometry?.walls ?? []:[],scanLedger:source.scanStructure?.record.retainedWalls ?? [],floorY:source.scanStructure?.record.floorY ?? 0,reference:traceReference).disabled(busy)
            Section("保留与更新") {
                Text("更新项目中的此房间，保留房间身份、独立家具、摆放、修形、配色、实物照片和设备绑定。球形设备标记的位置将待核对；全屋布局位置也需重新确认。")
                Text("首页当前房间是独立副本；更新后请从房间页“打开为当前房间”预览确认。若首页仍是旧版，项目家具会暂不显示。").font(.caption).foregroundStyle(.secondary)
                if source.scene.origin?.reference != nil { Text("原户型图参考保留，不会自动识图或校准比例。").font(.caption).foregroundStyle(.secondary) }
                Button("生成更新预览") { build() }.disabled(busy)
                if busy { ProgressView("正在生成新结构与保留家具…");Button("停止生成") { clearDraft() } }
                if let error { Text(error).foregroundStyle(.red) }
            }
            }
        }
    }
    private func previewContent(source:ManualRoomEditSource,prepared:ManualRoomStructureDraft,preview:SceneStore)->some View {
        VStack {
            if comparing,let original {
                SceneModelPreview(scene:original,points:[],appearance:original.document.appearance,furniture:project.furnitureItems(for:original.document),renderStyle:project.document.renderStyle ?? .original,cutawayWalls:cutaway).id("before")
            } else {
                SceneModelPreview(scene:preview,points:[],appearance:preview.document.appearance,onReady:{ ready=$0 },furniture:FurnitureRenderItem.items(room:prepared.room,document:prepared.document,directory:project.directory),renderStyle:project.document.renderStyle ?? .original,cutawayWalls:cutaway).id("after")
            }
            Form {
                Toggle("对比原房间",isOn:$comparing)
                Toggle("隐藏近侧墙，查看内部",isOn:$cutaway)
                Text("保留 \(prepared.room.furnitureModels?.count ?? 0) 个模型记录、\(prepared.room.photos.count) 张补充照片、\(prepared.document.points.count) 个设备标记；家具保持原坐标、大小和设置。")
                if let scan=source.scanStructure {
                    Text("同时保留 \(scan.retainedFurniture) 件扫描家具与 \(prepared.document.scanCapture?.frames.count ?? 0) 张自动参考。参考图描述原扫描，调整后的墙面仍需目视核对。")
                    if case let retained=(scan.record.retainedWalls ?? []).filter({ !($0.wallID.map { (design.plan.suppressedScanWalls ?? []).contains($0) } ?? false) }),!retained.isEmpty { Text("\(retained.count) 面原墙及关联门窗原样保留，原高度不随外圈层高改变。请核对新旧墙的交接。").foregroundStyle(.orange) }
                }
                if !prepared.outsideObjectIDs.isEmpty { Text("\(prepared.outsideObjectIDs.count) 件家具的摆放参考点在新轮廓外。可返回修改轮廓，或更新后在快速摆放中调整；尚未自动检查整件家具是否碰墙。").foregroundStyle(.orange) }
                if prepared.orphanAppearanceCount>0 { Text("\(prepared.orphanAppearanceCount) 项外观对应的原对象已移除，记录保留，不会套给其他墙面。").foregroundStyle(.orange) }
                Text("保存前备份整个项目；同一墙／地板标识保留的外观继续使用，移除对象的参考保留待核对。全屋位置与门洞辅助需另行检查。").font(.caption).foregroundStyle(.secondary)
                Toggle("已核对新外形与保留家具的位置",isOn:$checked)
                Button("备份并更新此房间") { save(prepared) }.disabled(!checked || !ready || comparing || saving)
                Button("返回修改轮廓与门窗") { clearDraft() }.disabled(saving)
                if !ready,!comparing { ProgressView("正在加载更新预览…") }
                if saving { ProgressView("正在备份并保存…") }
                if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
            }.disabled(saving)
        }
    }
    private func number(_ value:String)->Double { Double(value.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")) ?? .nan }
    private func build() {
        guard let source,!busy else { return }
        let definition=ManualRoomDefinition(name:name,width:design.plan.width,depth:design.plan.depth,height:number(height),reference:traceReference,plan:design.plan)
        let token=UUID();ticket=token;busy=true;error=nil
        task=Task { @MainActor in
            let worker=Task.detached(priority:.userInitiated) { try ManualRoomStructureDraft.prepare(source:source,definition:definition) }
            do {
                let result=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                guard !Task.isCancelled,ticket==token else { result.discard();return }
                prepared=result;preview=SceneStore(directory:result.directory,createDirectory:false);busy=false;ready=false;checked=false;comparing=false;task=nil
            } catch { if ticket==token { busy=false;task=nil;if !(error is CancellationError) { self.error=error.localizedDescription } } }
        }
    }
    private func save(_ value:ManualRoomStructureDraft) {
        guard checked,ready,!comparing,!saving else { return };saving=true
        task=Task { @MainActor in
            await Task.yield();guard !Task.isCancelled else { return }
            if project.saveManualRoomStructure(value,confirmed:checked) { dismiss() }
            else { error=project.error;saving=false }
        }
    }
    private func clearDraft() { ticket=UUID();task?.cancel();task=nil;prepared?.discard();prepared=nil;preview=nil;busy=false;ready=false;checked=false;comparing=false }
}

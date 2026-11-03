import SwiftUI
import RealityKit

struct FurniturePlacementScreen:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let record:FurnitureModelRecord
    @StateObject private var scene:SceneStore
    private let expectedRevision:Int
    private let readOnlyProbe:Bool
    private let startWithReferenceColor:Bool
    @State private var bounds:FurnitureModelBounds?
    @State private var fitted:FurniturePlacement?
    @State private var draft:FurniturePlacementDraft?
    @State private var viewport=CGRect(x:-3,y:-3,width:6,height:6)
    @State private var dragStart:FurniturePlacement?
    @State private var dragDelta=CGSize.zero
    @State private var showOriginal=false
    @State private var cutaway=true
    @State private var showUncleaned=false
    @State private var showCropBox=false
    @State private var showBrushRange=false
    @State private var localBrush=FurnitureLocalDeformation()
    @State private var materialSlots:[FurnitureMaterialSlot]=[]
    @State private var cleanupOptions=FurnitureMeshCleanup()
    @State private var cleanupReport:FurnitureCleanupReport?
    @State private var visibleGeometry:FurnitureVisibleGeometry?
    @State private var fitNetViewportPending=false
    @State private var netFocusRequest:UUID?
    @State private var previewReady=false
    @State private var discard=false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,roomID:UUID,record:FurnitureModelRecord,readOnlyProbe:Bool=false,startWithReferenceColor:Bool=false) {
        self.project=project;self.roomID=roomID;self.record=record;expectedRevision=project.document.revision;self.readOnlyProbe=readOnlyProbe
        self.startWithReferenceColor=startWithReferenceColor
        let directory=project.room(roomID).map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        _scene=StateObject(wrappedValue:SceneStore(directory:directory))
    }
    private var object:SceneObject? { project.room(roomID)?.object(id:record.objectID,in:scene.document) }
    private var isAdded:Bool { project.room(roomID)?.addedObjects?.contains(where:{ $0.id==record.objectID }) == true }
    private var cleanupPending:Bool { cleanupOptions != (draft?.value.meshCleanup ?? FurnitureMeshCleanup()) }
    private var hasUnsavedChanges:Bool { draft?.hasChanges == true || cleanupPending }
    private var displayed:FurniturePlacement? {
        guard var value=dragStart ?? draft?.value else { return nil }
        if dragStart != nil { value.x += Double(dragDelta.width);value.z += Double(dragDelta.height) }
        return value
    }
    private var items:[FurnitureRenderItem] {
        var items=project.furnitureItems(for:scene.document).filter { $0.placement.objectID != record.objectID }
        if !showOriginal,var value=displayed { if showUncleaned { value.meshCleanup=nil };items.append(FurnitureRenderItem(record:record,placement:value,url:project.furnitureURL(record),addedObject:isAdded ? object:nil)) }
        return items
    }
    var body:some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if readOnlyProbe { Text("隔离渲染检查 · 仅预览").font(.caption).foregroundStyle(.secondary) }
                    if let value=displayed,let bounds {
                        preparedContent(value,bounds:bounds)
                    } else if error == nil { ProgressView("正在检查来源并读取家具尺寸…") }
                    if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
                }.padding()
            }
            .onChange(of:showCropBox) { _,show in if show {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds:150_000_000)
                    guard !Task.isCancelled,showCropBox else { return }
                    scroll.scrollTo("furniture-preview",anchor:.top)
                }
            } }
            .onChange(of:showBrushRange) { _,show in if show {
                showCropBox=false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds:150_000_000)
                    guard !Task.isCancelled,showBrushRange else { return };scroll.scrollTo("furniture-preview",anchor:.top)
                }
            } }
            #if DEBUG
            .onChange(of:visibleGeometry) { _,geometry in
                let target=CommandLine.arguments.contains("--furniture-batch-probe") ? "furniture-batch-controls" : CommandLine.arguments.contains("--boundary-repair-probe") ? "furniture-cleanup-controls" : "furniture-net-size"
                if readOnlyProbe,(CommandLine.arguments.contains("--net-size-probe") || CommandLine.arguments.contains("--boundary-repair-probe") || CommandLine.arguments.contains("--furniture-batch-probe")),geometry != nil {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds:150_000_000)
                        guard !Task.isCancelled else { return }
                        scroll.scrollTo(target,anchor:.bottom)
                    }
                }
            }
            #endif
            }.navigationTitle("摆放家具 · "+record.title)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if hasUnsavedChanges { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("保存摆放") {
                    if let value=draft?.value,project.saveFurniturePlacement(value,objectID:record.objectID,roomID:roomID,expectedRevision:expectedRevision) { dismiss() }
                }.disabled(readOnlyProbe || draft == nil || !previewReady || showOriginal || showUncleaned || cleanupPending || dragStart != nil) }
            }
            .confirmationDialog("放弃这次家具摆放调整？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃调整",role:.destructive) { dismiss() };Button("继续编辑",role:.cancel) {}
            }
        }.interactiveDismissDisabled(hasUnsavedChanges)
        .onChange(of:showOriginal) { _,_ in previewReady=false }
        .onChange(of:showCropBox) { _,show in if show { showBrushRange=false } }
        .onChange(of:showUncleaned) { _,_ in if draft?.value.meshCleanup != nil { previewReady=false } }
        .onChange(of:draft?.value.meshCleanup) { _,options in cleanupOptions=options ?? FurnitureMeshCleanup();if options == nil { showUncleaned=false } }
        .onChange(of:visibleGeometry) { _,_ in
            if fitNetViewportPending,let value=draft?.value,matchingGeometry(for:value) != nil { fitNetViewportPending=false;fitViewport();netFocusRequest=UUID() }
        }
        .task {
            #if DEBUG
            DebugPreviewTrace.write("Placement prepare "+record.id.uuidString)
            #endif
            do {
                guard project.room(roomID)?.matches(model:record,in:scene.document) == true,let object else { throw ScenePackage.Failure.changed }
                let url=project.furnitureURL(record)
                try await Task.detached(priority:.userInitiated) { try FurnitureModelFiles.validate(url,digest:record.digest) }.value
                let model:Entity=try await withCheckedThrowingContinuation { continuation in RoomModelCache.shared.load(url) { continuation.resume(with:$0) } }
                guard !Task.isCancelled else { return }
                guard let bounds=FurnitureSceneRenderer.bounds(of:model),let fitted=FurniturePlacement.fitted(record:record,object:object,bounds:bounds) else { throw SceneTransferError.invalidModel }
                materialSlots=FurnitureSurfaceMaterials.slots(in:model)
                self.bounds=bounds;self.fitted=fitted
                let saved=project.room(roomID)?.furniturePlacements?.first { $0.modelID == record.id && $0.sourceScanDigest == record.sourceScanDigest }
                draft=FurniturePlacementDraft(saved ?? fitted);cleanupOptions=saved?.meshCleanup ?? FurnitureMeshCleanup();fitViewport()
                #if DEBUG
                if readOnlyProbe,CommandLine.arguments.contains("--crop-range-probe") { showCropBox=true }
                if readOnlyProbe,CommandLine.arguments.contains("--precision-tools-probe") { showBrushRange=true }
                #endif
            } catch { if !Task.isCancelled {
                self.error="无法准备家具摆放：\(error.localizedDescription)；原家具保留"
                #if DEBUG
                DebugPreviewTrace.write(self.error!)
                #endif
            } }
        }
    }
    @ViewBuilder private func preparedContent(_ value:FurniturePlacement,bounds:FurnitureModelBounds)->some View {
                        let adjusted=value.shapeCorrection?.bounds(of:bounds) ?? bounds
                        let geometry=matchingGeometry(for:value)
                        let planBounds=geometry?.localBounds ?? FurnitureModelBounds(min:[-adjusted.size[0]/2,0,-adjusted.size[2]/2],max:[adjusted.size[0]/2,adjusted.size[1],adjusted.size[2]/2])
        VStack(alignment:.leading,spacing:14) {
                        Text(isAdded ? "拖动平面图摆位置，再调朝向和大小。此模型为自行添加，可随时隐藏；原扫描保留。" : "拖动平面图摆位置，再调朝向和大小。保存前先看三维效果；随时可恢复原家具。")
                            .font(.caption).foregroundStyle(.secondary)
                        plan(value,bounds:planBounds,net:geometry != nil && value.meshCleanup != nil).frame(height:230)
                        HStack {
                            Button("适应平面图") { fitViewport() }
                            Button("撤销") { history(redo:false) }.disabled(draft?.canUndo != true)
                            Button("重做") { history(redo:true) }.disabled(draft?.canRedo != true)
                        }.buttonStyle(.bordered)
                        Toggle(isAdded ? "对比未添加此模型" : "对比原家具",isOn:$showOriginal)
                        Toggle("显示裁切范围框 / 拖动调整",isOn:$showCropBox).disabled(showOriginal)
                        Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
                        furniturePreview(value,bounds:bounds,geometry:geometry)
                            .id("furniture-preview")
                        if showCropBox,!showOriginal {
                            Text(String(format:"保留范围 · X %.1f–%.1f%% · Y %.1f–%.1f%% · Z %.1f–%.1f%%",cleanupOptions.lower[0]*100,cleanupOptions.upper[0]*100,cleanupOptions.lower[1]*100,cleanupOptions.upper[1]*100,cleanupOptions.lower[2]*100,cleanupOptions.upper[2]*100)).font(.caption)
                            HStack {
                                Button("预览清理") { previewCleanup() }.disabled(!cleanupOptions.isValid)
                                Button("收起范围框") { showCropBox=false }
                                if cleanupPending { Text("范围尚未预览").font(.caption).foregroundStyle(.orange) }
                            }.buttonStyle(.bordered)
                        }
                        Text("上方拖动三维模型只转动查看视角；家具位置在平面图调整。").font(.caption).foregroundStyle(.secondary)
                        if let cleanup=value.meshCleanup,!cleanup.isIdentity {
                            FurnitureNetSizeControls(geometry:geometry,pending:cleanupPending,comparing:showOriginal || showUncleaned,ready:previewReady,canFit:netFitted(value,geometry:geometry) != nil,fit:{ fitNetSize() })
                                .id("furniture-net-size")
                        }
                        controls(value,bounds:bounds)
                        correctionControls(value,bounds:bounds)
                        FurnitureLocalDeformationControls(options:$cleanupOptions,brush:$localBrush,showRange:$showBrushRange,report:showUncleaned ? nil : cleanupReport?.deformation,preview:{ previewCleanup() })
                        colorControls(value).id("furniture-batch-controls")
                        FurnitureCleanupControls(options:$cleanupOptions,applied:value.meshCleanup,report:cleanupReport,comparing:$showUncleaned,preview:{ previewCleanup() },reset:{
                            cleanupOptions=FurnitureMeshCleanup();showUncleaned=false;change { $0.meshCleanup=nil }
                        }).id("furniture-cleanup-controls")
                        HStack {
                            Button(isAdded ? "按添加时位置重新摆放" : "按原占位重新摆放") {
                                if let fitted { change { $0.x=fitted.x;$0.y=fitted.y;$0.z=fitted.z;$0.heading=fitted.heading;$0.scale=fitted.scale } }
                            }
                            if !readOnlyProbe,project.room(roomID)?.furniturePlacements?.contains(where: { $0.objectID == record.objectID }) == true {
                                Button(isAdded ? "隐藏此模型并关闭" : "恢复原家具并关闭") { if project.saveFurniturePlacement(nil,objectID:record.objectID,roomID:roomID,expectedRevision:expectedRevision) { dismiss() } }
                            }
                        }.buttonStyle(.bordered)
                        Text(isAdded ? "初始大小和参考点来自添加时的设置。设备标记位置不随家具移动。" : "初始大小按原扫描占位估算，保持模型比例；这不是自动精确配准。设备标记位置不随家具移动。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func furniturePreview(_ value:FurniturePlacement,bounds:FurnitureModelBounds,geometry:FurnitureVisibleGeometry?)->SceneModelPreview {
        let adjusted=value.shapeCorrection?.bounds(of:bounds) ?? bounds
        let focus=geometry?.worldCenter ?? SIMD3<Double>(value.x,value.y+adjusted.size[1]*value.scale/2,value.z)
        let distance=Float(max((geometry?.dimensions.max() ?? adjusted.size.max()! * value.scale)*2.5,1.5))
        return SceneModelPreview(scene:scene,points:[],appearance:project.displayAppearance(for:scene.document),
            onReady:{ previewReady=$0 },furniture:items,renderStyle:project.document.renderStyle ?? .original,
            focusPoint:SIMD3<Float>(focus),focusDistance:distance,onCleanupReports:{ cleanupReport=$0[record.id] },
            cropModelID:showCropBox && !showOriginal ? record.id : nil,cropOptions:showCropBox && !showOriginal ? $cleanupOptions : nil,
            onVisibleGeometry:{ visibleGeometry=$0[record.id] },focusRequest:netFocusRequest,
            brushModelID:showBrushRange && !showOriginal ? record.id : nil,brush:showBrushRange && !showOriginal ? $localBrush : nil,cutawayWalls:cutaway)
    }
    private func colorControls(_ value:FurniturePlacement)->some View {
        FurnitureColorControls(value:value.surfaceColor,partColors:value.partColors ?? [],slots:materialSlots,
            sources:ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID,objectID:record.objectID),
            change:{ tint in change { $0.surfaceColor=tint } },
            changePart:{ slot,tint in change { pose in
                var values=pose.partColors ?? [];values.removeAll { $0.id==slot.id }
                if let tint { values.append(FurniturePartColor(nodePath:slot.nodePath,materialIndex:slot.materialIndex,signature:slot.signature,color:tint)) }
                pose.partColors=values.isEmpty ? nil : values
            } },clearAll:{ change { $0.surfaceColor=nil;$0.partColors=nil } },startPicking:startWithReferenceColor)
    }
    private func visible(_ value:FurniturePlacement)->FurniturePlacement? {
        guard !showOriginal else { return nil };var value=value;if showUncleaned { value.meshCleanup=nil };return value
    }
    private func matchingGeometry(for value:FurniturePlacement)->FurnitureVisibleGeometry? {
        guard !showOriginal,!showUncleaned,let visibleGeometry,visibleGeometry.matches(record:record,placement:value) else { return nil }
        return visibleGeometry
    }
    private func netFitted(_ value:FurniturePlacement,geometry:FurnitureVisibleGeometry?)->FurniturePlacement? {
        guard let geometry,let object else { return nil }
        return value.fittingVisibleGeometry(geometry,record:record,to:object)
    }
    private func fitNetSize() {
        guard previewReady,!cleanupPending,!showOriginal,!showUncleaned,dragStart == nil,let value=draft?.value,
              let fitted=netFitted(value,geometry:matchingGeometry(for:value)) else { return }
        if fitted != value { change { $0=fitted };fitNetViewportPending=true }
    }
    private func previewCleanup() {
        if showUncleaned { showUncleaned=false;previewReady=false }
        change { $0.meshCleanup=cleanupOptions.isIdentity ? nil : cleanupOptions }
    }
    private func change(_ action:(inout FurniturePlacement)->Void) {
        guard var value=draft?.value else { return };let before=value;action(&value);guard value.isValid,value != before else { return }
        fitNetViewportPending=false
        if visible(before) != visible(value) { previewReady=false };draft?.set(value)
    }
    private func history(redo:Bool) {
        guard var next=draft else { return };let before=next.value
        fitNetViewportPending=false
        if redo { next.redo() } else { next.undo() }
        if visible(before) != visible(next.value) { previewReady=false };draft=next
    }
    private func field(_ key:WritableKeyPath<FurniturePlacement,Double>)->Binding<Double> {
        Binding(get:{ draft?.value[keyPath:key] ?? 0 },set:{ number in change { value in value[keyPath:key]=key == \FurniturePlacement.heading ? HomeRoomPose.normalizedHeading(number) : number } })
    }
    private func controls(_ value:FurniturePlacement,bounds:FurnitureModelBounds)->some View {
        let adjusted=value.shapeCorrection?.bounds(of:bounds) ?? bounds
        return VStack(alignment:.leading,spacing:10) {
            Text("调整家具本身").font(.headline)
            HStack {
                Button("左转 1°") { change { $0.heading=HomeRoomPose.normalizedHeading($0.heading-1) } }
                Button("右转 1°") { change { $0.heading=HomeRoomPose.normalizedHeading($0.heading+1) } }
                TextField("朝向（度）",value:field(\.heading),format:.number).textFieldStyle(.roundedBorder)
                Text("°")
            }.buttonStyle(.bordered)
            HStack {
                Text(value.meshCleanup == nil ? "等比宽度（米）" : "等比宽度（清理前，米）")
                TextField("宽度",value:Binding(get:{ (draft?.value.scale ?? 1)*adjusted.size[0] },set:{ width in change { $0.scale=width/adjusted.size[0] } }),format:.number).textFieldStyle(.roundedBorder)
                Button("缩小 5%") { change { $0.scale *= 0.95 } }
                Button("放大 5%") { change { $0.scale *= 1.05 } }
            }.buttonStyle(.bordered)
            Text(String(format:(value.meshCleanup == nil ? "修正后估算外框" : "清理前外框（含比例修正）")+" · 宽 × 高 × 深：%.2f × %.2f × %.2f m",adjusted.size[0]*value.scale,adjusted.size[1]*value.scale,adjusted.size[2]*value.scale)).font(.caption)
            HStack {
                Button("降低 2 cm") { change { $0.y -= 0.02 } }
                Text("上下微调")
                Button("抬高 2 cm") { change { $0.y += 0.02 } }
            }.buttonStyle(.bordered)
            DisclosureGroup("精确坐标（可选）") {
                HStack { Text("X");TextField("X（米）",value:field(\.x),format:.number);Text("Y");TextField("Y（米）",value:field(\.y),format:.number);Text("Z");TextField("Z（米）",value:field(\.z),format:.number) }.textFieldStyle(.roundedBorder)
            }
        }
    }
    private func correctionField(_ key:WritableKeyPath<FurnitureShapeCorrection,Double>)->Binding<Double> {
        Binding(get:{ (draft?.value.shapeCorrection ?? FurnitureShapeCorrection())[keyPath:key] },set:{ number in
            change { value in
                var correction=value.shapeCorrection ?? FurnitureShapeCorrection();correction[keyPath:key]=number
                value.shapeCorrection=correction.isIdentity ? nil : correction
            }
        })
    }
    private func correctionControls(_ value:FurniturePlacement,bounds:FurnitureModelBounds)->some View {
        DisclosureGroup("扶正和比例修正（可选）") {
            VStack(alignment:.leading,spacing:12) {
                Text("家具歪斜或宽高比例不对时再调整。先扶正，再改宽高深；底部继续落在当前高度，位置与房间朝向保留。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("前后倾（°）")
                    TextField("前后倾",value:correctionField(\.tiltX),format:.number).textFieldStyle(.roundedBorder)
                    Button("−1°") { correctionField(\.tiltX).wrappedValue -= 1 }
                    Button("+1°") { correctionField(\.tiltX).wrappedValue += 1 }
                }.buttonStyle(.bordered)
                HStack {
                    Text("左右倾（°）")
                    TextField("左右倾",value:correctionField(\.tiltZ),format:.number).textFieldStyle(.roundedBorder)
                    Button("−1°") { correctionField(\.tiltZ).wrappedValue -= 1 }
                    Button("+1°") { correctionField(\.tiltZ).wrappedValue += 1 }
                }.buttonStyle(.bordered)
                ForEach(0..<3,id:\.self) { axis in
                    HStack {
                        Text(["宽（米）","高（米）","深（米）"][axis])
                        TextField("修正后的外框尺寸",value:dimensionField(axis,bounds:bounds),format:.number).textFieldStyle(.roundedBorder)
                    }
                }
                Button("清除扶正与比例修正") { change { $0.shapeCorrection=nil } }.buttonStyle(.bordered).disabled(value.shapeCorrection == nil)
                Text("每个方向可修正为原模型的 0.25–4 倍；角度范围 −180°～180°。外框为估算，拉伸会同时改变纹理比例。背景裁切、小平面洞和局部推拉可用下方工具；自动修形待后续。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,8)
        }
    }
    private func dimensionField(_ axis:Int,bounds:FurnitureModelBounds)->Binding<Double> {
        Binding(get:{
            guard let value=draft?.value else { return 0 }
            return (value.shapeCorrection?.bounds(of:bounds) ?? bounds).size[axis]*value.scale
        },set:{ size in
            change { value in
                var correction=value.shapeCorrection ?? FurnitureShapeCorrection(),rotationOnly=correction
                rotationOnly.width=1;rotationOnly.height=1;rotationOnly.depth=1
                guard let rotated=rotationOnly.bounds(of:bounds) else { return }
                let factor=size/(rotated.size[axis]*value.scale)
                switch axis { case 0:correction.width=factor;case 1:correction.height=factor;default:correction.depth=factor }
                value.shapeCorrection=correction.isIdentity ? nil : correction
            }
        })
    }
    private func fitViewport() {
        var xs=scene.document.geometry?.surfaces.flatMap { [$0.startX,$0.endX] } ?? [],zs=scene.document.geometry?.surfaces.flatMap { [$0.startZ,$0.endZ] } ?? []
        if let value=draft?.value,let bounds {
            if let geometry=matchingGeometry(for:value) {
                let pose=HomeRoomPose(roomID:value.objectID,sourceScanDigest:value.sourceScanDigest,x:value.x,z:value.z,heading:value.heading)
                for x in [geometry.localBounds.min[0],geometry.localBounds.max[0]] { for z in [geometry.localBounds.min[2],geometry.localBounds.max[2]] {
                    let point=pose.world(x:x*value.scale,z:z*value.scale);xs.append(point.0);zs.append(point.1)
                } }
            } else { let adjusted=value.shapeCorrection?.bounds(of:bounds) ?? bounds;let radius=max(adjusted.size[0],adjusted.size[2])*value.scale;xs += [value.x-radius,value.x+radius];zs += [value.z-radius,value.z+radius] }
        }
        let minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2,maxZ=zs.max() ?? 2
        viewport=CGRect(x:minX-1,y:minZ-1,width:max(3,maxX-minX+2),height:max(3,maxZ-minZ+2))
    }
    private func plan(_ value:FurniturePlacement,bounds:FurnitureModelBounds,net:Bool)->some View {
        GeometryReader { proxy in
            let scale=min(proxy.size.width/viewport.width,proxy.size.height/viewport.height)
            let origin=CGPoint(x:(proxy.size.width-viewport.width*scale)/2-viewport.minX*scale,y:(proxy.size.height-viewport.height*scale)/2-viewport.minY*scale)
            Canvas { context,_ in
                func point(_ x:Double,_ z:Double)->CGPoint { CGPoint(x:origin.x+x*scale,y:origin.y+z*scale) }
                for wall in scene.document.geometry?.surfaces ?? [] where wall.kind == .wall {
                    var line=Path();line.move(to:point(wall.startX,wall.startZ));line.addLine(to:point(wall.endX,wall.endZ));context.stroke(line,with:.color(.secondary),lineWidth:2)
                }
                if let object {
                    var outline=Path()
                    for (i,p) in [(-1.0,-1.0),(1,-1),(1,1),(-1,1)].enumerated() {
                        let x=object.transform[12]+object.transform[0]*p.0*object.dimensions[0]/2+object.transform[8]*p.1*object.dimensions[2]/2
                        let z=object.transform[14]+object.transform[2]*p.0*object.dimensions[0]/2+object.transform[10]*p.1*object.dimensions[2]/2
                        if i == 0 { outline.move(to:point(x,z)) } else { outline.addLine(to:point(x,z)) }
                    }
                    outline.closeSubpath();context.stroke(outline,with:.color(.gray),style:StrokeStyle(lineWidth:2,dash:[4,3]))
                }
                let pose=HomeRoomPose(roomID:value.objectID,sourceScanDigest:value.sourceScanDigest,x:value.x,z:value.z,heading:value.heading)
                var shape=Path()
                for (i,p) in [(bounds.min[0],bounds.min[2]),(bounds.max[0],bounds.min[2]),(bounds.max[0],bounds.max[2]),(bounds.min[0],bounds.max[2])].enumerated() {
                    let world=pose.world(x:p.0*value.scale,z:p.1*value.scale)
                    if i == 0 { shape.move(to:point(world.0,world.1)) } else { shape.addLine(to:point(world.0,world.1)) }
                }
                shape.closeSubpath();context.fill(shape,with:.color(.orange.opacity(0.3)));context.stroke(shape,with:.color(.orange),lineWidth:2)
                context.draw(Text(isAdded ? "灰虚线：添加时参考 · 橙色：当前模型范围" : (net ? "灰虚线：原占位 · 橙色：清理后外框" : "灰虚线：原占位 · 橙色：模型估算范围")).font(.caption),at:CGPoint(x:proxy.size.width/2,y:14))
            }.background(Color.secondary.opacity(0.08)).contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance:3).onChanged { gesture in
                if dragStart == nil { previewReady=false;dragStart=draft?.value };dragDelta=CGSize(width:gesture.translation.width/scale,height:gesture.translation.height/scale)
            }.onEnded { _ in
                if let value=displayed { draft?.set(value) };dragStart=nil;dragDelta = .zero
            })
        }
    }
}

struct FurnitureProjectModelDetails:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let record:FurnitureModelRecord
    let document:SceneDocument
    @State private var placing=false
    @State private var removing=false
    @Environment(\.dismiss) private var dismiss
    private var isAdded:Bool { project.room(roomID)?.addedObjects?.contains(where:{ $0.id==record.objectID }) == true }
    private var isCurrent:Bool { project.room(roomID)?.matches(model:record,in:document) == true }
    var body:some View {
        Group {
            if placing { Text("正在调整家具摆放") }
            else {
                VStack {
                    SavedFurnitureModelView(directory:project.directory,record:record,isCurrent:isCurrent,isPlaced:project.room(roomID)?.furniturePlacements?.contains(where: { $0.modelID == record.id }) == true,isAdded:isAdded)
                    if isAdded { Button("移除此新增对象",role:.destructive) { removing=true }.padding() }
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }
            }
        }.toolbar { Button("放回房间 / 调整摆放") { placing=true }.disabled(!isCurrent) }
        .sheet(isPresented:$placing) { FurniturePlacementScreen(project:project,roomID:roomID,record:record) }
        .confirmationDialog("移除此自行添加的对象？",isPresented:$removing,titleVisibility:.visible) {
            Button("移除新增对象",role:.destructive) {
                if project.removeAddedObject(objectID:record.objectID,roomID:roomID,expectedRevision:project.document.revision) { dismiss() }
            };Button("取消",role:.cancel) {}
        } message: { Text("移除该对象的摆放与模型记录，并解除相关参考关联。原扫描和其他家具保留。若只想暂时不显示，请在调整摆放中选择隐藏。") }
    }
}

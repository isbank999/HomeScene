import SwiftUI

struct BindingLayoutView: View {
    @ObservedObject var scene: SceneStore
    let controls: [DeviceControl]
    let contextID: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BindingLayoutDraft
    @State private var selected: UUID?
    @State private var snap = true
    @State private var preview = false
    @State private var discard = false
    @State private var dragPosition: CGPoint?
    @State private var height = "1.0"
    @State private var newControl: ControlID?
    init(scene: SceneStore, controls: [DeviceControl], contextID: String) {
        self.scene = scene; self.controls = controls; self.contextID = contextID
        _draft = State(initialValue: BindingLayoutDraft(document: scene.document))
    }
    private var bounds: CGRect {
        var xs = draft.original.map { Double($0.x) }, zs = draft.original.map { Double($0.z) }
        for object in scene.document.catalog?.objects ?? [] {
            // Transform local corners into the unchanged scan X/Z plane.
            for x in [-object.dimensions[0]/2, object.dimensions[0]/2] {
                for z in [-object.dimensions[2]/2, object.dimensions[2]/2] {
                    xs.append(object.transform[12] + object.transform[0]*x + object.transform[8]*z)
                    zs.append(object.transform[14] + object.transform[2]*x + object.transform[10]*z)
                }
            }
        }
        let minX = min(xs.min() ?? -2, -1), maxX = max(xs.max() ?? 2, 1)
        let minZ = min(zs.min() ?? -2, -1), maxZ = max(zs.max() ?? 2, 1)
        return CGRect(x: minX-0.5, y: minZ-0.5, width: maxX-minX+1, height: maxZ-minZ+1)
    }
    private func projection(_ size: CGSize, _ bounds: CGRect) -> (CGFloat, CGPoint) {
        let scale = min((size.width-24)/bounds.width, (size.height-24)/bounds.height)
        return (scale, CGPoint(x: (size.width-bounds.width*scale)/2-bounds.minX*scale,
                              y: (size.height-bounds.height*scale)/2-bounds.minY*scale))
    }
    private func name(_ point: BindingPoint) -> String {
        controls.first { $0.id == point.resolvedControl(contextID: contextID) }?.name ?? "未匹配设备"
    }
    private var plan: some View {
                GeometryReader { geometry in
                    let box = bounds
                    let (scale, origin) = projection(geometry.size, box)
                    let screen: (Float, Float) -> CGPoint = { x,z in CGPoint(x: CGFloat(x)*scale+origin.x, y: CGFloat(z)*scale+origin.y) }
                    Canvas { context, _ in
                        for object in scene.document.catalog?.objects.filter({ [.wall,.door,.window,.opening].contains($0.kind) }) ?? [] {
                            let t = object.transform, half = object.dimensions[0]/2
                            let a = screen(Float(t[12]-t[0]*half), Float(t[14]-t[2]*half))
                            let b = screen(Float(t[12]+t[0]*half), Float(t[14]+t[2]*half))
                            var path = Path(); path.move(to: a); path.addLine(to: b)
                            context.stroke(path, with: .color(object.kind == .wall ? .secondary : .cyan), lineWidth: object.kind == .wall ? 4 : 2)
                        }
                        for (index, point) in draft.points.enumerated() {
                            let center = point.id == selected ? (dragPosition ?? screen(point.x,point.z)) : screen(point.x,point.z)
                            let circle = Path(ellipseIn: CGRect(x:center.x-12,y:center.y-12,width:24,height:24))
                            context.fill(circle, with: .color(point.id == selected ? .orange : .blue))
                            context.draw(Text("\(index+1)").foregroundColor(.white), at: center)
                        }
                    }.background(Color.secondary.opacity(0.08))
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { value in
                        if let hit = draft.points.min(by: { hypot(screen($0.x,$0.z).x-value.location.x,screen($0.x,$0.z).y-value.location.y) < hypot(screen($1.x,$1.z).x-value.location.x,screen($1.x,$1.z).y-value.location.y) }), hypot(screen(hit.x,hit.z).x-value.location.x,screen(hit.x,hit.z).y-value.location.y) < 24 {
                            selected = hit.id; height = String(hit.y)
                        } else if let selected, let point = draft.points.first(where: { $0.id == selected }) {
                            draft.move(selected, x: Float((value.location.x-origin.x)/scale), y: point.y, z: Float((value.location.y-origin.y)/scale), snap: snap)
                        }
                    })
                    .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
                        guard let selected, let point = draft.points.first(where: { $0.id == selected }), hypot(screen(point.x,point.z).x-value.startLocation.x,screen(point.x,point.z).y-value.startLocation.y) < 24 else { return }
                        dragPosition = value.location
                    }.onEnded { value in
                        guard dragPosition != nil, let selected, let point = draft.points.first(where: { $0.id == selected }) else { dragPosition = nil; return }
                        draft.move(selected, x: Float((value.location.x-origin.x)/scale), y: point.y, z: Float((value.location.y-origin.y)/scale), snap: snap)
                        dragPosition = nil
                    })
                }.frame(minHeight: 200, idealHeight: 280, maxHeight: 320).padding(.horizontal)
    }
    private var editorForm: some View {
                Form {
                    Section("设备位置") {
                        Picker("标记", selection: $selected) {
                            Text("请选择").tag(UUID?.none)
                            ForEach(Array(draft.points.enumerated()), id: \.element.id) { index, point in
                                Text("\(index+1) · \(name(point))").tag(Optional(point.id))
                            }
                        }.onChange(of: selected) { _, id in if let point = draft.points.first(where: { $0.id == id }) { height = String(point.y) } }
                        Toggle("平面吸附 5 cm", isOn: $snap)
                        Toggle("显示三维位置预览", isOn: $preview)
                        if let point = draft.points.first(where: { $0.id == selected }) {
                            Text(String(format: "X %.2f / Y %.2f / Z %.2f m", point.x,point.y,point.z))
                            TextField("高度（米）", text: $height).textFieldStyle(.roundedBorder)
                            Button("应用高度") {
                                guard let y = Float(height), y.isFinite else { scene.error = "请输入有效高度"; return }
                                draft.move(point.id,x:point.x,y:y,z:point.z,snap:false)
                            }
                            if let device = controls.first(where: { $0.id == point.resolvedControl(contextID: contextID) }) {
                                Text("\(device.homeName) / \(device.room) / \(device.name)").font(.caption)
                            }
                        }
                    }
                    Section("新增标记") {
                        Picker("设备", selection: $newControl) {
                            Text("请选择").tag(ControlID?.none)
                            ForEach(controls.filter { device in !draft.points.contains { $0.resolvedControl(contextID: contextID) == device.id } }) { device in
                                Text("\(device.homeName) / \(device.room) / \(device.name)").tag(Optional(device.id))
                            }
                        }
                        Button("加入平面图中心") {
                            guard let newControl else { return }
                            let point = BindingPoint(control:newControl,x:Float(bounds.midX),y:1,z:Float(bounds.midY))
                            draft.replace(draft.points + [point]); selected = point.id; self.newControl = nil
                        }.disabled(newControl == nil)
                    }
                    HStack {
                        Button("撤销") { draft.undo() }.disabled(!draft.canUndo)
                        Spacer()
                        Button("重做") { draft.redo() }.disabled(!draft.canRedo)
                    }
                    if !scene.document.allowsDevicePlacement && scene.modelURL != nil {
                        Text("房间户型尚未确认：确认外形后即可保存，无须填写实测尺寸。")
                    }
                    if let error = scene.error { Text(error).foregroundStyle(.red) }
                }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text("位置编辑模式 · 不发送设备控制命令").font(.headline)
                if scene.document.points.contains(where: { $0.positionNeedsReview == true }) { Text("重扫后的旧坐标仅供调整参考，尚未对齐。请核对所有标记；保存将确认全部设备位置。").foregroundStyle(.orange) }
                Text("先选标记，再点平面图放置或拖动标记；高度单独设置。位置保存前可撤销或取消。")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                if preview {
                    SceneModelPreview(scene:scene,points:draft.points,appearance:scene.document.appearance,cutawayWalls:scene.document.captureRepresentation == .solidMesh)
                }
                plan
                editorForm
            }.navigationTitle(draft.hasChanges ? "设备位置 · 未保存" : "设备位置")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if draft.hasChanges { discard = true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("保存") { if scene.saveLayout(draft) { dismiss() } }.disabled((!draft.hasChanges && !scene.document.points.contains(where: { $0.positionNeedsReview == true })) || (scene.modelURL != nil && !scene.document.allowsDevicePlacement)) }
            }
            .onChange(of: draft.points) { _, points in
                if !points.contains(where: { $0.id == selected }) { selected = nil }
            }
            .interactiveDismissDisabled(draft.hasChanges)
            .confirmationDialog("放弃未保存的位置调整？", isPresented:$discard, titleVisibility:.visible) {
                Button("放弃调整", role:.destructive) { dismiss() }
                Button("继续编辑",role:.cancel) { }
            }
        }
    }
}

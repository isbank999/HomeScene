import SwiftUI

struct ScanReviewView: View {
    @ObservedObject var store: SceneStore
    @Environment(\.dismiss) private var dismiss
    @State private var dirtyWalls: Set<UUID> = []
    @State private var uniformHeight = ""
    @State private var heightError: String?
    private var uniformDirty: Bool {
        let text = uniformHeight.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return store.document.review?.uniformHeight != nil }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite, value > 0 else { return true }
        return value != store.document.review?.uniformHeight
    }
    var body: some View {
        NavigationStack {
            Form {
                if let geometry = store.document.geometry {
                    if geometry.surfaces.contains(where:{ $0.confidence=="手动修正" }) {
                        Section("使用结构修正版") {
                            Text("当前墙、地板与门窗为手动修正后的规则结构；家具和自动参考仍来自原扫描。修正尺寸不等于实测尺寸，原结构可从更新前全屋备份查看。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("俯视平面图 · 米制扫描坐标") {
                        FloorPlanView(geometry: geometry).frame(height: 280)
                        Text("灰色：墙  绿色：门  蓝色：窗  橙色：开口\n墙段编号对应下方尺寸表；飘窗或转角可能把一面实际墙拆成多个墙段。方向为扫描 X/Z 轴，不表示地理北向。")
                            .font(.caption).foregroundStyle(.secondary)
                        if geometry.surfaces.contains(where: \.curved) {
                            Text("包含曲面；平面图仅以直线示意。曲面宽度不能当作两端直线距离。请结合现场核对。")
                                .foregroundStyle(.orange)
                        }
                    }
                    Section(store.document.captureRepresentation == .solidMesh ? "可选核对房间结构":"确认房间户型") {
                        Toggle("已核对墙与转角、门、窗和开口，外形基本正确", isOn: Binding(
                            get: { store.document.review?.structureChecked ?? false },
                            set: { store.setStructureChecked($0) }))
                        Text(store.document.captureRepresentation == .solidMesh ? "实景模型已可直接放置和移动设备。此处仅核对 RoomPlan 的辅助结构，不改变实景网格；无需填写尺寸才能使用。" : "确认户型后即可绑定和移动设备，无须逐墙测量。扫描尺寸为估算值；实测校准可稍后补充。结构明显缺失或错位时建议重新扫描。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let date = store.document.review?.acceptedAt {
                            Text("户型已确认：\(date.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.green)
                        }
                        if !dirtyWalls.isEmpty || uniformDirty { Text("有未保存的实测输入；确认户型不会保存这些输入，请先保存或清空后继续。").foregroundStyle(.orange) }
                        Button(store.document.captureRepresentation == .solidMesh ? "保存结构核对":"确认户型，开始使用") {
                            if store.acceptScan() { dismiss() }
                        }.disabled(!dirtyWalls.isEmpty || uniformDirty || store.document.review?.canAccept(geometry) != true || store.document.review?.acceptedAt != nil)
                    }
                    Section("可选校准 · 统一层高") {
                        Text(store.document.review?.hasMeasurements == true ? "已记录实测参考；原始模型仍使用扫描尺寸。" : "尚未填写实测值，当前使用扫描估算尺寸。")
                        TextField("统一实测层高（米，例如 2.79）", text: $uniformHeight).textFieldStyle(.roundedBorder)
                        Button("保存统一层高") {
                            let text = uniformHeight.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
                            guard let value = Double(text), value.isFinite, value > 0 else { heightError = "请输入大于零的米制层高"; return }
                            store.setUniformHeight(value); heightError = nil
                        }
                        if let value = store.document.review?.uniformHeight {
                            Text(String(format: "统一实测层高 %.2f m；个别墙段实测高度优先。", value))
                            Button("清除统一层高") { store.setUniformHeight(nil); uniformHeight = "" }
                        }
                        Text("一次填写即可为所有墙段提供高度参考。不会缩放模型、改动扫描原值或设备位置。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let heightError { Text(heightError).foregroundStyle(.red) }
                    }
                    Section("可选校准 · 逐墙段实测") {
                        Text("用卷尺或测距仪测量相同墙段。正偏差表示扫描较大；负偏差表示扫描较小。墙面高度是扫描估算值，不保证等于真实层高。")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(geometry.walls.enumerated()), id: \.element.id) { index, wall in
                            WallMeasurementRow(store: store, wall: wall, number: index + 1) { id, dirty in
                                if dirty { dirtyWalls.insert(id) } else { dirtyWalls.remove(id) }
                            }
                        }
                    }
                    Section("门、窗及开口") {
                        ForEach(Array(geometry.surfaces.filter { $0.kind != .wall }.enumerated()), id: \.element.id) { index, surface in
                            VStack(alignment: .leading) {
                                Text("\(surface.kind.label) \(index + 1)")
                                Text(String(format: "宽 %.2f m · 高 %.2f m · 中心 X %.2f / Z %.2f m", surface.width, surface.height,
                                    (surface.startX + surface.endX) / 2, (surface.startZ + surface.endZ) / 2))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if geometry.surfaces.allSatisfy({ $0.kind == .wall }) { Text("扫描未识别出门窗或开口，请现场确认是否漏扫。") }
                    }

                } else {
                    Section {
                        Text("当前场景没有可读取的扫描尺寸。请在 iPhone 打开旧扫描，或重新扫描后验收。")
                    }
                }
                if let error = store.error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("户型确认与尺寸")
            .onAppear { uniformHeight = store.document.review?.uniformHeight.map { String($0) } ?? "" }
            .toolbar { Button("关闭") { dismiss() } }
        }
    }
}
extension PlanSurface.Kind {
    var label: String {
        switch self { case .wall: return "墙"; case .door: return "门"; case .window: return "窗"; case .opening: return "开口" }
    }
    var color: Color {
        switch self { case .wall: return .secondary; case .door: return .green; case .window: return .blue; case .opening: return .orange }
    }
}
private struct FloorPlanView: View {
    let geometry: ScanGeometry
    var body: some View {
        Canvas { context, size in
            let surfaces = geometry.surfaces
            guard !surfaces.isEmpty else { return }
            let xs = surfaces.flatMap { [$0.startX, $0.endX] }
            let zs = surfaces.flatMap { [$0.startZ, $0.endZ] }
            let minX = xs.min()!, maxX = xs.max()!, minZ = zs.min()!, maxZ = zs.max()!
            let scale = min((size.width - 56) / max(maxX - minX, 0.5), (size.height - 56) / max(maxZ - minZ, 0.5))
            func point(_ x: Double, _ z: Double) -> CGPoint {
                CGPoint(x: size.width / 2 + (x - (minX + maxX) / 2) * scale,
                        y: size.height / 2 + (z - (minZ + maxZ) / 2) * scale)
            }
            for surface in surfaces {
                let a = point(surface.startX, surface.startZ), b = point(surface.endX, surface.endZ)
                var line = Path(); line.move(to: a); line.addLine(to: b)
                context.stroke(line, with: .color(surface.kind.color), lineWidth: surface.kind == .wall ? 4 : 6)
                let wallNumber = geometry.walls.firstIndex(where: { $0.id == surface.id }).map { "段\($0 + 1)" }
                let openingNumber = surfaces.filter { $0.kind != .wall }.firstIndex(where: { $0.id == surface.id }).map { "\($0 + 1)" } ?? ""
                context.draw(Text(wallNumber ?? "\(surface.kind.label)\(openingNumber)").font(.caption2).foregroundColor(.primary),
                             at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 12))
            }
            context.draw(Text("X →   Z ↓").font(.caption), at: CGPoint(x: 45, y: size.height - 12))
        }.accessibilityLabel("房间俯视图，具体墙长和门窗尺寸列在下方")
    }
}
private struct WallMeasurementRow: View {
    @ObservedObject var store: SceneStore
    let wall: PlanSurface
    let number: Int
    let onDirty: (UUID, Bool) -> Void
    @State private var length = ""
    @State private var height = ""
    @State private var inputError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("墙段 \(number)").font(.headline)
            Text(String(format: wall.confidence=="手动修正" ? "修正后墙长 %.2f m · 墙高 %.2f m":store.document.origin == nil ? "扫描估算墙长 %.2f m · 墙高 %.2f m" : "手动估算墙长 %.2f m · 墙高 %.2f m", wall.width, wall.height))
            Text("扫描置信度：\(wall.confidence)").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("实测长度（米，可留空）", text: $length)
                TextField("实测层高（米，可留空）", text: $height)
            }.textFieldStyle(.roundedBorder)
            Button("保存实测尺寸") { save() }
            if let measured = store.document.review?.measurements[wall.id.uuidString] {
                if let value = measured.length { Text("长度偏差：" + ScanReview.deviation(scanned: wall.width, measured: value)) }
                
            }
            if let value = store.document.review?.measuredHeight(for: wall.id) {
                Text(String(format: "实测高度参考 %.2f m · ", value) + ScanReview.deviation(scanned: wall.height, measured: value))
            }
            if let inputError { Text(inputError).foregroundStyle(.red) }
        }
        .onChange(of: length) { _, _ in checkDirty() }
        .onChange(of: height) { _, _ in checkDirty() }
        .onAppear {
            let measured = store.document.review?.measurements[wall.id.uuidString]
            length = measured?.length.map { String($0) } ?? ""
            height = measured?.height.map { String($0) } ?? ""
        }
    }
    private func checkDirty() {
        let saved = store.document.review?.measurements[wall.id.uuidString]
        func differs(_ text: String, _ value: Double?) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return value != nil }
            guard let number = Double(trimmed.replacingOccurrences(of: ",", with: ".")) else { return true }
            return number != value
        }
        onDirty(wall.id, differs(length, saved?.length) || differs(height, saved?.height))
    }
    private func save() {
        func parse(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        let l = parse(length), h = parse(height)
        guard (length.trimmingCharacters(in: .whitespaces).isEmpty || l.map { $0.isFinite && $0 > 0 } == true),
              (height.trimmingCharacters(in: .whitespaces).isEmpty || h.map { $0.isFinite && $0 > 0 } == true) else {
            inputError = "请输入大于零的米制尺寸；留空表示尚未测量"; return
        }
        inputError = nil
        store.setMeasurement(wallID: wall.id, length: l, height: h)
        checkDirty()
    }
}

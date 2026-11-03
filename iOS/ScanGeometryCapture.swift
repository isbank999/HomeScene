#if !targetEnvironment(macCatalyst)
import RoomPlan
import simd

extension ScanGeometry {
    init(room: CapturedRoom) {
        func convert(_ surface: CapturedRoom.Surface, kind: PlanSurface.Kind) -> PlanSurface {
            let half = surface.dimensions.x / 2
            let a = surface.transform * SIMD4<Float>(-half, 0, 0, 1)
            let b = surface.transform * SIMD4<Float>(half, 0, 0, 1)
            return PlanSurface(id: surface.identifier, kind: kind,
                startX: Double(a.x), startZ: Double(a.z), endX: Double(b.x), endZ: Double(b.z),
                width: Double(surface.dimensions.x), height: Double(surface.dimensions.y),
                confidence: String(describing: surface.confidence), curved: surface.curve != nil)
        }
        surfaces = room.walls.map { convert($0, kind: .wall) }
            + room.doors.map { convert($0, kind: .door) }
            + room.windows.map { convert($0, kind: .window) }
            + room.openings.map { convert($0, kind: .opening) }
    }
}
extension SceneStore {
    func recoverScanGeometry() {
        guard modelURL != nil, document.geometry == nil, document.solidCapture == nil else { return }
        do {
            let url = directory.appendingPathComponent(document.modelFile + ".json")
            let room = try JSONDecoder().decode(CapturedRoom.self, from: Data(contentsOf: url))
            attachGeometry(ScanGeometry(room: room))
        } catch { self.error = "无法读取旧扫描尺寸：\(error.localizedDescription)。可重新扫描；现有绑定仍保留。" }
    }
}
#endif

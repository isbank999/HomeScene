import Foundation

struct PlanSurface: Codable, Identifiable {
    enum Kind: String, Codable { case wall, door, window, opening }
    let id: UUID
    let kind: Kind
    let startX: Double
    let startZ: Double
    let endX: Double
    let endZ: Double
    let width: Double
    let height: Double
    let confidence: String
    let curved: Bool
}
struct ScanGeometry: Codable {
    let surfaces: [PlanSurface]
    var isValid: Bool {
        !walls.isEmpty && Set(surfaces.map(\.id)).count == surfaces.count && surfaces.allSatisfy {
            [$0.startX, $0.startZ, $0.endX, $0.endZ, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width > 0 && $0.height > 0
        }
    }
    var walls: [PlanSurface] { surfaces.filter { $0.kind == .wall } }
}
struct WallMeasurement: Codable {
    var length: Double?
    var height: Double?
}
struct ScanReview: Codable {
    var measurements: [String: WallMeasurement] = [:]
    var structureChecked = false
    var acceptedAt: Date?
    var uniformHeight: Double?
    func canAccept(_ geometry: ScanGeometry) -> Bool { geometry.isValid && structureChecked }
    func measuredHeight(for wallID: UUID) -> Double? { measurements[wallID.uuidString]?.height ?? uniformHeight }
    var hasMeasurements: Bool { uniformHeight != nil || measurements.values.contains { $0.length != nil || $0.height != nil } }
    static func deviation(scanned: Double, measured: Double) -> String {
        let delta = scanned - measured
        return String(format: "%+.1f cm（%+.1f%%）", delta * 100, delta / measured * 100)
    }
}

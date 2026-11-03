import Foundation

struct ControlID: Codable, Hashable, Identifiable {
    let home: UUID
    let accessory: UUID
    let service: UUID
    let characteristic: UUID
    var id: String { "\(home)/\(accessory)/\(service)/\(characteristic)" }
}
struct DeviceControl: Identifiable {
    let id: ControlID
    let homeName: String
    let name: String
    let room: String
    let type: String
    let serviceType: String
    let reachable: Bool
    let readable: Bool
    let writable: Bool
    let value: NSNumber?
    var numberMetadata: ControlNumberMetadata? = nil
}

struct ControlNumberMetadata: Equatable {
    var minimum: Double?
    var maximum: Double?
    var step: Double?
    var validValues: [Double]?
}


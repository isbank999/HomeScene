import Foundation

enum SceneObjectKind: String, Codable, CaseIterable {
    case wall, floor, door, window, opening, furniture
    var title: String {
        switch self { case .wall: return "墙段"; case .floor: return "地板"; case .door: return "门"; case .window: return "窗"; case .opening: return "开口"; case .furniture: return "家具与设施" }
    }
}
struct SceneObject: Codable, Identifiable, Equatable {
    let id: UUID
    let kind: SceneObjectKind
    let category: String
    let dimensions: [Double]
    /// Original RoomPlan column-major matrix, without centering or scaling.
    let transform: [Double]
    var isValid: Bool {
        !category.isEmpty && category.count <= 128 && dimensions.count == 3 && dimensions.allSatisfy { $0.isFinite && $0 >= 0 }
            && dimensions.filter { $0 > 0 }.count >= 2 && transform.count == 16 && transform.allSatisfy(\.isFinite)
            && abs(transform[3]) < 0.0001 && abs(transform[7]) < 0.0001 && abs(transform[11]) < 0.0001 && abs(transform[15] - 1) < 0.0001
    }
    var title: String {
        guard kind == .furniture else { return kind.title }
        if category=="importedFurniture" { return "导入家具" }
        return ["storage":"储物柜", "refrigerator":"冰箱", "stove":"灶台", "bed":"床", "sink":"水槽", "washerDryer":"洗衣/烘干机", "toilet":"马桶", "bathtub":"浴缸", "oven":"烤箱", "dishwasher":"洗碗机", "table":"桌子", "sofa":"沙发", "chair":"椅子", "fireplace":"壁炉", "television":"电视", "stairs":"楼梯", "cabinet":"储物柜", "shelf":"开放书架", "stool":"凳子", "coffeeTable":"茶几", "nightstand":"床头柜", "desk":"书桌", "floorLamp":"落地灯", "pendantLamp":"吊灯"][category] ?? category
    }
}
struct SceneObjectCatalog: Codable {
    var schemaVersion = 1
    let sceneID: UUID
    let modelDigest: String
    let scanDigest: String
    let objects: [SceneObject]
    var isValid: Bool {
        schemaVersion == 1 && objects.contains(where: { $0.kind == .wall }) && Self.isDigest(modelDigest) && Self.isDigest(scanDigest)
            && Set(objects.map(\.id)).count == objects.count && objects.allSatisfy(\.isValid)
    }
    static func isDigest(_ value: String) -> Bool { value.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) } }
    static func read(_ data: Data, sceneID: UUID, assets: SceneAssetDigests) throws -> SceneObjectCatalog {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let walls = json["walls"] as? [[String: Any]], !walls.isEmpty else { throw SceneTransferError.invalidScan }
        var result: [SceneObject] = []
        for (key, kind) in [("walls", SceneObjectKind.wall), ("floors", .floor), ("doors", .door), ("windows", .window), ("openings", .opening), ("objects", .furniture)] {
            guard json[key] == nil || json[key] is [[String: Any]] else { throw SceneTransferError.invalidScan }
            for item in json[key] as? [[String: Any]] ?? [] {
                guard let id = (item["identifier"] as? String).flatMap(UUID.init(uuidString:)),
                      let dimensions = item["dimensions"] as? [Double], let transform = item["transform"] as? [Double],
                      let categories = item["category"] as? [String: Any], categories.count == 1,
                      let category = categories.keys.first else { throw SceneTransferError.invalidScan }
                let object = SceneObject(id: id, kind: kind, category: category, dimensions: dimensions, transform: transform)
                guard object.isValid else { throw SceneTransferError.invalidScan }
                result.append(object)
            }
        }
        let catalog = SceneObjectCatalog(sceneID: sceneID, modelDigest: assets.model, scanDigest: assets.scan, objects: result)
        guard catalog.isValid else { throw SceneTransferError.invalidScan }
        return catalog
    }
}
enum SceneMaterialPreset: String, Codable { case original, oak, walnut, tile, stone, fabric, metal }
struct SceneObjectAppearance: Codable, Identifiable, Equatable {
    let objectID: UUID
    var tintHex: String?
    var material: SceneMaterialPreset?
    var roughness: Double?
    var metallic: Double?
    var texture: SceneSurfaceTexture? = nil
    var id: UUID { objectID }
    var isValid: Bool {
        let colorValid = tintHex.map { value in value.count == 7 && value.first == "#" && value.dropFirst().allSatisfy { "0123456789abcdefABCDEF".contains($0) } } ?? true
        return colorValid && [roughness, metallic].allSatisfy { $0.map { $0.isFinite && (0...1).contains($0) } ?? true }
            && (texture?.isValid ?? true)
    }
}
struct SceneAppearanceLayer: Codable {
    var schemaVersion = 1
    let sceneID: UUID
    let scanDigest: String
    var overrides: [SceneObjectAppearance] = []
    var isValid: Bool {
        schemaVersion == 1 && SceneObjectCatalog.isDigest(scanDigest)
            && Set(overrides.map(\.objectID)).count == overrides.count && overrides.allSatisfy(\.isValid)
    }
}
extension SceneDocument {
    var orphanedAppearance: [SceneObjectAppearance] {
        let ids = Set(catalog?.objects.map(\.id) ?? [])
        return appearance?.overrides.filter { !ids.contains($0.objectID) } ?? []
    }
    func appearanceForObject(_ id: UUID) -> SceneObjectAppearance? {
        guard catalog?.objects.contains(where: { $0.id == id }) == true else { return nil }
        return appearance?.overrides.first { $0.objectID == id }
    }
}
extension SceneStore {
    /// Both iOS and Catalyst use the original scan JSON; no RoomPlan dependency here.
    func recoverObjectCatalog() {
        guard modelURL != nil, document.catalog == nil, document.solidCapture == nil else { return }
        do {
            let scanURL = directory.appendingPathComponent(document.modelFile + ".json")
            let assets = try SceneAssetDigests(modelURL: modelURL!, scanURL: scanURL)
            let catalog = try SceneObjectCatalog.read(Data(contentsOf: scanURL), sceneID: document.id, assets: assets)
            var next = document
            next.assets = assets
            next.catalog = catalog
            if next.appearance == nil { next.appearance = SceneAppearanceLayer(sceneID: next.id, scanDigest: assets.scan) }
            _ = commit(next)
        } catch { self.error = "无法补读扫描对象：\(error.localizedDescription)；原场景与绑定已保留" }
    }
    @discardableResult func saveAppearance(_ override: SceneObjectAppearance) -> Bool {
        guard let catalog = document.catalog, catalog.objects.contains(where: { $0.id == override.objectID }), override.isValid else {
            error = "外观对象或参数无效"; return false
        }
        var next = document
        var layer = next.appearance ?? SceneAppearanceLayer(sceneID: next.id, scanDigest: catalog.scanDigest)
        layer.overrides.removeAll { $0.objectID == override.objectID }
        layer.overrides.append(override)
        next.appearance = layer
        return commit(next)
    }
    @discardableResult func resetAppearance(_ objectID: UUID) -> Bool {
        var next = document
        next.appearance?.overrides.removeAll { $0.objectID == objectID }
        return commit(next)
    }
}

import Foundation
struct SceneRenderNode {
    let key: String
    let name: String
    let transform: [Double]
}
enum SceneMaterialMatching {
    private static func samePose(_ a: [Double], _ b: [Double]) -> Bool {
        guard a.count == 16, b.count == 16, a.allSatisfy(\.isFinite), b.allSatisfy(\.isFinite),
              (12...14).allSatisfy({ abs(a[$0]-b[$0]) < 0.002 }) else { return false }
        // USDZ parametric meshes encode dimensions in scale, unlike scan JSON.
        // Compare unit axes and original translation; never use array/traversal order.
        for column in 0..<3 {
            let indices = (column*4)..<(column*4+3)
            let lengthA = sqrt(indices.reduce(0) { $0+a[$1]*a[$1] })
            let lengthB = sqrt(indices.reduce(0) { $0+b[$1]*b[$1] })
            guard lengthA > 1e-8, lengthB > 1e-8,
                  indices.allSatisfy({ abs(a[$0]/lengthA-b[$0]/lengthB) < 0.002 }) else { return false }
        }
        return true
    }
    static func doorwayKeys(catalog:SceneObjectCatalog,nodes:[SceneRenderNode])->Set<String> {
        let matches=match(objects:catalog.objects,nodes:nodes)
        return Set(catalog.objects.filter { $0.kind == .door || $0.kind == .opening }.compactMap { matches[$0.id] })
    }
    static func match(objects: [SceneObject], nodes: [SceneRenderNode]) -> [UUID: String] {
        var proposals: [UUID: String] = [:]
        for object in objects where object.isValid {
            let prefix = object.category.lowercased()
            let candidates = nodes.filter { node in
                let name = node.name.lowercased()
                let suffix = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : ""
                return !suffix.isEmpty && suffix.allSatisfy(\.isNumber) && node.transform.count == 16
                    && samePose(node.transform, object.transform)
            }
            if candidates.count == 1 { proposals[object.id] = candidates[0].key }
        }
        return proposals.filter { item in proposals.values.filter { $0 == item.value }.count == 1 }
    }
}
extension SceneMaterialPreset {
    static let all: [SceneMaterialPreset] = [.original,.oak,.walnut,.tile,.stone,.fabric,.metal]
    var title: String {
        switch self { case .original:return "基础颜色"; case .oak:return "浅木色"; case .walnut:return "深木色"; case .tile:return "瓷砖质感"; case .stone:return "石材质感"; case .fabric:return "织物质感"; case .metal:return "金属质感" }
    }
    var tint: String {
        switch self { case .oak:return "#C6A477"; case .walnut:return "#654735"; case .tile:return "#E5E1D8"; case .stone:return "#999B98"; case .fabric:return "#A8A093"; case .metal:return "#A6ADB5"; case .original:return "#FFFFFF" }
    }
    var roughness: Double { switch self { case .metal:return 0.25; case .tile:return 0.2; case .fabric:return 0.95; default:return 0.65 } }
}

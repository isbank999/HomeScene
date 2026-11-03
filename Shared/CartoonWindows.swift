import Foundation
import RealityKit
import simd

/// Viewer-only details for surfaces RoomPlan explicitly identified as windows.
/// An opening is never promoted to a window, and a deep sill requires both
/// return walls and the matching inner opening from the same scan.
enum CartoonWindowGeometry {
    struct Proposal: Equatable {
        let windowID: UUID
        let transform: [Double]
        let width: Double
        let height: Double
        /// +1 or -1 in the original window's local Z axis; nil means unresolved.
        let inwardSign: Double?
        let sillDepth: Double
        let sillMinX: Double
        let sillMaxX: Double
        let confirmedBayDepth: Double?
        let supportingWallIDs: [UUID]
        let supportingOpeningID: UUID?
        var isConfirmedBay: Bool { confirmedBayDepth != nil }
        var parts: [Part] {
            let rail = min(0.047, max(0.027, min(width, height) * 0.027))
            let thickness = 0.052
            var values: [Part] = [
                .init(role: .frame, center: [-width/2+rail/2, 0, 0], size: [rail, height, thickness], cornerRadius: rail*0.20),
                .init(role: .frame, center: [width/2-rail/2, 0, 0], size: [rail, height, thickness], cornerRadius: rail*0.20),
                .init(role: .frame, center: [0, height/2-rail/2, 0], size: [width-rail, rail, thickness], cornerRadius: rail*0.20),
                .init(role: .frame, center: [0, -height/2+rail/2, 0], size: [width-rail, rail, thickness], cornerRadius: rail*0.20),
                .init(role: .glass, center: [0, 0, 0], size: [width-rail*2, height-rail*2, 0.008], cornerRadius: 0)
            ]
            if let inwardSign, sillDepth > 0 {
                values.append(.init(role: .sill, center: [(sillMinX+sillMaxX)/2, -height/2-0.022, inwardSign*sillDepth/2], size: [sillMaxX-sillMinX, 0.052, sillDepth], cornerRadius: min(0.012, sillDepth*0.12)))
            }
            return values
        }
    }
    enum Role: String { case frame, glass, sill }
    struct Part: Equatable {
        let role: Role
        let center: SIMD3<Double>
        let size: SIMD3<Double>
        let cornerRadius: Double
    }
    private struct Return {
        let id: UUID
        let x: Double
        let depth: Double
    }

    static func proposals(catalog: SceneObjectCatalog?) -> [Proposal] {
        guard let catalog, catalog.isValid, catalog.objects.count <= 512 else { return [] }
        let floors = catalog.objects.filter { $0.kind == .floor && $0.isValid && abs($0.transform[9]) > 0.98 }
        return catalog.objects.filter { $0.kind == .window }.prefix(64).compactMap { window in
            guard window.isValid, rigidUpright(window.transform),
                  (0.25...8).contains(window.dimensions[0]), (0.30...5).contains(window.dimensions[1]), window.dimensions[2] <= 0.25 else { return nil }
            let width = window.dimensions[0], height = window.dimensions[1]
            func local(_ point: SIMD3<Double>) -> SIMD3<Double> { toLocal(point, transform: window.transform) }
            // The floor centers must agree on the room-facing side. An ambiguous
            // or missing floor still gets a window frame, but no projecting sill.
            let centers = floors.map { local([$0.transform[12], $0.transform[13], $0.transform[14]]) }
                .filter { abs($0.z) >= 0.30 && abs($0.z) <= 25 }
            let signs = Set(centers.map { $0.z > 0 ? 1.0 : -1.0 })
            let aboveFloor = floors.contains { window.transform[13]-height/2-$0.transform[13] >= 0.15 }
            let inward: Double? = signs.count == 1 && aboveFloor ? signs.first : nil
            var depth = inward == nil ? 0 : 0.10
            var minX = -width/2-0.035, maxX = width/2+0.035
            var confirmed: Double?, wallIDs: [UUID] = [], openingID: UUID?
            if let inward {
                var left: [Return] = [], right: [Return] = []
                for wall in catalog.objects where wall.kind == .wall && rigidUpright(wall.transform) {
                    let t = wall.transform, half = wall.dimensions[0]/2
                    let a = local([t[12]-t[0]*half, t[13], t[14]-t[2]*half])
                    let b = local([t[12]+t[0]*half, t[13], t[14]+t[2]*half])
                    guard abs(a.x-b.x) < 0.035 else { continue }
                    let near = abs(a.z) < abs(b.z) ? a : b, far = abs(a.z) < abs(b.z) ? b : a
                    let measured = far.z*inward
                    guard abs(near.z) <= 0.075, (0.18...1.2).contains(measured), abs(near.x-far.x) <= 0.035 else { continue }
                    let x = (a.x+b.x)/2, value = Return(id:wall.id, x:x, depth:measured)
                    if x < 0, abs(x+width/2) <= 0.30 { left.append(value) }
                    if x > 0, abs(x-width/2) <= 0.30 { right.append(value) }
                }
                // Competing return segments are not guessed from traversal order.
                if left.count == 1, right.count == 1, let l = left.first, let r = right.first,
                   abs(l.depth-r.depth) <= 0.075, r.x-l.x >= width, r.x-l.x <= width+0.60 {
                    let measured = (l.depth+r.depth)/2
                    let inner = catalog.objects.filter { opening in
                        guard opening.kind == .opening, rigidUpright(opening.transform) else { return false }
                        let t = opening.transform, center = local([t[12], t[13], t[14]])
                        let parallel = abs(t[0]*window.transform[0]+t[2]*window.transform[2])
                        return parallel > 0.98 && abs(center.z*inward-measured) <= 0.065
                            && abs(center.x-(l.x+r.x)/2) <= 0.12
                            && abs(opening.dimensions[0]-(r.x-l.x)) <= 0.16
                    }
                    if inner.count == 1 {
                        depth = min(l.depth, r.depth); minX = l.x; maxX = r.x
                        confirmed = depth; wallIDs = [l.id, r.id]; openingID = inner[0].id
                    }
                }
            }
            return Proposal(windowID:window.id, transform:window.transform, width:width, height:height, inwardSign:inward,
                            sillDepth:depth, sillMinX:minX, sillMaxX:maxX, confirmedBayDepth:confirmed,
                            supportingWallIDs:wallIDs, supportingOpeningID:openingID)
        }
    }
    private static func rigidUpright(_ t: [Double]) -> Bool {
        guard t.count == 16, t.allSatisfy(\.isFinite), abs(t[12]) < 1000, abs(t[13]) < 1000, abs(t[14]) < 1000 else { return false }
        let x = SIMD3(t[0],t[1],t[2]), y = SIMD3(t[4],t[5],t[6]), z = SIMD3(t[8],t[9],t[10])
        return abs(simd_length(x)-1) < 0.002 && abs(simd_length(y)-1) < 0.002 && abs(simd_length(z)-1) < 0.002
            && abs(simd_dot(x,y)) < 0.002 && abs(simd_dot(y,z)) < 0.002 && abs(simd_dot(x,z)) < 0.002
            && y.y > 0.995 && simd_dot(simd_cross(x,y),z) > 0.995
    }
    private static func toLocal(_ p: SIMD3<Double>, transform t: [Double]) -> SIMD3<Double> {
        let d = p-SIMD3(t[12],t[13],t[14])
        return [simd_dot(d,[t[0],t[1],t[2]]), simd_dot(d,[t[4],t[5],t[6]]), simd_dot(d,[t[8],t[9],t[10]])]
    }
}

/// No source mesh or ModelComponent is mutated here. The doorway display layer
/// owns hiding the original window proxy and cutting the corresponding wall.
@MainActor final class CartoonWindowsRenderer {
    private var proposals: [CartoonWindowGeometry.Proposal] = []
    private var groups: [UUID: Entity] = [:]
    private var container: Entity?
    private var catalog: SceneObjectCatalog?
    private var lastStyle: SceneRenderStyle?
    private var lastLighting: ScenePresentationLighting?
    private(set) var windowCount = 0
    private(set) var bayCount = 0
    func clear() {
        container?.removeFromParent(); container = nil; groups = [:]; proposals = []; catalog = nil
        lastStyle = nil; lastLighting = nil; windowCount = 0; bayCount = 0
    }
    func capture(_ room: Entity, catalog: SceneObjectCatalog?) {
        clear(); self.catalog = catalog
        guard let catalog else { return }
        var nodes: [SceneRenderNode] = [], visited = 0
        func visit(_ node: Entity, depth: Int) {
            guard depth <= 64, visited < 4096, !SceneToonOutlines.isOutline(node) else { return }
            visited += 1
            if node.components[ModelComponent.self] != nil {
                let m = node.transformMatrix(relativeTo:room)
                nodes.append(.init(key:String(visited), name:node.name, transform:(0..<4).flatMap { c in (0..<4).map { Double(m[c][$0]) } }))
            }
            for child in node.children { visit(child, depth:depth+1) }
        }
        visit(room, depth:0)
        guard visited < 4096 else { return }
        let matches = SceneMaterialMatching.match(objects:catalog.objects, nodes:nodes)
        proposals = CartoonWindowGeometry.proposals(catalog:catalog).filter { matches[$0.windowID] != nil }
    }
    func apply(style: SceneRenderStyle, to room: Entity, lighting: ScenePresentationLighting = .day) {
        guard style.usesToonShader, !proposals.isEmpty else {
            container?.removeFromParent(); container = nil; groups = [:]; windowCount = 0; bayCount = 0
            lastStyle = nil; lastLighting = nil; return
        }
        guard container == nil || lastStyle != style || lastLighting != lighting else { return }
        container?.removeFromParent(); groups = [:]
        let root = Entity(); root.name = "HomeScene-CartoonWindows"
        for proposal in proposals {
            let group = Entity(); group.name = "HomeScene-CartoonWindow-\(proposal.windowID.uuidString)"
            let t = proposal.transform
            let columns = (0..<4).map { c in SIMD4<Float>((0..<4).map { Float(t[c*4+$0]) }) }
            group.transform = Transform(matrix:simd_float4x4(columns:(columns[0],columns[1],columns[2],columns[3])))
            for (index, part) in proposal.parts.enumerated() {
                let size = SIMD3<Float>(Float(part.size.x),Float(part.size.y),Float(part.size.z))
                let mesh = MeshResource.generateBox(size:size, cornerRadius:Float(part.cornerRadius))
                let node = ModelEntity(mesh:mesh, materials:material(part.role, style:style, lighting:lighting))
                node.name = "HomeScene-Window-\(part.role.rawValue)-\(index)"
                node.position = SIMD3<Float>(Float(part.center.x),Float(part.center.y),Float(part.center.z))
                group.addChild(node)
            }
            root.addChild(group); groups[proposal.windowID] = group
        }
        room.addChild(root); container = root; windowCount = groups.count; bayCount = proposals.filter(\.isConfirmedBay).count
        lastStyle = style; lastLighting = lighting
    }
    func updateVisibility(camera: [Double], cutaway: Bool) {
        let hidden = cutaway ? SceneCutawayGeometry.hiddenObjects(catalog:catalog, camera:camera) : []
        for (id, group) in groups { group.isEnabled = !hidden.contains(id) }
    }
    private func material(_ role: CartoonWindowGeometry.Role, style: SceneRenderStyle, lighting: ScenePresentationLighting) -> [any Material] {
        var value = PhysicallyBasedMaterial()
        switch role {
        case .frame:
            value.baseColor = .init(tint:SceneRenderColor(red:0.14,green:0.15,blue:0.16,alpha:1))
            value.roughness = .init(floatLiteral:0.8)
        case .glass:
            value.baseColor = .init(tint:SceneRenderColor(red:0.70,green:0.84,blue:0.87,alpha:1))
            value.blending = .transparent(opacity:.init(floatLiteral:0.24))
            value.roughness = .init(floatLiteral:0.18)
            // Transparent glass keeps its semantics; the toon converter skips it.
        case .sill:
            value.baseColor = .init(tint:SceneRenderColor(red:0.93,green:0.90,blue:0.84,alpha:1))
            value.roughness = .init(floatLiteral:0.92)
        }
        return SceneStyleMaterials.apply(style, to:[value], lighting:lighting)
    }
}

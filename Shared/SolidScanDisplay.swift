import Foundation
import RealityKit
import simd

/// A reversible display cutaway for classified ARKit mesh nodes. Callers must
/// check SceneDocument.captureRepresentation before enabling this renderer.
/// It never edits a mesh, colour or the room's coordinate system. Physical
/// surfaces are rendered two-sided; ARKit winding must not hide an interior.
@MainActor final class SolidScanDisplayRenderer {
    private enum Kind: String {
        case wall = "Wall", floor = "Floor", ceiling = "Ceiling", other = "Other"
        init?(name: String) {
            for value in [Kind.wall,.floor,.ceiling,.other] {
                let prefix = "HomeScene_Solid_"+value.rawValue+"_"
                guard name.hasPrefix(prefix),
                      UUID(uuidString:String(name.dropFirst(prefix.count)).replacingOccurrences(of:"_",with:"-")) != nil else { continue }
                self = value; return
            }
            return nil
        }
    }
    private struct Plane {
        let center: SIMD2<Double>
        let normal: SIMD2<Double>
        var outerNormal: SIMD2<Double>?
    }
    private struct Node {
        let entity: Entity
        let enabled: Bool
        let kind: Kind
        let materials: [any Material]
        var plane: Plane?
    }
    private var nodes: [Node] = []
    private var hidden: Set<Int> = []
    private var roomCenter: SIMD2<Double>?
    private(set) var hiddenCount = 0

    func capture(_ root: Entity) {
        clear()
        var floorPoints: [SIMD3<Double>] = [], wallPoints: [SIMD3<Double>] = []
        var inspected = 0
        func visit(_ entity: Entity) {
            if let kind = Kind(name:entity.name), var model=entity.components[ModelComponent.self], nodes.count < 1536 {
                let points: [SIMD3<Double>]
                if kind == .wall || kind == .floor {
                    points = Self.positions(entity,relativeTo:root,inspected:&inspected) ?? []
                } else { points = [] }
                var node = Node(entity:entity,enabled:entity.isEnabled,kind:kind,materials:model.materials,plane:nil)
                model.materials=model.materials.map { material in
                    if var value=material as? PhysicallyBasedMaterial { value.faceCulling = .none;return value }
                    if var value=material as? CustomMaterial { value.faceCulling = .none;return value }
                    if #available(iOS 18,macOS 15,macCatalyst 18,*) {
                        if var value=material as? SimpleMaterial { value.faceCulling = .none;return value }
                        if var value=material as? UnlitMaterial { value.faceCulling = .none;return value }
                    }
                    return material
                }
                entity.components.set(model)
                if kind == .floor { floorPoints += points }
                if entity.isEnabled {
                    if kind == .wall { wallPoints += points; node.plane = Self.plane(points) }
                }
                nodes.append(node)
            }
            for child in entity.children { visit(child) }
        }
        visit(root)
        // Floors provide the room footprint. Without one, require several
        // independently planar wall chunks before attempting a near-wall cut.
        let footprint = floorPoints.isEmpty ? (nodes.filter { $0.plane != nil }.count >= 3 ? wallPoints : []) : floorPoints
        guard let center = Self.center(footprint) else { return }
        roomCenter = center
        let step = max(1,(footprint.count+8191)/8192)
        let samples = stride(from:0,to:footprint.count,by:step).map { SIMD2(footprint[$0].x,footprint[$0].z) }
        for index in nodes.indices {
            guard var plane = nodes[index].plane else { continue }
            var normal = plane.normal
            var offset = simd_dot(normal,plane.center-center)
            if offset < 0 { normal = -normal; offset = -offset }
            let edge = samples.reduce(0.0) { max($0,simd_dot(normal,$1-center)) }
            // A room's middle partitions, ambiguous strips, and incomplete
            // footprints stay visible. We hide only a confirmed outer strip.
            guard offset > 0.25,edge > 0.3,offset >= edge*0.80,
                  offset <= edge+0.25 else { continue }
            plane.outerNormal = normal; nodes[index].plane = plane
        }
    }

    /// Cutaway is independent of the material style, including original/compare.
    func apply(style _: SceneRenderStyle, camera: [Double], cutaway: Bool) {
        guard cutaway else { restore(); return }
        var desired = Set(nodes.indices.filter { nodes[$0].enabled && nodes[$0].kind == .ceiling })
        if camera.count == 3,camera.allSatisfy(\.isFinite),let center = roomCenter {
            let eye = SIMD2(camera[0],camera[2]),direction = eye-center,length = simd_length(direction)
            if length > 0.001 {
                for index in nodes.indices where nodes[index].enabled {
                    guard let plane = nodes[index].plane,let normal = plane.outerNormal else { continue }
                    let facing = simd_dot(normal,direction)/length
                    let outside = simd_dot(normal,eye-plane.center)
                    let wasHidden = hidden.contains(index)
                    if facing > (wasHidden ? 0.10 : 0.25),outside > (wasHidden ? 0.05 : 0.15) { desired.insert(index) }
                }
            }
        }
        for index in hidden.subtracting(desired) { nodes[index].entity.isEnabled = nodes[index].enabled }
        for index in desired.subtracting(hidden) { nodes[index].entity.isEnabled = false }
        hidden = desired; hiddenCount = desired.count
    }

    func restore() {
        for index in hidden { nodes[index].entity.isEnabled = nodes[index].enabled }
        hidden = []; hiddenCount = 0
    }
    func clear() {
        restore()
        for node in nodes {
            if var model=node.entity.components[ModelComponent.self] { model.materials=node.materials;node.entity.components.set(model) }
        }
        nodes = []; roomCenter = nil
    }

    /// Reading positions, including mesh instance transforms, lets this work for
    /// rooms rotated relative to ARSession axes. A chunk spanning a corner will
    /// fail the planar-width test and remain intact rather than lose both walls.
    private static func positions(_ entity: Entity,relativeTo root: Entity,inspected: inout Int) -> [SIMD3<Double>]? {
        guard let model = entity.components[ModelComponent.self] else { return nil }
        let contents = model.mesh.contents,models = Array(contents.models),instances = Array(contents.instances)
        guard !models.isEmpty,models.count <= 16,instances.count <= 16 else { return nil }
        let copies = instances.isEmpty ? models.map { ($0.id,matrix_identity_float4x4) } : instances.map { ($0.model,$0.transform) }
        let transform = entity.transformMatrix(relativeTo:root)
        var points: [SIMD3<Double>] = []
        for (id,instance) in copies {
            guard let mesh = models.first(where: { $0.id == id }),mesh.parts.count <= 64 else { return nil }
            let matrix = transform*instance
            for part in mesh.parts {
                guard part.positions.rate == .vertex,inspected <= 600_000-part.positions.count else { return nil }
                inspected += part.positions.count
                for position in part.positions {
                    let p = matrix*SIMD4<Float>(position,1)
                    guard p.x.isFinite,p.y.isFinite,p.z.isFinite,
                          abs(p.x) < 10_000,abs(p.y) < 10_000,abs(p.z) < 10_000 else { return nil }
                    points.append(SIMD3(Double(p.x),Double(p.y),Double(p.z)))
                }
            }
        }
        return points
    }
    private static func center(_ points: [SIMD3<Double>]) -> SIMD2<Double>? {
        guard let first = points.first else { return nil }
        var low = SIMD2(first.x,first.z),high = low
        for point in points { low = simd_min(low,SIMD2(point.x,point.z)); high = simd_max(high,SIMD2(point.x,point.z)) }
        guard high.x-low.x > 0.4,high.y-low.y > 0.4 else { return nil }
        return (low+high)/2
    }
    private static func plane(_ points: [SIMD3<Double>]) -> Plane? {
        guard points.count >= 3,let first = points.first else { return nil }
        let center = points.reduce(SIMD2<Double>.zero) { $0+SIMD2($1.x,$1.z) }/Double(points.count)
        var xx = 0.0,xz = 0.0,zz = 0.0,minY = first.y,maxY = first.y
        for p in points {
            let d = SIMD2(p.x,p.z)-center
            xx += d.x*d.x; xz += d.x*d.y; zz += d.y*d.y; minY = min(minY,p.y); maxY = max(maxY,p.y)
        }
        guard maxY-minY >= 0.35 else { return nil }
        let angle = 0.5*atan2(2*xz,xx-zz),along = SIMD2(cos(angle),sin(angle)),normal = SIMD2(-sin(angle),cos(angle))
        var minAlong = Double.infinity,maxAlong = -Double.infinity,minAcross = Double.infinity,maxAcross = -Double.infinity
        for p in points {
            let d = SIMD2(p.x,p.z)-center,a = simd_dot(d,along),n = simd_dot(d,normal)
            minAlong = min(minAlong,a); maxAlong = max(maxAlong,a); minAcross = min(minAcross,n); maxAcross = max(maxAcross,n)
        }
        let length = maxAlong-minAlong,thickness = maxAcross-minAcross
        guard length >= 0.2,thickness <= min(0.20,max(0.06,length*0.10)) else { return nil }
        return Plane(center:center+normal*((minAcross+maxAcross)/2),normal:normal,outerNormal:nil)
    }
}

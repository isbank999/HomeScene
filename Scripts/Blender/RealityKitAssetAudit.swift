import Foundation
import RealityKit

/// Read-only actual Apple loader audit, independent of the HomeScene stores.
@main struct RealityKitAssetAudit {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 3 else { fatalError("asset output.json") }
        let asset=URL(fileURLWithPath:CommandLine.arguments[1])
        let start=Date(),root=try await Entity(contentsOf:asset)
        var models:[[String:Any]]=[],triangles=0,materials=0
        func vector(_ x:SIMD3<Float>)->[Float] { [x.x,x.y,x.z] }
        func visit(_ e:Entity) {
            if let model=e.components[ModelComponent.self] {
                let b=e.visualBounds(relativeTo:root)
                var vertices=0,indices=0
                for mesh in model.mesh.contents.models { for p in mesh.parts {
                    vertices += p.positions.count
                    indices += p.triangleIndices?.count ?? 0
                } }
                triangles += indices/3;materials += model.materials.count
                models.append(["name":e.name,"vertices":vertices,"triangles":indices/3,"materials":model.materials.count,"minimum":vector(b.min),"maximum":vector(b.max)])
            }
            for child in e.children { visit(child) }
        }
        visit(root)
        let b=root.visualBounds(relativeTo:nil)
        guard !models.isEmpty,materials>0,triangles>0,b.extents.y>0.8,b.extents.y<1.4 else { fatalError("Missing mesh/materials or wrong up axis/units") }
        let build=try JSONSerialization.jsonObject(with:Data(contentsOf:asset.deletingLastPathComponent().appendingPathComponent("build-result.json"))) as! [String:Any]
        guard models.count==build["geometryObjects"] as? Int,triangles==build["triangles"] as? Int else { fatalError("Apple output dropped or changed source geometry") }
        let result:[String:Any]=["loader":"RealityKit Entity(contentsOf:)","loaded":true,"models":models,"materialSlots":materials,"triangles":triangles,"matchesAllBlenderMeshesAndTriangles":true,"extents":vector(b.extents),"seconds":Date().timeIntervalSince(start),"originalSceneModified":false,"homeKitWrites":0,"renderVisualTested":false]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
        print("RealityKit loaded \(models.count) mesh nodes, \(triangles) triangles in \(Date().timeIntervalSince(start))s")
    }
}

import Foundation
import RealityKit

/// Read-only loader audit for an explicitly unapproved visual study.
@main struct RealityKitVisualStudyAudit {
    @MainActor static func main() async throws {
        let directory=URL(fileURLWithPath:CommandLine.arguments[1]),start=Date()
        let report=try JSONSerialization.jsonObject(with:Data(contentsOf:directory.appendingPathComponent("export.json"))) as! [String:Any]
        guard report["scope"] as? String == "visual-study-only", report["adoptable"] as? Bool == false else {
            throw NSError(domain:"VisualStudy",code:1,userInfo:[NSLocalizedDescriptionKey:"Study scope missing"])
        }
        let root=try await Entity(contentsOf:directory.appendingPathComponent("visual-study.usdz"))
        var nodes=0,triangles=0,materials=0,finite=true
        func visit(_ entity:Entity) {
            if let model=entity.components[ModelComponent.self] {
                nodes+=1;materials+=model.materials.count
                for mesh in model.mesh.contents.models { for part in mesh.parts {
                    triangles+=(part.triangleIndices?.count ?? 0)/3
                    finite = finite && part.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
                } }
            }
            for child in entity.children { visit(child) }
        }
        visit(root)
        let bounds=root.visualBounds(relativeTo:nil),e=bounds.extents
        guard finite,nodes==report["geometryObjects"] as? Int,triangles==report["triangles"] as? Int,
              materials>0,e.y>2,e.y<4 else {
            throw NSError(domain:"VisualStudy",code:2,userInfo:[NSLocalizedDescriptionKey:"Apple meshes, units or geometry differ from Blender"])
        }
        let result:[String:Any] = ["loaded":true,"loader":"RealityKit Entity(contentsOf:)","meshes":nodes,
            "triangles":triangles,"materialSlots":materials,"extentsYUp":[e.x,e.y,e.z],"finiteVertices":finite,
            "adopted":false,"homeKitWrites":0,"visualAcceptance":false,"seconds":Date().timeIntervalSince(start)]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("apple-audit.json"))
        print("Actual Apple loader: \(nodes) meshes, \(triangles) triangles. Visual acceptance remains pending.")
    }
}

import Foundation
import RealityKit

/// Independent composite-scene loader; no per-furniture mesh lookup or HomeKit.
@main struct RealityKitMiniatureSceneAudit {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 4 else { fatalError("asset manifest output") }
        let asset=URL(fileURLWithPath:CommandLine.arguments[1])
        let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))) as! [String:Any]
        let started=Date(),scene=try await Entity(contentsOf:asset)
        var models=0,triangles=0,materials=0
        func visit(_ e:Entity) {
            if let model=e.components[ModelComponent.self] {
                models+=1;materials+=model.materials.count
                for mesh in model.mesh.contents.models { for part in mesh.parts { triangles+=(part.triangleIndices?.count ?? 0)/3 } }
            }
            for child in e.children { visit(child) }
        }
        visit(scene)
        guard models==manifest["geometryObjects"] as? Int,triangles==manifest["triangles"] as? Int,materials>0,
              let name=manifest["rootName"] as? String,scene.findEntity(named:name) != nil,
              let anchor=manifest["anchorYUp"] as? [Double],anchor.count==3 else { fatalError("Composite geometry/source root mismatch") }
        let bounds=scene.visualBounds(relativeTo:nil)
        guard (0..<3).allSatisfy({ bounds.extents[$0].isFinite && bounds.extents[$0]>0.001 }),bounds.extents.y<200 else { fatalError("Invalid scene bounds") }
        let floorError=abs(Double(bounds.min.y)-anchor[1])
        guard floorError<0.005 else { fatalError("Composite scene did not retain its floor anchor") }
        let result:[String:Any]=["loaded":true,"loader":"RealityKit Entity(contentsOf:)","geometryObjects":models,"triangles":triangles,"materialSlots":materials,
            "generationUnit":manifest["generationUnit"]!,"roomIDs":manifest["roomIDs"]!,"sourceRootFound":true,
            "sourceFloorErrorMetres":floorError,"extents":[bounds.extents.x,bounds.extents.y,bounds.extents.z],
            "separateFurnitureIdentityRequired":false,"adopted":false,"visualAcceptance":false,"homeKitWrites":0,"seconds":Date().timeIntervalSince(started)]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[3]))
        print("Loaded composite scene: \(models) meshes, \(triangles) triangles; floor error \(floorError)m")
    }
}

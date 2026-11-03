import Foundation
import RealityKit

/// Check actual USDZ source-frame placement; no app stores or HomeKit access.
@main struct RealityKitRecipeAudit {
    @MainActor static func main() async throws {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1]),output=URL(fileURLWithPath:CommandLine.arguments[2])
        let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("manifest.json"))) as! [String:Any]
        let started=Date(),root=try await Entity(contentsOf:folder.appendingPathComponent("model.usdz"))
        var count=0,triangles=0,materials=0
        func visit(_ e:Entity) {
            if let model=e.components[ModelComponent.self] {
                count += 1;materials += model.materials.count
                for mesh in model.mesh.contents.models { for p in mesh.parts { triangles += (p.triangleIndices?.count ?? 0)/3 } }
            }
            for c in e.children { visit(c) }
        };visit(root)
        precondition(count==manifest["geometryObjects"] as! Int && triangles==manifest["triangles"] as! Int && materials>=count,"USDZ lost geometry/materials")
        var objects:[[String:Any]]=[]
        func vector(_ v:SIMD3<Float>)->[Float] { [v.x,v.y,v.z] }
        let inverseBasis=simd_float4x4(columns:(SIMD4<Float>(1,0,0,0),SIMD4<Float>(0,0,-1,0),SIMD4<Float>(0,1,0,0),SIMD4<Float>(0,0,0,1)))
        for object in manifest["objects"] as! [[String:Any]] {
            guard let node=root.findEntity(named:object["rootName"] as! String) else { fatalError("Source root missing") }
            let a=(object["sourceTransformYUp"] as! [Double]).map(Float.init),dimensions=(object["sourceDimensions"] as! [Double]).map(Float.init)
            let source=simd_float4x4(columns:(SIMD4(a[0],a[1],a[2],a[3]),SIMD4(a[4],a[5],a[6],a[7]),SIMD4(a[8],a[9],a[10],a[11]),SIMD4(a[12],a[13],a[14],a[15])))
            let expected=source*inverseBasis,actual=node.transformMatrix(relativeTo:nil)
            let delta=(0..<4).flatMap { c in (0..<4).map { abs(expected[c][$0]-actual[c][$0]) } }.max()!
            // Entity.visualBounds unions transformed child boxes and can be
            // looser than the actual rotated cushions. Verify real vertices.
            var low=SIMD3<Float>(repeating:.infinity),high=SIMD3<Float>(repeating:-.infinity)
            func vertices(_ entity:Entity) {
                let matrix=entity.transformMatrix(relativeTo:node)
                if let model=entity.components[ModelComponent.self] {
                    for mesh in model.mesh.contents.models { for part in mesh.parts { for vertex in part.positions {
                        let q=matrix*SIMD4<Float>(vertex,1),p=SIMD3<Float>(q.x,q.y,q.z)
                        low=simd_min(low,p);high=simd_max(high,p)
                    } } }
                }
                for c in entity.children { vertices(c) }
            };vertices(node)
            let extent=high-low,center=(high+low)/2,anchor=actual.columns.3
            let sizes=(object["localExtentsZUp"] as? [Double])?.map(Float.init) ?? [dimensions[0],dimensions[2],dimensions[1]]
            let centers=(object["localCenterZUp"] as? [Double])?.map(Float.init) ?? [0,0,0]
            let wanted=SIMD3<Float>(sizes[0],sizes[1],sizes[2]),wantedCenter=SIMD3<Float>(centers[0],centers[1],centers[2])
            let diagnostic:[String:Any]=["sourceID":object["sourceID"]!,"matrixError":delta,"localBounds":vector(extent),"localCenter":vector(center),"wantedBounds":vector(wanted)]
            try JSONSerialization.data(withJSONObject:diagnostic,options:.prettyPrinted).write(to:output.deletingLastPathComponent().appendingPathComponent("last-placement-check.json"))
            precondition(delta<0.0002,"Source matrix/axis mismatch")
            precondition(simd_length(extent-wanted)<0.0005 && simd_length(center-wantedCenter)<0.0005,"Generated dimensions/center mismatch")
            precondition(abs(extent.x-dimensions[0])<0.0005 && abs(extent.y-dimensions[2])<0.0005 && abs(low.z+dimensions[1]/2)<0.0005,"Source footprint/support changed")
            precondition(extent.z>=dimensions[1]*0.75-0.0005 && extent.z<=dimensions[1]*2.5+0.0005,"Generated height exceeded limits")
            objects.append(["sourceID":object["sourceID"]!,"roomID":object["roomID"]!,"matrixMaximumError":delta,"localExtentsZUp":vector(extent),"localCenter":vector(center),"worldAnchorYUp":[anchor.x,anchor.y,anchor.z],"sourcePlacementMatches":true])
        }
        let result:[String:Any]=["actualRealityKit":true,"geometryObjects":count,"triangles":triangles,"materialSlots":materials,"objects":objects,"seconds":Date().timeIntervalSince(started),"sourceCoordinatesPreserved":true,"adopted":false,"providerCalls":0]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output)
        print("PASS actual RealityKit source world transforms, footprints, support levels, generated proportions and all \(count) meshes")
    }
}

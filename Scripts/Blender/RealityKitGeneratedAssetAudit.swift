import Foundation
import RealityKit
import CryptoKit

/// Inspect real vertices and source frame, allowing generated appearance height.
@main struct RealityKitGeneratedAssetAudit {
    @MainActor static func main() async throws {
        let directory=URL(fileURLWithPath:CommandLine.arguments[1]),start=Date()
        let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:directory.appendingPathComponent("manifest.json"))) as! [String:Any]
        let file=directory.appendingPathComponent("model.usdz"),bytes=try Data(contentsOf:file)
        let files=manifest["files"] as! [String:[String:Any]]
        let digest=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        precondition(digest==files["model.usdz"]!["digest"] as! String)
        let root=try await Entity(contentsOf:file)
        guard let node=root.findEntity(named:manifest["rootName"] as! String) else { fatalError("Source anchor missing") }
        let t=(manifest["sourceTransformYUp"] as! [Double]).map(Float.init),dims=(manifest["sourceDimensions"] as! [Double]).map(Float.init)
        let source=simd_float4x4(columns:(SIMD4(t[0],t[1],t[2],t[3]),SIMD4(t[4],t[5],t[6],t[7]),SIMD4(t[8],t[9],t[10],t[11]),SIMD4(t[12],t[13],t[14],t[15])))
        let inverseBasis=simd_float4x4(columns:(SIMD4<Float>(1,0,0,0),SIMD4<Float>(0,0,-1,0),SIMD4<Float>(0,1,0,0),SIMD4<Float>(0,0,0,1)))
        let expected=source*inverseBasis,actual=node.transformMatrix(relativeTo:nil)
        let matrixError=(0..<4).flatMap{c in (0..<4).map{abs(expected[c][$0]-actual[c][$0])}}.max()!
        var lo=SIMD3<Float>(repeating:.infinity),hi=SIMD3<Float>(repeating:-.infinity),nodes=0,triangles=0,textured=0
        func visit(_ entity:Entity) {
            let matrix=entity.transformMatrix(relativeTo:node)
            if let model=entity.components[ModelComponent.self] {
                nodes+=1
                for material in model.materials {
                    if let m=material as? PhysicallyBasedMaterial,m.baseColor.texture != nil {textured+=1}
                    else if let m=material as? SimpleMaterial,m.color.texture != nil {textured+=1}
                }
                for mesh in model.mesh.contents.models {for part in mesh.parts {
                    triangles+=(part.triangleIndices?.count ?? 0)/3
                    for v in part.positions {
                        let q=matrix*SIMD4<Float>(v,1),p=SIMD3<Float>(q.x,q.y,q.z)
                        precondition(p.x.isFinite && p.y.isFinite && p.z.isFinite);lo=simd_min(lo,p);hi=simd_max(hi,p)
                    }
                }}
            }
            for child in entity.children {visit(child)}
        }
        visit(node)
        let extent=hi-lo,wanted=(manifest["localExtentsZUp"] as! [Double]).map(Float.init)
        let extentError=simd_length(extent-SIMD3<Float>(wanted[0],wanted[1],wanted[2]))
        precondition(nodes==manifest["geometryObjects"] as! Int && triangles==manifest["triangles"] as! Int && textured>0)
        precondition(matrixError < 0.0002 && extentError < 0.0005 && abs(lo.z+dims[1]/2) < 0.0005)
        precondition(extent.x <= dims[0]+0.0005 && extent.y <= dims[2]+0.0005)
        let report:[String:Any] = ["actualRealityKit":true,"sourceKind":manifest["sourceKind"]!,"meshes":nodes,"triangles":triangles,
            "texturedMaterialSlots":textured,"matrixError":matrixError,"vertexExtentError":extentError,"baseError":abs(lo.z+dims[1]/2),
            "uniformScalePreserved":true,"generatedHeightNotForcedToScan":true,"originalSourceAnchorPreserved":true,
            "visualAcceptance":false,"adopted":false,"homeKitWrites":0,"seconds":Date().timeIntervalSince(start)]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("apple-placement-audit.json"))
        print("PASS actual Apple source anchor, generated bounds/base, geometry and textured materials; visual quality remains unproven.")
    }
}

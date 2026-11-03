import Foundation
import RealityKit
import Metal

@MainActor enum ScanGuidanceRenderer {
    private final class BundleToken:NSObject {}
    private static let library:(any MTLLibrary)? = {
        guard let device=MTLCreateSystemDefaultDevice() else { return nil }
        for bundle in [Bundle.main,Bundle(for:BundleToken.self)] {
            if let value=try? device.makeDefaultLibrary(bundle:bundle),value.functionNames.contains("homeSceneScanGrid") { return value }
        }
        return nil
    }()
    static func gridMaterial(observed:Bool,visibility:TextureResource?=nil)throws->any Material {
        if let library {
            var material=try CustomMaterial(surfaceShader:.init(named:"homeSceneScanGrid",in:library),
                geometryModifier:.init(named:"homeSceneScanGridGeometry",in:library),lightingModel:.unlit)
            material.baseColor = .init(tint:observed ? .init(red:0.05,green:0.95,blue:0.38,alpha:1):.init(red:1,green:0.55,blue:0.08,alpha:1))
            material.custom.value=SIMD4(0.03,0.85,0,55301)
            if let visibility { material.custom.texture = .init(visibility);material.custom.value.z=1 }
            material.blending = .transparent(opacity:.init(floatLiteral:1))
            material.opacityThreshold=0.025;material.faceCulling = .none
            if #available(iOS 18,macOS 15,macCatalyst 18,*) { material.writesDepth=false;material.readsDepth=true }
            return material
        }
        if #available(iOS 18,macOS 15,macCatalyst 18,*) {
            var value=UnlitMaterial(color:observed ? .green:.orange)
            value.triangleFillMode = .lines;value.faceCulling = .none;value.writesDepth=false
            return value
        }
        throw SolidScanMeshError.encoding
    }
    static func update(_ entity:ModelEntity,chunk:SolidMeshChunk,observed:[Bool],creases:[ScanGuideLine],visibility:TextureResource?=nil)throws {
        var descriptor=MeshDescriptor(name:"scan-coverage")
        descriptor.positions=MeshBuffer(chunk.positions.map { SIMD3($0[0],$0[1],$0[2]) })
        if chunk.normals.count==chunk.positions.count { descriptor.normals=MeshBuffer(chunk.normals.map { SIMD3($0[0],$0[1],$0[2]) }) }
        else {
            let points=chunk.positions.map { SIMD3<Float>($0[0],$0[1],$0[2]) }
            var normals=[SIMD3<Float>](repeating:.zero,count:points.count)
            for face in 0..<chunk.indices.count/3 {
                let a=Int(chunk.indices[face*3]),b=Int(chunk.indices[face*3+1]),c=Int(chunk.indices[face*3+2])
                let n=simd_cross(points[b]-points[a],points[c]-points[a]);normals[a]+=n;normals[b]+=n;normals[c]+=n
            }
            descriptor.normals=MeshBuffer(normals.map { simd_length_squared($0)>1e-12 ? simd_normalize($0):SIMD3(0,1,0) })
        }
        descriptor.primitives = .triangles(chunk.indices)
        descriptor.materials = .perFace((0..<chunk.indices.count/3).map { observed.indices.contains($0) && observed[$0] ? 0:1 })
        let mesh=try MeshResource.generate(from:[descriptor])
        let materials=try [gridMaterial(observed:true,visibility:visibility),gridMaterial(observed:false,visibility:visibility)]
        let lines=try lineEntity(creases,visibility:visibility)
        // No filled pass, including OcclusionMaterial, sits over the camera.
        // Only the shader's surviving line fragments may affect its pixels.
        entity.model = nil
        entity.children.removeAll()
        let overlay=ModelEntity(mesh:mesh,materials:materials)
        overlay.name="scan-coverage-grid";entity.addChild(overlay)
        if let lines { entity.addChild(lines) }
        let t=chunk.transform
        entity.transform = .init(matrix:simd_float4x4(SIMD4(t[0],t[1],t[2],t[3]),SIMD4(t[4],t[5],t[6],t[7]),SIMD4(t[8],t[9],t[10],t[11]),SIMD4(t[12],t[13],t[14],t[15])))
    }
    static func lineEntity(_ lines:[ScanGuideLine],visibility:TextureResource?=nil)throws->ModelEntity? {
        let data=ScanGuidanceGeometry.billboards(lines)
        guard !data.indices.isEmpty else { return nil }
        var descriptor=MeshDescriptor(name:"observed-structure-edges")
        descriptor.positions=MeshBuffer(data.points);descriptor.normals=MeshBuffer(data.directions)
        descriptor.textureCoordinates=MeshBuffer(data.uvs);descriptor.primitives = .triangles(data.indices)
        guard let library else { throw SolidScanMeshError.encoding }
        var material=try CustomMaterial(surfaceShader:.init(named:"homeSceneScanEdge",in:library),
            geometryModifier:.init(named:"homeSceneScanEdgeGeometry",in:library),lightingModel:.unlit)
        // Screen-relative width avoids hairlines on distant walls. The shader
        // draws a cyan core and dark border in one pass, so ordering is stable.
        material.custom.value=SIMD4(0.006,0,0,55302)
        if let visibility { material.custom.texture = .init(visibility);material.custom.value.z=1 }
        material.blending = .transparent(opacity:.init(floatLiteral:1));material.opacityThreshold=0.025
        material.faceCulling = .none
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { material.writesDepth=false;material.readsDepth=true }
        return ModelEntity(mesh:try MeshResource.generate(from:[descriptor]),materials:[material])
    }
}

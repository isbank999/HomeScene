import RealityKit
import UIKit
import simd

/// One batched, unlit mesh without collisions. Only attached to draft previews.
@MainActor enum NativeRoomBoundaryRenderer {
    static func make(_ boundary:NativeRoomBoundary)throws->Entity? {
        guard !boundary.segments.isEmpty,boundary.segments.count<=4096 else { return nil }
        var positions=[SIMD3<Float>](),indices=[UInt32]()
        for edge in boundary.segments {
            let direction=simd_normalize(edge.b-edge.a)
            let axis:SIMD3<Float>=abs(direction.y)<0.9 ? .init(0,1,0):.init(1,0,0)
            let u=simd_normalize(simd_cross(direction,axis))*boundary.radius,v=simd_normalize(simd_cross(direction,u))*boundary.radius
            let base=UInt32(positions.count)
            for p in [edge.a,edge.b] { positions += [p+u,p+v,p-u,p-v] }
            for i in 0..<4 { let a=UInt32(i),b=UInt32((i+1)%4);indices += [base+a,base+b,base+a+4,base+b,base+b+4,base+a+4] }
        }
        var descriptor=MeshDescriptor(name:"HomeScene-Scan-Open-Edges")
        descriptor.positions=MeshBuffer(positions);descriptor.primitives = .triangles(indices)
        let mesh=try MeshResource.generate(from:[descriptor])
        var material=UnlitMaterial(color:UIColor(red:1,green:0.55,blue:0.08,alpha:1))
        if #available(iOS 18.0,macCatalyst 18.0,*) { material.faceCulling = .none }
        let entity=ModelEntity(mesh:mesh,materials:[material]);entity.name="HomeScene-Preview-Open-Edges"
        return entity
    }
}

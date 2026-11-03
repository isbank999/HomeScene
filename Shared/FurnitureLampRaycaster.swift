import Foundation
import RealityKit
import simd

struct FurnitureLampRay {
    let origin:SIMD3<Double>
    let direction:SIMD3<Double>
    var isValid:Bool { (0..<3).allSatisfy { origin[$0].isFinite && direction[$0].isFinite } && simd_length(direction)>1e-12 }
    func sphere(center:SIMD3<Double>,radius:Double)->Double? {
        guard isValid,radius.isFinite,radius>0 else { return nil }
        let offset=origin-center,a=simd_dot(direction,direction),b=2*simd_dot(offset,direction),c=simd_dot(offset,offset)-radius*radius,discriminant=b*b-4*a*c
        guard discriminant>=0 else { return nil };let near=(-b-sqrt(discriminant))/(2*a),far=(-b+sqrt(discriminant))/(2*a)
        return near>0 ? near:far>0 ? far:nil
    }
    static func prefersMarker(distance:Double?,surface:Double?)->Bool {
        guard let distance,distance.isFinite,distance>0 else { return false }
        return surface.map { distance<$0-0.0001 } ?? true
    }
    func triangle(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ c:SIMD3<Double>)->Double? {
        let e1=b-a,e2=c-a,p=simd_cross(direction,e2),det=simd_dot(e1,p)
        guard abs(det)>1e-12 else { return nil };let inv=1/det,t=origin-a,u=simd_dot(t,p)*inv
        guard u >= -1e-9,u<=1+1e-9 else { return nil };let q=simd_cross(t,e1),v=simd_dot(direction,q)*inv
        guard v >= -1e-9,u+v<=1+1e-9 else { return nil };let distance=simd_dot(e2,q)*inv
        return distance.isFinite && distance>0.00001 ? distance:nil
    }
    func intersects(min:SIMD3<Double>,max:SIMD3<Double>,before:Double)->Bool {
        var near=0.0,far=before
        for i in 0..<3 {
            if abs(direction[i])<1e-12 { if origin[i]<min[i] || origin[i]>max[i] { return false } }
            else { let a=(min[i]-origin[i])/direction[i],b=(max[i]-origin[i])/direction[i];near=Swift.max(near,Swift.min(a,b));far=Swift.min(far,Swift.max(a,b));if near>far { return false } }
        };return far>0
    }
}
/// Tests the actual visible triangles; walls and unbound furniture occlude lamps, holes remain holes.
@MainActor final class FurnitureLampRaycaster {
    struct Hit { let modelID:UUID?;let distance:Double }
    private struct Part { let vertices:[SIMD3<Float>];let indices:[UInt32] }
    private struct Batch { let transform:simd_float4x4;let parts:[Part];let min:SIMD3<Double>;let max:SIMD3<Double> }
    private struct Cached { let mesh:MeshResource;let batches:[Batch];let vertices:Int;let triangles:Int }
    private var cache:[ObjectIdentifier:Cached]=[:]
    func clear() { cache=[:] }
    private func read(_ mesh:MeshResource)throws->Cached {
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard mesh.contents.skeletons.isEmpty else { throw Failure.unsupported } }
        let models=Array(mesh.contents.models),instances=Array(mesh.contents.instances)
        guard !models.isEmpty,models.count<=256,instances.count<=256 else { throw Failure.complex }
        var result:[Batch]=[],vertices=0,triangles=0
        let copies=instances.isEmpty ? models.map { ($0.id,matrix_identity_float4x4) }:instances.map { ($0.model,$0.transform) }
        for (id,transform) in copies {
            guard let model=models.first(where:{ $0.id==id }) else { throw Failure.unsupported };var parts:[Part]=[]
            for part in model.parts {
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID==nil,part.blendShapeNames.isEmpty else { throw Failure.unsupported } }
                guard let indices=part.triangleIndices,indices.count%3==0,part.positions.rate == .vertex else { throw Failure.unsupported }
                vertices += part.positions.count;triangles += indices.count/3
                guard vertices<=900_000,triangles<=300_000 else { throw Failure.complex }
                let points=Array(part.positions),faces=Array(indices)
                guard points.allSatisfy({ p in p.x.isFinite && p.y.isFinite && p.z.isFinite }),faces.allSatisfy({ Int($0)<points.count }) else { throw Failure.unsupported }
                parts.append(Part(vertices:points,indices:faces))
            }
            var lo=SIMD3<Double>(repeating:.infinity),hi=SIMD3<Double>(repeating:-Double.infinity)
            for part in parts { for p in part.vertices { let v=SIMD3<Double>(p);lo=simd_min(lo,v);hi=simd_max(hi,v) } }
            guard !parts.isEmpty else { throw Failure.unsupported }
            result.append(Batch(transform:transform,parts:parts,min:lo,max:hi))
        };return Cached(mesh:mesh,batches:result,vertices:vertices,triangles:triangles)
    }
    func hit(ray:FurnitureLampRay,root:Entity,models:[UUID:Entity],excluding:Set<ObjectIdentifier>=[])throws->Hit? {
        guard ray.isValid else { throw Failure.unsupported }
        let owners=Dictionary(uniqueKeysWithValues:models.map { (ObjectIdentifier($0.value),$0.key) }),started=Date()
        var result:Hit?,nodes=0,totalVertices=0,totalTriangles=0,used:Set<ObjectIdentifier>=[]
        func visit(_ node:Entity,owner:UUID?,depth:Int)throws {
            guard node.isEnabled,!excluding.contains(ObjectIdentifier(node)) else { return }
            nodes += 1;guard nodes<=4096,depth<=64,Date().timeIntervalSince(started)<0.15 else { throw Failure.complex }
            let owner=owners[ObjectIdentifier(node)] ?? owner
            guard node.availableAnimations.isEmpty else { throw Failure.unsupported }
            if let model=node.components[ModelComponent.self] {
                if !model.materials.isEmpty,model.materials.allSatisfy(SceneToonMaterials.isOutline) { return }
                let id=ObjectIdentifier(model.mesh),data:Cached
                if let value=cache[id],value.mesh === model.mesh { data=value } else { data=try read(model.mesh);cache[id]=data }
                used.insert(id);totalVertices += data.vertices;totalTriangles += data.triangles
                guard totalVertices<=900_000,totalTriangles<=300_000 else { throw Failure.complex }
                let world=node.transformMatrix(relativeTo:nil)
                for batch in data.batches {
                    let matrix=world*batch.transform,det=simd_determinant(matrix)
                    guard det.isFinite,abs(det)>1e-14 else { throw Failure.unsupported }
                    let inverse=matrix.inverse,o=inverse*SIMD4<Float>(SIMD3<Float>(ray.origin),1),d=inverse*SIMD4<Float>(SIMD3<Float>(ray.direction),0)
                    let local=FurnitureLampRay(origin:SIMD3<Double>(Double(o.x),Double(o.y),Double(o.z)),direction:SIMD3<Double>(Double(d.x),Double(d.y),Double(d.z)))
                    if !local.intersects(min:batch.min,max:batch.max,before:result?.distance ?? .infinity) { continue }
                    for part in batch.parts {
                        for i in stride(from:0,to:part.indices.count,by:3) {
                            if i%3000==0,Date().timeIntervalSince(started)>=0.15 { throw Failure.complex }
                            let a=SIMD3<Double>(part.vertices[Int(part.indices[i])]),b=SIMD3<Double>(part.vertices[Int(part.indices[i+1])]),c=SIMD3<Double>(part.vertices[Int(part.indices[i+2])])
                            if let t=local.triangle(a,b,c),t<(result?.distance ?? .infinity) { result=Hit(modelID:owner,distance:t) }
                        }
                    }
                }
            }
            for child in node.children { try visit(child,owner:owner,depth:depth+1) }
        }
        do { try visit(root,owner:nil,depth:0);cache=cache.filter { used.contains($0.key) };return result }
        catch { clear();throw error }
    }
    enum Failure:LocalizedError {
        case complex,unsupported
        var errorDescription:String? { "暂无法安全判定这次模型点击，请改用球形标记或真实设备列表；复杂模型／不支持的网格不会触发灯具控制。" }
    }
}

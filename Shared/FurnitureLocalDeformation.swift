import Foundation
import simd

/// Compact-support displacement in original model-parent coordinates. Applied in recorded order.
struct FurnitureLocalDeformation:Codable,Equatable,Hashable,Sendable {
    var center:[Double]=[0.5,0.5,0.5]
    var radiusRatio:Double=0.25
    var axis:Int=1
    var strength:Double=0.1
    var isValid:Bool {
        center.count==3 && center.allSatisfy { $0.isFinite && (0...1).contains($0) }
        && radiusRatio.isFinite && (0.02...0.5).contains(radiusRatio)
        && (0...2).contains(axis) && strength.isFinite && (-0.2...0.2).contains(strength)
    }
    func field(at point:SIMD3<Double>,bounds:FurnitureModelBounds)->(offset:SIMD3<Double>,jacobian:simd_double3x3) {
        let radius=bounds.size.max()!*radiusRatio
        let origin=SIMD3<Double>((0..<3).map { bounds.min[$0]+bounds.size[$0]*center[$0] })
        let delta=point-origin,t2=simd_length_squared(delta)/(radius*radius)
        guard t2<1 else { return (.zero,matrix_identity_double3x3) }
        let base=1-t2,weight=base*base*base
        var direction=SIMD3<Double>.zero;direction[axis]=radius*strength
        let gradient=delta * (-6*base*base/(radius*radius))
        let jacobian=matrix_identity_double3x3+simd_double3x3(columns:(direction*gradient.x,direction*gradient.y,direction*gradient.z))
        return (direction*weight,jacobian)
    }
}
struct FurnitureDeformationReport:Equatable,Sendable {
    let strokes:Int
    let affectedVertices:Int
    let maximumDisplacement:Double
    var summary:String { String(format:"局部修形 %d 次 · 影响 %d 个显示顶点 · 最大位移 %.4f 原模型单位",strokes,affectedVertices,maximumDisplacement) }
}
enum FurnitureLocalDeformer {
    static func process(_ input:[FurnitureMeshPartData],bounds:FurnitureModelBounds,strokes:[FurnitureLocalDeformation],check:()throws->Void)throws->(parts:[FurnitureMeshPartData],report:FurnitureDeformationReport) {
        guard bounds.isValid,strokes.count<=8,strokes.allSatisfy(\.isValid) else { throw FurnitureCleanupFailure.invalid }
        var output=input,affected=0,maximum=0.0
        for pi in output.indices {
            let toLocal=output[pi].localFromReference,toReference=toLocal.inverse
            guard abs(simd_determinant(toLocal))>1e-15 else { throw FurnitureCleanupFailure.invalid }
            for vi in output[pi].vertices.indices {
                if vi%256==0 { try check() }
                var vertex=output[pi].vertices[vi];let original=vertex.reference
                for stroke in strokes {
                    let field=stroke.field(at:vertex.reference,bounds:bounds)
                    guard simd_length_squared(field.offset)>0 else { continue }
                    let localJacobian=toLocal*field.jacobian*toReference
                    vertex.position += SIMD3<Float>(toLocal*field.offset)
                    vertex.reference += field.offset
                    func normalized(_ v:SIMD3<Double>)->SIMD3<Float> {
                        simd_length_squared(v)>1e-20 ? SIMD3<Float>(simd_normalize(v)) : .zero
                    }
                    if let normal=vertex.normal { vertex.normal=normalized(localJacobian.inverse.transpose*SIMD3<Double>(normal)) }
                    if let tangent=vertex.tangent { vertex.tangent=normalized(localJacobian*SIMD3<Double>(tangent)) }
                    if let bitangent=vertex.bitangent { vertex.bitangent=normalized(localJacobian*SIMD3<Double>(bitangent)) }
                }
                guard vertex.isValid else { throw FurnitureCleanupFailure.invalid }
                let distance=simd_distance(original,vertex.reference)
                if distance>1e-12 { affected += 1;maximum=max(maximum,distance) }
                output[pi].vertices[vi]=vertex
            }
        }
        for (pi,part) in output.enumerated() {
            for offset in stride(from:0,to:part.indices.count,by:3) {
                if offset%768==0 { try check() }
                let indices=(0..<3).map { Int(part.indices[offset+$0]) }
                let a=indices.map { input[pi].vertices[$0].reference },b=indices.map { part.vertices[$0].reference }
                let before=simd_cross(a[1]-a[0],a[2]-a[0]),after=simd_cross(b[1]-b[0],b[2]-b[0])
                if simd_length_squared(before)>1e-24 {
                    guard simd_length_squared(after)>simd_length_squared(before)*1e-8,simd_dot(before,after)>0 else { throw FurnitureCleanupFailure.deformation }
                }
            }
        }
        try check()
        return (output,FurnitureDeformationReport(strokes:strokes.count,affectedVertices:affected,maximumDisplacement:maximum))
    }
}

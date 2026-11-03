import Foundation
import CoreGraphics
import simd

struct FurnitureBrushRequest:Equatable {
    let modelID:UUID
    let brush:FurnitureLocalDeformation
}
struct FurnitureBrushProjection:Equatable {
    let center:CGPoint
    let rings:[[CGPoint]]
}
enum FurnitureBrushGeometry {
    static func center(_ brush:FurnitureLocalDeformation,frame:FurnitureCropFrame)->SIMD3<Double> { frame.world(SIMD3<Double>(brush.center)) }
    static func rings(_ brush:FurnitureLocalDeformation,frame:FurnitureCropFrame)->[[SIMD3<Double>]] {
        guard brush.isValid,frame.bounds.isValid else { return [] }
        let c=SIMD3<Double>((0..<3).map { frame.bounds.min[$0]+frame.bounds.size[$0]*brush.center[$0] })
        let radius=frame.bounds.size.max()!*brush.radiusRatio
        return [(0,1),(0,2),(1,2)].map { axes in (0...48).map { step in
            let angle=Double(step)*2 * .pi/48
            var p=c;p[axes.0] += cos(angle)*radius;p[axes.1] += sin(angle)*radius
            let world=frame.toWorld*SIMD4<Double>(p,1);return SIMD3(world.x,world.y,world.z)
        } }
    }
    /// Move on the view plane through the starting center; retain the handle's grab offset.
    /// This selects model-parent coordinates, not a mesh-surface raycast.
    static func dragged(_ brush:FurnitureLocalDeformation,frame:FurnitureCropFrame,startOrigin:SIMD3<Double>,startDirection:SIMD3<Double>,origin:SIMD3<Double>,direction:SIMD3<Double>)->FurnitureLocalDeformation? {
        guard brush.isValid,frame.bounds.isValid,abs(simd_determinant(frame.toWorld))>1e-15,
              [startOrigin,startDirection,origin,direction].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),simd_length_squared(startDirection)>1e-15,simd_length_squared(direction)>1e-15 else { return nil }
        let normal=simd_normalize(startDirection),c=center(brush,frame:frame)
        func intersect(_ o:SIMD3<Double>,_ d:SIMD3<Double>)->SIMD3<Double>? {
            let d=simd_normalize(d),denominator=simd_dot(normal,d)
            guard abs(denominator)>0.05 else { return nil }
            let t=simd_dot(normal,c-o)/denominator;guard t.isFinite,t>0 else { return nil };return o+d*t
        }
        guard let a=intersect(startOrigin,startDirection),let b=intersect(origin,direction) else { return nil }
        let local=frame.toWorld.inverse*SIMD4<Double>(c+b-a,1)
        var next=brush
        next.center=(0..<3).map { min(1,max(0,(local[$0]-frame.bounds.min[$0])/frame.bounds.size[$0])) }
        return next.isValid ? next : nil
    }
}

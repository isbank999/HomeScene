import Foundation
import CoreGraphics
import simd

enum FurnitureCropFace:Int,CaseIterable,Identifiable {
    case xStart,xEnd,yStart,yEnd,zStart,zEnd
    var id:Int { rawValue }
    var axis:Int { rawValue/2 }
    var upper:Bool { rawValue%2 == 1 }
    var title:String { ["X 起点","X 终点","Y 起点","Y 终点","Z 起点","Z 终点"][rawValue] }
    func fraction(in options:FurnitureMeshCleanup)->Double { upper ? options.upper[axis] : options.lower[axis] }
    func setting(_ fraction:Double,in options:FurnitureMeshCleanup)->FurnitureMeshCleanup? {
        guard fraction.isFinite,options.isValid else { return nil }
        var next=options
        if upper { next.upper[axis]=min(1,max(options.lower[axis]+0.01,fraction)) }
        else { next.lower[axis]=max(0,min(options.upper[axis]-0.01,fraction)) }
        return next.isValid ? next : nil
    }
}

struct FurnitureCropRequest:Equatable {
    let modelID:UUID
    let options:FurnitureMeshCleanup
}

/// Coordinates before correction, with the exact installed model-parent transform.
/// No conservative AABB approximation is used to position the crop box.
struct FurnitureCropFrame {
    let bounds:FurnitureModelBounds
    let toWorld:simd_double4x4
    func world(_ fraction:SIMD3<Double>)->SIMD3<Double> {
        let local=SIMD3<Double>((0..<3).map { bounds.min[$0]+bounds.size[$0]*fraction[$0] })
        let p=toWorld * SIMD4<Double>(local,1)
        return SIMD3(p.x,p.y,p.z)
    }
    static let edges:[(Int,Int)]=(0..<8).flatMap { i in (0..<3).compactMap { axis in
        let j=i ^ (1 << axis);return i<j ? (i,j) : nil
    } }
    func corners(_ options:FurnitureMeshCleanup)->[SIMD3<Double>] {
        guard bounds.isValid,options.isValid else { return [] }
        return (0..<8).map { i in world(SIMD3<Double>((0..<3).map { axis in i & (1 << axis) == 0 ? options.lower[axis] : options.upper[axis] })) }
    }
    func axisLine(_ face:FurnitureCropFace,options:FurnitureMeshCleanup)->(SIMD3<Double>,SIMD3<Double>) {
        var start=SIMD3<Double>((0..<3).map { (options.lower[$0]+options.upper[$0])/2 }),end=start
        start[face.axis]=0;end[face.axis]=1
        return (world(start),world(end))
    }
    /// Closest point on the face's movement axis to a camera ray. Reject near end-on views.
    func fraction(on face:FurnitureCropFace,options:FurnitureMeshCleanup,origin:SIMD3<Double>,direction:SIMD3<Double>)->Double? {
        guard bounds.isValid,options.isValid,(0..<3).allSatisfy({ origin[$0].isFinite && direction[$0].isFinite }),simd_length_squared(direction)>1e-12 else { return nil }
        let (a,b)=axisLine(face,options:options),axis=b-a,ray=simd_normalize(direction),q=origin-a
        let aa=simd_length_squared(axis),ar=simd_dot(axis,ray),denominator=aa-ar*ar
        guard aa.isFinite,aa>1e-16,denominator/aa>0.0025 else { return nil }
        let fraction=(simd_dot(axis,q)-ar*simd_dot(ray,q))/denominator
        let depth=ar*fraction-simd_dot(ray,q)
        return fraction.isFinite && depth>0 ? fraction : nil
    }
    func dragged(_ face:FurnitureCropFace,options:FurnitureMeshCleanup,startOrigin:SIMD3<Double>,startDirection:SIMD3<Double>,origin:SIMD3<Double>,direction:SIMD3<Double>)->FurnitureMeshCleanup? {
        guard let start=fraction(on:face,options:options,origin:startOrigin,direction:startDirection),
              let current=fraction(on:face,options:options,origin:origin,direction:direction) else { return nil }
        // Preserve the initial grab offset: touching the edge of a handle must not jump the face.
        return face.setting(face.fraction(in:options)+current-start,in:options)
    }
}

struct FurnitureCropProjection:Equatable {
    struct Handle:Identifiable,Equatable {
        let face:FurnitureCropFace
        let point:CGPoint
        let anchor:CGPoint
        let draggable:Bool
        var id:Int { face.id }
    }
    let corners:[CGPoint]
    let handles:[Handle]
    /// Separate small-model handles into two columns, with leaders to their actual face centers.
    func spaced(in viewport:CGRect)->Self {
        guard corners.count == 8,viewport.width>=120,viewport.height>=160 else { return self }
        let minX=corners.map(\.x).min()!,maxX=corners.map(\.x).max()!,minY=corners.map(\.y).min()!,maxY=corners.map(\.y).max()!
        let centerY=min(viewport.maxY-76,max(viewport.minY+76,(minY+maxY)/2))
        let left=min(viewport.midX-28,max(viewport.minX+28,minX-42))
        let right=max(viewport.midX+28,min(viewport.maxX-28,maxX+42))
        return Self(corners:corners,handles:handles.map { handle in
            .init(face:handle.face,point:CGPoint(x:handle.face.upper ? right : left,y:centerY+CGFloat(handle.face.axis-1)*50),anchor:handle.anchor,draggable:handle.draggable)
        })
    }
}

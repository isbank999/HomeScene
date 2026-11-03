import Foundation
import simd

/// Display-only correction in the model's local axes, before room heading/placement.
struct FurnitureShapeCorrection:Codable,Equatable {
    var tiltX:Double=0
    var tiltZ:Double=0
    var width:Double=1
    var height:Double=1
    var depth:Double=1
    var isIdentity:Bool { self == Self() }
    var isValid:Bool {
        [tiltX,tiltZ,width,height,depth].allSatisfy(\.isFinite)
        && [tiltX,tiltZ].allSatisfy { (-180...180).contains($0) }
        && [width,height,depth].allSatisfy { (0.25...4).contains($0) }
    }
    var rotation:simd_quatd {
        simd_quatd(angle:tiltZ * .pi/180,axis:[0,0,1]) * simd_quatd(angle:tiltX * .pi/180,axis:[1,0,0])
    }
    /// Conservative AABB from the original bounds, also used for the plan and framing.
    func bounds(of source:FurnitureModelBounds)->FurnitureModelBounds? {
        guard isValid,source.isValid else { return nil }
        let half=SIMD3<Double>(source.size[0]/2,source.size[1]/2,source.size[2]/2)
        var low=SIMD3<Double>(repeating:.infinity),high=SIMD3<Double>(repeating:-.infinity)
        for x in [-1.0,1] { for y in [-1.0,1] { for z in [-1.0,1] {
            let p=rotation.act(half * SIMD3(x,y,z)) * SIMD3(width,height,depth)
            low=simd_min(low,p);high=simd_max(high,p)
        } } }
        let result=FurnitureModelBounds(min:[low.x,low.y,low.z],max:[high.x,high.y,high.z])
        return result.isValid ? result : nil
    }
}

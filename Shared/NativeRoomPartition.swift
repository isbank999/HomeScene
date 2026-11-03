import Foundation
import simd

/// Prefer a low-complexity seam between observed surfaces, rather than
/// cutting a chair or table at the bounding-box midpoint.
enum NativeRoomPartition {
    struct Cut:Sendable { let axis:Int,position:Double }
    static func bestCut(vertices:[SIMD3<Double>],indices:[UInt32])throws->Cut? {
        guard !vertices.isEmpty,vertices.count<=100_000,indices.count%3==0,(24...300_000).contains(indices.count),
              vertices.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),indices.allSatisfy({ Int($0)<vertices.count }) else { return nil }
        let low=vertices.reduce(vertices[0],simd_min),high=vertices.reduce(vertices[0],simd_max)
        let axes=[0,2].sorted { high[$0]-low[$0]>high[$1]-low[$1] }
        var best:Cut?,cost=Int.max
        for axis in axes where high[axis]-low[axis]>1.8 {
            for fraction in [0.5,0.4,0.6,0.3,0.7] {
                try Task.checkCancellation()
                let position=low[axis]+(high[axis]-low[axis])*fraction
                var crossing=0,left=0,right=0
                for i in stride(from:0,to:indices.count,by:3) {
                    let a=vertices[Int(indices[i])][axis],b=vertices[Int(indices[i+1])][axis],c=vertices[Int(indices[i+2])][axis]
                    let minValue=min(a,min(b,c)),maxValue=max(a,max(b,c))
                    if abs(minValue-position)<0.0001 && abs(maxValue-position)<0.0001 { crossing+=10_000 }
                    else if minValue<position && maxValue>position { crossing+=1 }
                    if (a+b+c)/3<position { left+=1 } else { right+=1 }
                }
                guard min(left,right)>=max(8,indices.count/30) else { continue }
                if crossing<cost { cost=crossing;best = .init(axis:axis,position:position) }
            }
        }
        return best
    }
}

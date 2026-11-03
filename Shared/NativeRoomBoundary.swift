import Foundation
import simd

/// A preview annotation, not a repair. Position keys join UV seam duplicates
/// only for counting edges; no saved vertex, index or material is rewritten.
struct NativeRoomBoundary:Sendable {
    struct Segment:Sendable { let a:SIMD3<Float>,b:SIMD3<Float> }
    let segments:[Segment]
    let totalEdges:Int,nonManifoldEdges:Int,limited:Bool
    let radius:Float
    static func read(_ model:URL)throws->Self {
        let s=try NativeRoomTexture.Surface.load(model)
        return try analyse(points:s.points,indices:s.indices)
    }
    static func analyse(points:[SIMD3<Float>],indices:[UInt32],maximumEdges:Int=2048)throws->Self {
        guard !points.isEmpty,points.count<=100_000,indices.count%3==0,indices.count<=300_000,
              (1...4096).contains(maximumEdges),indices.allSatisfy({ Int($0)<points.count }),
              points.allSatisfy({ p in (0..<3).allSatisfy { p[$0].isFinite && abs(p[$0])<100 } }) else { throw NativeRoomTexture.Failure.invalid }
        struct Key:Hashable { let x:Int64,y:Int64,z:Int64 }
        struct Edge:Hashable { let a:Int,b:Int;init(_ a:Int,_ b:Int) { self.a=min(a,b);self.b=max(a,b) } }
        var ids=[Int](),canonical=[SIMD3<Float>](),lookup=[Key:Int](),edges=[Edge:Int]()
        for (i,p) in points.enumerated() {
            if i%512==0 { try Task.checkCancellation() }
            let key=Key(x:Int64((Double(p.x)*100_000).rounded()),y:Int64((Double(p.y)*100_000).rounded()),z:Int64((Double(p.z)*100_000).rounded()))
            if let id=lookup[key] { ids.append(id) } else { let id=canonical.count;lookup[key]=id;canonical.append(p);ids.append(id) }
        }
        for f in stride(from:0,to:indices.count,by:3) {
            if f%1536==0 { try Task.checkCancellation() }
            let t=(0..<3).map { ids[Int(indices[f+$0])] }
            guard Set(t).count==3 else { continue }
            for (a,b) in [(0,1),(1,2),(2,0)] { edges[Edge(t[a],t[b]),default:0]+=1 }
        }
        var boundary=[Edge]()
        for (edge,count) in edges where count==1 { boundary.append(edge) }
        boundary.sort { left,right in
            if left.a==right.a { return left.b<right.b };return left.a<right.a
        }
        let low=points.reduce(SIMD3<Float>(repeating:.infinity),simd_min),high=points.reduce(SIMD3<Float>(repeating:-.infinity),simd_max)
        let radius=min(0.008,max(0.0015,simd_length(high-low)*0.0012))
        let segments=boundary.prefix(maximumEdges).compactMap { edge -> Segment? in
            let a=canonical[edge.a],b=canonical[edge.b]
            return simd_distance(a,b)>0.00001 ? .init(a:a,b:b):nil
        }
        return .init(segments:segments,totalEdges:boundary.count,nonManifoldEdges:edges.values.filter { $0>2 }.count,limited:boundary.count>maximumEdges,radius:radius)
    }
}

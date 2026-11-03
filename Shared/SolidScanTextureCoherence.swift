import Foundation
import simd

/// Selects already depth-validated views; it never blends, repaints, moves a
/// surface, or borrows a photo from a rejected candidate. Bounded per mesh chunk.
enum SolidScanTextureCoherence {
    static func select(indices:[UInt32],positions:[SIMD3<Double>],scores:[Float],sourceCount:Int,
                       deadline:Double = .infinity)throws->[Int] {
        let count=indices.count/3
        precondition((1...8).contains(sourceCount) && scores.count==count*sourceCount)
        var labels=[Int](repeating:-1,count:count),best=[Float](repeating:0,count:count)
        for face in 0..<count {
            if face%256==0 { try Task.checkCancellation() }
            for source in 0..<sourceCount where scores[source*count+face]>best[face] {
                best[face]=scores[source*count+face];labels[face]=source
            }
        }
        guard sourceCount>1,count<=20_000,ProcessInfo.processInfo.systemUptime<deadline else { return labels }
        let original=labels
        struct Edge { let first:Int;var second:Int = -1;var blocked=false }
        var edges:[UInt64:Edge]=[:],normals=[SIMD3<Double>](repeating:.zero,count:count)
        for face in 0..<count {
            if face%256==0 { try Task.checkCancellation();guard ProcessInfo.processInfo.systemUptime<deadline else { return original } }
            let a=indices[face*3],b=indices[face*3+1],c=indices[face*3+2]
            let cross=simd_cross(positions[Int(b)]-positions[Int(a)],positions[Int(c)]-positions[Int(a)]),length=simd_length(cross)
            guard length>1e-10 else { continue };normals[face]=cross/length
            for (a,b) in [(a,b),(b,c),(c,a)] {
                let key=UInt64(min(a,b))<<32 | UInt64(max(a,b))
                if var edge=edges[key] {
                    if edge.second>=0 || edge.first==face { edge.blocked=true } else { edge.second=face }
                    edges[key]=edge
                } else { edges[key] = .init(first:face) }
            }
        }
        var neighbors=[SIMD3<Int32>](repeating:SIMD3(repeating:-1),count:count)
        for edge in edges.values where !edge.blocked && edge.second>=0 {
            let a=edge.first,b=edge.second
            // No smoothing preference across a sharp corner or non-manifold edge.
            guard labels[a]>=0,labels[b]>=0,abs(simd_dot(normals[a],normals[b]))>=0.97 else { continue }
            if let i=(0..<3).first(where:{ neighbors[a][$0]<0 }) { neighbors[a][i]=Int32(b) }
            if let i=(0..<3).first(where:{ neighbors[b][$0]<0 }) { neighbors[b][i]=Int32(a) }
        }
        for pass in 0..<2 {
            for index in 0..<count {
                if index%256==0 { try Task.checkCancellation();guard ProcessInfo.processInfo.systemUptime<deadline else { return original } }
                let face=pass==0 ? index:count-index-1
                guard labels[face]>=0 else { continue }
                func energy(_ source:Int)->Float {
                    let agreement=(0..<3).reduce(0) { value,i in
                        let neighbor=Int(neighbors[face][i]);return value+(neighbor>=0 && labels[neighbor]==source ? 1:0)
                    }
                    return scores[source*count+face]/best[face]+0.12*Float(agreement)
                }
                var chosen=labels[face],value=energy(chosen)
                for source in 0..<sourceCount where scores[source*count+face]>=best[face]*0.85 {
                    let candidate=energy(source)
                    if candidate>value+0.00001 { chosen=source;value=candidate }
                }
                labels[face]=chosen
            }
        }
        return labels
    }
}

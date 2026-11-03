import Foundation
import simd

/// Display-only repair of small scan ripples. No decimation, hole filling,
/// category inference or template substitution. Positions are in room metres.
enum SolidScanRefinement {
    static let maximumVertices = 250_000
    static let maximumTriangles = 250_000
    static let maximumDisplacement: Float = 0.003
    struct Result: Sendable {
        let positions: [SIMD3<Float>]
        let normals: [SIMD3<Float>]?
        let movedVertices: Int
    }
    private struct Edge: Hashable {
        let a: Int, b: Int
        init(_ x: Int, _ y: Int) { a=min(x,y); b=max(x,y) }
    }
    static func process(positions: [SIMD3<Float>], normals: [SIMD3<Float>]?, indices: [UInt32]) throws -> Result {
        guard positions.count <= maximumVertices, indices.count/3 <= maximumTriangles else { throw Failure.budget }
        guard indices.count % 3 == 0, normals == nil || normals?.count == positions.count,
              positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && simd_length($0)<20_000 }),
              normals?.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) ?? true,
              indices.allSatisfy({ $0 < positions.count }) else { throw Failure.unsupported }
        try Task.checkCancellation()
        // USD face-varying UVs split vertices along every colour tile. Weld only
        // exactly coincident positions for analysis, preserving the original UV
        // vertices, indices and texture when writing the display copy.
        var unique:[SIMD3<Float>]=[], lookup:[SIMD3<Float>:Int]=[:], remap:[Int]=[]
        for (i,p) in positions.enumerated() {
            if i % 2048 == 0 { try Task.checkCancellation() }
            if let found=lookup[p] { remap.append(found) }
            else { let index=unique.count;lookup[p]=index;unique.append(p);remap.append(index) }
        }
        var edges:[Edge:[Int]]=[:], faces:[SIMD3<Float>]=[], incident=[[Int]](repeating:[],count:unique.count)
        for f in 0..<(indices.count/3) {
            if f % 2048 == 0 { try Task.checkCancellation() }
            let v=(0..<3).map { remap[Int(indices[f*3+$0])] }
            let n=simd_cross(unique[v[1]]-unique[v[0]],unique[v[2]]-unique[v[0]])
            guard Set(v).count==3,simd_length_squared(n)>1e-16 else { throw Failure.unsupported }
            faces.append(simd_normalize(n))
            for i in 0..<3 { incident[v[i]].append(f);edges[Edge(v[i],v[(i+1)%3]),default:[]].append(f) }
        }
        var fixed=Set<Int>(),neighbours=[[Int]](repeating:[],count:unique.count)
        let smoothCos=Float(cos(25*Double.pi/180))
        for (e,fs) in edges {
            // Openings, chunk seams, non-manifold joins and sharp features stay.
            if fs.count != 2 || simd_dot(faces[fs[0]],faces[fs[1]]) < smoothCos { fixed.insert(e.a);fixed.insert(e.b) }
            neighbours[e.a].append(e.b);neighbours[e.b].append(e.a)
        }
        var proposed=unique,smoothedNormals=[SIMD3<Float>?](repeating:nil,count:unique.count)
        for i in unique.indices where !fixed.contains(i) {
            if i % 2048 == 0 { try Task.checkCancellation() }
            let ns=neighbours[i].sorted(), fs=incident[i]
            guard (3...32).contains(ns.count),!fs.isEmpty else { continue }
            let sum=fs.reduce(SIMD3<Float>.zero) { $0+faces[$1] }
            guard simd_length_squared(sum)>1e-8 else { continue }
            let n=simd_normalize(sum)
            guard fs.allSatisfy({ simd_dot(n,faces[$0])>=smoothCos }) else { continue }
            let average=ns.reduce(SIMD3<Float>.zero) { $0+unique[$1] }/Float(ns.count)
            let deviation=simd_dot(average-unique[i],n)
            // A large displacement can be a real feature. Leave it untouched.
            guard abs(deviation)<=0.012 else { continue }
            let amount=max(-maximumDisplacement,min(maximumDisplacement,deviation*0.5))
            proposed[i] += n*amount
            smoothedNormals[i]=n
        }
        // Synchronous proposals can collapse a small thin triangle. Reject all
        // participating proposals rather than change topology or invert a face.
        var rejected=Set<Int>()
        for f in faces.indices {
            if f % 2048 == 0 { try Task.checkCancellation() }
            let v=(0..<3).map { remap[Int(indices[f*3+$0])] }
            let before=simd_cross(unique[v[1]]-unique[v[0]],unique[v[2]]-unique[v[0]])
            let after=simd_cross(proposed[v[1]]-proposed[v[0]],proposed[v[2]]-proposed[v[0]])
            if simd_dot(before,after)<=0 || simd_length_squared(after)<simd_length_squared(before)*0.25 {
                rejected.formUnion(v)
            }
        }
        // Rejection is atomic for the whole part: a mixture of reverted and
        // proposed vertices could itself invert a neighbouring triangle.
        if !rejected.isEmpty { return Result(positions:positions,normals:normals,movedVertices:0) }
        var count=0
        let output=positions.indices.map { i -> SIMD3<Float> in
            let p=proposed[remap[i]];if simd_distance_squared(p,positions[i])>1e-14 { count += 1 };return p
        }
        let outputNormals=normals.map { original in original.indices.map { smoothedNormals[remap[$0]] ?? original[$0] } }
        try Task.checkCancellation()
        return Result(positions:output,normals:outputNormals,movedVertices:count)
    }
    enum Failure: Error { case budget, unsupported }
}

import Foundation
import simd
import CoreGraphics

/// Transient sensor evidence for guide visibility, not a renderable surface.
/// Opaque raw RGBA bytes keep camera pose metadata out of colour conversion.
struct ScanGuidanceDepthMap:Sendable {
    let width:Int,height:Int,bytes:[UInt8]
    init?(width:Int,height:Int,meters:[Float],confidence:[UInt8],worldToCamera:simd_float4x4,intrinsics:SIMD4<Float>) {
        guard (40...640).contains(width),(1...480).contains(height),meters.count==width*height,confidence.count==meters.count,
              (0..<4).allSatisfy({ c in (0..<4).allSatisfy({ worldToCamera[c][$0].isFinite }) }),
              intrinsics.x.isFinite,intrinsics.y.isFinite,intrinsics.x>0,intrinsics.y>0,
              intrinsics.z.isFinite,intrinsics.w.isFinite else { return nil }
        self.width=width;self.height=height
        var data=[UInt8](repeating:0,count:width*(height+1)*4)
        for i in stride(from:3,to:data.count,by:4) { data[i]=255 }
        let values=(0..<4).flatMap { c in (0..<4).map { worldToCamera[c][$0] } }+[intrinsics.x,intrinsics.y,intrinsics.z,intrinsics.w]
        for (i,value) in values.enumerated() {
            let bits=value.bitPattern,j=i*8
            data[j]=UInt8(truncatingIfNeeded:bits);data[j+1]=UInt8(truncatingIfNeeded:bits>>8)
            data[j+2]=UInt8(truncatingIfNeeded:bits>>16);data[j+4]=UInt8(truncatingIfNeeded:bits>>24)
        }
        for i in meters.indices {
            if i%1024==0 && Task.isCancelled { return nil }
            guard meters[i].isFinite,(0.18...6).contains(meters[i]),(1...2).contains(confidence[i]) else { continue }
            let mm=UInt16((meters[i]*1000).rounded()),j=(i+width)*4
            data[j]=UInt8(truncatingIfNeeded:mm);data[j+1]=UInt8(truncatingIfNeeded:mm>>8);data[j+2]=confidence[i]
        }
        bytes=data
    }
    var image:CGImage? {
        guard let provider=CGDataProvider(data:Data(bytes) as CFData) else { return nil }
        return CGImage(width:width,height:height+1,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
    }
}

struct ScanGuideLine:Equatable,Sendable {
    let a:SIMD3<Float>
    let b:SIMD3<Float>
}

/// Display-only evidence. Never enters the saved physical mesh or claims that
/// an unseen region is complete. Chunk borders are not classified as holes.
enum ScanGuidanceGeometry {
    static func creases(positions:[SIMD3<Float>],indices:[UInt32],maximumFaces:Int=20_000)throws->[ScanGuideLine] {
        let count=indices.count/3
        guard indices.count%3==0,count<=maximumFaces,indices.allSatisfy({ $0<positions.count }),
              positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return [] }
        struct Edge { let a:UInt32,b:UInt32,normal:SIMD3<Float>;var second:SIMD3<Float>?;var blocked=false }
        var edges:[UInt64:Edge]=[:]
        for face in 0..<count {
            if face%256==0 { try Task.checkCancellation() }
            let a=indices[face*3],b=indices[face*3+1],c=indices[face*3+2]
            let cross=simd_cross(positions[Int(b)]-positions[Int(a)],positions[Int(c)]-positions[Int(a)])
            guard simd_length_squared(cross)>1e-12 else { continue }
            let n=simd_normalize(cross)
            for (a,b) in [(a,b),(b,c),(c,a)] {
                let key=UInt64(min(a,b))<<32 | UInt64(max(a,b))
                if var old=edges[key] {
                    if old.second != nil { old.blocked=true } else { old.second=n };edges[key]=old
                } else { edges[key] = .init(a:a,b:b,normal:n) }
            }
        }
        var result:[ScanGuideLine]=[]
        for key in edges.keys.sorted() {
            guard result.count<2048 else { break }
            let edge=edges[key]!
            guard !edge.blocked,let second=edge.second,abs(simd_dot(edge.normal,second))<0.82 else { continue }
            let a=positions[Int(edge.a)],b=positions[Int(edge.b)]
            if simd_distance(a,b)>=0.04 { result.append(.init(a:a,b:b)) }
        }
        return result
    }
    static func rectangle(transform:simd_float4x4,width:Float,height:Float)->[ScanGuideLine] {
        guard width.isFinite,height.isFinite,width>0,height>0,width<=50,height<=6,
              (0..<4).allSatisfy({ column in (0..<4).allSatisfy({ transform[column][$0].isFinite }) }) else { return [] }
        let corners:[SIMD2<Float>]=[[-1,-1],[1,-1],[1,1],[-1,1]]
        let points=corners.map { p -> SIMD3<Float> in
            let q=transform*SIMD4(p.x*width/2,p.y*height/2,0,1);return SIMD3(q.x,q.y,q.z)
        }
        return (0..<4).map { .init(a:points[$0],b:points[($0+1)%4]) }
    }
    /// Endpoints and line direction feed camera-facing strips in the shader.
    /// A small nonzero CPU width keeps resource bounds and triangles valid;
    /// actual display width follows the screen, never alters the saved mesh.
    static func billboards(_ lines:[ScanGuideLine])->(points:[SIMD3<Float>],directions:[SIMD3<Float>],uvs:[SIMD2<Float>],indices:[UInt32]) {
        var points:[SIMD3<Float>]=[],directions:[SIMD3<Float>]=[],uvs:[SIMD2<Float>]=[],indices:[UInt32]=[]
        for line in lines.prefix(2048) {
            let d=line.b-line.a
            guard simd_length_squared(d)>1e-8,line.a.x.isFinite,line.a.y.isFinite,line.a.z.isFinite,
                  line.b.x.isFinite,line.b.y.isFinite,line.b.z.isFinite else { continue }
            let direction=simd_normalize(d),axis=abs(direction.y)<0.9 ? SIMD3<Float>(0,1,0):SIMD3<Float>(1,0,0)
            let side=simd_normalize(simd_cross(direction,axis))*0.0001,start=UInt32(points.count)
            points += [line.a-side,line.a+side,line.b-side,line.b+side]
            directions += [direction,direction,direction,direction]
            uvs += [[-1,0],[1,0],[-1,1],[1,1]]
            indices += [start,start+1,start+2,start+1,start+3,start+2]
        }
        return (points,directions,uvs,indices)
    }
}

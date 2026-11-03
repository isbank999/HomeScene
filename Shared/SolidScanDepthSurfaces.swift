import Foundation
import CoreGraphics
import ImageIO
import simd

struct SolidScanDepthSurfaceReport:Codable,Sendable {
    static let key="homesceneDepthSurfacesV1"
    let version:Int
    let original:SolidScanStatistics
    let output:SolidScanStatistics
    let sourceFrames:[UUID]
    var addedTriangles:Int { output.triangleCount-original.triangleCount }
    var isValid:Bool {
        version==1 && (1...256).contains(original.chunkCount) && (3...300_000).contains(original.vertexCount)
        && (1...500_000).contains(original.triangleCount) && (0...original.triangleCount).contains(original.colouredFaceCount)
        && (2...16).contains(sourceFrames.count) && Set(sourceFrames).count==sourceFrames.count
        && (1...8_000).contains(addedTriangles) && output.chunkCount>original.chunkCount
        && output.chunkCount<=SolidScanSnapshot.maxChunks && output.vertexCount>original.vertexCount
        && output.vertexCount<=SolidScanSnapshot.maxVertices && output.triangleCount<=SolidScanSnapshot.maxTriangles
        && output.colouredFaceCount-original.colouredFaceCount==addedTriangles
    }
    var metadata:String { ((try? JSONEncoder().encode(self)) ?? Data()).base64EncodedString() }
    static func read(_ url:URL)throws->Self? {
        let data=try SolidScanStoredArchive.rootLayerPrefix(url,maximumBytes:256_000)
        guard let text=String(data:data,encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\""),text.distance(from:start,to:end)<=8192,
              let bytes=Data(base64Encoded:String(text[start..<end])) else { throw SolidScanMeshError.encoding }
        let value=try JSONDecoder().decode(Self.self,from:bytes)
        guard value.isValid else { throw SolidScanMeshError.invalidGeometry };return value
    }
}

/// Derived additions only. The original anchor chunks stay byte-for-byte intact
/// in recovery; no mesh vertex is moved, relabelled or replaced.
struct SolidScanDepthSurfaces:Sendable {
    let original:SolidScanSnapshot
    let additions:[SolidMeshChunk]
    let report:SolidScanDepthSurfaceReport
    var combined:SolidScanSnapshot { .init(chunks:original.chunks+additions) }
    func matches(_ snapshot:SolidScanSnapshot)->Bool {
        guard report.isValid,report.original==snapshot.statistics,report.output==combined.statistics,
              snapshot.chunks.count==original.chunks.count,
              zip(snapshot.chunks,original.chunks).allSatisfy({ a,b in
                  a.id==b.id && a.transform==b.transform && a.positions==b.positions && a.indices==b.indices && a.faceColors==b.faceColors && a.faceClassifications==b.faceClassifications
              }),Set(combined.chunks.map(\.id)).count==combined.chunks.count else { return false }
        return (try? combined.validated().statistics)==report.output
    }
}

enum SolidScanDepthReconstruction {
    private enum Budget:Error { case exhausted }
    private struct View {
        let frame:ScanReferenceFrame,camera:simd_double4x4,inverse:simd_double4x4,depth:SolidScanTextureDepth
        var eye:SIMD3<Double> { SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z) }
        func supports(_ p:SIMD3<Double>)->Bool {
            guard let uv=ScanPhotoProjection.project(p,inverseCamera:inverse,frame:frame) else { return false }
            return depth.supportsDetail(u:uv.x,v:uv.y,depth:-(inverse*SIMD4(p,1)).z)
        }
    }
    private struct Triangle {
        let a:SIMD3<Double>,b:SIMD3<Double>,c:SIMD3<Double>
        var samples:[SIMD3<Double>] { [(a+b+c)/3,a,b,c,(a+b)/2,(a+c)/2,(b+c)/2] }
    }
    /// Six seconds is optional work; completed, independently supported patches
    /// survive budget exhaustion. A partially built exclusion index is never used.
    static func prepare(snapshot:SolidScanSnapshot,frames:[ScanReferenceFrame],maximumTriangles:Int=8_000,
                        maximumChecks:Int=2_000_000,maximumSeconds:Double=6)throws->SolidScanDepthSurfaces? {
        try Task.checkCancellation()
        guard maximumTriangles>0,maximumChecks>0,maximumSeconds.isFinite,maximumSeconds>0,
              frames.count<=64,Set(frames.map(\.id)).count==frames.count else { return nil }
        let snapshot=try snapshot.validated(),stats=snapshot.statistics
        guard stats.chunkCount<256,stats.vertexCount<300_000,stats.triangleCount<500_000 else { return nil }
        let deadline=ProcessInfo.processInfo.systemUptime+min(6,maximumSeconds)
        func checkTime()throws { try Task.checkCancellation();if ProcessInfo.processInfo.systemUptime>=deadline { throw Budget.exhausted } }
        var grid=Grid(),lo=SIMD3<Double>(repeating:.infinity),hi=SIMD3<Double>(repeating:-.infinity)
        do {
            for chunk in snapshot.chunks {
                try checkTime()
                let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
                let points=chunk.positions.map { p -> SIMD3<Double> in let q=matrix*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1);return SIMD3(q.x,q.y,q.z) }
                guard points.allSatisfy({ p in (0..<3).allSatisfy { p[$0].isFinite && abs(p[$0])<=10_000 } }) else { return nil }
                for p in points { lo=simd_min(lo,p);hi=simd_max(hi,p) }
                for f in 0..<(chunk.indices.count/3) {
                    if f%256==0 { try checkTime() }
                    try grid.insert(.init(a:points[Int(chunk.indices[f*3])],b:points[Int(chunk.indices[f*3+1])],c:points[Int(chunk.indices[f*3+2])]))
                }
            }
        } catch is Budget { return nil }
        let eligible=frames.filter {
            $0.isValid && $0.depth.map({ $0.width>=32 && $0.height>=24 })==true
            && SolidScanPhotoTextures.rawOrientation($0) && ScanPhotoProjection.isRigid($0.cameraTransform) && ScanPhotoProjection.validIntrinsics($0)
        }
        guard eligible.count>=2 else { return nil }
        let chosen=eligible.count<=16 ? eligible:(0..<16).map { eligible[$0*(eligible.count-1)/15] }
        var views:[View]=[]
        for frame in chosen {
            guard ProcessInfo.processInfo.systemUptime<deadline else { return nil }
            guard let depth=frame.depth.flatMap(SolidScanTextureDepth.init) else { continue }
            let camera=ScanPhotoProjection.matrix(frame.cameraTransform)!
            views.append(.init(frame:frame,camera:camera,inverse:camera.inverse,depth:depth))
        }
        var additions:[SolidMeshChunk]=[],used=Set<UUID>(),checks=0,total=0,vertices=0,ids=Set(snapshot.chunks.map(\.id))
        let limit=min(8_000,maximumTriangles,500_000-stats.triangleCount,(300_000-stats.vertexCount)/3)
        do {
            for (source,view) in views.enumerated() {
                try checkTime()
                guard total<limit,stats.chunkCount+additions.count<256 else { break }
                let alternatives=views.indices.filter { i in i != source && simd_distance(views[i].eye,view.eye)>=0.1 && simd_distance(views[i].eye,view.eye)<=2 }
                    .sorted { simd_distance_squared(views[$0].eye,view.eye)<simd_distance_squared(views[$1].eye,view.eye) }.prefix(4)
                guard !alternatives.isEmpty,let sensor=view.frame.depth else { continue }
                let width=sensor.width,height=sensor.height,k=view.frame.intrinsics
                guard width>=3,height>=3 else { continue }
                let determinant=k[0]*k[4]-k[3]*k[1]
                guard determinant>1e-6 else { continue }
                var points=[SIMD3<Double>?](repeating:nil,count:width*height)
                for y in 0..<height { for x in 0..<width {
                    guard let z=sensor.meters(x:x,y:y) else { continue }
                    let u=(Double(x)+0.5)*Double(view.frame.width)/Double(width)-k[6]
                    let v=(Double(y)+0.5)*Double(view.frame.height)/Double(height)-k[7]
                    let px=(k[4]*u-k[3]*v)*z/determinant,py=(k[1]*u-k[0]*v)*z/determinant
                    let p=view.camera*SIMD4(px,py,-z,1);points[y*width+x]=SIMD3(p.x,p.y,p.z)
                } }
                var positions:[[Float]]=[],colours:[UInt32]=[],pending:[Triangle]=[],frameUsed=Set<UUID>()
                var raster:Raster?
                var exhausted=false
                scanning: for y in 1..<(height-1) { for x in 1..<(width-1) {
                    do {
                        if x%16==0 { try checkTime() }
                        for corners in [[y*width+x,(y+1)*width+x,y*width+x+1],[y*width+x+1,(y+1)*width+x,(y+1)*width+x+1]] {
                            guard total+colours.count<limit else { break scanning }
                            guard let a=points[corners[0]],let b=points[corners[1]],let c=points[corners[2]] else { continue }
                            let triangle=Triangle(a:a,b:b,c:c)
                            guard max(simd_distance(a,b),simd_distance(a,c),simd_distance(b,c))<=0.1,
                                  simd_length_squared(simd_cross(b-a,c-a))>1e-12 else { continue }
                            let samples=triangle.samples
                            guard samples.allSatisfy({ p in (0..<3).allSatisfy { p[$0]>=lo[$0]-0.03 && p[$0]<=hi[$0]+0.03 } }) else { continue }
                            var clear=true
                            for p in samples { if try grid.covered(p,checks:&checks,maximum:maximumChecks) { clear=false;break } }
                            guard clear,samples.allSatisfy(view.supports) else { continue }
                            var witness:Int?
                            for i in alternatives {
                                checks+=7;guard checks<=maximumChecks else { throw Budget.exhausted }
                                if samples.allSatisfy(views[i].supports) { witness=i;break }
                            }
                            guard let witness,let uv=ScanPhotoProjection.project(samples[0],inverseCamera:view.inverse,frame:view.frame) else { continue }
                            if raster==nil { raster=try? Raster(view.frame) }
                            guard let colour=raster?.colour(uv) else { continue }
                            positions.append(contentsOf:[a,b,c].map { [Float($0.x),Float($0.y),Float($0.z)] });colours.append(colour);pending.append(triangle)
                            frameUsed.insert(view.frame.id);frameUsed.insert(views[witness].frame.id)
                        }
                    } catch is Budget { exhausted=true;break scanning }
                } }
                if !colours.isEmpty {
                    var id=view.frame.id;while ids.contains(id) { id=UUID() };ids.insert(id)
                    additions.append(.init(id:id,transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:positions,
                        indices:(0..<positions.count).map(UInt32.init),faceColors:colours))
                    total+=colours.count;vertices+=positions.count;used.formUnion(frameUsed)
                    // Same-frame neighbouring triangles may touch. Later frames
                    // cannot add a second layer over these completed patches.
                    for t in pending { try grid.insert(t) }
                }
                if exhausted { break }
            }
        } catch is Budget { /* Keep completed, verified patches only. */ }
        guard total>0,vertices>0 else { return nil }
        let combined=SolidScanSnapshot(chunks:snapshot.chunks+additions)
        let report=SolidScanDepthSurfaceReport(version:1,original:stats,output:combined.statistics,sourceFrames:used.sorted { $0.uuidString<$1.uuidString })
        let result=SolidScanDepthSurfaces(original:snapshot,additions:additions,report:report)
        guard result.matches(snapshot) else { return nil };return result
    }
    private struct Grid {
        private var triangles:[Triangle]=[],buckets:[SIMD3<Int>:[Int]]=[:],large:[Int]=[],entries=0
        private func cell(_ p:SIMD3<Double>)->SIMD3<Int> { SIMD3(Int(floor(p.x/0.1)),Int(floor(p.y/0.1)),Int(floor(p.z/0.1))) }
        mutating func insert(_ t:Triangle)throws {
            let low=cell(simd_min(t.a,simd_min(t.b,t.c))-SIMD3(repeating:0.04)),high=cell(simd_max(t.a,simd_max(t.b,t.c))+SIMD3(repeating:0.04))
            let dx=high.x-low.x+1,dy=high.y-low.y+1,dz=high.z-low.z+1
            let count=dx>256 || dy>256 || dz>256 ? 257:dx*dy*dz,id=triangles.count
            if count>256 { guard large.count<128 else { throw Budget.exhausted };large.append(id) }
            else {
                guard entries<=2_000_000-count else { throw Budget.exhausted };entries+=count
                for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x { buckets[SIMD3(x,y,z),default:[]].append(id) } } }
            }
            triangles.append(t)
        }
        func covered(_ p:SIMD3<Double>,checks:inout Int,maximum:Int)throws->Bool {
            for id in (buckets[cell(p)] ?? [])+large {
                checks+=1;guard checks<=maximum else { throw Budget.exhausted }
                if Self.distanceSquared(p,triangles[id])<=0.04*0.04 { return true }
            }
            return false
        }
        private static func distanceSquared(_ p:SIMD3<Double>,_ t:Triangle)->Double {
            let ab=t.b-t.a,ac=t.c-t.a,ap=p-t.a,d1=simd_dot(ab,ap),d2=simd_dot(ac,ap)
            if d1<=0 && d2<=0 { return simd_length_squared(ap) }
            let bp=p-t.b,d3=simd_dot(ab,bp),d4=simd_dot(ac,bp)
            if d3>=0 && d4<=d3 { return simd_length_squared(bp) }
            let vc=d1*d4-d3*d2
            if vc<=0 && d1>=0 && d3<=0 { return simd_length_squared(p-(t.a+ab*(d1/(d1-d3)))) }
            let cp=p-t.c,d5=simd_dot(ab,cp),d6=simd_dot(ac,cp)
            if d6>=0 && d5<=d6 { return simd_length_squared(cp) }
            let vb=d5*d2-d1*d6
            if vb<=0 && d2>=0 && d6<=0 { return simd_length_squared(p-(t.a+ac*(d2/(d2-d6)))) }
            let va=d3*d6-d5*d4
            if va<=0 && d4-d3>=0 && d5-d6>=0 { return simd_length_squared(p-(t.b+(t.c-t.b)*((d4-d3)/((d4-d3)+(d5-d6))))) }
            let normal=simd_cross(ab,ac),z=simd_dot(ap,normal)
            return z*z/simd_length_squared(normal)
        }
    }
    private struct Raster {
        let width:Int,height:Int,pixels:[UInt8]
        init(_ frame:ScanReferenceFrame)throws {
            guard let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),let space=CGColorSpace(name:CGColorSpace.sRGB) else { throw SolidScanMeshError.encoding }
            let width=image.width,height=image.height
            self.width=width;self.height=height
            var bytes=[UInt8](repeating:0,count:width*height*4)
            let success=bytes.withUnsafeMutableBytes { pointer -> Bool in
                guard let context=CGContext(data:pointer.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.draw(image,in:CGRect(x:0,y:0,width:width,height:height));return true
            }
            guard success else { throw SolidScanMeshError.encoding };pixels=bytes
        }
        func colour(_ uv:SIMD2<Double>)->UInt32 {
            let x=min(width-1,max(0,Int(uv.x*Double(width)))),y=min(height-1,max(0,Int(uv.y*Double(height)))),i=(y*width+x)*4
            return UInt32(pixels[i])<<16 | UInt32(pixels[i+1])<<8 | UInt32(pixels[i+2])
        }
    }
}

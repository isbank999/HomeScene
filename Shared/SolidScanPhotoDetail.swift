import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import simd

/// A bounded partial photograph atlas. Every stored photograph sample has its
/// own same-frame depth evidence; unknown areas keep the measured scan colour.
struct SolidScanPhotoDetailPlan:Sendable {
    static let metadataKey="homescenePhotoDetailV1"
    struct Region:Codable,Equatable,Sendable {
        let x:Int,y:Int,side:Int
        // Interior grids 9/18/36/72 share exact sample locations. Power-of-two
        // blocks in 12-pixel units keep atlas packing bounded and deterministic.
        var blockSide:Int { (side-3)/9*12 }
    }
    let snapshot:SolidScanSnapshot
    let tiles:[UUID:[Int:Int]]
    let regions:[Region]
    let side:Int
    let rgba:Data
    let observedTexels:Int
    let testedTexels:Int
    var fusedFaces=0,fusedTexels=0,fusionChangedTexels=0,fusionTestedTexels=0
    var faceCount:Int { tiles.values.reduce(0) { $0+$1.count } }
    var upgradedFaces:Int { regions.filter { $0.side>12 }.count }
    func uv(tile:Int,corner:Int)->SIMD2<Float> {
        let region=regions[tile]
        let point:SIMD2<Float>=corner==0 ? [1.5,1.5]:corner==1 ? [Float(region.side)-1.5,1.5]:[1.5,Float(region.side)-1.5]
        return SIMD2((Float(region.x)+point.x)/Float(side),1-(Float(region.y)+point.y)/Float(side))
    }
    func matches(_ other:SolidScanSnapshot)->Bool {
        guard snapshot.chunks.count==other.chunks.count,
              zip(snapshot.chunks,other.chunks).allSatisfy({ a,b in
                  a.id==b.id && a.transform==b.transform && a.positions==b.positions && a.indices==b.indices && a.faceColors==b.faceColors
              }),side>=12,side<=3072,side%12==0,(side/12).nonzeroBitCount==1,
              rgba.count==side*side*4,faceCount>0,faceCount<=32_768,regions.count==faceCount,
              observedTexels>0,testedTexels>=observedTexels,
              (0...faceCount).contains(fusedFaces),(0...observedTexels).contains(fusedTexels),
              (0...fusedTexels).contains(fusionChangedTexels),fusionTestedTexels>=fusedTexels,
              (fusedFaces==0)==(fusedTexels==0) else { return false }
        let grid=side/12
        var occupied=[Bool](repeating:false,count:grid*grid)
        for region in regions {
            guard [12,21,39,75].contains(region.side),region.x>=0,region.y>=0,region.x%12==0,region.y%12==0,
                  region.x<=side-region.blockSide,region.y<=side-region.blockSide else { return false }
            for y in region.y/12..<(region.y+region.blockSide)/12 { for x in region.x/12..<(region.x+region.blockSide)/12 {
                guard !occupied[y*grid+x] else { return false };occupied[y*grid+x]=true
            } }
        }
        let chunks=Dictionary(uniqueKeysWithValues:other.chunks.map { ($0.id,$0.indices.count/3) })
        var indices=Set<Int>()
        for (id,faces) in tiles {
            guard let count=chunks[id] else { return false }
            for (face,tile) in faces {
                guard (0..<count).contains(face),(0..<faceCount).contains(tile),indices.insert(tile).inserted else { return false }
            }
        }
        return indices.count==faceCount
    }
    var metadata:String {
        let value=["version":3,"fusedFaces":fusedFaces,"fusedTexels":fusedTexels,"fusionChangedTexels":fusionChangedTexels,"fusionTestedTexels":fusionTestedTexels,"facesWithPartialPhoto":faceCount,"observedTexels":observedTexels,"testedTexels":testedTexels,"upgradedFaces":upgradedFaces]
        return ((try? JSONSerialization.data(withJSONObject:value,options:.sortedKeys)) ?? Data()).base64EncodedString()
    }
    func writePNG(to url:URL)throws {
        try Task.checkCancellation()
        guard let provider=CGDataProvider(data:rgba as CFData),let space=CGColorSpace(name:CGColorSpace.sRGB),
              let image=CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,space:space,
                bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent),
              let destination=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw SolidScanMeshError.encoding }
        CGImageDestinationAddImage(destination,image,[kCGImagePropertyPNGDictionary:[kCGImagePropertyPNGsRGBIntent:0]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SolidScanMeshError.encoding }
        try Task.checkCancellation()
    }
}

enum SolidScanPhotoDetail {
    private struct View {
        let frame:ScanReferenceFrame,inverse:simd_double4x4,eye:SIMD3<Double>,depth:SolidScanTextureDepth,frustum:ScanPhotoProjection.Frustum
    }
    private struct Candidate {
        let chunk:UUID,face:Int,a:SIMD3<Double>,b:SIMD3<Double>,c:SIMD3<Double>,colour:UInt32
        let views:[Int],projectedEdge:Double
    }
    /// First keep the previous bounded 12px pass. Then use a separate small
    /// refinement window; unfinished upgrades never replace its completed tiles.
    static func prepare(snapshot:SolidScanSnapshot,frames:[ScanReferenceFrame],excluding:[UUID:Set<Int>]=[:],
                        maximumChecks:Int=4_000_000,maximumSamples:Int=6_000_000,maximumSeconds:Double=30,
                        maximumRefinementSeconds:Double=6,captureBase:((SolidScanPhotoDetailPlan)throws->Void)?=nil,
                        maximumFusionSeconds:Double=4,maximumFusionSamples:Int=500_000,
                        captureUnfused:((SolidScanPhotoDetailPlan)throws->Void)?=nil)throws->SolidScanPhotoDetailPlan? {
        try Task.checkCancellation()
        guard maximumChecks>0,maximumSamples>0,maximumSeconds.isFinite,maximumSeconds>0,
              maximumRefinementSeconds.isFinite,maximumRefinementSeconds>=0,maximumFusionSeconds.isFinite,maximumFusionSeconds>=0,maximumFusionSamples>=0,
              frames.count<=ScanTextureBuffer.maximumFrames,Set(frames.map(\.id)).count==frames.count else { return nil }
        let snapshot=try snapshot.validated(),start=ProcessInfo.processInfo.systemUptime
        let deadline=start+min(30,maximumSeconds),baseDeadline=min(deadline,start+20)
        let selectionDeadline=start+min(20,maximumSeconds)*0.45
        var views:[View]=[]
        for frame in frames where frame.isValid && SolidScanPhotoTextures.rawOrientation(frame)
            && ScanPhotoProjection.isRigid(frame.cameraTransform) && ScanPhotoProjection.validIntrinsics(frame) {
            guard ProcessInfo.processInfo.systemUptime<selectionDeadline else { break }
            guard let depth=frame.depth.flatMap(SolidScanTextureDepth.init),let frustum=ScanPhotoProjection.Frustum(frame:frame) else { continue }
            let matrix=ScanPhotoProjection.matrix(frame.cameraTransform)!
            views.append(.init(frame:frame,inverse:matrix.inverse,eye:SIMD3(matrix.columns.3.x,matrix.columns.3.y,matrix.columns.3.z),depth:depth,frustum:frustum))
        }
        guard !views.isEmpty else { return nil }
        var candidates:[Candidate]=[],checks=0
        selecting: for chunk in snapshot.chunks {
            let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            let points=chunk.positions.map { p -> SIMD3<Double> in
                let q=matrix*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1);return SIMD3(q.x,q.y,q.z)
            }
            var low=SIMD3<Double>(repeating:.infinity),high=SIMD3<Double>(repeating:-.infinity)
            for p in points { low=simd_min(low,p);high=simd_max(high,p) }
            let active=views.indices.filter { views[$0].frustum.intersects(low:low,high:high) }
            guard !active.isEmpty else { continue }
            for face in 0..<(chunk.indices.count/3) where !(excluding[chunk.id]?.contains(face) ?? false) {
                if face%128==0 { try Task.checkCancellation() }
                guard candidates.count<32_768,ProcessInfo.processInfo.systemUptime<selectionDeadline else { break selecting }
                let a=points[Int(chunk.indices[face*3])],b=points[Int(chunk.indices[face*3+1])],c=points[Int(chunk.indices[face*3+2])]
                let normal=simd_cross(b-a,c-a),length=simd_length(normal),center=(a+b+c)/3
                guard length>1e-10 else { continue }
                let samples=[center,(a+b)/2,(b+c)/2,(a+c)/2,a,b,c]
                var ranking:[(index:Int,score:Double,edge:Double)]=[]
                for index in active {
                    let view=views[index]
                    checks+=1
                    guard checks<=maximumChecks else { break selecting }
                    let toward=view.eye-center,distance=simd_length(toward)
                    guard distance>0.18,abs(simd_dot(normal/length,toward/distance))>=0.35 else { continue }
                    guard view.frustum.intersects(a,b,c) else { continue }
                    var supported=0
                    for p in samples {
                        if let uv=ScanPhotoProjection.project(p,inverseCamera:view.inverse,frame:view.frame),
                           view.depth.supportsDetail(u:uv.x,v:uv.y,depth:-(view.inverse*SIMD4(p,1)).z) { supported+=1 }
                    }
                    guard supported>0 else { continue }
                    let z = -(view.inverse*SIMD4(center,1)).z
                    guard z>0.18 else { continue }
                    let density=view.frame.intrinsics[0]*view.frame.intrinsics[4]/(z*z)
                    let edge=max(simd_length(b-a),simd_length(c-a))*sqrt(density)
                    ranking.append((index,Double(supported)*density,edge))
                }
                guard !ranking.isEmpty else { continue }
                let ranked=ranking.sorted { $0.score==$1.score ? $0.index<$1.index:$0.score>$1.score }
                let selected=Array(ranked.prefix(3))
                let colour=chunk.faceColors.isEmpty || chunk.faceColors[face]==UInt32.max ? UInt32(0x999999):chunk.faceColors[face]
                candidates.append(.init(chunk:chunk.id,face:face,a:a,b:b,c:c,colour:colour,views:selected.map(\.index),projectedEdge:selected[0].edge))
            }
        }
        guard !candidates.isEmpty else { return nil }
        var pixels=candidates.map { [UInt32](repeating:$0.colour,count:144) }
        var observed=candidates.map { _ in [Bool](repeating:false,count:144) },samples=0
        let sizes=[Int](repeating:12,count:candidates.count)
        _=try bake(candidates:candidates,views:views,sizes:sizes,pixels:&pixels,observed:&observed,samples:&samples,
                   maximumSamples:min(4_000_000,maximumSamples),deadline:baseDeadline)
        let baseCore=core(12)
        let accepted=candidates.indices.filter { index in baseCore.contains { observed[index][$0] } }
        guard !accepted.isEmpty else { return nil }
        if let captureBase {
            try captureBase(assemble(snapshot:snapshot,candidates:candidates,accepted:accepted,sizes:sizes,pixels:pixels,observed:observed))
        }
        var finalSizes=sizes
        let refinementDeadline=min(deadline,ProcessInfo.processInfo.systemUptime+min(6,maximumRefinementSeconds))
        if maximumRefinementSeconds>0,samples<maximumSamples,ProcessInfo.processInfo.systemUptime<refinementDeadline {
            var chosen:[Int]=[],newSizes:[Int]=[],extra=0
            for index in accepted.sorted(by:{ candidates[$0].projectedEdge==candidates[$1].projectedEdge ? $0<$1:candidates[$0].projectedEdge>candidates[$1].projectedEdge }) {
                let edge=candidates[index].projectedEdge
                guard edge>9 else { continue }
                let size=[21,39,75].first(where:{ Double($0-3)>=edge }) ?? 75
                let block=(size-3)/9*12,additional=block*block-144
                guard extra<=1_000_000-additional else { continue }
                extra+=additional;chosen.append(index);newSizes.append(size)
            }
            if !chosen.isEmpty {
                let selected=chosen.map { candidates[$0] }
                var fine=chosen.enumerated().map { offset,index in [UInt32](repeating:candidates[index].colour,count:newSizes[offset]*newSizes[offset]) }
                var seen=newSizes.map { [Bool](repeating:false,count:$0*$0) }
                // Reuse only exact same 3D sample positions, never interpolate
                // observed colour into a new pixel without its own depth test.
                for (offset,index) in chosen.enumerated() {
                    let factor=(newSizes[offset]-3)/9
                    for p in baseCore where observed[index][p] {
                        let x=1+(p%12-1)*factor,y=1+(p/12-1)*factor,to=y*newSizes[offset]+x
                        fine[offset][to]=pixels[index][p];seen[offset][to]=true
                    }
                }
                let fineLimit=min(maximumSamples,samples+2_000_000)
                let completed=try bake(candidates:selected,views:views,sizes:newSizes,pixels:&fine,observed:&seen,samples:&samples,
                    maximumSamples:fineLimit,deadline:refinementDeadline)
                for (offset,index) in chosen.enumerated() where completed[offset] {
                    let area=core(newSizes[offset]),count=area.reduce(0) { $0+(seen[offset][$1] ? 1:0) }
                    let oldCount=baseCore.reduce(0) { $0+(observed[index][$1] ? 1:0) }
                    guard Double(count)/Double(area.count)+0.05>=Double(oldCount)/Double(baseCore.count) else { continue }
                    pixels[index]=fine[offset];observed[index]=seen[offset];finalSizes[index]=newSizes[offset]
                }
            }
        }
        if let captureUnfused {
            try captureUnfused(assemble(snapshot:snapshot,candidates:candidates,accepted:accepted,sizes:finalSizes,pixels:pixels,observed:observed))
        }
        let fusion=try fuse(candidates:candidates,views:views,accepted:accepted,sizes:finalSizes,pixels:&pixels,observed:observed,
            maximumSamples:min(500_000,maximumFusionSamples),deadline:min(deadline,ProcessInfo.processInfo.systemUptime+min(4,maximumFusionSeconds)))
        var result=try assemble(snapshot:snapshot,candidates:candidates,accepted:accepted,sizes:finalSizes,pixels:pixels,observed:observed)
        result.fusedFaces=fusion.faces;result.fusedTexels=fusion.texels;result.fusionChangedTexels=fusion.changed;result.fusionTestedTexels=fusion.tested
        return result
    }
    private struct FusionCount { var faces=0,texels=0,changed=0,tested=0 }
    /// Flat, colour-consistent, independently observed texels only. Each tile
    /// completes all of its sources before replacing pixels; interrupted tiles
    /// keep the previous complete atlas. At most three decoded RGB frames live.
    private static func fuse(candidates:[Candidate],views:[View],accepted:[Int],sizes:[Int],pixels:inout [[UInt32]],observed:[[Bool]],
                             maximumSamples:Int,deadline:Double)throws->FusionCount {
        var result=FusionCount(),cache:[Int:Raster]=[:],lru:[Int]=[]
        guard maximumSamples>0,ProcessInfo.processInfo.systemUptime<deadline else { return result }
        let order=accepted.sorted { a,b in
            let x=candidates[a].views,y=candidates[b].views
            return x==y ? a<b:x.lexicographicallyPrecedes(y)
        }
        for index in order {
            try Task.checkCancellation()
            guard result.tested<maximumSamples,ProcessInfo.processInfo.systemUptime<deadline else { break }
            let value=candidates[index],sources=value.views,size=sizes[index]
            guard sources.contains(where:{ i in sources.contains { j in i != j && (0.05...2).contains(simd_distance(views[i].eye,views[j].eye)) } }) else { continue }
            let normal=simd_normalize(simd_cross(value.b-value.a,value.c-value.a))
            var sums=[SIMD4<Double>](repeating:.zero,count:size*size)
            var first=[Int16](repeating:-1,count:size*size),independent=[Bool](repeating:false,count:size*size),veto=[Bool](repeating:false,count:size*size)
            for source in sources {
                if cache[source]==nil {
                    if lru.count>=3 { cache.removeValue(forKey:lru.removeFirst()) }
                    cache[source]=try? Raster(views[source].frame)
                }
                lru.removeAll { $0==source };if cache[source] != nil { lru.append(source) }
                guard let raster=cache[source] else { continue }
                let view=views[source]
                for y in 0..<size { for x in 0..<size {
                    let offset=y*size+x
                    guard observed[index][offset],!veto[offset] else { continue }
                    guard result.tested<maximumSamples,ProcessInfo.processInfo.systemUptime<deadline else { return result }
                    result.tested+=1
                    if result.tested%128==0 { try Task.checkCancellation() }
                    var u=min(1,max(0,Double(x-1)/Double(size-3))),v=min(1,max(0,Double(y-1)/Double(size-3)))
                    if u+v>1 { let correction=(u+v-1)/2;u-=correction;v-=correction }
                    let p=value.a+(value.b-value.a)*u+(value.c-value.a)*v
                    guard let uv=ScanPhotoProjection.project(p,inverseCamera:view.inverse,frame:view.frame) else { continue }
                    let z = -(view.inverse*SIMD4(p,1)).z
                    guard view.depth.supportsDetail(u:uv.x,v:uv.y,depth:z) else { continue }
                    let colour=raster.colour(uv),baseline=pixels[index][offset]
                    // Disagreement/edge in even one selected observation vetoes
                    // blending, retaining the sharp original rather than ghosting.
                    guard compatible(colour,baseline),raster.isFlat(uv) else { veto[offset]=true;continue }
                    if first[offset]>=0 {
                        let distance=simd_distance(views[Int(first[offset])].eye,view.eye)
                        guard (0.05...2).contains(distance) else { continue }
                        independent[offset]=true
                    } else { first[offset]=Int16(source) }
                    let toward=view.eye-p,incidence=abs(simd_dot(normal,simd_normalize(toward)))
                    let border=min(uv.x,1-uv.x,uv.y,1-uv.y),t=min(1,max(0,border/0.15))
                    let weight=incidence*incidence*view.frame.intrinsics[0]*view.frame.intrinsics[4]/(z*z)*t*t*(3-2*t)
                        * view.depth.fusionFeather(u:uv.x,v:uv.y,depth:z)
                    guard weight.isFinite,weight>0 else { continue }
                    let rgb=linear(colour);sums[offset]+=SIMD4(rgb*weight,weight)
                } }
            }
            var revised=pixels[index],count=0,changed=0
            for y in 0..<size { for x in 0..<size {
                let offset=y*size+x,total=sums[offset]
                guard !veto[offset],independent[offset],total.w>0 else { continue }
                let colour=encoded(SIMD3(total.x,total.y,total.z)/total.w)
                revised[offset]=colour
                if x>=1,y>=1,x+y<=size-1 {
                    count+=1;if colour != pixels[index][offset] { changed+=1 }
                }
            } }
            if count>0 { pixels[index]=revised;result.faces+=1;result.texels+=count;result.changed+=changed }
        }
        return result
    }
    private static func compatible(_ a:UInt32,_ b:UInt32)->Bool {
        [0,8,16].allSatisfy { abs(Int((a>>$0)&255)-Int((b>>$0)&255))<=18 }
    }
    private static let linearValues:[Double]=(0...255).map { i in
        let v=Double(i)/255;return v<=0.04045 ? v/12.92:pow((v+0.055)/1.055,2.4)
    }
    private static func linear(_ rgb:UInt32)->SIMD3<Double> {
        SIMD3(linearValues[Int((rgb>>16)&255)],linearValues[Int((rgb>>8)&255)],linearValues[Int(rgb&255)])
    }
    private static func encoded(_ rgb:SIMD3<Double>)->UInt32 {
        func byte(_ x:Double)->UInt32 { let v=min(1,max(0,x));return UInt32(min(255,max(0,Int(((v<=0.0031308 ? v*12.92:1.055*pow(v,1/2.4)-0.055)*255).rounded())))) }
        return byte(rgb.x)<<16 | byte(rgb.y)<<8 | byte(rgb.z)
    }
    private static func assemble(snapshot:SolidScanSnapshot,candidates:[Candidate],accepted:[Int],sizes:[Int],pixels:[[UInt32]],observed:[[Bool]])throws->SolidScanPhotoDetailPlan {
        let packed=try pack(accepted.map { sizes[$0] })
        var rgba=Data(count:packed.side*packed.side*4),tiles:[UUID:[Int:Int]]=[:],observedCount=0,testedCount=0
        for (tile,index) in accepted.enumerated() {
            if tile%128==0 { try Task.checkCancellation() }
            let candidate=candidates[index],region=packed.regions[tile],size=region.side
            tiles[candidate.chunk,default:[:]][candidate.face]=tile
            for y in 0..<region.blockSide { for x in 0..<region.blockSide {
                let offset=min(y,size-1)*size+min(x,size-1),colour=pixels[index][offset],to=((region.y+y)*packed.side+region.x+x)*4
                rgba[to]=UInt8((colour>>16)&255);rgba[to+1]=UInt8((colour>>8)&255);rgba[to+2]=UInt8(colour&255);rgba[to+3]=255
            } }
            for offset in core(size) { testedCount+=1;if observed[index][offset] { observedCount+=1 } }
        }
        guard observedCount>0 else { throw SolidScanMeshError.empty }
        return .init(snapshot:snapshot,tiles:tiles,regions:packed.regions,side:packed.side,rgba:rgba,observedTexels:observedCount,testedTexels:testedCount)
    }
    private static func core(_ side:Int)->[Int] {
        (0..<(side*side)).filter { p in let x=p%side,y=p/side;return x>=1 && y>=1 && x+y<=side-1 }
    }
    private static func bake(candidates:[Candidate],views:[View],sizes:[Int],pixels:inout [[UInt32]],observed:inout [[Bool]],
                             samples:inout Int,maximumSamples:Int,deadline:Double)throws->[Bool] {
        var completed=[Bool](repeating:false,count:candidates.count)
        for rank in 0..<3 { for (source,view) in views.enumerated() {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime<deadline else { return completed }
            let assigned=candidates.indices.filter { candidates[$0].views.indices.contains(rank) && candidates[$0].views[rank]==source }
            guard !assigned.isEmpty,let raster=try? Raster(view.frame) else { continue }
            for index in assigned {
                let value=candidates[index],size=sizes[index]
                for y in 0..<size { for x in 0..<size {
                    let offset=y*size+x
                    if observed[index][offset] { continue }
                    if samples%256==0 { try Task.checkCancellation() }
                    guard samples<maximumSamples,ProcessInfo.processInfo.systemUptime<deadline else { return completed }
                    samples+=1
                    var u=min(1,max(0,Double(x-1)/Double(size-3))),v=min(1,max(0,Double(y-1)/Double(size-3)))
                    if u+v>1 { let correction=(u+v-1)/2;u-=correction;v-=correction }
                    let p=value.a+(value.b-value.a)*u+(value.c-value.a)*v
                    guard let uv=ScanPhotoProjection.project(p,inverseCamera:view.inverse,frame:view.frame),
                          view.depth.supportsDetail(u:uv.x,v:uv.y,depth:-(view.inverse*SIMD4(p,1)).z) else { continue }
                    pixels[index][offset]=raster.colour(uv);observed[index][offset]=true
                } }
                if rank==0 { completed[index]=true }
            }
        } }
        return completed
    }
    /// Power-of-two square subdivision. Capacity depends on total block area;
    /// mixed resolutions cannot overlap or leave an unbounded packing search.
    static func pack(_ sizes:[Int])throws->(side:Int,regions:[SolidScanPhotoDetailPlan.Region]) {
        guard !sizes.isEmpty,sizes.count<=32_768,sizes.allSatisfy({ [12,21,39,75].contains($0) }) else { throw SolidScanMeshError.limit }
        let units=sizes.map { ($0-3)/9 },area=units.reduce(0) { $0+$1*$1 }
        var grid=1
        while grid*grid<area { grid*=2 }
        guard grid<=256 else { throw SolidScanMeshError.limit }
        var free:[Int:[SIMD2<Int>]]=[grid:[.zero]]
        var result=sizes.map { SolidScanPhotoDetailPlan.Region(x:0,y:0,side:$0) }
        for i in sizes.indices.sorted(by:{ units[$0]==units[$1] ? $0<$1:units[$0]>units[$1] }) {
            try Task.checkCancellation()
            var size=units[i]
            while free[size]?.isEmpty != false { size*=2;guard size<=grid else { throw SolidScanMeshError.limit } }
            let point=free[size]!.removeLast()
            while size>units[i] {
                size/=2;free[size,default:[]].append(contentsOf:[SIMD2(point.x+size,point.y),SIMD2(point.x,point.y+size),SIMD2(point.x+size,point.y+size)])
            }
            result[i] = .init(x:point.x*12,y:point.y*12,side:sizes[i])
        }
        return (grid*12,result)
    }
    private struct Raster {
        let width:Int,height:Int,pixels:[UInt8]
        init(_ frame:ScanReferenceFrame)throws {
            guard let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),
                  let space=CGColorSpace(name:CGColorSpace.sRGB) else { throw SolidScanMeshError.encoding }
            let width=image.width,height=image.height
            self.width=width;self.height=height
            var bytes=[UInt8](repeating:0,count:width*height*4)
            let success=bytes.withUnsafeMutableBytes { pointer -> Bool in
                guard let context=CGContext(data:pointer.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:space,
                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.draw(image,in:CGRect(x:0,y:0,width:width,height:height));return true
            }
            guard success else { throw SolidScanMeshError.encoding };pixels=bytes
        }
        func isFlat(_ uv:SIMD2<Double>)->Bool {
            guard width>=3,height>=3 else { return false }
            let x=min(width-2,max(1,Int(uv.x*Double(width)))),y=min(height-2,max(1,Int(uv.y*Double(height))))
            let centre=(y*width+x)*4
            for (dx,dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
                let p=((y+dy)*width+x+dx)*4
                for c in 0..<3 where abs(Int(pixels[p+c])-Int(pixels[centre+c]))>24 { return false }
            }
            return true
        }
        func colour(_ uv:SIMD2<Double>)->UInt32 {
            let x=min(width-1,max(0,Int(uv.x*Double(width)))),y=min(height-1,max(0,Int(uv.y*Double(height)))),i=(y*width+x)*4
            return UInt32(pixels[i])<<16 | UInt32(pixels[i+1])<<8 | UInt32(pixels[i+2])
        }
    }
}

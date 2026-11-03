import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import simd

struct SolidScanPhotoTextureReport:Codable,Equatable,Sendable {
    static let key="homescenePhotoTexturesV1"
    let version:Int
    let triangles:Int
    let photoTriangles:Int
    let photoFrames:Int
    var isValid:Bool {
        version==1 && (1...SolidScanSnapshot.maxTriangles).contains(triangles)
        && (1...triangles).contains(photoTriangles) && (1...20).contains(photoFrames)
    }
    var metadata:String? {
        guard isValid,let data=try? JSONEncoder().encode(self) else { return nil }
        return data.base64EncodedString()
    }
    static func read(modelURL:URL)throws->Self? {
        let prefix=try SolidScanStoredArchive.rootLayerPrefix(modelURL,maximumBytes:256_000)
        return read(prefix:prefix)
    }
    static func read(prefix:Data)->Self? {
        guard let text=String(data:prefix,encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound,
              let end=text[start...].firstIndex(of:"\"") else { return nil }
        let encoded=String(text[start..<end])
        guard encoded.utf8.count<=1024,let data=Data(base64Encoded:encoded),
              let report=try? JSONDecoder().decode(Self.self,from:data),report.isValid else { return nil }
        return report
    }
}

/// Cache the five observed depths once. Comparing their minimum and maximum
/// preserves the original cross-pixel test exactly, including unknown borders.
struct SolidScanTextureDepth {
    let width:Int,height:Int
    private let ranges:[SIMD2<Double>]
    private let detail:[SIMD3<Double>]
    init?(_ depth:ScanReferenceDepth) {
        guard depth.isValid else { return nil }
        width=depth.width;height=depth.height
        var ranges=[SIMD2<Double>](repeating:.zero,count:width*height)
        var measured=[Double](repeating:0,count:width*height)
        depth.millimeters.withUnsafeBytes { raw in
            let bytes=raw.bindMemory(to:UInt8.self)
            for i in measured.indices {
                let mm=UInt16(bytes[i*2]) | UInt16(bytes[i*2+1])<<8
                if (180...6000).contains(mm) { measured[i]=Double(mm)/1000 }
            }
        }
        var detail=[SIMD3<Double>](repeating:.zero,count:width*height)
        for y in 0..<height { for x in 0..<width {
            var low=Double.infinity,high=0.0,known=true
            for (dx,dy) in [(0,0),(-1,0),(1,0),(0,-1),(0,1)] {
                let px=x+dx,py=y+dy
                guard px>=0,px<width,py>=0,py<height else { known=false;continue }
                let value=measured[py*width+px]
                guard value>0 else { known=false;continue }
                low=min(low,value);high=max(high,value)
            }
            if known { ranges[y*width+x]=SIMD2(low,high) }
            if measured[y*width+x]>0 { detail[y*width+x]=SIMD3(measured[y*width+x],low,high) }
        } }
        self.ranges=ranges;self.detail=detail
    }
    func supports(u:Double,v:Double,depth:Double)->Bool {
        guard u.isFinite,v.isFinite,depth.isFinite,(0...1).contains(u),(0...1).contains(v),
              (0.18...6).contains(depth) else { return false }
        let x=Int(u*Double(width)),y=Int(v*Double(height))
        guard x<width,y<height else { return false }
        let range=ranges[y*width+x],tolerance=max(0.035,depth*0.015)
        return range.x>0 && max(abs(range.x-depth),abs(range.y-depth))<=tolerance
    }
    /// Even one measured centre protects a surface; unknown neighbours and
    /// foreground edges must not weaken this conservative veto.
    func observesSurface(u:Double,v:Double,depth:Double)->Bool {
        guard u.isFinite,v.isFinite,depth.isFinite,(0...1).contains(u),(0...1).contains(v),
              (0.18...6).contains(depth) else { return false }
        let x=Int(u*Double(width)),y=Int(v*Double(height))
        guard x<width,y<height else { return false }
        let value=detail[y*width+x].x
        return value>0 && abs(value-depth)<=max(0.035,depth*0.015)
    }
    /// All five pixels must be measured BEHIND the candidate. A closer object,
    /// an unknown pixel or a depth edge is never evidence for deleting it.
    func observesFreeSpace(u:Double,v:Double,depth:Double)->Bool {
        guard u.isFinite,v.isFinite,depth.isFinite,(0.04...0.96).contains(u),(0.04...0.96).contains(v),
              (0.18...6).contains(depth) else { return false }
        let x=Int(u*Double(width)),y=Int(v*Double(height))
        guard x<width,y<height else { return false }
        let range=ranges[y*width+x],margin=max(0.08,depth*0.04)
        return range.x>depth+margin && range.y-range.x<=max(0.06,range.x*0.02)
    }
    /// Feather near measured depth support boundaries, without ever admitting
    /// a texel that failed its own depth test. This only changes blend weights.
    func fusionFeather(u:Double,v:Double,depth:Double)->Double {
        for radius in 1...2 {
            for (dx,dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
                if !supportsDetail(u:u+Double(dx*radius)/Double(width),v:v+Double(dy*radius)/Double(height),depth:depth) {
                    return Double(radius)/3
                }
            }
        }
        return 1
    }
    /// A single baked texel, unlike a whole-photo triangle, needs evidence for
    /// its own pixel. Missing neighbours never become inferred observations.
    /// Any known depth discontinuity still erodes the silhouette in both
    /// directions; RGB and LiDAR pixels have different footprints at that edge.
    func supportsDetail(u:Double,v:Double,depth:Double)->Bool {
        guard u.isFinite,v.isFinite,depth.isFinite,(0...1).contains(u),(0...1).contains(v),
              (0.18...6).contains(depth) else { return false }
        let x=Int(u*Double(width)),y=Int(v*Double(height))
        guard x<width,y<height else { return false }
        let value=detail[y*width+x],tolerance=max(0.035,depth*0.015)
        return value.x>0 && abs(value.x-depth)<=tolerance && value.y>=depth-tolerance && value.z<=depth+tolerance
    }
}

/// A temporary projection map. The stored raw coordinates, normals, triangles,
/// observed colour atlas and semantic JSON remain unchanged.
struct SolidScanPhotoTexturePlan:Sendable {
    struct Face:Codable,Sendable {
        var source:Int16 = -1
        var a=SIMD2<Float>.zero,b=SIMD2<Float>.zero,c=SIMD2<Float>.zero
    }
    let snapshot:SolidScanSnapshot
    let sources:[ScanReferenceFrame]
    let faces:[UUID:[Face]]
    let report:SolidScanPhotoTextureReport
    var usedSources:[Int] {
        var used=Set<Int>()
        for values in faces.values { for value in values where value.source>=0 { used.insert(Int(value.source)) } }
        return used.sorted()
    }
    func matches(_ other:SolidScanSnapshot)->Bool {
        guard report.isValid,snapshot.chunks.count==other.chunks.count,faces.count==other.chunks.count,
              (1...20).contains(sources.count),sources.allSatisfy(\.isValid) else { return false }
        var total=0,photos=0,used=Set<Int>()
        func validUV(_ uv:SIMD2<Float>)->Bool { uv.x.isFinite && uv.y.isFinite && (0...1).contains(uv.x) && (0...1).contains(uv.y) }
        for (a,b) in zip(snapshot.chunks,other.chunks) {
            guard a.id==b.id,a.transform==b.transform,a.positions==b.positions,a.indices==b.indices,
                  let values=faces[b.id],values.count==b.indices.count/3 else { return false }
            total+=values.count
            for value in values {
                guard value.source>=(-1),Int(value.source)<sources.count else { return false }
                if value.source>=0 {
                    guard validUV(value.a),validUV(value.b),validUV(value.c) else { return false }
                    photos+=1;used.insert(Int(value.source))
                }
            }
        }
        return total==report.triangles && photos==report.photoTriangles && used.count==report.photoFrames
    }
}

enum SolidScanPhotoTextures {
    /// Build the bounded eight-view base, then supplement uncovered faces.
    /// Reports count actual accepted faces, never full room coverage.
    static func prepare(snapshot:SolidScanSnapshot,frames:[ScanReferenceFrame],maximumChecks:Int=4_000_000,
                        maximumDepthChecks:Int=2_000_000,includeAdditionalViews:Bool=true)throws->SolidScanPhotoTexturePlan? {
        try Task.checkCancellation()
        let started=ProcessInfo.processInfo.systemUptime
        let analysisSeconds=frames.contains(where:{ $0.textureKeyframe==true }) ? 12.0:6.0
        let snapshot=try snapshot.validated()
        guard frames.count<=ScanTextureBuffer.maximumFrames,Set(frames.map(\.id)).count==frames.count else { return nil }
        let eligible=frames.filter { frame in
            frame.isValid && frame.depth != nil && ScanPhotoProjection.isRigid(frame.cameraTransform)
            && ScanPhotoProjection.validIntrinsics(frame) && rawOrientation(frame)
        }
        var valid:[ScanReferenceFrame]=[]
        for frame in eligible {
            // Different IDs/timestamps may still contain the exact same sensor
            // observation. Keep the original capture list; avoid duplicate work.
            if valid.contains(where:{ $0.cameraTransform==frame.cameraTransform && $0.intrinsics==frame.intrinsics
                && $0.width==frame.width && $0.height==frame.height && $0.digest==frame.digest && $0.depth==frame.depth }) { continue }
            valid.append(frame)
        }
        guard !valid.isEmpty else { return nil }
        let deadline=started+analysisSeconds
        // Prefer actual depth-supported coverage over time spacing. Keep spare
        // views as alternatives: sparse samples cannot prove a whole face clear.
        guard let sources=try selectSources(snapshot:snapshot,frames:valid,deadline:deadline),!sources.isEmpty else { return nil }
        let depths=sources.map { SolidScanTextureDepth($0.depth!)! }
        var result=Dictionary(uniqueKeysWithValues:snapshot.chunks.map { ($0.id,[SolidScanPhotoTexturePlan.Face](repeating:.init(),count:$0.indices.count/3)) })
        var checks=0,depthChecks=0,photos=0
        var used=Set<Int>()
        for chunk in snapshot.chunks {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime<deadline else { break }
            let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            let world=chunk.positions.map { p -> SIMD3<Double> in
                let q=matrix*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1)
                return SIMD3(q.x,q.y,q.z)
            }
            let faceCount=chunk.indices.count/3
            var scores=[Float](repeating:0,count:faceCount*sources.count)
            var best=[Double](repeating:0,count:faceCount)
            evaluating: for (source,frame) in sources.enumerated() {
                let camera=ScanPhotoProjection.matrix(frame.cameraTransform)!,inverse=camera.inverse,depth=depths[source]
                let eye=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
                for face in 0..<faceCount {
                    checks+=1
                    if checks%256==0 { try Task.checkCancellation() }
                    guard checks<=maximumChecks,ProcessInfo.processInfo.systemUptime<deadline else { break evaluating }
                    let a=world[Int(chunk.indices[face*3])],b=world[Int(chunk.indices[face*3+1])],c=world[Int(chunk.indices[face*3+2])]
                    let center=(a+b+c)/3,cross=simd_cross(b-a,c-a),area=simd_length(cross)/2,toward=eye-center,distance=simd_length(toward)
                    guard area>1e-10,distance>0.18,abs(simd_dot(cross/(area*2),toward/distance))>=0.35,
                          let ua=ScanPhotoProjection.project(a,inverseCamera:inverse,frame:frame),
                          let ub=ScanPhotoProjection.project(b,inverseCamera:inverse,frame:frame),
                          let uc=ScanPhotoProjection.project(c,inverseCamera:inverse,frame:frame) else { continue }
                    let za = -(inverse*SIMD4(a,1)).z,zb = -(inverse*SIMD4(b,1)).z,zc = -(inverse*SIMD4(c,1)).z
                    let lo=min(za,min(zb,zc)),hi=max(za,max(zb,zc))
                    // Large projective distortion requires subdivision/fusion,
                    // not stretching a flat photo over a strongly slanted face.
                    guard hi<=6,hi-lo<=lo*0.10 else { continue }
                    let projectedArea=abs(cross2(ub-ua,uc-ua))*Double(frame.width*frame.height)/2
                    // A near-best valid view may remove an adjacent photo seam.
                    // Never admit an occluded or substantially coarser image.
                    guard projectedArea>=1,projectedArea>=best[face]*0.85 else { continue }
                    guard supported([a,b,c,(a+b)/2,(b+c)/2,(a+c)/2,center],inverse:inverse,frame:frame,depth:depth,checks:&depthChecks,limit:maximumDepthChecks) else {
                        if depthChecks>maximumDepthChecks { break evaluating };continue
                    }
                    // Inspect every covered depth-pixel centre, including the
                    // triangle interior: vertex-only tests miss foreground holes.
                    guard interior(ua,ub,uc,za,zb,zc,depth:depth,checks:&depthChecks,limit:maximumDepthChecks) else {
                        if depthChecks>maximumDepthChecks { break evaluating };continue
                    }
                    scores[source*faceCount+face]=Float(projectedArea)
                    best[face]=max(best[face],projectedArea)
                }
            }
            let labels=try SolidScanTextureCoherence.select(indices:chunk.indices,positions:world,scores:scores,
                sourceCount:sources.count,deadline:min(deadline,ProcessInfo.processInfo.systemUptime+0.4))
            var values=[SolidScanPhotoTexturePlan.Face](repeating:.init(),count:faceCount)
            let inverses=sources.map { ScanPhotoProjection.matrix($0.cameraTransform)!.inverse }
            for face in 0..<faceCount where labels[face]>=0 {
                if face%256==0 { try Task.checkCancellation() }
                let source=labels[face],frame=sources[source],inverse=inverses[source]
                let points=(0..<3).map { world[Int(chunk.indices[face*3+$0])] }
                guard let a=ScanPhotoProjection.project(points[0],inverseCamera:inverse,frame:frame),
                      let b=ScanPhotoProjection.project(points[1],inverseCamera:inverse,frame:frame),
                      let c=ScanPhotoProjection.project(points[2],inverseCamera:inverse,frame:frame) else { return nil }
                values[face] = .init(source:Int16(source),a:SIMD2(Float(a.x),Float(1-a.y)),b:SIMD2(Float(b.x),Float(1-b.y)),c:SIMD2(Float(c.x),Float(1-c.y)))
            }
            for value in values where value.source>=0 { photos+=1;used.insert(Int(value.source)) }
            result[chunk.id]=values
            if checks>=maximumChecks || depthChecks>=maximumDepthChecks { break }
        }
        try Task.checkCancellation()
        guard photos>0 else { return nil }
        let base=SolidScanPhotoTexturePlan(snapshot:snapshot,sources:sources,faces:result,report:.init(version:1,triangles:snapshot.statistics.triangleCount,photoTriangles:photos,photoFrames:used.count))
        guard includeAdditionalViews else { return base }
        return try supplement(base,frames:valid)
    }
    /// Preserve every accepted base face. Extra views may fill remaining faces;
    /// reaching this optional budget retains the valid result already obtained.
    /// Counts describe actual textured faces, never room completion.
    static func supplement(_ base:SolidScanPhotoTexturePlan,frames:[ScanReferenceFrame],maximumChecks:Int=2_000_000,
                           maximumDepthChecks:Int=1_000_000,maximumSeconds:Double=4)throws->SolidScanPhotoTexturePlan {
        try Task.checkCancellation()
        let validated=try base.snapshot.validated()
        guard base.matches(validated),frames.count<=ScanTextureBuffer.maximumFrames,Set(frames.map(\.id)).count==frames.count,
              base.report.photoTriangles<base.report.triangles,
              maximumChecks>0,maximumDepthChecks>0,maximumSeconds>0 else { return base }
        let extra=frames.filter { frame in
            !base.sources.contains(where:{ $0.id==frame.id || ($0.cameraTransform==frame.cameraTransform && $0.intrinsics==frame.intrinsics && $0.digest==frame.digest && $0.depth==frame.depth) })
            && frame.isValid && frame.depth != nil && ScanPhotoProjection.isRigid(frame.cameraTransform)
            && ScanPhotoProjection.validIntrinsics(frame) && rawOrientation(frame)
        }
        guard !extra.isEmpty else { return base }
        let deadline=ProcessInfo.processInfo.systemUptime+min(4,maximumSeconds)
        var sources=base.sources,result=base.faces,checks=0,depthChecks=0
        var sourceIndices:[UUID:Int]=[:]
        var depthCache:[UUID:SolidScanTextureDepth]=[:]
        filling: for chunk in base.snapshot.chunks {
            let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            let world=chunk.positions.map { p -> SIMD3<Double> in
                let q=matrix*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1);return SIMD3(q.x,q.y,q.z)
            }
            let originals=base.faces[chunk.id]!
            var values=originals,scores=[Double](repeating:0,count:chunk.indices.count/3)
            for frame in extra {
                let camera=ScanPhotoProjection.matrix(frame.cameraTransform)!,inverse=camera.inverse
                let eye=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
                for face in values.indices where originals[face].source<0 {
                    checks+=1
                    if checks%256==0 { try Task.checkCancellation() }
                    if checks>maximumChecks || depthChecks>=maximumDepthChecks || ProcessInfo.processInfo.systemUptime>=deadline {
                        result[chunk.id]=values;break filling
                    }
                    let a=world[Int(chunk.indices[face*3])],b=world[Int(chunk.indices[face*3+1])],c=world[Int(chunk.indices[face*3+2])]
                    let center=(a+b+c)/3,cross=simd_cross(b-a,c-a),length=simd_length(cross),toward=eye-center,distance=simd_length(toward)
                    guard length>2e-10,distance>0.18,abs(simd_dot(cross/length,toward/distance))>=0.35,
                          let ua=ScanPhotoProjection.project(a,inverseCamera:inverse,frame:frame),
                          let ub=ScanPhotoProjection.project(b,inverseCamera:inverse,frame:frame),
                          let uc=ScanPhotoProjection.project(c,inverseCamera:inverse,frame:frame) else { continue }
                    let za = -(inverse*SIMD4(a,1)).z,zb = -(inverse*SIMD4(b,1)).z,zc = -(inverse*SIMD4(c,1)).z
                    let lo=min(za,min(zb,zc)),hi=max(za,max(zb,zc)),area=abs(cross2(ub-ua,uc-ua))*Double(frame.width*frame.height)/2
                    guard hi<=6,hi-lo<=lo*0.10,area>=1,area>scores[face] else { continue }
                    let depth:SolidScanTextureDepth
                    if let cached=depthCache[frame.id] { depth=cached }
                    else { depth=SolidScanTextureDepth(frame.depth!)!;depthCache[frame.id]=depth }
                    guard supported([a,b,c,(a+b)/2,(b+c)/2,(a+c)/2,center],inverse:inverse,frame:frame,depth:depth,checks:&depthChecks,limit:maximumDepthChecks),
                          interior(ua,ub,uc,za,zb,zc,depth:depth,checks:&depthChecks,limit:maximumDepthChecks) else { continue }
                    let source:Int
                    if let index=sourceIndices[frame.id] { source=index }
                    else {
                        guard sources.count<20 else { continue }
                        source=sources.count;sources.append(frame);sourceIndices[frame.id]=source
                    }
                    scores[face]=area
                    values[face] = .init(source:Int16(source),a:SIMD2(Float(ua.x),Float(1-ua.y)),b:SIMD2(Float(ub.x),Float(1-ub.y)),c:SIMD2(Float(uc.x),Float(1-uc.y)))
                }
            }
            result[chunk.id]=values
        }
        try Task.checkCancellation()
        var count=0,used=Set<Int>()
        for values in result.values { for value in values where value.source>=0 { count+=1;used.insert(Int(value.source)) } }
        return .init(snapshot:base.snapshot,sources:sources,faces:result,
                     report:.init(version:1,triangles:base.report.triangles,photoTriangles:count,photoFrames:used.count))
    }
    private static func selectSources(snapshot:SolidScanSnapshot,frames:[ScanReferenceFrame],deadline:Double)throws->[ScanReferenceFrame]? {
        guard frames.count>8 else { return frames }
        struct Sample { let point:SIMD3<Double>;let normal:SIMD3<Double>;let area:Double }
        var samples:[Sample]=[],offset=0
        let step=max(1,(snapshot.statistics.triangleCount+255)/256)
        for chunk in snapshot.chunks {
            let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            for face in stride(from:(step-offset%step)%step,to:chunk.indices.count/3,by:step) {
                let p=(0..<3).map { corner -> SIMD3<Double> in
                    let v=chunk.positions[Int(chunk.indices[face*3+corner])],q=matrix*SIMD4(Double(v[0]),Double(v[1]),Double(v[2]),1)
                    return SIMD3(q.x,q.y,q.z)
                }
                let cross=simd_cross(p[1]-p[0],p[2]-p[0]),length=simd_length(cross)
                if length>1e-10 { samples.append(.init(point:(p[0]+p[1]+p[2])/3,normal:cross/length,area:length/2)) }
            }
            offset+=chunk.indices.count/3
        }
        guard !samples.isEmpty else { return nil }
        var coverage=[[Double]](),maxima=[Double](repeating:0,count:samples.count)
        for frame in frames {
            try Task.checkCancellation();guard ProcessInfo.processInfo.systemUptime<deadline else { return nil }
            let camera=ScanPhotoProjection.matrix(frame.cameraTransform)!,inverse=camera.inverse
            let eye=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
            var values=[Double](repeating:0,count:samples.count)
            for (i,sample) in samples.enumerated() {
                let toward=eye-sample.point,distance=simd_length(toward)
                guard distance>0.18 else { continue }
                let incidence=abs(simd_dot(sample.normal,toward/distance)),z = -(inverse*SIMD4(sample.point,1)).z
                guard incidence>=0.35,let uv=ScanPhotoProjection.project(sample.point,inverseCamera:inverse,frame:frame),
                      frame.depth!.supports(u:uv.x,v:uv.y,depth:z) else { continue }
                values[i]=incidence*frame.intrinsics[0]*frame.intrinsics[4]/(z*z)
                maxima[i]=max(maxima[i],values[i])
            }
            coverage.append(values)
        }
        // First cover unseen observed surfaces; pixel density only breaks close
        // coverage choices. This is a bounded selection heuristic, not coverage %.
        for source in coverage.indices { for i in samples.indices where coverage[source][i]>0 {
            coverage[source][i]=1+0.2*coverage[source][i]/maxima[i]
        } }
        var selected:[Int]=[],covered=[Double](repeating:0,count:samples.count)
        while selected.count<8 {
            var winner:Int?,gain=0.0
            for source in frames.indices where !selected.contains(source) {
                let value=samples.indices.reduce(0.0) { $0+samples[$1].area*max(0,coverage[source][$1]-covered[$1]) }
                if value>gain+1e-12 { winner=source;gain=value }
            }
            guard let winner else { break }
            selected.append(winner)
            for i in samples.indices { covered[i]=max(covered[i],coverage[winner][i]) }
        }
        guard !selected.isEmpty else { return nil }
        // Preserve backup views for edges/interior occlusion missed by samples.
        let alternatives=frames.indices.filter { !selected.contains($0) }.sorted { a,b in
            let x=samples.indices.reduce(0.0) { $0+samples[$1].area*coverage[a][$1] }
            let y=samples.indices.reduce(0.0) { $0+samples[$1].area*coverage[b][$1] }
            return x==y ? a<b:x>y
        }
        selected.append(contentsOf:alternatives.prefix(8-selected.count))
        return selected.map { frames[$0] }
    }
    private static func cross2(_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Double { a.x*b.y-a.y*b.x }
    static func rawOrientation(_ frame:ScanReferenceFrame)->Bool {
        guard let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),
              let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any] else { return false }
        return (properties[kCGImagePropertyOrientation] as? Int).map { $0==1 } ?? true
    }
    private static func supported(_ points:[SIMD3<Double>],inverse:simd_double4x4,frame:ScanReferenceFrame,depth:SolidScanTextureDepth,checks:inout Int,limit:Int)->Bool {
        for point in points {
            checks+=1;guard checks<=limit,let uv=ScanPhotoProjection.project(point,inverseCamera:inverse,frame:frame),
                  depth.supports(u:uv.x,v:uv.y,depth:-(inverse*SIMD4(point,1)).z) else { return false }
        }
        return true
    }
    private static func interior(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,_ za:Double,_ zb:Double,_ zc:Double,
                                 depth:SolidScanTextureDepth,checks:inout Int,limit:Int)->Bool {
        let low=simd_min(a,simd_min(b,c)),high=simd_max(a,simd_max(b,c)),denominator=cross2(b-a,c-a)
        guard abs(denominator)>1e-12 else { return false }
        let x0=max(0,Int(floor(low.x*Double(depth.width)))),x1=min(depth.width-1,Int(ceil(high.x*Double(depth.width))))
        let y0=max(0,Int(floor(low.y*Double(depth.height)))),y1=min(depth.height-1,Int(ceil(high.y*Double(depth.height))))
        guard x0<=x1,y0<=y1 else { return false }
        for y in y0...y1 { for x in x0...x1 {
            checks+=1;guard checks<=limit else { return false }
            let p=SIMD2((Double(x)+0.5)/Double(depth.width),(Double(y)+0.5)/Double(depth.height))
            let wb=cross2(p-a,c-a)/denominator,wc=cross2(b-a,p-a)/denominator,wa=1-wb-wc
            if min(wa,min(wb,wc)) < -1e-8 { continue }
            let z=1/(wa/za+wb/zb+wc/zc)
            guard depth.supports(u:p.x,v:p.y,depth:z) else { return false }
        } }
        return true
    }
    /// Canonical full-resolution sRGB PNG, with no display rotation or EXIF
    /// orientation. Do not use the colour picker's 512px thumbnail here.
    static func writePNG(_ frame:ScanReferenceFrame,to url:URL)throws {
        try Task.checkCancellation()
        guard frame.isValid,rawOrientation(frame),let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),image.width==frame.width,image.height==frame.height,
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw SolidScanMeshError.encoding }
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        guard let canonical=context.makeImage(),let destination=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw SolidScanMeshError.encoding }
        CGImageDestinationAddImage(destination,canonical,[kCGImagePropertyPNGDictionary:[kCGImagePropertyPNGsRGBIntent:0]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SolidScanMeshError.encoding }
        try Task.checkCancellation()
    }
}


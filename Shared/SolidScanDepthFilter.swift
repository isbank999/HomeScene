import Foundation
import simd

/// A rendering derivative, never the retained capture. Unknown or occluded
/// observations cannot prove that an existing surface is wrong.
struct SolidScanDepthFilterReport:Codable,Sendable {
    static let key="homesceneDepthFilterV1"
    let version:Int
    let original:SolidScanStatistics
    let output:SolidScanStatistics
    let sourceFrames:[UUID]
    var removedTriangles:Int { original.triangleCount-output.triangleCount }
    var isValid:Bool {
        func valid(_ s:SolidScanStatistics)->Bool {
            (1...256).contains(s.chunkCount) && (3...300_000).contains(s.vertexCount)
            && (1...500_000).contains(s.triangleCount) && (0...s.triangleCount).contains(s.colouredFaceCount)
        }
        return version==1 && valid(original) && valid(output) && output.chunkCount<=original.chunkCount
            && output.vertexCount<=original.vertexCount && removedTriangles>0 && removedTriangles<=max(1,original.triangleCount/10)
            && output.colouredFaceCount<=original.colouredFaceCount && (2...64).contains(sourceFrames.count)
            && Set(sourceFrames).count==sourceFrames.count
    }
    var metadata:String { ((try? JSONEncoder().encode(self)) ?? Data()).base64EncodedString() }
    static func read(_ url:URL)throws->Self? {
        let data=try SolidScanStoredArchive.rootLayerPrefix(url,maximumBytes:256_000)
        guard let text=String(data:data,encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\""),text.distance(from:start,to:end)<=8192,
              let bytes=Data(base64Encoded:String(text[start..<end])) else { throw SolidScanMeshError.encoding }
        let result=try JSONDecoder().decode(Self.self,from:bytes)
        guard result.isValid else { throw SolidScanMeshError.invalidGeometry };return result
    }
}
struct SolidScanDepthFilter:Sendable {
    let original:SolidScanSnapshot
    let filtered:SolidScanSnapshot
    let removedFaces:[UUID:Set<Int>]
    let report:SolidScanDepthFilterReport
    func matches(_ snapshot:SolidScanSnapshot)->Bool {
        guard report.isValid,report.original==snapshot.statistics,report.output==filtered.statistics,
              snapshot.chunks.count==original.chunks.count,
              zip(snapshot.chunks,original.chunks).allSatisfy({ a,b in
                  a.id==b.id && a.transform==b.transform && a.positions==b.positions && a.indices==b.indices
                  && a.faceColors==b.faceColors && a.faceClassifications==b.faceClassifications
                  && a.normals.count==b.normals.count && zip(a.normals,b.normals).allSatisfy({ x,y in
                      x.count==y.count && zip(x,y).allSatisfy { abs($0-$1)<=0.000001 }
                  })
              }),let rebuilt=try? Self.removing(removedFaces,from:original),rebuilt==filtered else { return false }
        return true
    }
    fileprivate static func removing(_ removals:[UUID:Set<Int>],from snapshot:SolidScanSnapshot)throws->SolidScanSnapshot {
        guard Set(removals.keys).isSubset(of:Set(snapshot.chunks.map(\.id))) else { throw SolidScanMeshError.invalidGeometry }
        var chunks:[SolidMeshChunk]=[]
        for chunk in snapshot.chunks {
            guard let removed=removals[chunk.id],!removed.isEmpty else { chunks.append(chunk);continue }
            let count=chunk.indices.count/3
            guard removed.allSatisfy({ (0..<count).contains($0) }) else { throw SolidScanMeshError.invalidGeometry }
            let kept=(0..<count).filter { !removed.contains($0) }
            guard !kept.isEmpty else { continue }
            chunks.append(.init(id:chunk.id,transform:chunk.transform,positions:chunk.positions,normals:chunk.normals,
                indices:kept.flatMap { Array(chunk.indices[($0*3)..<($0*3+3)]) },
                faceColors:chunk.faceColors.isEmpty ? []:kept.map { chunk.faceColors[$0] },
                faceClassifications:chunk.faceClassifications.isEmpty ? []:kept.map { chunk.faceClassifications[$0] }))
        }
        return try SolidScanSnapshot(chunks:chunks).validated()
    }
}

struct SolidScanDepthFilterDiagnostics:Codable,Sendable {
    var visitedFaces=0,checks=0,candidateFaces=0
    var completedAllFaces=false,globalMismatch=false
}
enum SolidScanDepthFiltering {
    private enum Exhausted:Error { case budget }
    private struct View {
        let frame:ScanReferenceFrame,inverse:simd_double4x4,eye:SIMD3<Double>,depth:SolidScanTextureDepth
    }
    /// All seven interior samples must lie in measured free space in two
    /// translated views. Any agreeing sample in ANY eligible view vetoes it.
    /// Complete all faces and the support-veto pass before publishing. If time
    /// or work runs out, retain the complete original rather than a partial mask.
    static func prepare(snapshot:SolidScanSnapshot,frames:[ScanReferenceFrame],maximumChecks:Int=4_000_000,
                        maximumSeconds:Double=6,captureDiagnostics:((SolidScanDepthFilterDiagnostics)->Void)?=nil)throws->SolidScanDepthFilter? {
        try Task.checkCancellation()
        guard frames.count<=64,Set(frames.map(\.id)).count==frames.count,maximumChecks>0,
              maximumSeconds.isFinite,maximumSeconds>0 else { return nil }
        let raw=try snapshot.validated(),deadline=ProcessInfo.processInfo.systemUptime+min(6,maximumSeconds)
        let eligible=frames.filter {
            $0.isValid && $0.depth.map({ $0.width>=32 && $0.height>=24 })==true
            && SolidScanPhotoTextures.rawOrientation($0) && ScanPhotoProjection.isRigid($0.cameraTransform) && ScanPhotoProjection.validIntrinsics($0)
        }
        // Never omit a usable view that might contradict the removal evidence.
        // The complete input is retained; this optional pass skips excess views.
        guard (2...64).contains(eligible.count) else { return nil }
        var views:[View]=[]
        for frame in eligible {
            guard ProcessInfo.processInfo.systemUptime<deadline else { return nil }
            guard let depth=frame.depth.flatMap(SolidScanTextureDepth.init),let pose=ScanPhotoProjection.matrix(frame.cameraTransform) else { return nil }
            views.append(.init(frame:frame,inverse:pose.inverse,eye:SIMD3(pose.columns.3.x,pose.columns.3.y,pose.columns.3.z),depth:depth))
        }
        let weights:[SIMD3<Double>]=[SIMD3(repeating:1.0/3),SIMD3(0.8,0.1,0.1),SIMD3(0.1,0.8,0.1),SIMD3(0.1,0.1,0.8),SIMD3(0.45,0.45,0.1),SIMD3(0.45,0.1,0.45),SIMD3(0.1,0.45,0.45)]
        var removed:[UUID:Set<Int>]=[:],used=Set<UUID>(),checks=0,count=0
        var diagnostic=SolidScanDepthFilterDiagnostics()
        defer { diagnostic.checks=checks;captureDiagnostics?(diagnostic) }
        let ceiling=max(1,raw.statistics.triangleCount/10)
        for chunk in raw.chunks {
            let matrix=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            let points=chunk.positions.map { p -> SIMD3<Double> in let q=matrix*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1);return SIMD3(q.x,q.y,q.z) }
            for f in 0..<(chunk.indices.count/3) {
                try Task.checkCancellation()
                if checks>=maximumChecks || ProcessInfo.processInfo.systemUptime>=deadline { return nil }
                diagnostic.visitedFaces+=1
                let a=points[Int(chunk.indices[f*3])],b=points[Int(chunk.indices[f*3+1])],c=points[Int(chunk.indices[f*3+2])]
                let samples=weights.map { a*$0.x+b*$0.y+c*$0.z }
                var votes:[Int]=[],protected=false
                for (i,view) in views.enumerated() {
                    var allFree=true
                    for p in samples {
                        checks+=1
                        if checks>maximumChecks || ProcessInfo.processInfo.systemUptime>=deadline { return nil }
                        guard let uv=ScanPhotoProjection.project(p,inverseCamera:view.inverse,frame:view.frame) else { allFree=false;break }
                        let z = -(view.inverse*SIMD4(p,1)).z
                        if view.depth.observesSurface(u:uv.x,v:uv.y,depth:z) { protected=true;break }
                        if !view.depth.observesFreeSpace(u:uv.x,v:uv.y,depth:z) { allFree=false;break }
                    }
                    if protected { break }
                    if allFree {
                        do {
                            let result=try interior(a,b,c,view:view,requireFree:true,checks:&checks,maximum:maximumChecks,deadline:deadline)
                            if result.supported { protected=true;break }
                            if result.free { votes.append(i) }
                        } catch is Exhausted { return nil }
                    }
                }
                guard !protected,votes.count>=2 else { continue }
                diagnostic.candidateFaces+=1
                // The fast contradiction search may stop at a non-free sample;
                // check every sample/view for a surface veto before removal.
                for view in views {
                    for p in samples {
                        checks+=1
                        if checks>maximumChecks || ProcessInfo.processInfo.systemUptime>=deadline { return nil }
                        guard let uv=ScanPhotoProjection.project(p,inverseCamera:view.inverse,frame:view.frame) else { continue }
                        if view.depth.observesSurface(u:uv.x,v:uv.y,depth:-(view.inverse*SIMD4(p,1)).z) { protected=true;break }
                    }
                    if !protected {
                        do { protected=try interior(a,b,c,view:view,requireFree:false,checks:&checks,maximum:maximumChecks,deadline:deadline).supported }
                        catch is Exhausted { return nil }
                    }
                    if protected { break }
                }
                guard !protected else { continue }
                var witnesses=Set<Int>()
                for i in votes { for j in votes where j<i {
                    let distance=simd_distance(views[i].eye,views[j].eye)
                    if (0.15...2).contains(distance) { witnesses.insert(i);witnesses.insert(j) }
                } }
                guard witnesses.count>=2 else { continue }
                count+=1
                // A global pose mismatch must not erase a room. All-or-nothing
                // guard, rather than retaining whichever ten percent came first.
                if count>ceiling { diagnostic.globalMismatch=true;return nil }
                removed[chunk.id,default:[]].insert(f)
                used.formUnion(witnesses.map { views[$0].frame.id })
            }
        }
        diagnostic.completedAllFaces=true
        guard count>0,count<raw.statistics.triangleCount else { return nil }
        let filtered=try SolidScanDepthFilter.removing(removed,from:raw)
        let report=SolidScanDepthFilterReport(version:1,original:raw.statistics,output:filtered.statistics,sourceFrames:used.sorted { $0.uuidString<$1.uuidString })
        let plan=SolidScanDepthFilter(original:raw,filtered:filtered,removedFaces:removed,report:report)
        return plan.matches(raw) ? plan:nil
    }
    /// Check every depth-pixel centre inside the projection, including islands
    /// between the seven probes. Perspective depth is interpolated reciprocally.
    private static func interior(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ c:SIMD3<Double>,view:View,requireFree:Bool,
                                 checks:inout Int,maximum:Int,deadline:Double)throws->(free:Bool,supported:Bool) {
        let q=[a,b,c].map { view.inverse*SIMD4($0,1) },z=q.map { -$0.z }
        guard z.allSatisfy({ (0.18...6).contains($0) }) else {
            // Crossing the near/range plane is ambiguous; do not delete it
            // based on an incomplete raster in another view.
            return (false,!requireFree && z.contains(where:{ (0.18...6).contains($0) }))
        }
        let k=view.frame.intrinsics
        let uv=q.enumerated().map { i,p in SIMD2(((k[0]*p.x-k[3]*p.y)/z[i]+k[6])/Double(view.frame.width),((k[1]*p.x-k[4]*p.y)/z[i]+k[7])/Double(view.frame.height)) }
        guard uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x)<1000 && abs($0.y)<1000 }) else { return (false,!requireFree) }
        if requireFree && !uv.allSatisfy({ (0.04...0.96).contains($0.x) && (0.04...0.96).contains($0.y) }) { return (false,false) }
        func cross(_ x:SIMD2<Double>,_ y:SIMD2<Double>)->Double { x.x*y.y-x.y*y.x }
        let denominator=cross(uv[1]-uv[0],uv[2]-uv[0])
        guard abs(denominator)>1e-12 else { return (false,false) }
        let low=simd_min(uv[0],simd_min(uv[1],uv[2])),high=simd_max(uv[0],simd_max(uv[1],uv[2]))
        let width=view.depth.width,height=view.depth.height
        let x0=max(0,Int(floor(low.x*Double(width)))),x1=min(width-1,Int(ceil(high.x*Double(width))))
        let y0=max(0,Int(floor(low.y*Double(height)))),y1=min(height-1,Int(ceil(high.y*Double(height))))
        guard x0<=x1,y0<=y1 else { return (false,false) }
        for y in y0...y1 { for x in x0...x1 {
            checks+=1
            guard checks<=maximum,ProcessInfo.processInfo.systemUptime<deadline else { throw Exhausted.budget }
            if checks%128==0 { try Task.checkCancellation() }
            let p=SIMD2((Double(x)+0.5)/Double(width),(Double(y)+0.5)/Double(height))
            let wb=cross(p-uv[0],uv[2]-uv[0])/denominator,wc=cross(uv[1]-uv[0],p-uv[0])/denominator,wa=1-wb-wc
            guard min(wa,min(wb,wc))>=(-1e-8) else { continue }
            let depth=1/(wa/z[0]+wb/z[1]+wc/z[2])
            if view.depth.observesSurface(u:p.x,v:p.y,depth:depth) { return (false,true) }
            if requireFree && !view.depth.observesFreeSpace(u:p.x,v:p.y,depth:depth) { return (false,false) }
        } }
        return (requireFree,false)
    }

}

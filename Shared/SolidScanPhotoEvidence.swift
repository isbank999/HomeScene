import Foundation
import simd

struct SolidObjectPhotoView:Codable,Equatable,Sendable {
    let frameID:UUID
    let frameFingerprint:String
    /// Normalized raw-sensor x/y/width/height, before display rotation.
    let crop:[Double]
    let sampleCount:Int
    let dominantRGB:UInt32
    var isValid:Bool {
        SceneObjectCatalog.isDigest(frameFingerprint) && crop.count==4 && crop.allSatisfy(\.isFinite)
        && crop[0]>=0 && crop[1]>=0 && crop[2]>0 && crop[3]>0
        && crop[0]+crop[2]<=1.000001 && crop[1]+crop[3]<=1.000001
        && (12...256).contains(sampleCount) && dominantRGB<=0xffffff
    }
    func frame(in scene:SceneDocument)->ScanReferenceFrame? {
        guard isValid,let capture=scene.scanCapture,capture.isValid,capture.roomSceneID==scene.id,
              capture.scanDigest==scene.assets?.scan else { return nil }
        return capture.frames.first { $0.id==frameID && $0.fingerprint==frameFingerprint }
    }
}

/// Read-only evidence of seen patches, not a segmented full-object photograph,
/// reconstructed texture, or calibrated style/colour recognition confidence.
struct SolidObjectPhotoEvidence:Codable,Equatable,Sendable {
    let version:Int
    let views:[SolidObjectPhotoView]
    let consistentRGB:UInt32?
    var isValid:Bool {
        version==1 && (1...3).contains(views.count) && views.allSatisfy(\.isValid)
        && Set(views.map(\.frameID)).count==views.count
        && (consistentRGB.map { value in views.count>=2 && value<=0xffffff && views.contains { $0.dominantRGB==value }
            && views.allSatisfy { Self.similar($0.dominantRGB,value) } } ?? true)
    }
    var title:String { views.count>=2 ? "已自动找到 \(views.count) 个不同机位的实物参考":"已找到实物参考，观察角度仍不足" }
    static func similar(_ a:UInt32,_ b:UInt32)->Bool {
        [16,8,0].allSatisfy { abs(Int((a>>$0)&255)-Int((b>>$0)&255))<=40 }
    }
}

enum SolidScanPhotoMatcher {
    private struct SurfaceSample {
        let point:SIMD3<Double>
        let normal:SIMD3<Double>
        let area:Double
    }
    private struct View {
        let record:SolidObjectPhotoView
        let position:SIMD3<Double>
        let direction:SIMD3<Double>
    }
    /// Only same-session, depth-supported actual mesh points are used. All
    /// optional results are discarded on budget expiry; the scan still saves.
    static func enrich(snapshot:SolidScanSnapshot,partition:SolidScanObjectPartition,catalog:SceneObjectCatalog,
                       frames:[ScanReferenceFrame],maximumProjectionChecks:Int=200_000)throws->SolidScanObjectPartition {
        try Task.checkCancellation()
        let snapshot=try snapshot.validated()
        guard partition.matches(snapshot),partition.evidence.matches(catalog),partition.evidence.objects.count<=32,
              frames.count<=20,Set(frames.map(\.id)).count==frames.count,frames.allSatisfy(\.isValid) else { return partition }
        let frames=frames.filter { $0.depth != nil && ScanPhotoProjection.isRigid($0.cameraTransform) && ScanPhotoProjection.validIntrinsics($0) }
        guard !frames.isEmpty else { return partition }
        let started=ProcessInfo.processInfo.systemUptime
        let objects=Dictionary(uniqueKeysWithValues:catalog.objects.map { ($0.id,$0) })
        let targets=partition.evidence.objects.compactMap { objects[$0.id] }
        guard targets.count==partition.evidence.objects.count,targets.allSatisfy({ ScanPhotoProjection.isRigid($0.transform) }) else { return partition }
        let inverses=targets.map { ScanPhotoProjection.matrix($0.transform)!.inverse }
        var cells=targets.map { _ in [Int:SurfaceSample]() }
        for chunk in snapshot.chunks {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime-started<3 else { return partition }
            let transform=ScanPhotoProjection.matrix(chunk.transform.map(Double.init))!
            let world=chunk.positions.map { p -> SIMD3<Double> in
                let q=transform*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1)
                return SIMD3(q.x,q.y,q.z)
            }
            for (face,assigned) in partition.assignments[chunk.id]!.enumerated() {
                if face%512==0 { try Task.checkCancellation();if ProcessInfo.processInfo.systemUptime-started>=3 { return partition } }
                guard assigned>=0 else { continue }
                let index=Int(assigned),a=world[Int(chunk.indices[face*3])],b=world[Int(chunk.indices[face*3+1])],c=world[Int(chunk.indices[face*3+2])]
                let cross=simd_cross(b-a,c-a),length=simd_length(cross)
                guard length>1e-10 else { continue }
                let center=(a+b+c)/3,local=inverses[index]*SIMD4(center,1),dimensions=targets[index].dimensions
                let x=max(0,min(7,Int(floor((local.x/dimensions[0]+0.5)*8))))
                let y=max(0,min(7,Int(floor((local.y/dimensions[1]+0.5)*8))))
                let z=max(0,min(7,Int(floor((local.z/dimensions[2]+0.5)*8))))
                let key=x+y*8+z*64
                if cells[index][key].map({ $0.area>=length/2 }) ?? false { continue }
                cells[index][key]=SurfaceSample(point:center,normal:cross/length,area:length/2)
            }
        }
        let samples=cells.map { cells -> [SurfaceSample] in
            let all=cells.sorted { $0.key<$1.key }.map(\.value)
            return all.count<=256 ? all:(0..<256).map { all[$0*all.count/256] }
        }
        var views=targets.map { _ in [View]() },checks=0
        for frame in frames {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime-started<3 else { return partition }
            let camera=ScanPhotoProjection.matrix(frame.cameraTransform)!,inverse=camera.inverse
            let position=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
            guard let depth=frame.depth,let fingerprint=frame.fingerprint,
                  let raster=try? ReferenceColorRaster(data:frame.jpeg) else { continue }
            for index in targets.indices {
                var colors:[UInt32]=[],uvs:[SIMD2<Double>]=[],pixels=Set<Int>()
                for sample in samples[index] {
                    checks+=1
                    guard checks<=maximumProjectionChecks,ProcessInfo.processInfo.systemUptime-started<3 else { return partition }
                    let toward=position-sample.point,distance=simd_length(toward)
                    guard distance>0.18,abs(simd_dot(sample.normal,toward/distance))>=0.3,
                          let uv=ScanPhotoProjection.project(sample.point,inverseCamera:inverse,frame:frame) else { continue }
                    let p=inverse*SIMD4(sample.point,1)
                    guard depth.supports(u:uv.x,v:uv.y,depth:-p.z) else { continue }
                    let x=min(raster.width-1,Int(uv.x*Double(raster.width))),y=min(raster.height-1,Int(uv.y*Double(raster.height)))
                    guard pixels.insert(y*raster.width+x).inserted else { continue }
                    let offset=(y*raster.width+x)*4
                    guard raster.rgba[offset+3]>=250 else { continue }
                    let rgb=UInt32(raster.rgba[offset])<<16 | UInt32(raster.rgba[offset+1])<<8 | UInt32(raster.rgba[offset+2])
                    // Completely clipped pixels cannot identify the real material colour.
                    let channels=[(rgb>>16)&255,(rgb>>8)&255,rgb&255]
                    guard channels.max()!>4,channels.min()!<251 else { continue }
                    colors.append(rgb);uvs.append(uv)
                }
                guard colors.count>=12 else { continue }
                let low=uvs.reduce(SIMD2<Double>(repeating:1),simd_min),high=uvs.reduce(SIMD2<Double>(repeating:0),simd_max)
                guard high.x-low.x>=0.04,high.y-low.y>=0.04 else { continue }
                let padding=simd_max((high-low)*0.12,SIMD2(repeating:0.015))
                let a=simd_max(.zero,low-padding),b=simd_min(SIMD2(repeating:1),high+padding)
                let record=SolidObjectPhotoView(frameID:frame.id,frameFingerprint:fingerprint,crop:[a.x,a.y,b.x-a.x,b.y-a.y],sampleCount:colors.count,dominantRGB:representative(colors))
                let t=targets[index].transform,center=SIMD3(t[12],t[13],t[14]),direction=position-center
                guard record.isValid,simd_length(direction)>0.18 else { continue }
                views[index].append(View(record:record,position:position,direction:simd_normalize(direction)))
            }
        }
        var observations=partition.evidence.objects
        for index in observations.indices {
            let ranked=views[index].sorted {
                $0.record.sampleCount == $1.record.sampleCount ? $0.record.frameID.uuidString<$1.record.frameID.uuidString:$0.record.sampleCount>$1.record.sampleCount
            }
            var selected:[View]=[]
            for view in ranked where selected.count<3 {
                // Turning a phone in place does not provide a new object viewpoint.
                guard selected.allSatisfy({ simd_distance($0.position,view.position)>=0.15 && simd_dot($0.direction,view.direction)<=cos(12*Double.pi/180) }) else { continue }
                selected.append(view)
            }
            guard !selected.isEmpty else { continue }
            let colors=selected.map { $0.record.dominantRGB },color=representative(colors)
            let consistent=selected.count>=2 && colors.allSatisfy({ SolidObjectPhotoEvidence.similar($0,color) })
            observations[index].photoEvidence=SolidObjectPhotoEvidence(version:1,views:selected.map(\.record),consistentRGB:consistent ? color:nil)
        }
        let base=partition.evidence
        let evidence=SolidScanObjectEvidence(version:base.version,semanticDigest:base.semanticDigest,triangleCount:base.triangleCount,ambiguousTriangleCount:base.ambiguousTriangleCount,objects:observations)
        guard evidence.isValid else { return partition }
        return SolidScanObjectPartition(evidence:evidence,assignments:partition.assignments)
    }
    private static func representative(_ colors:[UInt32])->UInt32 {
        var bins:[UInt32:[UInt32]]=[:]
        for rgb in colors { let key=rgb&0xe0e0e0;bins[key,default:[]].append(rgb) }
        let key=bins.keys.sorted().max { bins[$0]!.count<bins[$1]!.count }!
        let values=bins[key]!.sorted();return values[values.count/2]
    }
}

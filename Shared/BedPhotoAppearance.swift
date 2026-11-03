import Foundation
import simd

/// A measured colour and its exact photograph location. Coordinates refer to the raw JPEG,
/// before display rotation; localPoint uses the original RoomPlan bed transform.
struct BedPhotoSample: Codable {
    let frameID: UUID
    let role: String
    let localPoint: [Double]
    let uv: [Double]
    let hex: String
}

struct BedHeadboardBoundary: Codable {
    let normalizedX: Double
    /// Height above the catalog's mattress top. This is not a calibrated measurement.
    let height: Double
    let frameIDs: [UUID]
}

struct BedPhotoEvidence: Codable {
    let objectID: UUID
    let sourceScanDigest: String
    let headboardHex: String?
    let beddingHex: String?
    let frameHex: String?
    let topProfile: [Double]?
    let frameIDs: [UUID]
    let confidence: Double
    /// +1 is reported explicitly rather than painting evidence from the foot onto the head.
    let headboardEnd: Int
    let headboardFrameIDs: [UUID]
    let beddingFrameIDs: [UUID]
    let headboardConfidence: Double?
    let beddingConfidence: Double?
    let visibleBoundary: [BedHeadboardBoundary]
    let samples: [BedPhotoSample]
    var headboardStyle:BedHeadboardStyleEvidence?=nil
}

/// Local, bounded evidence extraction. It never invents an unobserved frame colour or a
/// hidden headboard outline, and never modifies source photographs or scene geometry.
enum BedPhotoAppearance {
    static func estimate(scene: SceneDocument) throws -> [BedPhotoEvidence] {
        try Task.checkCancellation()
        guard let assets = scene.assets, let catalog = scene.catalog, let capture = scene.scanCapture,
              catalog.isValid, capture.isValid, catalog.sceneID == scene.id,
              capture.roomSceneID == scene.id, catalog.scanDigest == assets.scan,
              capture.scanDigest == assets.scan, catalog.modelDigest == assets.model,
              capture.frames.count >= 2, catalog.objects.count <= 512,
              capture.referenceOriginTransform.map(ScanPhotoProjection.isRigid) ?? true else { return [] }
        return try estimate(catalog:catalog,frames:capture.frames)
    }
    /// Photo poses must already share the confirmed layout coordinate system.
    static func estimate(catalog:SceneObjectCatalog,frames:[ScanReferenceFrame])throws->[BedPhotoEvidence] {
        guard catalog.isValid,catalog.objects.count<=512,(2...64).contains(frames.count) else { return [] }
        let boxes = catalog.objects.compactMap(ScanPhotoProjection.Box.init)
        let beds = boxes.filter { $0.object.kind == .furniture && $0.object.category == "bed" }
        let openings = boxes.filter { [.door, .window, .opening].contains($0.object.kind) }
        guard !beds.isEmpty else { return [] }
        var observations: [UUID: [Observation]] = [:]
        for frame in frames {
            try Task.checkCancellation()
            guard ScanPhotoProjection.isRigid(frame.cameraTransform), ScanPhotoProjection.validIntrinsics(frame),
                  let camera = ScanPhotoProjection.matrix(frame.cameraTransform) else { continue }
            let raster = try ReferenceColorRaster(data: frame.jpeg)
            let cameraPoint = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
            for bed in beds {
                try Task.checkCancellation()
                let localCamera = bed.local(cameraPoint)
                guard localCamera.y > bed.extent.y + 0.12 else { continue }
                let context = Context(bed: bed, frame: frame, raster: raster, camera:camera,inverseCamera: camera.inverse,
                                      cameraPoint: cameraPoint, boxes: boxes, openings: openings)
                let beddingPoints = grid(bed: bed, end: nil)
                if let observation = observe(context, points: beddingPoints, role: "bedding", end: 0,
                                              incidence: (localCamera.y-bed.extent.y)/simd_length(localCamera-SIMD3(0,bed.extent.y,0))) {
                    observations[bed.object.id, default: []].append(observation)
                }
                for end in [-1, 1] {
                    let inward = Double(-end) * (localCamera.z-Double(end)*bed.extent.z)
                    let center = SIMD3<Double>(0, bed.extent.y+0.3, Double(end)*bed.extent.z)
                    guard inward > 0.18 else { continue }
                    let incidence = inward/simd_distance(localCamera,center)
                    guard incidence >= 0.2,
                          let observation = observe(context, points: grid(bed:bed,end:end), role:"headboard", end:end,
                                                    incidence:incidence) else { continue }
                    // A wall directly behind a bed must not become a fictitious headboard.
                    // Require an observed colour boundary above the candidate surface.
                    let boundary = headboardBoundary(context, end:end, color:observation.rgb)
                    guard boundary.count >= 4 else { continue }
                    let style=BedHeadboardStyle.inspect(frame:frame,extent:bed.extent,sample:{ pixel(context,local:$0) },end:end,color:observation.rgb)
                    observations[bed.object.id,default:[]].append(observation.with(boundary:boundary,style:style))
                }
            }
        }
        var output: [BedPhotoEvidence] = []
        for bed in beds {
            try Task.checkCancellation()
            let values = observations[bed.object.id] ?? []
            let bedding = consensus(values.filter { $0.role == "bedding" })
            let negative = consensus(values.filter { $0.role == "headboard" && $0.end == -1 })
            let positive = consensus(values.filter { $0.role == "headboard" && $0.end == 1 })
            // Prefer no headboard over an ambiguous end. A secondary candidate must be
            // substantially weaker before assigning either direction.
            let headboard: Consensus?
            if let a=negative, let b=positive {
                headboard = a.weight > b.weight*1.35 ? a : (b.weight > a.weight*1.35 ? b : nil)
            } else { headboard = negative ?? positive }
            guard bedding != nil || headboard != nil else { continue }
            let boundaries = mergedBoundaries(headboard?.observations ?? [])
            let profile = measuredProfile(boundaries, bed:bed)
            let style=profile == nil ? BedHeadboardStyle.consensus((headboard?.observations ?? []).compactMap(\.style)):nil
            let members = (headboard?.observations ?? []) + (bedding?.observations ?? [])
            let frameIDs = Array(Set(members.map(\.frameID))).sorted { $0.uuidString < $1.uuidString }
            let scores = [headboard?.confidence,bedding?.confidence].compactMap { $0 }
            output.append(BedPhotoEvidence(objectID:bed.object.id, sourceScanDigest:catalog.scanDigest,
                                          headboardHex:headboard.map { hex($0.rgb) }, beddingHex:bedding.map { hex($0.rgb) },
                                          frameHex:nil, topProfile:profile, frameIDs:frameIDs,
                                          confidence:scores.reduce(0,+)/Double(scores.count), headboardEnd:headboard?.observations.first?.end ?? -1,
                                          headboardFrameIDs:headboard?.observations.map(\.frameID) ?? [],
                                          beddingFrameIDs:bedding?.observations.map(\.frameID) ?? [],
                                          headboardConfidence:headboard?.confidence,beddingConfidence:bedding?.confidence,
                                          visibleBoundary:boundaries, samples:members.flatMap { value in
                                              let stride = max(1,value.samples.count/20)
                                              return value.samples.enumerated().filter { $0.offset % stride == 0 }.prefix(20).map(\.element)
                                          },headboardStyle:style))
        }
        return output
    }

    private struct Context {
        let bed: ScanPhotoProjection.Box
        let frame: ScanReferenceFrame
        let raster: ReferenceColorRaster
        let camera: simd_double4x4
        let inverseCamera: simd_double4x4
        let cameraPoint: SIMD3<Double>
        let boxes: [ScanPhotoProjection.Box]
        let openings: [ScanPhotoProjection.Box]
    }
    private struct Observation {
        let frameID: UUID
        let camera: simd_double4x4
        let role: String
        let end: Int
        let rgb: SIMD3<Double>
        let share: Double
        let count: Int
        let incidence: Double
        let samples: [BedPhotoSample]
        var boundary: [Int:Double] = [:]
        var style:BedHeadboardStyleObservation?=nil
        var weight: Double { Double(count) * share * incidence }
        func with(boundary:[Int:Double],style:BedHeadboardStyleObservation?) -> Self { var copy=self;copy.boundary=boundary;copy.style=style;return copy }
    }
    private struct Consensus {
        let rgb: SIMD3<Double>
        let observations: [Observation]
        let confidence: Double
        var weight: Double { observations.reduce(0) { $0+$1.weight } }
    }
    private static func grid(bed:ScanPhotoProjection.Box,end:Int?) -> [SIMD3<Double>] {
        var points: [SIMD3<Double>] = []
        for x in 0..<9 { for v in 0..<9 {
            let span=end == nil ? 0.55:0.7
            let nx = -span+Double(x)*span/4
            if let end {
                // RoomPlan commonly measures a bed up to the mattress, omitting its back.
                // This is a bounded search region above that proxy, not a claimed dimension.
                points.append(SIMD3(nx*bed.extent.x,bed.extent.y+0.08+Double(v)*0.0525,Double(end)*bed.extent.z))
            } else {
                points.append(SIMD3(nx*bed.extent.x,bed.extent.y,(-0.55+Double(v)*0.1375)*bed.extent.z))
            }
        } }
        return points
    }
    private static func observe(_ context:Context,points:[SIMD3<Double>],role:String,end:Int,incidence:Double) -> Observation? {
        guard incidence.isFinite, incidence >= 0.25 else { return nil }
        var colors: [SIMD3<Double>] = [], samples: [BedPhotoSample] = [], unique=Set<Int>()
        for local in points {
            guard let value=pixel(context,local:local) else { continue }
            let index=Int(value.uv.y*Double(context.raster.height))*context.raster.width+Int(value.uv.x*Double(context.raster.width))
            guard unique.insert(index).inserted else { continue }
            colors.append(value.rgb)
            samples.append(.init(frameID:context.frame.id,role:role,localPoint:[local.x,local.y,local.z],
                                 uv:[value.uv.x,value.uv.y],hex:hex(value.rgb)))
        }
        guard colors.count >= 10, let cluster=dominant(colors,role:role), cluster.members.count >= 8,
              Double(cluster.members.count)/Double(colors.count) >= 0.5 else { return nil }
        return Observation(frameID:context.frame.id,camera:context.camera,role:role,end:end,rgb:cluster.rgb,
                           share:Double(cluster.members.count)/Double(colors.count),count:cluster.members.count,
                           incidence:incidence,samples:cluster.members.map { samples[$0] })
    }
    private static func pixel(_ context:Context,local:SIMD3<Double>) -> (uv:SIMD2<Double>,rgb:SIMD3<Double>)? {
        let world=context.bed.world(local)
        guard let uv=ScanPhotoProjection.project(world,inverseCamera:context.inverseCamera,frame:context.frame),
              !occluded(context,world:world) else { return nil }
        let raster=context.raster
        let px=min(raster.width-1,Int(uv.x*Double(raster.width))),py=min(raster.height-1,Int(uv.y*Double(raster.height)))
        var values: [SIMD3<Double>] = []
        for y in max(0,py-1)...min(raster.height-1,py+1) { for x in max(0,px-1)...min(raster.width-1,px+1) {
            let i=(y*raster.width+x)*4,alpha=Double(raster.rgba[i+3])/255
            guard alpha >= 0.95 else { continue }
            let color=SIMD3(Double(raster.rgba[i]),Double(raster.rgba[i+1]),Double(raster.rgba[i+2]))/(255*alpha)
            guard color.max() > 0.016,color.min() < 0.985 else { continue }
            values.append(color)
        } }
        guard values.count >= 5 else { return nil }
        return (uv,median(values))
    }
    private static func occluded(_ context:Context,world:SIMD3<Double>) -> Bool {
        let length=simd_distance(context.cameraPoint,world)
        guard length > 0.1 else { return true }
        for box in context.boxes where box.object.id != context.bed.object.id && [.wall,.floor,.furniture].contains(box.object.kind) {
            guard let fraction=box.firstIntersection(from:context.cameraPoint,to:world), fraction < 1-0.035/length else { continue }
            let hit=context.cameraPoint+(world-context.cameraPoint)*fraction
            if box.object.kind == .wall {
                if context.openings.contains(where: { $0.containsSurface(hit) }) { continue }
                // Catalog bed/wall proxies can overlap by a few centimetres. Only their
                // final 16 cm may disagree; an intervening wall still blocks the sample.
                if simd_distance(hit,world) <= 0.16 { continue }
            }
            return true
        }
        return false
    }
    private static func dominant(_ colors:[SIMD3<Double>],role:String) -> (rgb:SIMD3<Double>,members:[Int])? {
        guard !colors.isEmpty else { return nil }
        var best: [Int] = []
        for seed in colors {
            let members=colors.indices.filter { simd_distance(colors[$0],seed) <= 0.18 && chromaticityDistance(colors[$0],seed) <= (role=="bedding" ? 0.035:0.09) }
            if members.count > best.count { best=members }
        }
        return (median(best.map { colors[$0] }),best)
    }
    private static func consensus(_ values:[Observation]) -> Consensus? {
        guard values.count >= 2 else { return nil }
        // Use the best-covered, obliquity-weighted real photograph as the colour anchor.
        // Averaging a close-up, patterned sheet and a bright foot view washes out textiles.
        for anchor in values.sorted(by: { $0.weight > $1.weight }) {
            let members=values.filter { compatible($0.rgb,anchor.rgb,role:anchor.role) }
            guard members.count >= 2,distinctViews(members),members.reduce(0,{ $0+$1.count }) >= 24 else { continue }
            let agreement=Double(members.count)/Double(values.count)
            guard agreement >= 0.5 else { continue }
            let meanShare=members.reduce(0) { $0+$1.share }/Double(members.count)
            let confidence=min(0.92,0.3*agreement+0.3*meanShare+0.2*min(1,Double(anchor.count)/40)+0.2*min(1,Double(members.count)/4))
            guard confidence >= 0.6 else { continue }
            return Consensus(rgb:anchor.rgb,observations:members,confidence:confidence)
        }
        return nil
    }
    private static func chromaticityDistance(_ a:SIMD3<Double>,_ b:SIMD3<Double>)->Double {
        let sa=a.x+a.y+a.z,sb=b.x+b.y+b.z
        return sa>0.04 && sb>0.04 ? simd_distance(a/sa,b/sb):.infinity
    }
    private static func compatible(_ a:SIMD3<Double>,_ b:SIMD3<Double>,role:String) -> Bool {
        let sa=a.x+a.y+a.z,sb=b.x+b.y+b.z
        guard sa > 0.04,sb > 0.04 else { return false }
        // Exposure variation is accepted only with similar measured chromaticity. No
        // preferred green/bright/dark hue is used to select a furniture material.
        return chromaticityDistance(a,b) <= (role=="bedding" ? 0.035:0.075) && max(sa,sb)/min(sa,sb) <= 2.4 && simd_distance(a,b) <= 0.43
    }
    private static func distinctViews(_ values:[Observation]) -> Bool {
        guard let first=values.first else { return false }
        return values.dropFirst().contains { value in
            let a=first.camera.columns.3,b=value.camera.columns.3
            let translation=simd_length(SIMD3(a.x-b.x,a.y-b.y,a.z-b.z))
            let af=first.camera.columns.2,bf=value.camera.columns.2
            return translation >= 0.05 || simd_dot(SIMD3(af.x,af.y,af.z),SIMD3(bf.x,bf.y,bf.z)) < cos(0.06)
        }
    }
    private static func headboardBoundary(_ context:Context,end:Int,color:SIMD3<Double>) -> [Int:Double] {
        var result: [Int:Double] = [:]
        for column in 0..<9 {
            let x=(-0.92+Double(column)*0.23)*context.bed.extent.x
            let samples=(0..<43).map { row in
                pixel(context,local:SIMD3(x,context.bed.extent.y+Double(row)*0.025,Double(end)*context.bed.extent.z))?.rgb
            }
            let matches=samples.map { $0.map { simd_distance($0,color) <= 0.18 } ?? false }
            var start: Int?, best: (Int,Int)?
            for row in 0...43 {
                let match=row<43 && matches[row]
                if match && start == nil { start=row }
                if !match, let first=start {
                    if row-first >= 4,row+3 < 43,
                       samples[row..<(row+3)].allSatisfy({ $0 != nil }),
                       !matches[row..<(row+3)].contains(true),
                       best.map({ row-first > $0.1-$0.0 }) ?? true { best=(first,row) }
                    start=nil
                }
            }
            if let best { result[column]=Double(best.1)*0.025 }
        }
        return result
    }
    private static func mergedBoundaries(_ observations:[Observation]) -> [BedHeadboardBoundary] {
        (0..<9).compactMap { column in
            let values=observations.compactMap { value -> (Observation,Double)? in value.boundary[column].map { (value,$0) } }
            guard values.count >= 2 else { return nil }
            let sorted=values.map(\.1).sorted(),center=sorted[sorted.count/2]
            let agreeing=values.filter { abs($0.1-center) <= 0.075 }
            guard agreeing.count >= 2,distinctViews(agreeing.map(\.0)) else { return nil }
            let heights=agreeing.map(\.1).sorted()
            return BedHeadboardBoundary(normalizedX:-0.92+Double(column)*0.23,height:heights[heights.count/2],
                                        frameIDs:agreeing.map { $0.0.frameID })
        }
    }
    private static func measuredProfile(_ boundaries:[BedHeadboardBoundary],bed:ScanPhotoProjection.Box) -> [Double]? {
        // Missing tips, occluding lamps or patterned/wall ambiguity are deliberately nil.
        // The original usable furniture remains a template when full-width evidence lacks.
        guard boundaries.count == 9,let maximum=boundaries.map(\.height).max(),maximum > 0.1 else { return nil }
        let base=bed.extent.y*1.5
        let heights=boundaries.map { (base+$0.height)/(base+maximum) }
        guard heights.allSatisfy({ $0 >= 0.2 && $0 <= 1 }) else { return nil }
        return heights
    }
    private static func median(_ colors:[SIMD3<Double>]) -> SIMD3<Double> {
        var rgb=SIMD3<Double>.zero
        for channel in 0..<3 { let sorted=colors.map { $0[channel] }.sorted();rgb[channel]=sorted[sorted.count/2] }
        return rgb
    }
    private static func hex(_ rgb:SIMD3<Double>) -> String {
        let c=(0..<3).map { min(255,max(0,Int((rgb[$0]*255).rounded()))) }
        return String(format:"#%02X%02X%02X",c[0],c[1],c[2])
    }
}

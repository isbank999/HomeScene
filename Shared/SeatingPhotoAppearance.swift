import Foundation
import simd

struct SeatingPhotoSample: Codable {
    let frameID: UUID
    let role: String
    let localPoint: [Double]
    let uv: [Double]
    let hex: String
}

struct SeatingPhotoEvidence: Codable {
    let objectID: UUID
    let sourceScanDigest: String
    let recipe: SeatingAppearanceRecipe
    let frameIDs: [UUID]
    let confidence: Double
    /// Fixed role keys: top, frame, seat, back. A corroborated single-view seat
    /// remains one view here, rather than pretending a second photo saw it.
    let partFrameIDs: [String: [UUID]]
    let samples: [SeatingPhotoSample]
    let styleEvidence: [String: Double]
}

/// Local photo-to-part projection, with occlusion and separate material roles.
/// Edge strips keep equipment on a desk from becoming the desk's own material.
enum SeatingPhotoAppearance {
    static func estimate(scene: SceneDocument) throws -> [SeatingPhotoEvidence] {
        try Task.checkCancellation()
        guard let assets=scene.assets,let catalog=scene.catalog,let capture=scene.scanCapture,
              catalog.isValid,capture.isValid,catalog.sceneID == scene.id,capture.roomSceneID == scene.id,
              catalog.scanDigest == assets.scan,capture.scanDigest == assets.scan,catalog.modelDigest == assets.model,
              capture.frames.count >= 2,catalog.objects.count <= 512,
              capture.referenceOriginTransform.map(ScanPhotoProjection.isRigid) ?? true else { return [] }
        return try estimate(catalog:catalog,frames:capture.frames)
    }
    /// Photo poses must already share the confirmed layout coordinate system.
    static func estimate(catalog:SceneObjectCatalog,frames:[ScanReferenceFrame])throws->[SeatingPhotoEvidence] {
        guard catalog.isValid,catalog.objects.count<=512,(2...64).contains(frames.count) else { return [] }
        let boxes=catalog.objects.compactMap(ScanPhotoProjection.Box.init)
        let targets=boxes.filter { $0.object.kind == .furniture && (["chair","table","desk"].contains($0.object.category) || ($0.object.category == "sofa" && $0.object.dimensions[0]<=1.25 && $0.object.dimensions[2]<=1.3)) }
        guard !targets.isEmpty else { return [] }
        let openings=boxes.filter { [.door,.window,.opening].contains($0.object.kind) }
        var observations: [UUID: [Observation]]=[:]
        var styles: [UUID: [StyleObservation]]=[:]
        for frame in frames {
            try Task.checkCancellation()
            guard ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),
                  let camera=ScanPhotoProjection.matrix(frame.cameraTransform) else { continue }
            let raster=try ReferenceColorRaster(data:frame.jpeg)
            let point=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
            for target in targets {
                try Task.checkCancellation()
                let context=Context(target:target,frame:frame,raster:raster,camera:camera,inverseCamera:camera.inverse,point:point,boxes:boxes,structuralBoxes:boxes.filter { $0.object.kind != .furniture },openings:openings)
                let c=target.local(point),e=target.extent
                if (target.object.category == "chair" || target.object.category == "sofa") {
                    if c.y > e.y+0.10 {
                        let points=grid(xs:9,ys:9) { x,v in SIMD3(x*e.x*0.70,-e.y+2*e.y*0.45,(-0.35+(v+1)*0.525)*e.z) }
                        if let observation=observe(context,points:points,role:"seat",incidence:(c.y+e.y*0.1)/max(0.1,simd_length(c-SIMD3(0,-e.y*0.1,0)))) {
                            observations[target.object.id,default:[]].append(observation)
                        }
                    }
                    let center=SIMD3(0,e.y*0.7,-e.z*0.82)
                    let incidence=(c.z+e.z*0.82)/max(0.1,simd_length(c-center))
                    if incidence >= 0.025,c.y > -e.y*0.2 {
                        let points=grid(xs:9,ys:9) { x,v in SIMD3(x*e.x*0.70,-e.y+2*e.y*(0.76+(v+1)*0.09),-e.z*0.82) }
                        if let observation=observe(context,points:points,role:"back",incidence:max(0.15,incidence)) {
                            observations[target.object.id,default:[]].append(observation)
                            // The broad, continuous upper back and independently
                            // photographed padded seat justify only a soft family
                            // match, never a measured outline or leather claim.
                            styles[target.object.id,default:[]].append(StyleObservation(frameID:frame.id,camera:camera,
                                side:0,coverage:observation.share,contrast:0,span:Double(observation.count)/81,sampleCount:observation.count))
                        }
                    }
                } else {
                    if c.y > e.y+0.12 {
                        var points: [SIMD3<Double>]=[]
                        // The front edge is less likely to hold a screen or mat
                        // than the center. Coverage is checked in image space.
                        for x in 0..<33 { for z in 0..<7 {
                            points.append(SIMD3((-0.92+Double(x)*1.84/32)*e.x,e.y,(0.72+Double(z)*0.26/6)*e.z))
                        } }
                        if let observation=observe(context,points:points,role:"top",incidence:(c.y-e.y)/max(0.1,simd_length(c-SIMD3(0,e.y,0)))) {
                            observations[target.object.id,default:[]].append(observation)
                        }
                    }
                    if c.z > e.z+0.12 {
                        var points: [SIMD3<Double>]=[]
                        for x in 0..<33 { for y in 0..<7 {
                            points.append(SIMD3((-0.90+Double(x)*1.80/32)*e.x,-e.y+2*e.y*(0.82+Double(y)*0.14/6),e.z*0.96))
                        } }
                        if let observation=observe(context,points:points,role:"frame",incidence:(c.z-e.z)/max(0.1,simd_length(c))) {
                            observations[target.object.id,default:[]].append(observation)
                            styles[target.object.id,default:[]] += pedestal(context,color:observation.rgb)
                        }
                    }
                }
            }
        }
        var result: [SeatingPhotoEvidence]=[]
        for target in targets {
            try Task.checkCancellation()
            let values=observations[target.object.id] ?? []
            var roles: [String: Consensus]=[:]
            for role in ["top","frame","seat","back"] {
                if let value=consensus(values.filter { $0.role == role }) { roles[role]=value }
            }
            if (target.object.category == "chair" || target.object.category == "sofa"),roles["seat"] == nil,let back=roles["back"] {
                // A close-up can show the seat once while two oblique views see
                // its matching back. Retain its true single-view provenance.
                let candidates=values.filter { $0.role == "seat" && $0.count >= 16 && $0.share >= 0.55 && compatible($0.rgb,back.rgb) }
                if let best=candidates.max(by:{ $0.weight < $1.weight }) {
                    roles["seat"]=Consensus(rgb:best.rgb,observations:[best],confidence:0.64)
                }
            }
            guard !roles.isEmpty else { continue }
            var recipe=SeatingAppearanceRecipe(kind:target.object.category == "sofa" ? .sofa:(target.object.category == "chair" ? .chair:(target.object.category == "desk" ? .desk:.table)),
                topHex:roles["top"].map { hex($0.rgb) },frameHex:roles["frame"].map { hex($0.rgb) },
                seatHex:roles["seat"].map { hex($0.rgb) },backHex:roles["back"].map { hex($0.rgb) })
            var metrics: [String: Double]=[:]
            if (recipe.kind == .chair || recipe.kind == .sofa),let back=roles["back"],let seat=roles["seat"],compatible(back.rgb,seat.rgb) {
                let broad=back.observations.filter { $0.share >= 0.55 && $0.count >= 30 }
                if broad.count >= 2,distinctViews(broad.map(\.camera)) {
                    recipe.chairStyle = .paddedBack
                    metrics["backCoverage"]=broad.map(\.share).min()
                    metrics["backViewCount"]=Double(broad.count)
                    metrics["seatViewCount"]=Double(seat.observations.count)
                    metrics["seatBackColorDistance"]=simd_distance(back.rgb,seat.rgb)
                }
            } else if recipe.kind != .chair && recipe.kind != .sofa,roles["frame"] != nil {
                let values=styles[target.object.id] ?? []
                for side in [-1,1] {
                    let support=values.filter { $0.side == side && $0.coverage >= 0.60 && $0.contrast >= 0.12 && $0.span >= 0.12 }
                    let clear=support.filter { $0.sampleCount>=24 && $0.coverage>=0.75 && $0.contrast>=0.18 && $0.span>=0.18 }
                    let confirmed=support.count>=2 && distinctViews(support.map(\.camera)) ? support:clear
                    // One clearly visible continuous pedestal can choose a coarse
                    // cartoon family after the desk colours have independent views.
                    // Keep its true view count; this is not a measured outline.
                    if !confirmed.isEmpty {
                        recipe.tableStyle=side == 1 ? .rightPedestal:.leftPedestal
                        metrics["pedestalCoverage"]=confirmed.map(\.coverage).min()
                        metrics["centerOpeningContrast"]=confirmed.map(\.contrast).min()
                        metrics["pedestalVisibleHeight"]=confirmed.map(\.span).min()
                        metrics["pedestalViewCount"]=Double(confirmed.count)
                        break
                    }
                }
            }
            guard recipe.isValid else { continue }
            let all=roles.values.flatMap(\.observations)
            let ids=Array(Set(all.map(\.frameID))).sorted { $0.uuidString < $1.uuidString }
            guard ids.count >= 2 else { continue }
            result.append(SeatingPhotoEvidence(objectID:target.object.id,sourceScanDigest:catalog.scanDigest,recipe:recipe,
                frameIDs:ids,confidence:roles.values.map(\.confidence).reduce(0,+)/Double(roles.count),
                partFrameIDs:roles.mapValues { Array(Set($0.observations.map(\.frameID))).sorted { $0.uuidString < $1.uuidString } },
                samples:all.flatMap { Array($0.samples.prefix(16)) },styleEvidence:metrics))
        }
        return result
    }

    private struct Context {
        let target: ScanPhotoProjection.Box
        let frame: ScanReferenceFrame
        let raster: ReferenceColorRaster
        let camera: simd_double4x4
        let inverseCamera: simd_double4x4
        let point: SIMD3<Double>
        let boxes: [ScanPhotoProjection.Box]
        let structuralBoxes: [ScanPhotoProjection.Box]
        let openings: [ScanPhotoProjection.Box]
    }
    private struct Observation {
        let frameID: UUID
        let camera: simd_double4x4
        let role: String
        let rgb: SIMD3<Double>
        let share: Double
        let count: Int
        let incidence: Double
        let samples: [SeatingPhotoSample]
        var weight: Double { Double(count)*share*max(0.15,incidence) }
    }
    private struct Consensus {
        let rgb: SIMD3<Double>
        let observations: [Observation]
        let confidence: Double
    }
    private struct StyleObservation {
        let frameID: UUID
        let camera: simd_double4x4
        let side: Int
        let coverage: Double
        let contrast: Double
        let span: Double
        let sampleCount: Int
    }
    private static func grid(xs: Int,ys: Int,make: (Double,Double)->SIMD3<Double>) -> [SIMD3<Double>] {
        (0..<xs).flatMap { x in (0..<ys).map { y in make(-1+2*Double(x)/Double(xs-1),-1+2*Double(y)/Double(ys-1)) } }
    }
    private static func observe(_ context: Context,points: [SIMD3<Double>],role: String,incidence: Double) -> Observation? {
        guard incidence.isFinite,incidence >= 0.10 else { return nil }
        var colors: [SIMD3<Double>]=[],samples: [SeatingPhotoSample]=[],unique=Set<Int>()
        for point in points {
            guard let value=pixel(context,local:point) else { continue }
            let index=Int(value.uv.y*Double(context.raster.height))*context.raster.width+Int(value.uv.x*Double(context.raster.width))
            guard unique.insert(index).inserted else { continue }
            colors.append(value.rgb)
            samples.append(SeatingPhotoSample(frameID:context.frame.id,role:role,localPoint:[point.x,point.y,point.z],
                uv:[value.uv.x,value.uv.y],hex:hex(value.rgb)))
        }
        guard colors.count >= 10 else { return nil }
        let members=dominant(colors)
        let share=Double(members.count)/Double(colors.count)
        guard members.count >= 8,share >= (role == "top" ? 0.40:0.50) else { return nil }
        return Observation(frameID:context.frame.id,camera:context.camera,role:role,rgb:median(members.map { colors[$0] }),
            share:share,count:members.count,incidence:incidence,samples:members.map { samples[$0] })
    }
    private static func pixel(_ context: Context,local: SIMD3<Double>,shapeOnly: Bool=false) -> (uv: SIMD2<Double>,rgb: SIMD3<Double>)? {
        let world=context.target.world(local)
        guard let uv=ScanPhotoProjection.project(world,inverseCamera:context.inverseCamera,frame:context.frame),
              !ScanPhotoProjection.occluded(from:context.point,to:world,target:context.target.object.id,boxes:shapeOnly ? context.structuralBoxes:context.boxes,openings:context.openings) else { return nil }
        let r=context.raster,px=min(r.width-1,Int(uv.x*Double(r.width))),py=min(r.height-1,Int(uv.y*Double(r.height)))
        var values: [SIMD3<Double>]=[]
        for y in max(0,py-1)...min(r.height-1,py+1) { for x in max(0,px-1)...min(r.width-1,px+1) {
            let i=(y*r.width+x)*4,alpha=Double(r.rgba[i+3])/255
            guard alpha >= 0.95 else { continue }
            let rgb=SIMD3(Double(r.rgba[i]),Double(r.rgba[i+1]),Double(r.rgba[i+2]))/(255*alpha)
            guard rgb.max() > 0.016,rgb.min() < 0.985 else { continue };values.append(rgb)
        } }
        return values.count >= 5 ? (uv,median(values)):nil
    }
    private static func dominant(_ colors: [SIMD3<Double>]) -> [Int] {
        var best: [Int]=[]
        for seed in colors {
            let members=colors.indices.filter { simd_distance(colors[$0],seed) <= 0.16 }
            if members.count > best.count { best=members }
        };return best
    }
    private static func consensus(_ values: [Observation]) -> Consensus? {
        guard values.count >= 2 else { return nil }
        for anchor in values.sorted(by:{ $0.weight > $1.weight }) {
            let agreeing=values.filter { compatible($0.rgb,anchor.rgb) }
            guard agreeing.count >= 2,distinctViews(agreeing.map(\.camera)),agreeing.reduce(0,{ $0+$1.count }) >= 20 else { continue }
            let share=agreeing.map(\.share).reduce(0,+)/Double(agreeing.count)
            let confidence=min(0.92,0.35*Double(agreeing.count)/Double(values.count)+0.35*share+0.2*min(1,Double(anchor.count)/40)+0.1*min(1,Double(agreeing.count)/3))
            guard confidence >= 0.60 else { continue }
            return Consensus(rgb:anchor.rgb,observations:agreeing,confidence:confidence)
        };return nil
    }
    private static func compatible(_ a: SIMD3<Double>,_ b: SIMD3<Double>) -> Bool {
        let sa=a.x+a.y+a.z,sb=b.x+b.y+b.z
        return sa > 0.04 && sb > 0.04 && max(sa,sb)/min(sa,sb) <= 2.5
            && simd_distance(a/sa,b/sb) <= 0.13 && simd_distance(a,b) <= 0.48
    }
    private static func distinctViews(_ cameras: [simd_double4x4]) -> Bool {
        guard let first=cameras.first else { return false }
        return cameras.dropFirst().contains { value in
            let a=first.columns.3,b=value.columns.3,af=first.columns.2,bf=value.columns.2
            return simd_length(SIMD3(a.x-b.x,a.y-b.y,a.z-b.z)) >= 0.05
                || simd_dot(SIMD3(af.x,af.y,af.z),SIMD3(bf.x,bf.y,bf.z)) < cos(0.06)
        }
    }
    private static func pedestal(_ context: Context,color: SIMD3<Double>) -> [StyleObservation] {
        let e=context.target.extent
        // A coarse furniture bounding box includes empty gaps and can overlap
        // an adjacent drawer pedestal. For the family hint only, compare actual
        // visible photo continuity against the central knee opening; walls and
        // floors still occlude it. All material colours keep full proxy occlusion.
        var result: [StyleObservation]=[]
        for side in [-1,1] {
            var seen=0,matches=0,center: [SIMD3<Double>]=[],levels: [Double]=[]
            for y in 0..<11 { for x in 0..<5 {
                let v=0.40+Double(y)*0.04
                let point=SIMD3(Double(side)*(0.45+Double(x)*0.10)*e.x,-e.y+2*e.y*v,e.z*0.96)
                if let value=pixel(context,local:point,shapeOnly:true) {
                    seen += 1
                    if compatible(value.rgb,color) { matches += 1;levels.append(v) }
                }
                if let value=pixel(context,local:SIMD3((-0.20+Double(x)*0.10)*e.x,point.y,point.z),shapeOnly:true) { center.append(value.rgb) }
            } }
            guard seen >= 8,matches >= 6,center.count >= 6,let low=levels.min(),let high=levels.max() else { continue }
            result.append(StyleObservation(frameID:context.frame.id,camera:context.camera,side:side,
                coverage:Double(matches)/Double(seen),contrast:simd_distance(median(center),color),span:high-low,sampleCount:seen))
        }
        return result
    }
    private static func median(_ colors: [SIMD3<Double>]) -> SIMD3<Double> {
        SIMD3((0..<3).map { c in let values=colors.map { $0[c] }.sorted();return values[values.count/2] })
    }
    private static func hex(_ rgb: SIMD3<Double>) -> String {
        let c=(0..<3).map { min(255,max(0,Int((rgb[$0]*255).rounded()))) }
        return String(format:"#%02X%02X%02X",c[0],c[1],c[2])
    }
}

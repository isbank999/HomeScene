import Foundation
import simd

enum ScanPhotoColorSource: String { case direct, roomPalette }
enum ScanPhotoTextureHint: String { case woodPlanks }

struct ScanObjectColorEstimate {
    let objectID: UUID
    let hex: String
    let confidence: Double
    let frameCount: Int
    let sampleCount: Int
    /// A direct projection or a clearly identified inference from this room's other wall faces.
    var source: ScanPhotoColorSource = .direct
    /// Display reflectance for the cartoon style. `hex` always retains the photograph color.
    var cartoonHex: String? = nil
    var textureHint: ScanPhotoTextureHint? = nil
}

/// Estimates each scanned surface separately, using only photographs from that exact scan.
/// Nothing here changes a scene, writes a file or sends an image outside the device.
enum ScanPhotoColors {
    static func estimate(scene: SceneDocument) throws -> [ScanObjectColorEstimate] {
        try Task.checkCancellation()
        guard let capture = scene.scanCapture, let catalog = scene.catalog, let assets = scene.assets,
              capture.isValid, catalog.isValid, capture.roomSceneID == scene.id, catalog.sceneID == scene.id,
              capture.scanDigest == assets.scan, catalog.scanDigest == assets.scan,
              catalog.modelDigest == assets.model, catalog.objects.count <= 512,
              capture.referenceOriginTransform.map(ScanPhotoProjection.isRigid) ?? true,
              capture.frames.count >= 2 else { return [] }
        return try estimate(catalog:catalog,frames:capture.frames)
    }

    /// Same projection/occlusion and multi-view consensus for a confirmed local layout.
    static func estimate(catalog:SceneObjectCatalog,frames:[ScanReferenceFrame],inferWallPalette:Bool=true)throws->[ScanObjectColorEstimate] {
        guard catalog.isValid,catalog.objects.count<=512,(2...64).contains(frames.count) else { return [] }
        // CapturedRoom.Object/Surface.transform is retained verbatim by SceneObjectCatalog.
        // It already describes the session scene. referenceOriginTransform is an opaque Codable
        // archive field, NOT a public room-to-AR conversion; applying it again misprojects scans.
        // Camera.transform and intrinsics follow ARKit's fixed landscape sensor coordinates:
        // +X right, +Y up, -Z forward. displayRotation rotates only the UI, never the raw JPEG/K.
        let boxes = catalog.objects.compactMap(ScanPhotoProjection.Box.init)
        let targets = boxes.filter { [.wall, .floor, .furniture].contains($0.object.kind) }
        let openings = boxes.filter { [.door, .window, .opening].contains($0.object.kind) }
        guard !targets.isEmpty else { return [] }
        // Keep the total structural sample budget comparable to the old 25-point
        // pass even for unusually fragmented catalogs; normal rooms use 31 × 31.
        let surfaceCount=max(1,targets.filter { [.wall,.floor].contains($0.object.kind) }.count)
        var surfaceSide=max(5,min(31,Int(sqrt(12_000/Double(surfaceCount)))))
        if surfaceSide%2==0 { surfaceSide-=1 }
        var observations: [UUID: [FrameColor]] = [:]
        for frame in frames {
            try Task.checkCancellation()
            guard let camera = ScanPhotoProjection.matrix(frame.cameraTransform),
                  ScanPhotoProjection.isRigid(frame.cameraTransform), ScanPhotoProjection.validIntrinsics(frame) else { continue }
            let raster = try ReferenceColorRaster(data: frame.jpeg)
            let cameraPoint = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
            let inverse = camera.inverse
            for target in targets {
                try Task.checkCancellation()
                var colors: [SIMD3<Double>] = []
                var pixels = Set<Int>()
                var floorSamples: [Int: SIMD3<Double>] = [:]
                let candidateSamples = target.samples(toward: cameraPoint,surfaceGridSide:surfaceSide)
                for (sampleIndex,sample) in candidateSamples.enumerated() {
                    if target.object.kind == .wall && openings.contains(where: { $0.containsSurface(sample) }) { continue }
                    guard let uv = ScanPhotoProjection.project(sample, inverseCamera: inverse, frame: frame),
                          !ScanPhotoProjection.occluded(from: cameraPoint, to: sample, target: target.object.id,
                                                        boxes: boxes, openings: openings) else { continue }
                    let px = min(raster.width - 1, Int(uv.x * Double(raster.width)))
                    let py = min(raster.height - 1, Int(uv.y * Double(raster.height)))
                    guard pixels.insert(py * raster.width + px).inserted,
                          let rgb = sampleColor(raster, px: px, py: py) else { continue }
                    colors.append(rgb)
                    if target.object.kind == .floor { floorSamples[sampleIndex] = rgb }
                }
                // A bed/sofa's primary color means its central horizontal textile, not a nearby
                // headboard or arm. Partial close-ups cannot justify tinting the whole model.
                let minimumSamples = target.requiresPrimarySurface ? max(20, Int(ceil(Double(candidateSamples.count) * 0.75))) : 8
                guard colors.count >= minimumSamples, let cluster = dominant(colors),
                      cluster.share >= (target.requiresPrimarySurface ? 0.6 : 0.45) else { continue }
                observations[target.object.id, default: []].append(FrameColor(rgb: cluster.rgb, dominance: cluster.share,
                                                                            count: cluster.count, camera: camera, woodPattern: target.object.kind == .floor && woodPattern(floorSamples,side:surfaceSide)))
            }
        }
        var result: [ScanObjectColorEstimate] = []
        for target in targets {
            try Task.checkCancellation()
            guard let frames = observations[target.object.id], frames.count >= 2,
                  let consensus = dominant(frames.map(\.rgb)), consensus.share >= 0.6 else { continue }
            let agreeing = frames.filter { simd_distance($0.rgb, consensus.rgb) <= clusterRadius }
            guard agreeing.count >= 2, distinctViewpoints(agreeing) else { continue }
            let sampleCount = agreeing.reduce(0) { $0 + $1.count }
            guard sampleCount >= 16 else { continue }
            let meanDominance = agreeing.reduce(0) { $0 + $1.dominance } / Double(agreeing.count)
            let agreement = Double(agreeing.count) / Double(frames.count)
            let confidence = 0.4 * agreement + 0.3 * meanDominance
                + 0.2 * min(1, Double(sampleCount) / 40) + 0.1 * min(1, Double(agreeing.count) / 4)
            guard confidence >= 0.55 else { continue }
            let rgb = median(agreeing.map(\.rgb))
            let channels = (0..<3).map { min(255, max(0, Int((rgb[$0] * 255).rounded()))) }
            result.append(.init(objectID: target.object.id,
                                hex: String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2]),
                                confidence: confidence, frameCount: agreeing.count, sampleCount: sampleCount,
                                cartoonHex: target.object.kind == .wall ? creamReflectance(rgb) : nil,
                                textureHint: target.object.kind == .floor && agreeing.filter(\.woodPattern).count >= 2 ? .woodPlanks : nil))
        }
        return inferWallPalette ? roomWallPalette(result, catalog: catalog):result
    }

    /// A warm, near-neutral painted wall photographed under an incandescent cast is not
    /// a brown wall. Keep the measured JPEG value above; only the miniature reflectance
    /// removes that lighting cast, leaving a restrained cream tint instead of default grey.
    private static func creamReflectance(_ rgb: SIMD3<Double>) -> String? {
        let hi=rgb.max(),lo=rgb.min()
        guard hi >= 0.63,lo >= 0.42,hi-lo <= 0.36,
              rgb.x >= rgb.z-0.035,rgb.y >= rgb.z-0.035,
              abs(rgb.x-rgb.y) <= 0.17 else { return nil }
        let red=0.95,green=red-min(0.025,max(0,(rgb.x-rgb.y)*0.18)),blue=red-min(0.055,max(0,(rgb.x-rgb.z)*0.22))
        return hex(SIMD3(red,green,blue))
    }
    private static func hex(_ rgb: SIMD3<Double>) -> String {
        let channels=(0..<3).map { min(255,max(0,Int((rgb[$0]*255).rounded()))) }
        return String(format:"#%02X%02X%02X",channels[0],channels[1],channels[2])
    }
    private static func parse(_ hex: String) -> SIMD3<Double>? {
        guard hex.count==7,hex.first=="#",let value=UInt32(hex.dropFirst(),radix:16) else { return nil }
        return SIMD3(Double((value>>16)&255),Double((value>>8)&255),Double(value&255))/255
    }
    /// Majority wall paint may fill a small unobserved/occluded return beside a window.
    /// Never infer a whole room from one face, or erase a full-size contrasting wall.
    private static func roomWallPalette(_ measured: [ScanObjectColorEstimate], catalog: SceneObjectCatalog) -> [ScanObjectColorEstimate] {
        let walls=catalog.objects.filter { $0.kind == .wall }
        let direct=measured.filter { value in walls.contains(where:{ $0.id==value.objectID }) && value.cartoonHex != nil }
        guard direct.count>=2 else { return measured }
        let colors=direct.compactMap { parse($0.hex) }
        guard colors.count==direct.count,let consensus=dominant(colors),consensus.share>=0.75 else { return measured }
        let supporters=direct.filter { value in parse(value.hex).map { simd_distance($0,consensus.rgb)<=clusterRadius } ?? false }
        guard supporters.count>=2 else { return measured }
        let areas=supporters.compactMap { value in walls.first(where:{$0.id==value.objectID}).map { $0.dimensions[0]*$0.dimensions[1] } }.sorted()
        let supportingArea=areas.reduce(0,+),totalArea=walls.reduce(0) { $0+$1.dimensions[0]*$1.dimensions[1] }
        guard let medianArea=areas.dropFirst(areas.count/2).first,supportingArea>=totalArea*0.6,
              let cream=creamReflectance(consensus.rgb) else { return measured }
        let supporterIDs=Set(supporters.map(\.objectID))
        var result=measured
        for wall in walls where !supporterIDs.contains(wall.id) {
            let previous=result.first { $0.objectID==wall.id }
            // A known full-sized accent is retained. A narrow proxy beside a window can
            // sample curtain, glass or a shelf absent from RoomPlan's furniture boxes.
            guard previous==nil || wall.dimensions[0]*wall.dimensions[1] <= medianArea*0.45 else { continue }
            result.removeAll { $0.objectID==wall.id }
            result.append(.init(objectID:wall.id,hex:hex(consensus.rgb),
                                confidence:min(0.85,supporters.map(\.confidence).min() ?? 0.55),
                                frameCount:supporters.map(\.frameCount).min() ?? 2,
                                sampleCount:supporters.reduce(0) { $0+$1.sampleCount },
                                source:.roomPalette,cartoonHex:cream))
        }
        return result
    }
    /// A material suggestion needs both a wood-like chroma and directional variation
    /// on the projected floor lattice. A flat brown photograph cannot imply planks.
    private static func woodPattern(_ points: [Int: SIMD3<Double>], side: Int) -> Bool {
        guard points.count>=20,(5...31).contains(side) else { return false }
        let rgb=median(Array(points.values))
        guard rgb.x>rgb.y*1.22,rgb.y>rgb.z*1.16,rgb.x-rgb.z>0.10,
              rgb.x>0.15,rgb.x<0.82 else { return false }
        var a:[Double]=[],b:[Double]=[]
        for (index,color) in points {
            if let neighbor=points[index+side] { a.append(simd_distance(color,neighbor)) }
            if index%side<side-1,let neighbor=points[index+1] { b.append(simd_distance(color,neighbor)) }
        }
        guard a.count>=8,b.count>=8 else { return false }
        a.sort();b.sort()
        let x=a[a.count/2],y=b[b.count/2],hi=max(x,y),lo=min(x,y)
        return hi>=0.025 && hi<=0.30 && hi>=max(0.012,lo)*1.35
    }

    private struct FrameColor {
        let rgb: SIMD3<Double>
        let dominance: Double
        let count: Int
        let camera: simd_double4x4
        let woodPattern: Bool
    }
    private static let clusterRadius = 0.20
    private static func dominant(_ colors: [SIMD3<Double>]) -> (rgb: SIMD3<Double>, share: Double, count: Int)? {
        guard !colors.isEmpty else { return nil }
        // Quantized candidate seeds keep work bounded and deterministic; neighboring bins merge.
        var bins: [Int: [SIMD3<Double>]] = [:]
        for color in colors {
            let key = (Int(color.x * 7) << 8) | (Int(color.y * 7) << 4) | Int(color.z * 7)
            bins[key, default: []].append(color)
        }
        let seeds = bins.keys.sorted().compactMap { bins[$0].map(median) }
        var best: [SIMD3<Double>] = []
        for seed in seeds {
            let members = colors.filter { simd_distance($0, seed) <= clusterRadius }
            if members.count > best.count { best = members }
        }
        guard !best.isEmpty else { return nil }
        return (median(best), Double(best.count) / Double(colors.count), best.count)
    }
    private static func median(_ colors: [SIMD3<Double>]) -> SIMD3<Double> {
        var value = SIMD3<Double>.zero
        for c in 0..<3 { let sorted = colors.map { $0[c] }.sorted(); value[c] = sorted[sorted.count / 2] }
        return value
    }
    private static func distinctViewpoints(_ frames: [FrameColor]) -> Bool {
        guard let first = frames.first else { return false }
        return frames.dropFirst().contains { frame in
            let a = first.camera.columns.3, b = frame.camera.columns.3
            let movement = simd_length(SIMD3(a.x-b.x, a.y-b.y, a.z-b.z))
            let firstForward = first.camera.columns.2, forward = frame.camera.columns.2
            return movement >= 0.05 || simd_dot(SIMD3(firstForward.x,firstForward.y,firstForward.z),
                                               SIMD3(forward.x,forward.y,forward.z)) < cos(0.06)
        }
    }
    private static func sampleColor(_ raster: ReferenceColorRaster, px: Int, py: Int) -> SIMD3<Double>? {
        var colors: [SIMD3<Double>] = []
        for y in max(0,py-1)...min(raster.height-1,py+1) {
            for x in max(0,px-1)...min(raster.width-1,px+1) {
                let i = (y * raster.width + x) * 4
                let alpha = Double(raster.rgba[i+3]) / 255
                guard alpha >= 0.95 else { continue }
                let rgb = SIMD3(Double(raster.rgba[i]),Double(raster.rgba[i+1]),Double(raster.rgba[i+2])) / (255 * alpha)
                // Completely clipped pixels cannot establish the underlying surface color.
                guard rgb.max() > 0.016, rgb.min() < 0.985 else { continue }
                colors.append(rgb)
            }
        }
        return colors.count >= 5 ? median(colors) : nil
    }
}

/// Raw-sensor projection and conservative visibility checks, independent of RealityKit rendering.
enum ScanPhotoProjection {
    static func matrix(_ values: [Double]) -> simd_double4x4? {
        guard values.count == 16, values.allSatisfy(\.isFinite) else { return nil }
        return simd_double4x4(columns: (SIMD4(values[0],values[1],values[2],values[3]),
                                       SIMD4(values[4],values[5],values[6],values[7]),
                                       SIMD4(values[8],values[9],values[10],values[11]),
                                       SIMD4(values[12],values[13],values[14],values[15])))
    }
    static func isRigid(_ values: [Double]) -> Bool {
        guard ScanReferenceFrame.validTransform(values), let m = matrix(values) else { return false }
        let axes = [m.columns.0,m.columns.1,m.columns.2].map { SIMD3($0.x,$0.y,$0.z) }
        return axes.allSatisfy { abs(simd_length($0)-1) < 0.015 }
            && abs(simd_dot(axes[0],axes[1])) < 0.015 && abs(simd_dot(axes[0],axes[2])) < 0.015
            && abs(simd_dot(axes[1],axes[2])) < 0.015 && simd_dot(simd_cross(axes[0],axes[1]),axes[2]) > 0.985
    }
    static func validIntrinsics(_ frame: ScanReferenceFrame) -> Bool {
        let k = frame.intrinsics
        return k.count == 9 && k.allSatisfy(\.isFinite) && k[0] > 0 && k[4] > 0
            && abs(k[2]) < 0.0001 && abs(k[5]) < 0.0001 && abs(k[8]-1) < 0.0001
            && (0...Double(frame.width)).contains(k[6]) && (0...Double(frame.height)).contains(k[7])
    }
    static func project(_ point: SIMD3<Double>, inverseCamera: simd_double4x4, frame: ScanReferenceFrame) -> SIMD2<Double>? {
        let p = inverseCamera * SIMD4(point,1), depth = -p.z
        guard depth >= 0.18, depth <= 12 else { return nil }
        let k = frame.intrinsics
        let u = (k[0] * p.x - k[3] * p.y) / depth + k[6]
        let v = (k[1] * p.x - k[4] * p.y) / depth + k[7]
        let uv = SIMD2(u / Double(frame.width), v / Double(frame.height))
        guard uv.x.isFinite, uv.y.isFinite, (0.025...0.975).contains(uv.x), (0.025...0.975).contains(uv.y) else { return nil }
        return uv
    }

    /// World-space camera half-spaces. Exclusion is conservative for complete
    /// triangles/bounds, including faces crossing the near plane. It does not
    /// decide visibility or relax any per-sample depth evidence.
    struct Frustum {
        let planes:[SIMD4<Double>]
        init?(frame:ScanReferenceFrame) {
            guard ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),
                  let camera=ScanPhotoProjection.matrix(frame.cameraTransform) else { return nil }
            let m=camera.inverse
            let x=SIMD4(m.columns.0.x,m.columns.1.x,m.columns.2.x,m.columns.3.x)
            let y=SIMD4(m.columns.0.y,m.columns.1.y,m.columns.2.y,m.columns.3.y)
            let z = -SIMD4(m.columns.0.z,m.columns.1.z,m.columns.2.z,m.columns.3.z)
            let k=frame.intrinsics,u=k[0]*x-k[3]*y+k[6]*z,v=k[1]*x-k[4]*y+k[7]*z
            planes=[z-SIMD4(0,0,0,0.18),SIMD4(0,0,0,6)-z,
                    u-Double(frame.width)*0.025*z,Double(frame.width)*0.975*z-u,
                    v-Double(frame.height)*0.025*z,Double(frame.height)*0.975*z-v]
        }
        func intersects(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ c:SIMD3<Double>)->Bool {
            let aa=SIMD4(a,1),bb=SIMD4(b,1),cc=SIMD4(c,1)
            for p in planes where simd_dot(p,aa) < -1e-8 && simd_dot(p,bb) < -1e-8 && simd_dot(p,cc) < -1e-8 { return false }
            return true
        }
        func intersects(low:SIMD3<Double>,high:SIMD3<Double>)->Bool {
            let center=(low+high)/2,extent=(high-low)/2
            for p in planes {
                let n=SIMD3(p.x,p.y,p.z)
                if simd_dot(n,center)+p.w+simd_dot(simd_abs(n),extent) < -1e-8 { return false }
            }
            return true
        }
    }

    struct Box {
        let object: SceneObject
        let transform: simd_double4x4
        let inverse: simd_double4x4
        let extent: SIMD3<Double>
        init?(_ object: SceneObject) {
            guard object.isValid, isRigid(object.transform), let matrix = matrix(object.transform),
                  object.dimensions.allSatisfy({ $0 <= 50 }),
                  [.wall,.floor,.door,.window,.opening,.furniture].contains(object.kind) else { return nil }
            self.object = object; transform = matrix; inverse = matrix.inverse
            extent = SIMD3(object.dimensions[0],object.dimensions[1],object.dimensions[2]) / 2
        }
        func world(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let value = transform * SIMD4(p,1); return SIMD3(value.x,value.y,value.z)
        }
        func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let value = inverse * SIMD4(p,1); return SIMD3(value.x,value.y,value.z)
        }
        var requiresPrimarySurface: Bool { object.kind == .furniture && ["bed","sofa"].contains(object.category) }
        func samples(toward camera: SIMD3<Double>, surfaceGridSide: Int=31) -> [SIMD3<Double>] {
            let c = local(camera)
            let side=max(5,min(31,surfaceGridSide))
            let structuralCoordinates=(0..<side).map { -0.94+Double($0)*1.88/Double(side-1) }
            let coordinates: [Double] = [.wall,.floor].contains(object.kind) ? structuralCoordinates : (requiresPrimarySurface ? [-0.6,-0.4,-0.2,0,0.2,0.4,0.6] : [-0.8,-0.4,0,0.4,0.8])
            var result: [SIMD3<Double>] = []
            if requiresPrimarySurface && c.y <= extent.y+0.15 { return [] }
            let floorNormal=(0..<3).min { extent[$0] < extent[$1] } ?? 2
            let axes = requiresPrimarySurface ? [1] : (object.kind == .furniture ? [0,1,2] : (object.kind == .floor ? [floorNormal] : [2]))
            for axis in axes {
                let sign: Double = c[axis] >= 0 ? 1 : -1
                let faceCenter = SIMD3<Double>(axis == 0 ? sign*extent.x : 0,
                                               axis == 1 ? sign*extent.y : 0,
                                               axis == 2 ? sign*extent.z : 0)
                let direction = c-faceCenter
                guard simd_length(direction) > 0.05,
                      abs(direction[axis]) / simd_length(direction) >= (requiresPrimarySurface ? 0.4 : 0.25) else { continue }
                let a = (axis+1)%3, b = (axis+2)%3
                guard extent[a] >= 0.04, extent[b] >= 0.04 else { continue }
                for u in coordinates { for v in coordinates {
                    var p = faceCenter; p[a] = u*extent[a]; p[b] = v*extent[b]
                    result.append(world(p))
                } }
            }
            return result
        }
        func containsSurface(_ point: SIMD3<Double>) -> Bool {
            let p = local(point)
            return abs(p.x) <= extent.x+0.05 && abs(p.y) <= extent.y+0.05 && abs(p.z) <= max(0.12,extent.z+0.03)
        }
        /// Fraction along the segment, including planar RoomPlan walls with zero Z thickness.
        func firstIntersection(from start: SIMD3<Double>, to end: SIMD3<Double>) -> Double? {
            let a = local(start), b = local(end), d = b-a
            let e = SIMD3(max(0.012,extent.x),max(0.012,extent.y),max(0.012,extent.z))
            var low = 0.0, high = 1.0
            for axis in 0..<3 {
                if abs(d[axis]) < 0.0000001 {
                    if abs(a[axis]) > e[axis] { return nil }
                } else {
                    let t0 = (-e[axis]-a[axis])/d[axis], t1 = (e[axis]-a[axis])/d[axis]
                    low = max(low,min(t0,t1)); high = min(high,max(t0,t1))
                    if low > high { return nil }
                }
            }
            // A camera inside a furniture proxy cannot establish its visible color reliably.
            return high > 0.001 ? max(0,low) : nil
        }
    }
    static func occluded(from camera: SIMD3<Double>, to sample: SIMD3<Double>, target: UUID,
                         boxes: [Box], openings: [Box]) -> Bool {
        let length = simd_distance(camera,sample)
        guard length > 0.05 else { return true }
        let endMargin = max(0.015,0.035/length)
        for box in boxes where box.object.id != target && [.wall,.floor,.furniture].contains(box.object.kind) {
            guard let t = box.firstIntersection(from:camera,to:sample), t < 1-endMargin else { continue }
            let hit = camera+(sample-camera)*t
            if box.object.kind == .wall && openings.contains(where: { $0.containsSurface(hit) }) { continue }
            return true
        }
        return false
    }
}

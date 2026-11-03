#if os(iOS) && !targetEnvironment(macCatalyst)
import ARKit
import CoreVideo
import Metal
import RealityKit
import UIKit
import simd

/// The camera and sparse guides use RoomPlan's external session and its world coordinates.
/// No session delegate is installed here: the owner polls `currentFrame`.
@MainActor
final class LiveSolidSceneCapture {
    let view: ARView
    private(set) var meshCount = 0
    private(set) var triangleCount = 0
    private(set) var coloredFaces = 0
    private(set) var limitReached = false
    private(set) var displayError:String?
    var hasPendingWork: Bool { job != nil }

    private let root = AnchorEntity(world: .zero)
    private var meshes: [UUID: SolidMeshChunk] = [:]
    private var observed: [UUID: [Bool]] = [:]
    private var entities: [UUID: ModelEntity] = [:]
    private var job: Task<Void, Never>?
    private var worker: Task<[Processed], Never>?
    private var generation = UUID()
    private var lastTimestamp: TimeInterval = -.infinity
    private var cursor = 0
    private var frozen = false
    private var sampledAt:[UUID:TimeInterval]=[:]
    private var bounds:[UUID:(center:SIMD3<Float>,radius:Float)]=[:]
    private var structure:ModelEntity?
    private var lastStructureUpdate:TimeInterval = -.infinity
    private var guideDepth:TextureResource?
    private var depthJob:Task<Void,Never>?
    private var depthWorker:Task<ScanGuidanceDepthMap?,Never>?
    private var lastGuideTimestamp:TimeInterval = -.infinity
    private var currentTimestamp:TimeInterval = -.infinity
    private var trackingNormal=false
    private static let batchSize = 4

    init(session: ARSession) {
        view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.session = session
        view.environment.sceneUnderstanding.options = []
        view.renderOptions.formUnion([.disableMotionBlur, .disableDepthOfField])
        root.name = "live-solid-scan"
        view.scene.addAnchor(root)
    }

    /// At most four copied chunks and one worker are in flight. Intermediate frames are skipped.
    func update(frame: ARFrame) {
        currentTimestamp=frame.timestamp
        if case .normal=frame.camera.trackingState { trackingNormal=true;updateGuideDepth(frame) } else { trackingNormal=false }
        root.isEnabled=trackingNormal && guideDepth != nil && frame.timestamp-lastGuideTimestamp<0.6
        guard !frozen, job == nil, frame.timestamp - lastTimestamp >= 0.25 else { return }
        lastTimestamp = frame.timestamp
        let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
            .sorted { $0.identifier.uuidString < $1.identifier.uuidString }
        removeRetired(keeping: Set(anchors.map(\.identifier)))
        guard !anchors.isEmpty else { return }
        guard withinBudget(anchors) else { limitReached = true; return }
        limitReached = false
        let count = min(Self.batchSize, anchors.count)
        // One rotating slot prevents starvation; other slots follow the current
        // camera. A large room no longer waits for a full UUID-ordered cycle.
        let inverse=frame.camera.transform.inverse
        let k=frame.camera.intrinsics,resolution=frame.camera.imageResolution
        var ranked:[(anchor:ARMeshAnchor,score:Double)]=[]
        for anchor in anchors {
            let box:(center:SIMD3<Float>,radius:Float)=bounds[anchor.identifier] ?? (SIMD3<Float>.zero,1)
            let world=anchor.transform*SIMD4<Float>(box.center,1)
            let p=inverse*world
            let z:Float = -p.z
            let xLimit=max(Float(0.15),z)*Float(resolution.width)/(2*k[0][0])+box.radius
            let yLimit=max(Float(0.15),z)*Float(resolution.height)/(2*k[1][1])+box.radius
            let visible=z+box.radius>0.15 && abs(p.x)<=xLimit && abs(p.y)<=yLimit
            let previousTime=sampledAt[anchor.identifier] ?? (frame.timestamp-60)
            let age=min(60.0,frame.timestamp-previousTime)
            let distance=Double(simd_length(SIMD3<Float>(p.x,p.y,p.z)))
            let score=(visible ? 1000.0:0.0)+age*10.0-distance*0.2
            ranked.append((anchor,score))
        }
        ranked.sort { $0.score == $1.score ? $0.anchor.identifier.uuidString<$1.anchor.identifier.uuidString:$0.score>$1.score }
        var selected=[anchors[cursor%anchors.count]]
        for entry in ranked where selected.count<count && !selected.contains(where:{ $0.identifier==entry.anchor.identifier }) { selected.append(entry.anchor) }
        cursor = (cursor + 1) % anchors.count
        let inputs = selected.compactMap(copy)
        let previous = Dictionary(uniqueKeysWithValues: inputs.compactMap { input -> (UUID, PriorColor)? in
            guard let mesh = meshes[input.id], let mask = observed[input.id] else { return nil }
            return (input.id, PriorColor(indices: mesh.indices, positions: mesh.positions, transform: mesh.transform,
                                         colors: mesh.faceColors, observed: mask))
        })
        let camera = CameraInput(frame)
        let attempt = generation
        let work = Task.detached(priority: .utility) { Self.process(inputs, camera: camera, previous: previous) }
        worker = work
        job = Task { @MainActor [weak self] in
            let results = await work.value
            guard let self, self.generation == attempt else { return }
            defer { self.job = nil; self.worker = nil }
            guard !Task.isCancelled else { return }
            self.commit(results, render: true)
        }
    }

    /// A quick inspection of committed geometry. Saving should use `freeze(frame:)` instead.
    func snapshot() -> SolidScanSnapshot? {
        guard !meshes.isEmpty else { return nil }
        return SolidScanSnapshot(chunks: meshes.values.sorted { $0.id.uuidString < $1.id.uuidString })
    }

    /// Waits for the current worker, then copies every final anchor without dropping queued geometry.
    /// Exceeding the archive budget fails explicitly rather than saving a silently truncated room.
    func freeze(frame: ARFrame?) async throws -> SolidScanSnapshot? {
        frozen = true
        depthJob?.cancel();depthWorker?.cancel()
        let attempt = generation
        await job?.value
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        if let frame {
            let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
                .sorted { $0.identifier.uuidString < $1.identifier.uuidString }
            guard withinBudget(anchors) else { limitReached = true; throw CaptureError.budgetExceeded }
            removeRetired(keeping: Set(anchors.map(\.identifier)))
            let camera = CameraInput(frame)
            for start in stride(from: 0, to: anchors.count, by: Self.batchSize) {
                try Task.checkCancellation()
                guard generation == attempt else { throw CancellationError() }
                let batch = anchors[start..<min(start + Self.batchSize, anchors.count)]
                let inputs = batch.compactMap(copy)
                guard inputs.count == batch.count else { throw CaptureError.unreadableGeometry }
                let previous = Dictionary(uniqueKeysWithValues: inputs.compactMap { input -> (UUID, PriorColor)? in
                    guard let mesh = meshes[input.id], let mask = observed[input.id] else { return nil }
                    return (input.id, PriorColor(indices: mesh.indices, positions: mesh.positions, transform: mesh.transform,
                                                colors: mesh.faceColors, observed: mask))
                })
                let work = Task.detached(priority: .userInitiated) { Self.process(inputs, camera: camera, previous: previous) }
                worker = work
                let results = await work.value
                try Task.checkCancellation()
                guard generation == attempt else { throw CancellationError() }
                worker = nil
                commit(results, render: false)
            }
        }
        guard let value = snapshot() else { return nil }
        let checked = try await Task.detached(priority: .userInitiated) { try value.validated() }.value
        guard generation == attempt else { throw CancellationError() }
        return checked
    }

    func clear() {
        generation = UUID()
        job?.cancel(); job = nil; worker?.cancel(); worker = nil
        depthJob?.cancel();depthJob=nil;depthWorker?.cancel();depthWorker=nil
        meshes.removeAll(); observed.removeAll(); entities.removeAll()
        sampledAt.removeAll();bounds.removeAll();structure=nil;guideDepth=nil;displayError=nil;lastStructureUpdate = -.infinity
        root.children.removeAll()
        meshCount = 0; triangleCount = 0; coloredFaces = 0
        limitReached = false; lastTimestamp = -.infinity; cursor = 0; frozen = false
        lastGuideTimestamp = -.infinity;currentTimestamp = -.infinity;trackingNormal=false
    }

    enum CaptureError: LocalizedError {
        case budgetExceeded, unreadableGeometry
        var errorDescription: String? {
            switch self {
            case .budgetExceeded: return "本次实体扫描超过处理上限，请分房间扫描；原场景尚未改变。"
            case .unreadableGeometry: return "部分实体网格未能读取，请继续缓慢扫描后重试。"
            }
        }
    }

    private func withinBudget(_ anchors: [ARMeshAnchor]) -> Bool {
        guard anchors.count <= SolidScanSnapshot.maxChunks else { return false }
        var vertices = 0, triangles = 0
        for anchor in anchors {
            vertices += anchor.geometry.vertices.count
            triangles += anchor.geometry.faces.count
            if vertices > SolidScanSnapshot.maxVertices || triangles > SolidScanSnapshot.maxTriangles { return false }
        }
        return true
    }

    private func removeRetired(keeping ids: Set<UUID>) {
        for id in Array(meshes.keys) where !ids.contains(id) {
            meshes[id] = nil; observed[id] = nil
            entities.removeValue(forKey: id)?.removeFromParent()
            sampledAt[id]=nil;bounds[id]=nil
        }
        updateCounts()
    }

    private func commit(_ results: [Processed], render: Bool) {
        for result in results {
            meshes[result.chunk.id] = result.chunk
            observed[result.chunk.id] = result.observed
            sampledAt[result.chunk.id]=lastTimestamp;bounds[result.chunk.id]=(result.center,result.radius)
            if render { renderMesh(result) }
        }
        updateCounts()
    }

    private func updateCounts() {
        meshCount = meshes.count
        triangleCount = meshes.values.reduce(0) { $0 + $1.indices.count / 3 }
        coloredFaces = observed.values.reduce(0) { $0 + $1.filter { $0 }.count }
    }

    private func renderMesh(_ result: Processed) {
        guard let guideDepth else { return }
        let chunk = result.chunk
        let entity = entities[chunk.id] ?? ModelEntity()
        entity.name = "solid-\(chunk.id)"
        do {
            try ScanGuidanceRenderer.update(entity,chunk:chunk,observed:result.observed,creases:result.creases,visibility:guideDepth)
            if entities[chunk.id] == nil { entities[chunk.id] = entity; root.addChild(entity) }
            displayError=nil
        } catch { displayError="扫描网格暂未显示，请重试本次扫描；已采集资料仍保留" }
    }

    func updateStructure(_ lines:[ScanGuideLine]) {
        let now=ProcessInfo.processInfo.systemUptime
        guard !frozen,now-lastStructureUpdate>=0.5 else { return };lastStructureUpdate=now
        guard let guideDepth,let next=try? ScanGuidanceRenderer.lineEntity(lines,visibility:guideDepth) else { return }
        structure?.removeFromParent();structure=next;root.addChild(next)
    }

    /// A small raw texture clips only guide fragments using current depth. No
    /// filled mesh or camera resampling pass is required for occlusion.
    private func updateGuideDepth(_ frame:ARFrame) {
        guard !frozen,depthJob==nil else { return }
        let input=CameraInput(frame),stamp=frame.timestamp,attempt=generation
        let worker=Task.detached(priority:.userInitiated) { Self.guideDepthMap(input) }
        depthWorker=worker
        depthJob=Task { @MainActor [weak self] in
            let map=await worker.value
            guard let self,self.generation==attempt else { return }
            defer { self.depthJob=nil;self.depthWorker=nil }
            guard !Task.isCancelled,!self.frozen,let image=map?.image else { return }
            do {
                let options=TextureResource.CreateOptions(semantic:.raw,mipmapsMode:.none)
                if let texture=self.guideDepth { try texture.replace(withImage:image,options:options) }
                else { self.guideDepth=try TextureResource.generate(from:image,options:options) }
                self.lastGuideTimestamp=stamp
                self.root.isEnabled=self.trackingNormal && self.currentTimestamp-stamp<0.6
            } catch { self.displayError="深度提示暂不可用；请保持手机平稳";self.root.isEnabled=false }
        }
    }
    nonisolated private static func guideDepthMap(_ camera:CameraInput)->ScanGuidanceDepthMap? {
        guard let depth=camera.depth,let confidence=camera.confidence,
              CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8 else { return nil }
        let width=CVPixelBufferGetWidth(depth),height=CVPixelBufferGetHeight(depth)
        guard (40...640).contains(width),(1...480).contains(height),CVPixelBufferGetWidth(confidence)==width,
              CVPixelBufferGetHeight(confidence)==height else { return nil }
        CVPixelBufferLockBaseAddress(depth,.readOnly);CVPixelBufferLockBaseAddress(confidence,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly);CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let dp=CVPixelBufferGetBaseAddress(depth),let cp=CVPixelBufferGetBaseAddress(confidence) else { return nil }
        var meters:[Float]=[],values:[UInt8]=[];meters.reserveCapacity(width*height);values.reserveCapacity(width*height)
        for y in 0..<height {
            let row=dp.advanced(by:y*CVPixelBufferGetBytesPerRow(depth)).assumingMemoryBound(to:Float.self)
            meters.append(contentsOf:UnsafeBufferPointer(start:row,count:width))
            let c=cp.advanced(by:y*CVPixelBufferGetBytesPerRow(confidence)).assumingMemoryBound(to:UInt8.self)
            values.append(contentsOf:UnsafeBufferPointer(start:c,count:width))
        }
        let k=camera.intrinsics,size=camera.imageResolution
        let calibration=SIMD4(k[0][0]/Float(size.width),k[1][1]/Float(size.height),k[2][0]/Float(size.width),k[2][1]/Float(size.height))
        return ScanGuidanceDepthMap(width:width,height:height,meters:meters,confidence:values,
            worldToCamera:camera.worldToCamera,intrinsics:calibration)
    }

    /// Copy ARKit's Metal storage before leaving this turn. No retained MTLBuffer reaches the worker.
    private func copy(_ anchor: ARMeshAnchor) -> MeshInput? {
        let geometry = anchor.geometry
        let source = geometry.vertices
        let faces = geometry.faces
        guard source.format == .float3, source.count > 0, source.stride >= 12,
              source.offset >= 0, source.offset + (source.count - 1) * source.stride + 12 <= source.buffer.length,
              faces.primitiveType == .triangle, faces.indexCountPerPrimitive == 3,
              [2, 4].contains(faces.bytesPerIndex), faces.count > 0,
              faces.count * 3 * faces.bytesPerIndex <= faces.buffer.length else { return nil }
        func vectors(_ source: ARGeometrySource) -> [SIMD3<Float>]? {
            guard source.format == .float3, source.count > 0, source.stride >= 12,
                  source.offset >= 0, source.offset + (source.count - 1) * source.stride + 12 <= source.buffer.length else { return nil }
            let base = source.buffer.contents()
            return (0..<source.count).map { index in
                let p = base.advanced(by: source.offset + index * source.stride).assumingMemoryBound(to: Float.self)
                return SIMD3(p[0], p[1], p[2])
            }
        }
        guard let positions = vectors(source), positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        let base = faces.buffer.contents()
        var indices: [UInt32] = []; indices.reserveCapacity(faces.count * 3)
        for index in 0..<(faces.count * 3) {
            let address = base.advanced(by: index * faces.bytesPerIndex)
            let value = faces.bytesPerIndex == 2 ? UInt32(address.load(as: UInt16.self)) : address.load(as: UInt32.self)
            guard value < positions.count else { return nil }
            indices.append(value)
        }
        let normals = vectors(geometry.normals) ?? []
        var classifications: [UInt8] = []
        if let classification = geometry.classification, classification.count == faces.count,
           classification.stride >= 1, classification.offset >= 0,
           classification.offset + (classification.count - 1) * classification.stride + 1 <= classification.buffer.length {
            let p = classification.buffer.contents().assumingMemoryBound(to: UInt8.self)
            classifications = (0..<classification.count).map { index in
                let raw = p[classification.offset + index * classification.stride]
                return raw <= 7 ? raw : 0
            }
        }
        return MeshInput(id: anchor.identifier, transform: anchor.transform, positions: positions,
                         normals: normals.count == positions.count ? normals : [], indices: indices,
                         classifications: classifications)
    }

    private struct MeshInput: @unchecked Sendable {
        let id: UUID
        let transform: simd_float4x4
        let positions: [SIMD3<Float>]
        let normals: [SIMD3<Float>]
        let indices: [UInt32]
        let classifications: [UInt8]
    }
    private struct PriorColor: Sendable {
        let indices: [UInt32]
        let positions: [[Float]]
        let transform: [Float]
        let colors: [UInt32]
        let observed: [Bool]
    }
    private struct CameraInput: @unchecked Sendable {
        let image: CVPixelBuffer
        let depth: CVPixelBuffer?
        let confidence: CVPixelBuffer?
        let worldToCamera: simd_float4x4
        let intrinsics: simd_float3x3
        let imageResolution: CGSize
        let trackingNormal: Bool
        init(_ frame: ARFrame) {
            image = frame.capturedImage
            depth = frame.sceneDepth?.depthMap
            confidence = frame.sceneDepth?.confidenceMap
            worldToCamera = simd_inverse(frame.camera.transform)
            intrinsics = frame.camera.intrinsics
            imageResolution = frame.camera.imageResolution
            if case .normal = frame.camera.trackingState { trackingNormal = true }
            else { trackingNormal = false }
        }
    }
    private struct Processed: @unchecked Sendable {
        let chunk: SolidMeshChunk
        let observed: [Bool]
        let creases:[ScanGuideLine]
        let center:SIMD3<Float>
        let radius:Float
    }

    nonisolated private static func process(_ inputs: [MeshInput], camera: CameraInput,
                                            previous: [UUID: PriorColor]) -> [Processed] {
        autoreleasepool {
            let raster = CameraRaster(camera)
            return inputs.compactMap { input in
                guard !Task.isCancelled else { return nil }
                let faceCount = input.indices.count / 3
                let old = previous[input.id]
                let canReuse = old?.positions.count == input.positions.count && old?.indices == input.indices
                    && zip(old?.positions ?? [], input.positions).allSatisfy { old, current in
                        old.count == 3 && simd_length_squared(SIMD3(old[0], old[1], old[2]) - current) <= 0.0025
                    }
                var colors = canReuse && old?.colors.count == faceCount ? old!.colors : [UInt32](repeating: UInt32.max, count: faceCount)
                var mask = canReuse && old?.observed.count == faceCount ? old!.observed : [Bool](repeating: false, count: faceCount)
                let priorSurfaces = canReuse ? [:] : surfaceSamples(old)
                let cameraTransform = camera.worldToCamera * input.transform
                for face in 0..<faceCount {
                    if face % 512 == 0 && Task.isCancelled { return nil }
                    let a = input.positions[Int(input.indices[face * 3])]
                    let b = input.positions[Int(input.indices[face * 3 + 1])]
                    let c = input.positions[Int(input.indices[face * 3 + 2])]
                    let normal = simd_cross(b - a, c - a)
                    guard simd_length_squared(normal) > 1e-12 else { continue }
                    let center = (a + b + c) / 3
                    if !canReuse, !priorSurfaces.isEmpty {
                        let world = input.transform * SIMD4(center.x, center.y, center.z, 1)
                        let n = input.transform * SIMD4(normal.x, normal.y, normal.z, 0)
                        if let prior = inheritedColor(center: SIMD3(world.x, world.y, world.z),
                            normal: simd_normalize(SIMD3(n.x, n.y, n.z)), samples: priorSurfaces) {
                            colors[face] = prior; mask[face] = true
                        }
                    }
                    guard camera.trackingNormal, let raster else { continue }
                    let p = cameraTransform * SIMD4(center.x, center.y, center.z, 1)
                    let facing = cameraTransform * SIMD4(normal.x, normal.y, normal.z, 0)
                    let direction = SIMD3(p.x, p.y, p.z)
                    let n = SIMD3(facing.x, facing.y, facing.z)
                    guard abs(simd_dot(simd_normalize(n), simd_normalize(direction))) > 0.2,
                          let color = raster.color(cameraPoint: direction, camera: camera) else { continue }
                    colors[face] = color; mask[face] = true
                }
                let transform = (0..<4).flatMap { column in (0..<4).map { input.transform[column][$0] } }
                let chunk = SolidMeshChunk(id: input.id, transform: transform,
                    positions: input.positions.map { [$0.x, $0.y, $0.z] },
                    normals: input.normals.map { [$0.x, $0.y, $0.z] }, indices: input.indices, faceColors: colors,
                    faceClassifications: input.classifications)
                guard let creases=try? ScanGuidanceGeometry.creases(positions:input.positions,indices:input.indices) else { return nil }
                let low=input.positions.reduce(SIMD3<Float>(repeating:.greatestFiniteMagnitude),simd_min)
                let high=input.positions.reduce(SIMD3<Float>(repeating:-.greatestFiniteMagnitude),simd_max)
                return Processed(chunk:chunk,observed:mask,creases:creases,center:(low+high)/2,radius:simd_length(high-low)/2)
            }
        }
    }

    private struct SurfaceCell: Hashable {
        let x: Int, y: Int, z: Int
        init(_ point: SIMD3<Float>) {
            x = Int(floor(point.x / 0.03)); y = Int(floor(point.y / 0.03)); z = Int(floor(point.z / 0.03))
        }
        init(x: Int, y: Int, z: Int) { self.x = x; self.y = y; self.z = z }
    }
    private struct SurfaceSample {
        let center: SIMD3<Float>
        let normal: SIMD3<Float>
        let rgb: UInt32
    }
    /// ARKit remeshing may reorder faces. Retain prior observations only at the same small surface,
    /// never by a coincident face index in unrelated geometry or across a perpendicular boundary.
    nonisolated private static func surfaceSamples(_ prior: PriorColor?) -> [SurfaceCell: [SurfaceSample]] {
        guard let prior, prior.transform.count == 16 else { return [:] }
        let t = prior.transform
        let transform = simd_float4x4(SIMD4(t[0], t[1], t[2], t[3]), SIMD4(t[4], t[5], t[6], t[7]),
            SIMD4(t[8], t[9], t[10], t[11]), SIMD4(t[12], t[13], t[14], t[15]))
        var result: [SurfaceCell: [SurfaceSample]] = [:]
        for face in 0..<min(prior.indices.count / 3, prior.colors.count, prior.observed.count) {
            guard prior.observed[face], prior.colors[face] != UInt32.max else { continue }
            let points = (0..<3).map { vertex -> SIMD3<Float> in
                let p = prior.positions[Int(prior.indices[face * 3 + vertex])]
                let world = transform * SIMD4(p[0], p[1], p[2], 1)
                return SIMD3(world.x, world.y, world.z)
            }
            let normal = simd_cross(points[1] - points[0], points[2] - points[0])
            guard simd_length_squared(normal) > 1e-12 else { continue }
            let center = (points[0] + points[1] + points[2]) / 3, cell = SurfaceCell(center)
            if result[cell, default: []].count < 4 {
                result[cell, default: []].append(SurfaceSample(center: center, normal: simd_normalize(normal), rgb: prior.colors[face]))
            }
        }
        return result
    }
    nonisolated private static func inheritedColor(center: SIMD3<Float>, normal: SIMD3<Float>,
                                                    samples: [SurfaceCell: [SurfaceSample]]) -> UInt32? {
        let cell = SurfaceCell(center)
        var nearest: Float = 0.04 * 0.04, color: UInt32?
        for x in -1...1 { for y in -1...1 { for z in -1...1 {
            for sample in samples[SurfaceCell(x: cell.x + x, y: cell.y + y, z: cell.z + z)] ?? [] {
                let distance = simd_length_squared(sample.center - center)
                if distance < nearest, simd_dot(normal, sample.normal) > 0.9 {
                    nearest = distance; color = sample.rgb
                }
            }
        } } }
        return color
    }

    /// AR camera pixels stay in their native landscape sensor coordinates. UIKit display rotation
    /// does not enter projection. LiDAR depth prevents a foreground object coloring the wall behind.
    private struct CameraRaster {
        let width: Int, height: Int
        let rgb: [UInt32]
        let depthWidth: Int, depthHeight: Int
        let depths: [Float]
        let confidences: [UInt8]?
        init?(_ camera: CameraInput) {
            let image = camera.image
            guard camera.trackingNormal, let depth = camera.depth,
                  CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
                  CVPixelBufferGetPlaneCount(image) == 2,
                  [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange].contains(CVPixelBufferGetPixelFormatType(image)) else { return nil }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let yp = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self),
                  let cp = CVPixelBufferGetBaseAddressOfPlane(image, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let nativeWidth = CVPixelBufferGetWidth(image), nativeHeight = CVPixelBufferGetHeight(image)
            let scale = min(1, 640.0 / Double(max(nativeWidth, nativeHeight)))
            width = max(1, Int(Double(nativeWidth) * scale)); height = max(1, Int(Double(nativeHeight) * scale))
            let ys = CVPixelBufferGetBytesPerRowOfPlane(image, 0), cs = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
            let full = CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String
            let kr: Double, kb: Double
            if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) { kr = 0.2126; kb = 0.0722 }
            else if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { kr = 0.2627; kb = 0.0593 }
            else { kr = 0.299; kb = 0.114 }
            let redCr = 2 * (1 - kr), blueCb = 2 * (1 - kb)
            let greenCb = 2 * kb * (1 - kb) / (1 - kr - kb)
            let greenCr = 2 * kr * (1 - kr) / (1 - kr - kb)
            var pixels = [UInt32](repeating: 0, count: width * height)
            for y in 0..<height {
                let sy = min(nativeHeight - 1, Int((Double(y) + 0.5) / scale))
                for x in 0..<width {
                    let sx = min(nativeWidth - 1, Int((Double(x) + 0.5) / scale))
                    let luminance = Double(yp[sy * ys + sx])
                    let cb = Double(cp[(sy / 2) * cs + (sx / 2) * 2]) - 128
                    let cr = Double(cp[(sy / 2) * cs + (sx / 2) * 2 + 1]) - 128
                    let l = full ? luminance : (luminance - 16) * 255 / 219
                    let chromaScale = full ? 1.0 : 255.0 / 224.0
                    func channel(_ value: Double) -> UInt32 { UInt32(min(255, max(0, value.rounded()))) }
                    let r = channel(l + redCr * cr * chromaScale)
                    let g = channel(l - greenCb * cb * chromaScale - greenCr * cr * chromaScale)
                    let b = channel(l + blueCb * cb * chromaScale)
                    pixels[y * width + x] = (r << 16) | (g << 8) | b
                }
            }
            rgb = pixels
            depthWidth = CVPixelBufferGetWidth(depth); depthHeight = CVPixelBufferGetHeight(depth)
            CVPixelBufferLockBaseAddress(depth, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
            guard depthWidth > 0, depthHeight > 0, let dp = CVPixelBufferGetBaseAddress(depth) else { return nil }
            let ds = CVPixelBufferGetBytesPerRow(depth)
            var values = [Float](); values.reserveCapacity(depthWidth * depthHeight)
            for row in 0..<depthHeight {
                let p = dp.advanced(by: row * ds).assumingMemoryBound(to: Float.self)
                values.append(contentsOf: UnsafeBufferPointer(start: p, count: depthWidth))
            }
            depths = values
            if let confidence = camera.confidence,
               CVPixelBufferGetWidth(confidence) == depthWidth, CVPixelBufferGetHeight(confidence) == depthHeight {
                CVPixelBufferLockBaseAddress(confidence, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
                if let p = CVPixelBufferGetBaseAddress(confidence)?.assumingMemoryBound(to: UInt8.self) {
                    let stride = CVPixelBufferGetBytesPerRow(confidence)
                    var copied = [UInt8](); copied.reserveCapacity(depthWidth * depthHeight)
                    for row in 0..<depthHeight {
                        copied.append(contentsOf: UnsafeBufferPointer(start: p.advanced(by: row * stride), count: depthWidth))
                    }
                    confidences = copied
                } else { confidences = nil }
            } else { confidences = nil }
        }

        func color(cameraPoint p: SIMD3<Float>, camera: CameraInput) -> UInt32? {
            let depth = -p.z
            guard depth.isFinite, depth >= 0.15, depth <= 6,
                  camera.imageResolution.width > 0, camera.imageResolution.height > 0 else { return nil }
            let k = camera.intrinsics
            let u = Double(k[0][0] * p.x / depth + k[2][0]) / camera.imageResolution.width
            let v = Double(-k[1][1] * p.y / depth + k[2][1]) / camera.imageResolution.height
            guard u > 0.01, u < 0.99, v > 0.01, v < 0.99 else { return nil }
            return SolidScanColorSampling.sample(u:u,v:v,expectedDepth:depth,width:width,height:height,rgb:rgb,
                depthWidth:depthWidth,depthHeight:depthHeight,depths:depths,confidences:confidences)
        }
    }
}
#endif

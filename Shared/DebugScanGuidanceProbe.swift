#if DEBUG
import SwiftUI
import RealityKit
import UIKit

struct DebugScanGuidanceProbe:UIViewRepresentable {
    func makeUIView(context:Context)->ARView {
        let view=ARView(frame:.zero,cameraMode:.nonAR,automaticallyConfigureSession:false)
        view.environment.background = .color(.init(red:0.22,green:0.20,blue:0.32,alpha:1))
        view.renderOptions.formUnion([.disableMotionBlur,.disableDepthOfField])
        let anchor=AnchorEntity(world:.zero),camera=PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees=60;anchor.addChild(camera)
        let guides=Entity();guides.name="guidance-comparison";anchor.addChild(guides)
        do {
            // Detail behind the guide detects filled/depth passes that a flat
            // background cannot expose. Capture the same view with guides off/on.
            let image=UIGraphicsImageRenderer(size:CGSize(width:1024,height:1024)).image { context in
                for y in 0..<128 { for x in 0..<128 {
                    let value:CGFloat=(x+y)%2==0 ? 0.18:0.88
                    UIColor(white:value,alpha:1).setFill()
                    context.fill(CGRect(x:x*8,y:y*8,width:8,height:8))
                } }
                for y in 0..<8 {
                    let text="DETAIL \(y) | WOOD / FABRIC 0123456789"
                    text.draw(at:CGPoint(x:32,y:y*128+40),withAttributes:[.font:UIFont.monospacedSystemFont(ofSize:24,weight:.bold),.foregroundColor:UIColor.systemRed,.backgroundColor:UIColor.white])
                }
            }
            var background=MeshDescriptor(name:"detail-backboard")
            background.positions=MeshBuffer([SIMD3<Float>(-4,3,-4),[4,3,-4],[-4,-3,-4],[4,-3,-4]])
            background.textureCoordinates=MeshBuffer([SIMD2<Float>(0,1),[1,1],[0,0],[1,0]])
            background.primitives = .triangles([0,2,1,1,2,3])
            var backdrop=UnlitMaterial()
            backdrop.color = .init(texture:.init(try TextureResource.generate(from:image.cgImage!,options:.init(semantic:.color))))
            anchor.addChild(ModelEntity(mesh:try MeshResource.generate(from:[background]),materials:[backdrop]))
            let chunk=SolidMeshChunk(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:[[-1,1,-2],[1,1,-2],[-1,-1,-2],[1,-1,-2]],indices:[0,2,1,1,2,3],faceColors:[0x654321,UInt32.max])
            let entity=ModelEntity()
            try ScanGuidanceRenderer.update(entity,chunk:chunk,observed:[true,false],creases:[]);guides.addChild(entity)
            var pose=matrix_identity_float4x4;pose.columns.3.z = -1.995
            if let edges=try ScanGuidanceRenderer.lineEntity(ScanGuidanceGeometry.rectangle(transform:pose,width:2,height:2)+[
                .init(a:[-0.55,-0.25,-1],b:[-0.55,0.25,-1]),.init(a:[1.65,-0.75,-3],b:[1.65,0.75,-3])
            ]) { guides.addChild(edges) }
        } catch { context.coordinator.error=error.localizedDescription }
        guides.isEnabled=false
        view.scene.addAnchor(anchor)
        context.coordinator.view=view
        context.coordinator.guides=guides
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:2_500_000_000)
            context.coordinator.capture()
        }
        return view
    }
    func updateUIView(_ view:ARView,context:Context) {}
    func makeCoordinator()->Coordinator { Coordinator() }
    @MainActor final class Coordinator {
        weak var view:ARView?
        weak var guides:Entity?
        var error:String?
        private func snapshot(_ view:ARView)async->UIImage? {
            await withCheckedContinuation { done in view.snapshot(saveToHDR:false) { done.resume(returning:$0) } }
        }
        func capture() {
            let args=CommandLine.arguments
            guard let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1),let view,let guides else { return }
            let folder=URL(fileURLWithPath:args[i+1])
            Task { @MainActor in
                let baseline=await snapshot(view)
                try? baseline?.pngData()?.write(to:folder.appendingPathComponent("scan-guidance-baseline.png"))
                guides.isEnabled=true
                try? await Task.sleep(nanoseconds:1_500_000_000)
                let image=await snapshot(view)
                try? image?.pngData()?.write(to:folder.appendingPathComponent("scan-guidance.png"))
                let state:[String:Any]=["synthetic":true,"detailedBackboard":true,"cameraSessionStarted":false,"automaticHomeKitWrites":0,"error":error ?? "","snapshot":image != nil,"greenFaces":1,"amberFaces":1,"structuralEdges":6,"storedScanChanged":false]
                try? JSONSerialization.data(withJSONObject:state,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("scan-guidance.json"))
                do {
                    let width=128,height=96
                    let depth=(0..<width*height).map { Float($0%width<width/2 ? 2:1) }
                    func map(_ pose:simd_float4x4)->ScanGuidanceDepthMap {
                        ScanGuidanceDepthMap(width:width,height:height,meters:depth,confidence:[UInt8](repeating:2,count:width*height),
                            worldToCamera:pose,intrinsics:[0.7698,0.866,0.5,0.5])!
                    }
                    let options=TextureResource.CreateOptions(semantic:.raw,mipmapsMode:.none)
                    let texture=try TextureResource.generate(from:map(matrix_identity_float4x4).image!,options:options)
                    @MainActor func bind(_ entity:Entity) {
                        if var model=entity.components[ModelComponent.self] {
                            model.materials=model.materials.map { value in
                                guard var material=value as? CustomMaterial else { return value }
                                material.custom.texture = .init(texture);material.custom.value.z=1;return material
                            };entity.components.set(model)
                        }
                        for child in entity.children { bind(child) }
                    }
                    bind(guides)
                    try? await Task.sleep(nanoseconds:1_500_000_000)
                    let first=await snapshot(view)
                    try? first?.pngData()?.write(to:folder.appendingPathComponent("scan-guidance-depth.png"))
                    let rotated=simd_float4x4(SIMD4(0,1,0,0),SIMD4(-1,0,0,0),SIMD4(0,0,1,0),SIMD4(0.25,0,0,1))
                    try texture.replace(withImage:map(rotated).image!,options:options)
                    try? await Task.sleep(nanoseconds:1_500_000_000)
                    let second=await snapshot(view)
                    try? second?.pngData()?.write(to:folder.appendingPathComponent("scan-guidance-depth-updated.png"))
                    try? JSONSerialization.data(withJSONObject:["depthSnapshots":first != nil && second != nil,"updatedSharedTexture":true,"sensorPoseRotatedDegrees":90,"sensorPoseTranslatedMeters":0.25],options:.prettyPrinted).write(to:folder.appendingPathComponent("scan-guidance-depth.json"))
                } catch {
                    try? Data(error.localizedDescription.utf8).write(to:folder.appendingPathComponent("depth-error.txt"))
                }
            }
        }
    }
}
/// Explicit developer replay over a private copy. No scene or physical device writes.
struct DebugScanPhotoReplayProbe:View {
    struct DetailInput:Codable {
        let snapshot:SolidScanSnapshot
        let frames:[ScanReferenceFrame]
        let excludedFaces:[String:[Int]]
    }
    struct Input:Codable {
        let snapshot:SolidScanSnapshot
        let frames:[ScanReferenceFrame]
        let baseSourceIndices:[Int]
        let faces:[String:[SolidScanPhotoTexturePlan.Face]]
    }
    struct Output:Codable {
        let sourceFrameIDs:[UUID]
        let faces:[String:[SolidScanPhotoTexturePlan.Face]]
        let report:SolidScanPhotoTextureReport
    }
    @State private var status="正在核对已保存照片…"
    var body:some View {
        Text(status).padding().frame(minWidth:480,minHeight:200).task {
            let args=CommandLine.arguments
            guard let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1),args[i+1].contains("/lu/work/") else { status="需要隔离验证目录";return }
            let directory=URL(fileURLWithPath:args[i+1])
            if args.contains("--scan-depth-filter-probe") {
                do {
                    let count=try await Task.detached(priority:.userInitiated) {
                        let data=try Data(contentsOf:directory.appendingPathComponent("detail-replay-input.json"))
                        guard data.count<=80_000_000 else { throw SolidScanMeshError.limit }
                        let input=try JSONDecoder().decode(DetailInput.self,from:data),start=ProcessInfo.processInfo.systemUptime
                        var diagnostic=SolidScanDepthFilterDiagnostics()
                        let plan=try SolidScanDepthFiltering.prepare(snapshot:input.snapshot,frames:input.frames,captureDiagnostics:{ diagnostic=$0 })
                        try JSONEncoder().encode(diagnostic).write(to:directory.appendingPathComponent("filter-diagnostics.json"))
                        let seconds=ProcessInfo.processInfo.systemUptime-start
                        if let plan {
                            try JSONEncoder().encode(plan.report).write(to:directory.appendingPathComponent("filter-report.json"))
                            try JSONEncoder().encode(plan.removedFaces.reduce(into:[String:[Int]]()) { $0[$1.key.uuidString]=$1.value.sorted() }).write(to:directory.appendingPathComponent("removed-faces.json"))
                            try JSONEncoder().encode(plan.filtered).write(to:directory.appendingPathComponent("filtered-snapshot.json"))
                        }
                        let report:[String:Any]=["removedTriangles":plan?.report.removedTriangles ?? 0,"filterSeconds":seconds,
                            "originalUnchanged":plan?.original==input.snapshot || plan==nil,"sourceSceneWrites":0,"homeKitWrites":0,
                            "inputTriangles":input.snapshot.statistics.triangleCount,"inputViews":input.frames.count,"oldPortableReferenceInput":true]
                        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("filter-summary.json"))
                        return plan?.report.removedTriangles ?? 0
                    }.value
                    status="实测矛盾面检查：\(count) 个面"
                } catch {
                    status=error.localizedDescription
                    try? Data(status.utf8).write(to:directory.appendingPathComponent("filter-error.txt"))
                }
                return
            }
            if args.contains("--scan-depth-surfaces-probe") {
                do {
                    let count=try await Task.detached(priority:.userInitiated) {
                        let data=try Data(contentsOf:directory.appendingPathComponent("detail-replay-input.json"))
                        guard data.count<=80_000_000 else { throw SolidScanMeshError.limit }
                        let input=try JSONDecoder().decode(DetailInput.self,from:data),start=ProcessInfo.processInfo.systemUptime
                        let plan=try SolidScanDepthReconstruction.prepare(snapshot:input.snapshot,frames:input.frames)
                        let seconds=ProcessInfo.processInfo.systemUptime-start
                        if let plan {
                            try JSONEncoder().encode(plan.report).write(to:directory.appendingPathComponent("depth-report.json"))
                            let snapshot=SolidScanSnapshot(chunks:plan.additions)
                            try JSONEncoder().encode(snapshot).write(to:directory.appendingPathComponent("depth-additions.json"))
                            let photos=try SolidScanPhotoTextures.prepare(snapshot:snapshot,frames:input.frames)
                            try snapshot.exportUSDZ(to:directory.appendingPathComponent("depth-additions.usdz"),photoTextures:photos)
                            _=try plan.combined.validated()
                        }
                        let report:[String:Any]=["addedTriangles":plan?.report.addedTriangles ?? 0,"addedChunks":plan?.additions.count ?? 0,
                            "reconstructionSeconds":seconds,"originalUnchanged":plan?.original==input.snapshot || plan==nil,
                            "sourceSceneWrites":0,"homeKitWrites":0,"oldPortableReferenceInput":true]
                        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("depth-replay-summary.json"))
                        return plan?.report.addedTriangles ?? 0
                    }.value
                    status="实测表面恢复检查：\(count) 个面"
                } catch {
                    status=error.localizedDescription
                    try? Data(status.utf8).write(to:directory.appendingPathComponent("depth-error.txt"))
                }
                return
            }
            if args.contains("--scan-recovery-probe") {
                do {
                    let output=try await Task.detached(priority:.userInitiated) {
                        let data=try Data(contentsOf:directory.appendingPathComponent("detail-replay-input.json"))
                        guard data.count<=80_000_000 else { throw SolidScanMeshError.limit }
                        let input=try JSONDecoder().decode(DetailInput.self,from:data)
                        let exported=try SolidScanExport.prepare(snapshot:input.snapshot,semanticJSON:nil,directory:directory.appendingPathComponent("recovered"),referenceFrames:input.frames)
                        let recovered=try SolidScanRecovery.read(modelURL:exported.modelURL)
                        guard let recovered,recovered.matches(try input.snapshot.validated()),
                              recovered.references.map(\.fingerprint)==input.frames.map(\.fingerprint) else { throw SolidScanMeshError.invalidGeometry }
                        return exported
                    }.value
                    let model=try Entity.load(contentsOf:output.modelURL)
                    let recovery=try SolidScanRecovery.read(modelURL:output.modelURL)!
                    let report:[String:Any]=["triangles":recovery.snapshot.statistics.triangleCount,"referenceFrames":recovery.references.count,
                        "highFrames":recovery.textures.count,"sameInputBytes":true,"recoveryBytes":recovery.layer.count,"renderImport":!model.children.isEmpty,
                        "modelFile":output.modelFile,"sourceSceneWrites":0,"homeKitWrites":0,"realHighDepthRecovered":false]
                    try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("recovery-report.json"),options:.atomic)
                    status="原始资料保存与模型载入检查完成"
                } catch {
                    status=error.localizedDescription
                    try? Data(status.utf8).write(to:directory.appendingPathComponent("recovery-error.txt"))
                }
                return
            }
            if args.contains("--scan-photo-detail-probe") {
                do {
                    let count=try await Task.detached(priority:.userInitiated) {
                        let data=try Data(contentsOf:directory.appendingPathComponent("detail-replay-input.json"))
                        guard data.count<=80_000_000 else { throw SolidScanMeshError.limit }
                        let input=try JSONDecoder().decode(DetailInput.self,from:data)
                        let excluded=Dictionary(uniqueKeysWithValues:try input.excludedFaces.map { key,value in
                            guard let id=UUID(uuidString:key) else { throw SolidScanMeshError.invalidGeometry };return (id,Set(value))
                        })
                        let coarse=args.contains("--scan-detail-coarse")
                        func write(_ plan:SolidScanPhotoDetailPlan,name:String)throws {
                            try plan.writePNG(to:directory.appendingPathComponent(name+".png"))
                            let report:[String:Any]=["facesWithPartialPhoto":plan.faceCount,"observedTexels":plan.observedTexels,"testedTexels":plan.testedTexels,
                                "atlasSide":plan.side,"regions":plan.regions.map { ["x":$0.x,"y":$0.y,"side":$0.side,"blockSide":$0.blockSide] },
                                "fusedFaces":plan.fusedFaces,"fusedTexels":plan.fusedTexels,"fusionChangedTexels":plan.fusionChangedTexels,"fusionTestedTexels":plan.fusionTestedTexels,
                                "upgradedFaces":plan.upgradedFaces,"coarseOnly":plan.upgradedFaces==0,
                                "tiles":Dictionary(uniqueKeysWithValues:plan.tiles.map { ($0.key.uuidString,Dictionary(uniqueKeysWithValues:$0.value.map { (String($0.key),$0.value) })) }),
                                "geometryUnchanged":plan.snapshot==input.snapshot,"sourceSceneWrites":0,"homeKitWrites":0]
                            try JSONSerialization.data(withJSONObject:report,options:.sortedKeys).write(to:directory.appendingPathComponent(name+"-report.json"),options:.atomic)
                        }
                        let result=try SolidScanPhotoDetail.prepare(snapshot:input.snapshot,frames:input.frames,excluding:excluded,
                            maximumSeconds:coarse ? 20:30,maximumRefinementSeconds:coarse ? 0:6,
                            captureBase:{ try write($0,name:"details-base") },maximumFusionSeconds:coarse ? 0:4,
                            captureUnfused:{ try write($0,name:"details-unfused") })
                        guard let result,result.matches(try input.snapshot.validated()) else { throw SolidScanMeshError.empty }
                        try write(result,name:"details")
                        return result.faceCount
                    }.value
                    status="已保留 \(count) 个面的局部实拍细节"
                } catch {
                    status=error.localizedDescription
                    try? Data(error.localizedDescription.utf8).write(to:directory.appendingPathComponent("detail-replay-error.txt"))
                }
                return
            }
            do {
                let report=try await Task.detached(priority:.userInitiated) {
                    let data=try Data(contentsOf:directory.appendingPathComponent("photo-replay-input.json"))
                    guard data.count<=80_000_000 else { throw SolidScanMeshError.limit }
                    let input=try JSONDecoder().decode(Input.self,from:data)
                    guard input.frames.count<=ScanTextureBuffer.maximumFrames,input.baseSourceIndices.allSatisfy({ input.frames.indices.contains($0) }) else { throw SolidScanMeshError.invalidGeometry }
                    let snapshot=try input.snapshot.validated()
                    let faces=Dictionary(uniqueKeysWithValues:try input.faces.map { key,value in
                        guard let id=UUID(uuidString:key) else { throw SolidScanMeshError.invalidGeometry };return (id,value)
                    })
                    let photoCount=faces.values.reduce(0) { $0+$1.filter { $0.source>=0 }.count }
                    var used=Set<Int16>();for values in faces.values { for face in values where face.source>=0 { used.insert(face.source) } }
                    let base=SolidScanPhotoTexturePlan(snapshot:snapshot,sources:input.baseSourceIndices.map { input.frames[$0] },faces:faces,
                        report:.init(version:1,triangles:snapshot.statistics.triangleCount,photoTriangles:photoCount,photoFrames:used.count))
                    let result=try SolidScanPhotoTextures.supplement(base,frames:input.frames)
                    guard result.matches(snapshot) else { throw SolidScanMeshError.invalidGeometry }
                    let output=Output(sourceFrameIDs:result.sources.map(\.id),faces:Dictionary(uniqueKeysWithValues:result.faces.map { ($0.key.uuidString,$0.value) }),report:result.report)
                    try JSONEncoder().encode(output).write(to:directory.appendingPathComponent("photo-replay-plan.json"),options:.atomic)
                    let report:[String:Any]=["basePhotoFaces":photoCount,"resultPhotoFaces":result.report.photoTriangles,"resultPhotoFrames":result.report.photoFrames,"geometryUnchanged":result.snapshot==snapshot,"sourceSceneWrites":0,"homeKitWrites":0]
                    try JSONSerialization.data(withJSONObject:report,options:.prettyPrinted).write(to:directory.appendingPathComponent("photo-replay-report.json"),options:.atomic)
                    return result.report
                }.value
                status="已核对 \(report.photoTriangles) 个照片贴图面"
            } catch {
                status=error.localizedDescription
                try? Data(error.localizedDescription.utf8).write(to:directory.appendingPathComponent("photo-replay-error.txt"))
            }
        }
    }
}
#endif

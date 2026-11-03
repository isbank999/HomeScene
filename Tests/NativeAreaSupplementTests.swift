import XCTest
import simd
import RealityKit

final class NativeAreaSupplementTests:XCTestCase {
    private static let a=UUID(uuidString:"0E5FACDB-8A7D-4146-AE1F-649CB18E95BB")!,b=UUID(uuidString:"D6AE1661-152E-4BB8-B28C-055594DB584A")!
    private static func info(_ i:Int,session:UUID)->NativeAreaSampleInfo {
        var m=matrix_identity_double4x4
        m[3] = .init(Double(i%4)*0.08-0.12-(session==b ? 0.45:0),Double(i/4)*0.08-0.08,0,1)
        return .init(camera:(0..<4).flatMap { c in (0..<4).map { m[c][$0] } },intrinsics:[80,0,0,0,80,0,50,50,1],gravity:[0,-1,0],hasDepth:true,sessionID:session)
    }
    private struct Inspector:NativeAreaSampleInspecting {
        var id=NativeAreaSupplementTests.b
        func inspect(_ url:URL)throws->NativeAreaSampleInfo { NativeAreaSupplementTests.info(Int(url.deletingPathExtension().lastPathComponent)!,session:id) }
    }
    private func root()throws->URL {
        let r=FileManager.default.temporaryDirectory.appendingPathComponent("Supplement-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:r,withIntermediateDirectories:true);return r
    }
    private func shots(_ root:URL,_ name:String,count:Int=12)throws->URL {
        let dir=root.appendingPathComponent(name);try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        for i in 0..<count { try Data("\(name)-sensor-\(i)".utf8).write(to:dir.appendingPathComponent(String(format:"%03d.heic",i))) };return dir
    }
    private func grid(_ root:URL)throws->URL {
        var points=[[Float]](),indices=[UInt32]()
        for y in 0...10 { for x in 0...10 { points.append([Float(x)*0.04-0.2,Float(y)*0.04-0.2,-1]) } }
        for y in 0..<10 { for x in 0..<10 { let a=UInt32(y*11+x),b=a+1,c=a+11,d=c+1;indices += [a,b,c,b,d,c] } }
        let snapshot=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:NativeAreaCompositeArchive.identity.map(Float.init),positions:points,indices:indices,faceColors:[UInt32](repeating:0x988877,count:indices.count/3))])
        let model=root.appendingPathComponent("grid.usdz");try snapshot.exportUSDZ(to:model);return model
    }
    private func base(_ root:URL)throws->(model:URL,render:URL,images:URL) {
        let images=try shots(root,"old"),payload=try NativeAreaSensorArchive.prepare(images:images,inspector:Inspector(id:Self.a)),render=try grid(root)
        let folder=root.appendingPathComponent("render"),entries=try NativeRoomArchive.extract(render,to:folder)
        let layer=root.appendingPathComponent("SolidScan.usda")
        try Data(("#usda 1.0\n(defaultPrim = \"AreaCapture\"\n customLayerData = { string \(NativeAreaSensorArchive.key) = \"\(payload.digest)\" })\ndef Xform \"AreaCapture\" (prepend references = @Render/SolidScan.usda@) {}\n").utf8).write(to:layer)
        let model=root.appendingPathComponent("base.usdz")
        try SolidScanStoredArchive.write([("SolidScan.usda",layer)]+payload.archiveFiles(manifestAt:root.appendingPathComponent(NativeAreaSensorArchive.entry))+entries.map { ("Render/"+$0.name,folder.appendingPathComponent($0.name)) },to:model)
        return (model,render,images)
    }
    private func pending(_ root:URL)throws->(NativeAreaSupplementInput,URL,URL) {
        let base=try base(root),extra=try shots(root,"added"),work=root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        return (try .prepare(baseModel:base.model,digest:SceneAssetDigests.hash(base.model),added:extra,workspace:work,inspector:Inspector()),base.model,base.render)
    }
    private func product(_ mesh:URL,missing:Bool=false)->NativeRoomProduct {
        var cameras=[NativeCameraAlignment.Camera]()
        for prefix in ["a","b"] { for i in 0..<12 where !missing || prefix=="a" {
            cameras.append(.init(name:String(format:"%@_%04d.heic",prefix,i),transform:Self.info(i,session:Self.a).camera!))
        } }
        return .init(model:mesh,cameras:cameras,skipped:0,invalid:0)
    }
    private static func view(_ url:URL,depth:Float=1)throws->NativeRoomTexture.View? {
        let parts=url.deletingPathExtension().lastPathComponent.split(separator:"_")
        let id=parts[0]=="a" ? a:b,i=Int(parts[1])!,info=info(i,session:id),m=NativeAreaCompositeArchive.matrix(info.camera!)
        return .init(url:url,inverse:m.inverse,k:.init(SIMD3(80,0,0),SIMD3(0,80,0),SIMD3(50,50,1)),width:100,height:100,depthWidth:64,depthHeight:64,depth:[Float](repeating:depth,count:4096),sessionID:id)
    }
    func testJointInputRenamesWithoutChangingEitherSensorsOrSourceModel()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let (input,model,_)=try pending(root),digest=try SceneAssetDigests.hash(model)
        XCTAssertEqual(input.images.count,24);XCTAssertEqual(Set(input.images.compactMap { $0.info.sessionID }),Set([Self.a,Self.b]))
        XCTAssertEqual(input.canonicalCameras.count,12)
        for image in input.images { XCTAssertEqual(try SceneAssetDigests.hash(input.imagesDirectory.appendingPathComponent(image.name)),image.digest) }
        XCTAssertEqual(try SceneAssetDigests.hash(model),digest)
    }
    func testTwoCoordinateSystemsAlignAndNeedSharedObservedSurface()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let (input,_,mesh)=try pending(root),p=product(mesh),fit=try NativeCameraAlignment.solve(original:input.canonicalCameras,reconstructed:p.cameras)
        let archive=try input.align(product:p,canonical:fit,inspectorViews:{ try Self.view($0) })
        XCTAssertEqual(archive.record.groups.count,2);XCTAssertGreaterThanOrEqual(archive.record.sharedFaces,64)
        XCTAssertEqual(try XCTUnwrap(archive.cameraMappings[Self.b])[12],0.45,accuracy:0.0001)
        XCTAssertEqual(archive.cameraMappings[Self.a],NativeAreaCompositeArchive.identity)
        XCTAssertEqual(archive.record.images.filter { $0.info.sessionID==Self.b }.map { $0.info.camera![12] },(0..<12).map { Self.info($0,session:Self.b).camera![12] })
        XCTAssertThrowsError(try input.align(product:p,canonical:fit,inspectorViews:{ try Self.view($0,depth:2) }))
        XCTAssertThrowsError(try input.align(product:product(mesh,missing:true),canonical:fit,inspectorViews:{ try Self.view($0) }))
    }
    func testCompositeArchiveKeepsBothSessionsAndDetectsChangedPhotoAndManifest()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let (input,_,mesh)=try pending(root),p=product(mesh),fit=try NativeCameraAlignment.solve(original:input.canonicalCameras,reconstructed:p.cameras)
        let archive=try input.align(product:p,canonical:fit,inspectorViews:{ try Self.view($0) })
        let layer=root.appendingPathComponent("CompositeRoot.usda");try Data(("#usda 1.0\n( customLayerData = { string \(NativeAreaCompositeArchive.key) = \"\(archive.digest)\" })\ndef Xform \"Composite\" {}\n").utf8).write(to:layer)
        let output=root.appendingPathComponent("combined.usdz");try SolidScanStoredArchive.write([("SolidScan.usda",layer)]+archive.archiveFiles(manifestAt:root.appendingPathComponent(NativeAreaCompositeArchive.entry)),to:output)
        let extracted=root.appendingPathComponent("unpacked");_=try NativeRoomArchive.extract(output,to:extracted)
        let prefix=try Data(contentsOf:extracted.appendingPathComponent("SolidScan.usda")),read=try XCTUnwrap(NativeAreaCompositeArchive.read(extracted:extracted,root:prefix))
        XCTAssertEqual(read.record.images.map(\.digest),input.images.map(\.digest));XCTAssertEqual(read.canonicalCameras.count,12);XCTAssertEqual(read.viewpoints?.views,24)
        try Data([0]).write(to:extracted.appendingPathComponent(NativeAreaSensorArchive.imagePrefix+read.record.images[0].name))
        XCTAssertThrowsError(try NativeAreaCompositeArchive.read(extracted:extracted,root:prefix))
        try Data("changed".utf8).write(to:extracted.appendingPathComponent(NativeAreaCompositeArchive.entry))
        XCTAssertThrowsError(try NativeAreaCompositeArchive.read(extracted:extracted,root:prefix))
    }
    func testMalformedMappingsAndMixedManifestsCannotBecomeCompositeArchive()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let (input,_,_)=try pending(root)
        XCTAssertFalse(NativeAreaCompositeArchive.validMapping([.nan]))
        var reflection=NativeAreaCompositeArchive.identity;reflection[0] = -1;XCTAssertFalse(NativeAreaCompositeArchive.validMapping(reflection))
        let r=NativeAreaCompositeArchive.Record(version:1,baseModelDigest:input.baseModelDigest,canonicalSessionID:Self.a,groups:[.init(sessionID:Self.a,toCanonical:reflection),.init(sessionID:Self.b,toCanonical:NativeAreaCompositeArchive.identity)],images:input.images,sharedFaces:200)
        XCTAssertThrowsError(try NativeAreaCompositeArchive.make(record:r,images:input.imagesDirectory))
        let files=[(NativeAreaCompositeArchive.entry,100),(NativeAreaSensorArchive.entry,100)]+input.images.map { (NativeAreaSensorArchive.imagePrefix+$0.name,$0.size) }
        XCTAssertThrowsError(try SolidScanArchiveLimits.recoveryBytes(files))
    }
    func testSameSessionOrChangedBaseIsRejectedBeforeReconstruction()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try base(root),extra=try shots(root,"new"),work=root.appendingPathComponent("work");try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        XCTAssertThrowsError(try NativeAreaSupplementInput.prepare(baseModel:source.model,digest:SceneAssetDigests.hash(source.model),added:extra,workspace:work,inspector:Inspector(id:Self.a)))
        let other=root.appendingPathComponent("other");try FileManager.default.createDirectory(at:other,withIntermediateDirectories:true)
        XCTAssertThrowsError(try NativeAreaSupplementInput.prepare(baseModel:source.model,digest:String(repeating:"0",count:64),added:extra,workspace:other,inspector:Inspector()))
    }
    func testCancelledSharedSurfaceCheckStopsWithoutPartialResult()async throws {
        let surface=NativeRoomTexture.Surface(points:[SIMD3(0,0,-1),SIMD3(0.1,0,-1),SIMD3(0,0.1,-1)],uv:[SIMD2(0,0),SIMD2(1,0),SIMD2(0,1)],indices:[0,1,2],texture:"x.png")
        let v=try XCTUnwrap(Self.view(URL(fileURLWithPath:"/a_0000.heic")))
        let task=Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try NativeAreaSupplementInput.sharedFaces(surface:surface,groups:[[NativeRoomTexture.View](repeating:v,count:6),[NativeRoomTexture.View](repeating:v,count:6)])
        }
        task.cancel();do { _=try await task.value;XCTFail("cancel ignored") } catch is CancellationError {} catch { XCTFail("\(error)") }
    }
    private struct Engine:NativeRoomEngine {
        let value:NativeRoomProduct
        var wait=false
        func reconstruct(input:URL,workspace:URL,progress:@escaping @Sendable (Double)->Void)async throws->NativeRoomProduct {
            if wait { try await Task.sleep(nanoseconds:30_000_000_000) };return value
        }
    }
    @MainActor func testJointPipelinePackageRoundtripAndCommitPreserveRoomAndBindings()async throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try base(root),extra=try shots(root,"supplement"),digest=try SceneAssetDigests.hash(source.model)
        let currentDir=root.appendingPathComponent("current");try FileManager.default.createDirectory(at:currentDir,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:source.model,to:currentDir.appendingPathComponent("base.usdz"))
        let stats=try NativeRoomReconstruction.meshStatistics(source.model)
        try JSONEncoder().encode(SolidScanSidecar(statistics:stats)).write(to:currentDir.appendingPathComponent("base.usdz.json"))
        let current=SceneStore(directory:currentDir);try current.installScan(modelFile:"base.usdz",captureRepresentation:.solidMesh)
        current.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0.1,y:0.2,z:0.3)
        let id=current.document.id,points=current.document.points,revision=try XCTUnwrap(current.rescanRevision)
        let jobs=current.directory.appendingPathComponent(".area-captures")
        var parent=try NativeAreaCaptureJob.create(in:jobs,sceneID:id,revision:revision,replacing:true)
        let parentDraft=parent.directory(in:jobs).appendingPathComponent("draft");try FileManager.default.createDirectory(at:parentDraft,withIntermediateDirectories:true)
        for name in ["base.usdz","base.usdz.json"] { try FileManager.default.copyItem(at:currentDir.appendingPathComponent(name),to:parentDraft.appendingPathComponent(name)) }
        let old=SceneStore(directory:parentDraft);try old.installScan(modelFile:"base.usdz",captureRepresentation:.solidMesh)
        parent.phase = .ready;parent.imageCount=12;try parent.save(in:jobs)
        var child=try NativeAreaSupplementSeed.create(from:parent,in:jobs)
        let seed=try XCTUnwrap(child.supplement),folder=child.directory(in:jobs)
        XCTAssertEqual(seed.modelDigest,digest);XCTAssertEqual(current.document.id,id);XCTAssertEqual(current.document.points,points)
        let result=try await NativeAreaReconstruction.supplement(baseModel:folder.appendingPathComponent("baseline/base.usdz"),expectedDigest:digest,added:extra,directory:folder.appendingPathComponent("draft"),engine:Engine(value:product(source.render)),inspector:Inspector(),viewLoader:{ try Self.view($0) })
        XCTAssertEqual(result.inputViews,24)
        let draft=SceneStore(directory:result.export.directory);try draft.installScan(modelFile:result.export.modelFile,captureRepresentation:.solidMesh)
        let expanded=folder.appendingPathComponent("checked");_=try NativeRoomArchive.extract(result.export.modelURL,to:expanded)
        let payload=try XCTUnwrap(NativeAreaCompositeArchive.read(extracted:expanded,root:Data(contentsOf:expanded.appendingPathComponent("SolidScan.usda"))))
        XCTAssertEqual(payload.record.images.count,24)
        let entity=try Entity.load(contentsOf:result.export.modelURL);XCTAssertGreaterThan(entity.visualBounds(relativeTo:nil).extents.x,0.1)
        let package=root.appendingPathComponent("combined.homescene");try ScenePackage.create(document:draft.document,directory:draft.directory,output:package)
        let imported=SceneStore(directory:root.appendingPathComponent("imported"));await imported.prepareSceneInput([package])
        XCTAssertTrue(imported.finishImport(try XCTUnwrap(imported.pendingImport)),imported.error ?? "")
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(imported.modelURL)),try SceneAssetDigests.hash(result.export.modelURL))
        let home=WholeHomeStore(directory:root.appendingPathComponent("home"));XCTAssertTrue(home.collect(imported,name:"补扫测试"))
        let full=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:home.document,directory:home.directory,output:full)
        let restored=WholeHomeStore(directory:root.appendingPathComponent("restored"));await restored.prepareProjectPackage(full)
        XCTAssertTrue(restored.finishProjectImport(try XCTUnwrap(restored.pendingProjectImport)),restored.error ?? "")
        let room=SceneStore(directory:restored.roomDirectory(try XCTUnwrap(restored.document.rooms.first)))
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(room.modelURL)),try SceneAssetDigests.hash(result.export.modelURL))
        child.phase = .ready;child.imageCount=24;try child.save(in:jobs)
        try NativeAreaSceneCommit.apply(draft:draft,to:current,job:child)
        XCTAssertEqual(current.document.id,id);XCTAssertEqual(current.document.points.map(\.id),points.map(\.id))
        XCTAssertEqual(current.document.points.map(\.x),points.map(\.x));XCTAssertEqual(current.document.points.map(\.y),points.map(\.y));XCTAssertEqual(current.document.points.map(\.z),points.map(\.z))
        XCTAssertEqual(try SceneAssetDigests.hash(parentDraft.appendingPathComponent("base.usdz")),digest)
        let retired=try JSONDecoder().decode(NativeAreaCaptureJob.self,from:Data(contentsOf:parent.directory(in:jobs).appendingPathComponent("job.json")))
        XCTAssertEqual(retired.superseded,true)
    }
    @MainActor func testDiscardingSupplementRestoresParentAndKeepsCurrentScene()throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try base(root),jobs=root.appendingPathComponent("jobs"),sceneID=UUID()
        var parent=try NativeAreaCaptureJob.create(in:jobs,sceneID:sceneID,revision:nil,replacing:false)
        let folder=parent.directory(in:jobs).appendingPathComponent("draft");try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:source.model,to:folder.appendingPathComponent("base.usdz"))
        let stats=try NativeRoomReconstruction.meshStatistics(source.model);try JSONEncoder().encode(SolidScanSidecar(statistics:stats)).write(to:folder.appendingPathComponent("base.usdz.json"))
        let store=SceneStore(directory:folder);try store.installScan(modelFile:"base.usdz",captureRepresentation:.solidMesh)
        parent.phase = .ready;parent.imageCount=12;try parent.save(in:jobs)
        let original=try Data(contentsOf:folder.appendingPathComponent("scene.json")),digest=try SceneAssetDigests.hash(source.model)
        var child=try NativeAreaSupplementSeed.create(from:parent,in:jobs)
        child.phase = .interrupted;child.imageCount=1;try child.save(in:jobs)
        XCTAssertEqual(try NativeAreaSupplementSeed.parent(of:child,in:jobs).id,parent.id)
        try Data([1]).write(to:child.directory(in:jobs).appendingPathComponent("images/one.heic"))
        XCTAssertEqual(NativeAreaCaptureJob.latest(in:jobs,sceneID:sceneID,replacing:false)?.id,child.id)
        try FileManager.default.removeItem(at:child.directory(in:jobs))
        XCTAssertEqual(NativeAreaCaptureJob.latest(in:jobs,sceneID:sceneID,replacing:false)?.id,parent.id)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("scene.json")),original);XCTAssertEqual(try SceneAssetDigests.hash(source.model),digest)
    }
    func testFailedOrCancelledJointGenerationDoesNotPublishPartialCandidate()async throws {
        let root=try root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try base(root),extra=try shots(root,"supplement"),digest=try SceneAssetDigests.hash(source.model),out=root.appendingPathComponent("candidate")
        do {
            _=try await NativeAreaReconstruction.supplement(baseModel:source.model,expectedDigest:digest,added:extra,directory:out,engine:Engine(value:product(source.render,missing:true)),inspector:Inspector(),viewLoader:{ try Self.view($0) })
            XCTFail("missing second group was accepted")
        } catch {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:out.path)) ?? [],[])
        let task=Task { try await NativeAreaReconstruction.supplement(baseModel:source.model,expectedDigest:digest,added:extra,directory:out,engine:Engine(value:product(source.render),wait:true),inspector:Inspector(),viewLoader:{ try Self.view($0) }) }
        try await Task.sleep(nanoseconds:100_000_000);task.cancel()
        do { _=try await task.value;XCTFail("cancel ignored") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:out.path)) ?? [],[]);XCTAssertEqual(try SceneAssetDigests.hash(source.model),digest)
    }
}

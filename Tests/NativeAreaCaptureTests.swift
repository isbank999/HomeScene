import XCTest
import simd
import RealityKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class NativeAreaCaptureTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("NativeArea-"+UUID().uuidString) }
    private static let sessionID=UUID(uuidString:"18BE1FEE-B712-4DFA-A549-00A40C13266C")!
    private static func info(_ index:Int)->NativeAreaSampleInfo {
        var m=matrix_identity_double4x4;m[3] = .init(Double(index)*0.12,sin(Double(index))*0.15,cos(Double(index))*0.2,1)
        return .init(camera:(0..<4).flatMap { c in (0..<4).map { m[c][$0] } },intrinsics:[8,0,0,0,8,0,8,8,1],gravity:[0,-1,0],hasDepth:true,sessionID:sessionID)
    }
    private struct Inspector:NativeAreaSampleInspecting {
        func inspect(_ url:URL)throws->NativeAreaSampleInfo { info(Int(url.deletingPathExtension().lastPathComponent)!) }
        private func info(_ i:Int)->NativeAreaSampleInfo { NativeAreaCaptureTests.info(i) }
    }
    private func images(_ root:URL,count:Int=12)throws->URL {
        let input=root.appendingPathComponent("images");try FileManager.default.createDirectory(at:input,withIntermediateDirectories:true)
        for i in 0..<count { try Data("sensor-fixture-\(i)".utf8).write(to:input.appendingPathComponent(String(format:"%03d.heic",i))) }
        return input
    }
    private func mesh(_ root:URL)throws->URL {
        let s=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:[[0,0,0],[1,0,0],[0,1,0]],indices:[0,1,2],faceColors:[0xbb9988])])
        let model=root.appendingPathComponent("mesh.usdz");try s.exportUSDZ(to:model);return model
    }
    private struct Engine:NativeRoomEngine {
        let model:URL,cameras:[NativeCameraAlignment.Camera]
        var wait=false
        func reconstruct(input:URL,workspace:URL,progress:@escaping @Sendable (Double)->Void)async throws->NativeRoomProduct {
            if wait { try await Task.sleep(nanoseconds:30_000_000_000) }
            return .init(model:model,cameras:cameras,skipped:0,invalid:0)
        }
    }
    private func engine(_ root:URL,count:Int=12,wait:Bool=false)throws->Engine {
        .init(model:try mesh(root),cameras:(0..<count).map { .init(name:String(format:"%03d.heic",$0),transform:Self.info($0).camera!) },wait:wait)
    }
    func testOriginalSensorBytesAndMetadataSurviveArchiveAndRestore()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),capture=try NativeAreaCapturePayload.prepare(images:input,inspector:Inspector())
        let folder=root.appendingPathComponent("archive");try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try capture.layer.write(to:folder.appendingPathComponent(NativeAreaCapturePayload.entry))
        let prefix=Data(("#usda 1.0\n( customLayerData = { string \(NativeAreaCapturePayload.key) = \"\(capture.digest)\" })").utf8)
        let read=try XCTUnwrap(NativeAreaCapturePayload.read(extracted:folder,root:prefix));XCTAssertEqual(read.layer,capture.layer)
        let restored=root.appendingPathComponent("restored");try read.restore(to:restored)
        for f in read.record.images {
            XCTAssertEqual(try Data(contentsOf:restored.appendingPathComponent(f.name)),try Data(contentsOf:input.appendingPathComponent(f.name)))
            XCTAssertTrue(f.info.usable);XCTAssertEqual(f.info.gravity,[0,-1,0])
        }
        XCTAssertEqual(read.cameras.count,12)
        try Data("tampered".utf8).write(to:folder.appendingPathComponent(NativeAreaCapturePayload.entry))
        XCTAssertThrowsError(try NativeAreaCapturePayload.read(extracted:folder,root:prefix))
    }
    func testMissingMixedAndInvalidSensorMetadataCannotBecomeAlignedCapture()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let capture=try NativeAreaCapturePayload.prepare(images:images(root),inspector:Inspector()),original=capture.record.images
        func replacing(_ info:NativeAreaSampleInfo)->[NativeAreaCapturePayload.Image] {
            original.map { .init(name:$0.name,digest:$0.digest,bytes:$0.bytes,info:info) }
        }
        let missing=NativeAreaSampleInfo(camera:nil,intrinsics:nil,gravity:nil,hasDepth:false,sessionID:nil)
        XCTAssertThrowsError(try NativeAreaCapturePayload.encode(.init(version:1,coordinateSpace:"objectCaptureSession",images:replacing(missing))))
        let mixed=original.enumerated().map { i,f -> NativeAreaCapturePayload.Image in
            let info=NativeAreaSampleInfo(camera:f.info.camera,intrinsics:f.info.intrinsics,gravity:f.info.gravity,hasDepth:true,sessionID:i%2==0 ? Self.sessionID:UUID())
            return .init(name:f.name,digest:f.digest,bytes:f.bytes,info:info)
        }
        XCTAssertThrowsError(try NativeAreaCapturePayload.encode(.init(version:1,coordinateSpace:"objectCaptureSession",images:mixed)))
        XCTAssertThrowsError(try NativeAreaCapturePayload.encode(.init(version:1,coordinateSpace:"arSession",images:original)))
    }
    func testTooFewTooManyDuplicateUnsafeAndCorruptInputsAreRejected()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        XCTAssertThrowsError(try NativeAreaCapturePayload.prepare(images:images(root,count:5),inspector:Inspector()))
        let input=try images(root,count:91);XCTAssertThrowsError(try NativeAreaCapturePayload.prepare(images:input,inspector:Inspector()))
        let raw=Data("raw".utf8),good=NativeAreaCapturePayload.Image(name:"a.heic",digest:ScanReferenceFrame.hash(raw),bytes:raw,info:Self.info(0))
        XCTAssertThrowsError(try NativeAreaCapturePayload.encode(.init(version:1,coordinateSpace:"objectCaptureSession",images:Array(repeating:good,count:12))))
        let bad=NativeAreaCapturePayload.Image(name:"../outside.heic",digest:good.digest,bytes:raw,info:Self.info(0))
        XCTAssertThrowsError(try NativeAreaCapturePayload.encode(.init(version:1,coordinateSpace:"objectCaptureSession",images:[bad]+(1..<12).map { .init(name:"\($0).heic",digest:String(repeating:"0",count:64),bytes:raw,info:Self.info($0)) })))
    }
    func testOversizedSensorFileIsRejectedBeforeImageDecoding()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),file=input.appendingPathComponent("000.heic"),writer=try FileHandle(forWritingTo:file)
        try writer.truncate(atOffset:10_000_001);try writer.close()
        final class Counter:@unchecked Sendable { let lock=NSLock();var calls=0 }
        struct Spy:NativeAreaSampleInspecting {
            let counter:Counter
            func inspect(_ url:URL)throws->NativeAreaSampleInfo {
                counter.lock.lock();counter.calls+=1;counter.lock.unlock()
                return NativeAreaCaptureTests.info(0)
            }
        }
        let counter=Counter()
        XCTAssertThrowsError(try NativeAreaCapturePayload.prepare(images:input,inspector:Spy(counter:counter)))
        XCTAssertEqual(counter.calls,0)
    }
    func testNativeInspectorDoesNotInventPoseDepthForOrdinaryJPEG()throws {
        guard #available(macOS 15.0,*) else { return }
        let root=root();defer { try? FileManager.default.removeItem(at:root) };try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let raw=Data(repeating:120,count:16*16*4),image=try XCTUnwrap(CGImage(width:16,height:16,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:64,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:.init(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:raw as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let url=root.appendingPathComponent("plain.jpg"),dest=try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil));CGImageDestinationAddImage(dest,image,nil);XCTAssertTrue(CGImageDestinationFinalize(dest))
        let info=try SystemNativeAreaSampleInspector().inspect(url)
        XCTAssertFalse(info.usable);XCTAssertNil(info.camera);XCTAssertFalse(info.hasDepth)
    }
    func testCaptureJobPersistsAndOnlyMatchingRoomAndModeCanResume()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let room=UUID(),revision=String(repeating:"a",count:64)
        var job=try NativeAreaCaptureJob.create(in:root,sceneID:room,revision:revision,replacing:true)
        job.imageCount=14;job.phase = .interrupted;try job.save(in:root)
        let restored=try XCTUnwrap(NativeAreaCaptureJob.latest(in:root,sceneID:room,replacing:true))
        XCTAssertEqual(restored.id,job.id);XCTAssertEqual(restored.revision,revision);XCTAssertEqual(restored.imageCount,14)
        XCTAssertNil(NativeAreaCaptureJob.latest(in:root,sceneID:UUID(),replacing:true));XCTAssertNil(NativeAreaCaptureJob.latest(in:root,sceneID:room,replacing:false))
    }
    func testAreaGenerationRendersAndRebuildRetainsExactlyTheSameCaptureWithoutNesting()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),engine=try engine(root),draft=root.appendingPathComponent("draft")
        let result=try await NativeAreaReconstruction.generate(images:input,directory:draft,engine:engine,inspector:Inspector())
        XCTAssertEqual(result.inputViews,12);XCTAssertEqual(result.alignment.inlierViews,12)
        let entity=try Entity.load(contentsOf:result.export.modelURL);XCTAssertFalse(entity.children.isEmpty)
        let extraction=root.appendingPathComponent("first"),entries=try NativeRoomArchive.extract(result.export.modelURL,to:extraction)
        let payload=try XCTUnwrap(NativeAreaSensorArchive.read(extracted:extraction,root:Data(contentsOf:extraction.appendingPathComponent("SolidScan.usda"))))
        let second=try await NativeAreaReconstruction.rebuild(model:result.export.modelURL,expectedDigest:SceneAssetDigests.hash(result.export.modelURL),directory:root.appendingPathComponent("second"),engine:engine)
        let again=root.appendingPathComponent("again"),newEntries=try NativeRoomArchive.extract(second.export.modelURL,to:again)
        XCTAssertEqual(entries.count,newEntries.count)
        XCTAssertEqual(try Data(contentsOf:again.appendingPathComponent(NativeAreaSensorArchive.entry)),payload.layer)
        for image in payload.record.images {
            XCTAssertEqual(try SceneAssetDigests.hash(again.appendingPathComponent(NativeAreaSensorArchive.imagePrefix+image.name)),image.digest)
        }
    }
    func testCancelledGenerationKeepsOriginalImagesAndPublishesNoModel()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),engine=try engine(root,wait:true),draft=root.appendingPathComponent("draft")
        let task=Task { try await NativeAreaReconstruction.generate(images:input,directory:draft,engine:engine,inspector:Inspector()) }
        try await Task.sleep(nanoseconds:100_000_000);task.cancel()
        do { _=try await task.value;XCTFail("cancel must fail") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:input.path).count,12)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:draft.path)) ?? [],[])
    }
    func testLegacyAreaRebuildKeepsOriginalEmbeddedPayloadReadable()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let payload=try NativeAreaCapturePayload.prepare(images:images(root),inspector:Inspector()),engine=try engine(root)
        let render=root.appendingPathComponent("render"),entries=try NativeRoomArchive.extract(engine.model,to:render)
        let layer=root.appendingPathComponent(NativeAreaCapturePayload.entry);try payload.layer.write(to:layer)
        let header=root.appendingPathComponent("SolidScan.usda")
        try Data(("#usda 1.0\n( customLayerData = { string \(NativeAreaCapturePayload.key) = \"\(payload.digest)\" })\ndef Xform \"Area\" (prepend references = @Render/\(entries[0].name)@) {}\n").utf8).write(to:header)
        let legacy=root.appendingPathComponent("legacy.usdz")
        try SolidScanStoredArchive.write([("SolidScan.usda",header),(NativeAreaCapturePayload.entry,layer)]+entries.map { ("Render/"+$0.name,render.appendingPathComponent($0.name)) },to:legacy)
        let result=try await NativeAreaReconstruction.rebuild(model:legacy,expectedDigest:SceneAssetDigests.hash(legacy),directory:root.appendingPathComponent("rebuilt"),engine:engine)
        let output=root.appendingPathComponent("output");_=try NativeRoomArchive.extract(result.export.modelURL,to:output)
        XCTAssertEqual(try Data(contentsOf:output.appendingPathComponent(NativeAreaCapturePayload.entry)),payload.layer)
        XCTAssertNotNil(try NativeAreaCapturePayload.read(extracted:output,root:Data(contentsOf:output.appendingPathComponent("SolidScan.usda"))))
        XCTAssertFalse(FileManager.default.fileExists(atPath:output.appendingPathComponent(NativeAreaSensorArchive.entry).path))
    }
    @MainActor func testConfirmationAndSceneAndWholeHomePackagesKeepSensorCaptureAndIdentity()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),result=try await NativeAreaReconstruction.generate(images:input,directory:root.appendingPathComponent("draft"),engine:engine(root),inspector:Inspector())
        let draft=SceneStore(directory:result.export.directory);try draft.installScan(modelFile:result.export.modelFile,captureRepresentation:.solidMesh)
        let original=try SolidScanExport.prepare(snapshot:.init(chunks:[.init(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:[[0,0,0],[1,0,0],[0,1,0]],indices:[0,1,2])]),semanticJSON:nil,directory:root.appendingPathComponent("current"))
        let current=SceneStore(directory:original.directory);try current.installScan(modelFile:original.modelFile,captureRepresentation:.solidMesh)
        current.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0)
        let id=current.document.id,point=current.document.points[0].id
        var job=try NativeAreaCaptureJob.create(in:root.appendingPathComponent("jobs"),sceneID:id,revision:current.rescanRevision,replacing:true);job.phase = .ready
        try NativeAreaSceneCommit.apply(draft:draft,to:current,job:job)
        XCTAssertEqual(current.document.id,id);XCTAssertEqual(current.document.points[0].id,point);XCTAssertTrue(current.document.points[0].positionNeedsReview==true)
        XCTAssertTrue(current.hasPreviousScene)
        let package=root.appendingPathComponent("native.homescene");try ScenePackage.create(document:current.document,directory:current.directory,output:package)
        let target=SceneStore(directory:root.appendingPathComponent("imported"));await target.prepareSceneInput([package]);XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        let project=WholeHomeStore(directory:root.appendingPathComponent("whole"));XCTAssertTrue(project.collect(target,name:"区域"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("whole-imported"));await imported.prepareProjectPackage(whole);XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(room.modelURL)),try SceneAssetDigests.hash(try XCTUnwrap(current.modelURL)))
    }
    @MainActor func testStaleRevisionCannotCommitAndNewRoomCreatesNewIdentityWithoutOldBindings()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let result=try await NativeAreaReconstruction.generate(images:images(root),directory:root.appendingPathComponent("draft"),engine:engine(root),inspector:Inspector())
        let draft=SceneStore(directory:result.export.directory);try draft.installScan(modelFile:result.export.modelFile,captureRepresentation:.solidMesh)
        let current=SceneStore(directory:root.appendingPathComponent("current")),empty=UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
        var job=try NativeAreaCaptureJob.create(in:root.appendingPathComponent("jobs"),sceneID:empty,revision:nil,replacing:false);job.phase = .ready
        try NativeAreaSceneCommit.apply(draft:draft,to:current,job:job)
        XCTAssertNotEqual(current.document.id,empty);XCTAssertTrue(current.document.points.isEmpty)
        let before=try Data(contentsOf:current.directory.appendingPathComponent("scene.json"))
        XCTAssertThrowsError(try NativeAreaSceneCommit.apply(draft:draft,to:current,job:job))
        XCTAssertEqual(try Data(contentsOf:current.directory.appendingPathComponent("scene.json")),before)
    }
    func testNinetyViewAlignmentUsesBoundedSamplingAndStaysAccurate()throws {
        let cameras=(0..<90).map { NativeCameraAlignment.Camera(name:"\($0)",transform:Self.info($0).camera!) }
        let result=try NativeCameraAlignment.solve(original:cameras,reconstructed:cameras)
        XCTAssertEqual(result.inlierViews,90);XCTAssertEqual(result.scale,1,accuracy:1e-8)
    }
}

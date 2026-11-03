import XCTest
import simd
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import RealityKit

final class NativeRoomTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("NativeRoom-"+UUID().uuidString) }
    private func cameras(_ count:Int=10)->[NativeCameraAlignment.Camera] {
        (0..<count).map { i in
            var m=matrix_identity_double4x4;m[3]=SIMD4(Double(i)*0.12,sin(Double(i))*0.15,cos(Double(i))*0.2,1)
            return .init(name:String(format:"frame-%03d.jpg",i),transform:(0..<4).flatMap { c in (0..<4).map { m[c][$0] } })
        }
    }
    func testSimilarityRecoversScaleRotationTranslationAndIgnoresOrder()throws {
        let native=cameras(),r=simd_double3x3(simd_quatd(angle:0.7,axis:simd_normalize(SIMD3<Double>(1,2,3)))),s=1.18,t=SIMD3<Double>(2,-1,3)
        let original=native.map { p -> NativeCameraAlignment.Camera in
            var a=matrix_identity_double4x4
            for c in 0..<3 { a[c]=SIMD4(r[c],0) };a[3]=SIMD4(s*r*SIMD3(p.transform[12],p.transform[13],p.transform[14])+t,1)
            return .init(name:p.name,transform:(0..<4).flatMap { c in (0..<4).map { a[c][$0] } })
        }
        let result=try NativeCameraAlignment.solve(original:original,reconstructed:Array(native.reversed()))
        XCTAssertEqual(result.scale,s,accuracy:1e-8);XCTAssertLessThan(result.maximumPositionErrorMeters,1e-8)
        XCTAssertLessThan(result.medianAngleDegrees,0.001);XCTAssertEqual(result.inlierViews,10)
        XCTAssertEqual(result.matrix[12],t.x,accuracy:1e-8)
    }
    func testOutlierExcludedButMissingAndDuplicatePosesFail()throws {
        let original=cameras();var modified=original
        var a=modified[0].transform;a[12]+=3;modified[0] = .init(name:modified[0].name,transform:a)
        XCTAssertEqual(try NativeCameraAlignment.solve(original:original,reconstructed:modified).inlierViews,9)
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:original,reconstructed:Array(original.prefix(6))))
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:original,reconstructed:Array(original.prefix(9))+[original[0]]))
    }
    func testStationaryCollinearReflectionAndWrongOrientationFail()throws {
        let source=cameras()
        let line=source.map { c -> NativeCameraAlignment.Camera in var m=c.transform;m[13]=0;m[14]=0;return .init(name:c.name,transform:m) }
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:line,reconstructed:line))
        let still=source.map { c -> NativeCameraAlignment.Camera in var m=c.transform;m[12]=0;m[13]=0;m[14]=0;return .init(name:c.name,transform:m) }
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:still,reconstructed:still))
        let reflected=source.map { c -> NativeCameraAlignment.Camera in var m=c.transform;m[0] = -1;return .init(name:c.name,transform:m) }
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:source,reconstructed:reflected))
        let rotated=source.map { c -> NativeCameraAlignment.Camera in var m=c.transform;m[0] = -1;m[10] = -1;return .init(name:c.name,transform:m) }
        XCTAssertThrowsError(try NativeCameraAlignment.solve(original:source,reconstructed:rotated))
    }
    private func mesh()->SolidScanSnapshot {
        .init(chunks:[.init(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:[[0,0,0],[1,0,0],[0,1,0]],indices:[0,1,2],faceColors:[0xaaaabb])])
    }
    private func frames()throws->[ScanReferenceFrame] {
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        let image=try XCTUnwrap(CGImage(width:16,height:16,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:64,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:.init(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(repeating:128,count:1024) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        CGImageDestinationAddImage(destination,image,nil);XCTAssertTrue(CGImageDestinationFinalize(destination));let jpeg=data as Data
        return cameras().enumerated().map { i,c in .init(id:UUID(),timestamp:Double(i),capturedAt:Date(timeIntervalSince1970:Double(i)),cameraTransform:c.transform,intrinsics:[8,0,0,0,8,0,8,8,1],width:16,height:16,nativeWidth:16,nativeHeight:16,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)) }
    }
    private struct FakeEngine:NativeRoomEngine {
        let output:URL,cameras:[NativeCameraAlignment.Camera]
        var wait=false
        func reconstruct(input:URL,workspace:URL,progress:@escaping @Sendable (Double)->Void)async throws->NativeRoomProduct {
            if wait { try await Task.sleep(nanoseconds:30_000_000_000) }
            progress(1);return .init(model:output,cameras:cameras,skipped:0,invalid:0)
        }
    }
    private func source(_ root:URL)throws->NativeRoomSource {
        let e=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:nil,directory:root.appendingPathComponent("original"))
        return .init(model:e.modelURL,scan:e.scanURL,expectedModelDigest:try SceneAssetDigests.hash(e.modelURL),expectedScanDigest:try SceneAssetDigests.hash(e.scanURL),frames:try frames())
    }
    func testDraftPreservesEverySourcePayloadAndPortableInputAndFlattensRebuild()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try source(root),engine=FakeEngine(output:source.model,cameras:cameras())
        let result=try await NativeRoomReconstruction.generate(source:source,directory:root.appendingPathComponent("draft"),engine:engine)
        let entity=try Entity.load(contentsOf:result.export.modelURL);XCTAssertFalse(entity.children.isEmpty)
        let dir=root.appendingPathComponent("extracted"),entries=try NativeRoomArchive.extract(result.export.modelURL,to:dir)
        for entry in result.record.originalEntries { XCTAssertEqual(try SceneAssetDigests.hash(dir.appendingPathComponent("Source/"+entry.name)),entry.digest) }
        XCTAssertEqual(result.record.portableFrames?.map(\.fingerprint),source.frames.map(\.fingerprint))
        XCTAssertEqual(try SceneAssetDigests.hash(source.model),source.expectedModelDigest)
        let next=NativeRoomSource(model:result.export.modelURL,scan:result.export.scanURL,expectedModelDigest:try SceneAssetDigests.hash(result.export.modelURL),expectedScanDigest:try SceneAssetDigests.hash(result.export.scanURL),frames:[])
        let repeated=try await NativeRoomReconstruction.generate(source:next,directory:root.appendingPathComponent("second"),engine:engine)
        let repeatedEntries=try NativeRoomArchive.extract(repeated.export.modelURL,to:root.appendingPathComponent("again"))
        XCTAssertEqual(repeatedEntries.count,entries.count);XCTAssertFalse(repeatedEntries.contains { $0.name.contains("Source/Source/") })
        XCTAssertEqual(repeated.record.originalEntries.map(\.digest),result.record.originalEntries.map(\.digest))
    }
    func testFullRecoveryPayloadSurvivesNativeRebuild()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let high=try frames().map { f in ScanReferenceFrame(id:f.id,timestamp:f.timestamp,capturedAt:f.capturedAt,cameraTransform:f.cameraTransform,intrinsics:f.intrinsics,width:f.width,height:f.height,nativeWidth:f.nativeWidth,nativeHeight:f.nativeHeight,displayRotation:f.displayRotation,ambientColorTemperature:nil,jpeg:f.jpeg,digest:f.digest,depth:.init(width:16,height:16,millimeters:Data((0..<256).flatMap { _ in [UInt8(0xd0),UInt8(0x07)] })),textureKeyframe:true) }
        let recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:mesh(),references:[],textures:high))
        let original=root.appendingPathComponent("original.usdz");try recovery.snapshot.exportUSDZ(to:original,recovery:recovery)
        let sidecar=original.appendingPathExtension("json");try JSONEncoder().encode(SolidScanSidecar(statistics:recovery.snapshot.statistics)).write(to:sidecar)
        let source=NativeRoomSource(model:original,scan:sidecar,expectedModelDigest:try SceneAssetDigests.hash(original),expectedScanDigest:try SceneAssetDigests.hash(sidecar),frames:[])
        let result=try await NativeRoomReconstruction.generate(source:source,directory:root.appendingPathComponent("draft"),engine:FakeEngine(output:original,cameras:cameras()))
        XCTAssertNil(result.record.portableFrames)
        let recovered=try XCTUnwrap(SolidScanRecovery.read(modelURL:result.export.modelURL))
        XCTAssertEqual(recovered.layer,recovery.layer);XCTAssertEqual(recovered.textures.map(\.fingerprint),high.map(\.fingerprint))
    }
    func testCancellationAndChangedSourceDoNotPublish()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try source(root),draft=root.appendingPathComponent("draft")
        let task=Task { try await NativeRoomReconstruction.generate(source:source,directory:draft,engine:FakeEngine(output:source.model,cameras:cameras(),wait:true)) }
        try await Task.sleep(nanoseconds:100_000_000);task.cancel()
        do { _=try await task.value;XCTFail("cancel must fail") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:draft.path)) ?? [],[])
        try Data("changed".utf8).write(to:source.scan)
        do { _=try await NativeRoomReconstruction.generate(source:source,directory:draft,engine:FakeEngine(output:source.model,cameras:cameras()));XCTFail("changed input must fail") } catch {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:draft.path)) ?? [],[])
    }
    func testMisalignedResultAndCorruptOrUnsafeArchiveDoNotPublish()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try source(root),draft=root.appendingPathComponent("draft")
        do { _=try await NativeRoomReconstruction.generate(source:source,directory:draft,engine:FakeEngine(output:source.model,cameras:Array(cameras().prefix(4))));XCTFail("unaligned must fail") } catch {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath:draft.path)) ?? [],[])
        let unsafe=root.appendingPathComponent("bad.usdz")
        XCTAssertThrowsError(try SolidScanStoredArchive.write([(name:"../outside.usda",url:source.scan)],to:unsafe))
        // Corrupt both matching names after writing: the hardened writer no
        // longer creates unsafe paths even for a reader rejection fixture.
        try SolidScanStoredArchive.write([(name:"xx/outside.usda",url:source.scan)],to:unsafe)
        var unsafeBytes=try Data(contentsOf:unsafe)
        while let range=unsafeBytes.range(of:Data("xx/outside.usda".utf8)) { unsafeBytes.replaceSubrange(range,with:Data("../outside.usda".utf8)) }
        try unsafeBytes.write(to:unsafe)
        XCTAssertThrowsError(try NativeRoomArchive.extract(unsafe,to:root.appendingPathComponent("bad")))
        var bytes=try Data(contentsOf:source.model);bytes[100] ^= 1;try bytes.write(to:unsafe)
        XCTAssertThrowsError(try NativeRoomArchive.extract(unsafe,to:root.appendingPathComponent("corrupt")))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("bad").path))
    }
    @MainActor func testApplyAndSinglePackageRoundTripKeepRoomAndBindingIdentity()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try source(root),current=SceneStore(directory:source.model.deletingLastPathComponent())
        try current.installScan(modelFile:source.model.lastPathComponent,captureRepresentation:.solidMesh)
        current.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0)
        let id=current.document.id,points=current.document.points,revision=try XCTUnwrap(current.rescanRevision)
        let result=try await NativeRoomReconstruction.generate(source:source,directory:root.appendingPathComponent("draft"),engine:FakeEngine(output:source.model,cameras:cameras()))
        let draft=SceneStore(directory:result.export.directory);try draft.installScan(modelFile:result.export.modelFile,captureRepresentation:.solidMesh)
        try current.replaceWithRescan(draft,expectedRevision:revision)
        XCTAssertEqual(current.document.id,id);XCTAssertEqual(current.document.points.map(\.id),points.map(\.id));XCTAssertTrue(current.document.points[0].positionNeedsReview==true)
        XCTAssertTrue(current.hasPreviousScene)
        let package=root.appendingPathComponent("native.homescene");try ScenePackage.create(document:current.document,directory:current.directory,output:package)
        let target=SceneStore(directory:root.appendingPathComponent("target"));await target.prepareSceneInput([package])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(target.modelURL)),try SceneAssetDigests.hash(try XCTUnwrap(current.modelURL)))
        let project=WholeHomeStore(directory:root.appendingPathComponent("whole"));XCTAssertTrue(project.collect(target,name:"实景"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("whole-target"));await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(room.modelURL)),try SceneAssetDigests.hash(try XCTUnwrap(current.modelURL)))

    }
}

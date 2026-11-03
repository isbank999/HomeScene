import XCTest
import simd

final class NativeAreaSensorArchiveTests:XCTestCase {
    private let session=UUID(uuidString:"58E98359-D2D7-4E3D-BF90-6C9F2076B384")!
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("AreaFiles-"+UUID().uuidString) }
    private struct Inspector:NativeAreaSampleInspecting {
        let session:UUID
        func inspect(_ url:URL)throws->NativeAreaSampleInfo {
            let i=Double(Int(url.deletingPathExtension().lastPathComponent) ?? 0)
            var m=matrix_identity_double4x4;m[3] = .init(i*0.12,sin(i)*0.2,cos(i)*0.2,1)
            return .init(camera:(0..<4).flatMap { c in (0..<4).map { m[c][$0] } },intrinsics:[100,0,0,0,100,0,50,50,1],gravity:[0,-1,0],hasDepth:true,sessionID:session)
        }
    }
    private func images(_ root:URL,count:Int=12,size:Int=32)throws->URL {
        let folder=root.appendingPathComponent("images");try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for i in 0..<count { try Data(repeating:UInt8(i%255),count:size).write(to:folder.appendingPathComponent(String(format:"%03d.heic",i))) };return folder
    }
    private func archive(_ value:NativeAreaSensorArchive,root:URL)throws->URL {
        let layer=root.appendingPathComponent("root.usda")
        try Data(("#usda 1.0\n( customLayerData = { string \(NativeAreaSensorArchive.key) = \"\(value.digest)\" })\ndef Xform \"Area\" {}\n").utf8).write(to:layer)
        let file=root.appendingPathComponent("area.usdz")
        try SolidScanStoredArchive.write([(name:"SolidScan.usda",url:layer)]+value.archiveFiles(manifestAt:root.appendingPathComponent(NativeAreaSensorArchive.entry)),to:file)
        return file
    }
    func testZIPCRC32MatchesStandardAndIncrementalBlocks() {
        let a=Data("1234".utf8),b=Data("56789".utf8)
        XCTAssertEqual(ScanArchiveCRC32.update(0,data:a+b),0xcbf43926)
        XCTAssertEqual(ScanArchiveCRC32.update(ScanArchiveCRC32.update(0,data:a),data:b),0xcbf43926)
        XCTAssertEqual(ScanArchiveCRC32.update(0xcbf43926,data:Data()),0xcbf43926)
    }
    func test128SensorFilesStreamThroughArchiveAndRestoreWithoutBase64Images()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root,count:128),payload=try NativeAreaSensorArchive.prepare(images:input,inspector:Inspector(session:session))
        XCTAssertEqual(payload.record.images.count,128);XCTAssertLessThan(payload.layer.count,100000)
        let file=try archive(payload,root:root),extracted=root.appendingPathComponent("extracted")
        let entries=try NativeRoomArchive.extract(file,to:extracted);XCTAssertEqual(entries.count,130)
        let read=try XCTUnwrap(NativeAreaSensorArchive.read(extracted:extracted,root:SolidScanStoredArchive.rootLayerPrefix(file,maximumBytes:256000)))
        let restored=try read.restore(to:root.appendingPathComponent("restored"))
        XCTAssertEqual(restored.layer,payload.layer);XCTAssertEqual(restored.cameras.count,128)
        for f in read.record.images { XCTAssertEqual(try SceneAssetDigests.hash(restored.imagesDirectory.appendingPathComponent(f.name)),f.digest) }
        let fit=try NativeCameraAlignment.solve(original:read.cameras,reconstructed:read.cameras)
        XCTAssertEqual(fit.inlierViews,128)
    }
    func testMoreThanOld60MBPreservesEveryRawByteWithSmallManifest()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root,count:16,size:4_000_000),payload=try NativeAreaSensorArchive.prepare(images:input,inspector:Inspector(session:session))
        XCTAssertEqual(payload.record.images.reduce(0) { $0+$1.size },64_000_000)
        XCTAssertLessThan(payload.layer.count,20_000)
        let restored=try payload.restore(to:root.appendingPathComponent("copy"));try restored.verifyFiles()
        XCTAssertEqual(restored.record.images.map(\.digest),payload.record.images.map(\.digest))
    }
    func testChangedMissingExtraAndSymlinkedImagesCannotBeRestored()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),payload=try NativeAreaSensorArchive.prepare(images:input,inspector:Inspector(session:session))
        try Data("changed".utf8).write(to:input.appendingPathComponent("000.heic"))
        XCTAssertThrowsError(try payload.restore(to:root.appendingPathComponent("bad")))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("bad").path))
        _=try images(root)
        try FileManager.default.removeItem(at:input.appendingPathComponent("000.heic"))
        XCTAssertThrowsError(try payload.verifyFiles())
        try FileManager.default.createSymbolicLink(at:input.appendingPathComponent("000.heic"),withDestinationURL:input.appendingPathComponent("001.heic"))
        XCTAssertThrowsError(try NativeAreaSensorArchive.prepare(images:input,inspector:Inspector(session:session)))
        try FileManager.default.removeItem(at:input.appendingPathComponent("000.heic"));_=try images(root)
        try Data([1]).write(to:input.appendingPathComponent("extra.heic"));XCTAssertThrowsError(try payload.verifyFiles())
    }
    func testOversizedPhotoAndExcessCountAreRejectedBeforeSensorDecode()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let input=try images(root),writer=try FileHandle(forWritingTo:input.appendingPathComponent("000.heic"))
        try writer.truncate(atOffset:UInt64(NativeAreaSensorArchive.maximumImageBytes+1));try writer.close()
        struct Never:NativeAreaSampleInspecting { func inspect(_ url:URL)throws->NativeAreaSampleInfo { XCTFail("must reject size before decode");throw NativeRoomFailure.failed } }
        XCTAssertThrowsError(try NativeAreaSensorArchive.prepare(images:input,inspector:Never()))
        _=try images(root,count:129);XCTAssertThrowsError(try NativeAreaSensorArchive.prepare(images:input,inspector:Never()))
    }
    func testManifestDigestAndFileDigestsAreBothRequired()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let payload=try NativeAreaSensorArchive.prepare(images:images(root),inspector:Inspector(session:session)),file=try archive(payload,root:root)
        let extracted=root.appendingPathComponent("unpacked");_=try NativeRoomArchive.extract(file,to:extracted)
        let prefix=try SolidScanStoredArchive.rootLayerPrefix(file,maximumBytes:256000),manifest=extracted.appendingPathComponent(NativeAreaSensorArchive.entry)
        try Data("bad".utf8).write(to:manifest);XCTAssertThrowsError(try NativeAreaSensorArchive.read(extracted:extracted,root:prefix))
        try payload.layer.write(to:manifest)
        try Data(repeating:0,count:32).write(to:extracted.appendingPathComponent(NativeAreaSensorArchive.imagePrefix+"001.heic"))
        XCTAssertThrowsError(try NativeAreaSensorArchive.read(extracted:extracted,root:prefix))
    }
    func testRawAllowanceCannotBeUsedByRenderedFilesOrMixedRecoveryFormats()throws {
        let good=[(name:NativeAreaSensorArchive.entry,size:1000)]+(0..<30).map { (name:NativeAreaSensorArchive.imagePrefix+"\($0).heic",size:10_000_000) }
        XCTAssertEqual(try SolidScanArchiveLimits.recoveryBytes(good),300001000)
        XCTAssertThrowsError(try SolidScanArchiveLimits.recoveryBytes(good+[(NativeAreaSensorArchive.imagePrefix+"31.heic",1)]))
        XCTAssertThrowsError(try SolidScanArchiveLimits.recoveryBytes(good+[(NativeAreaCapturePayload.entry,10)]))
        XCTAssertThrowsError(try SolidScanArchiveLimits.recoveryBytes([(NativeAreaSensorArchive.imagePrefix+"../bad.heic",10)]))
        XCTAssertEqual(try SolidScanArchiveLimits.recoveryBytes([(name:"Render/large.png",size:200_000_000)]),0)
    }
    func testResourceStopIsNotRoomCompletionAndOldJobCanStillDecode()throws {
        XCTAssertFalse(NativeAreaCaptureBudget.mustStop(shots:16,sdkMaximum:250,rawBytes:53_366_126))
        XCTAssertFalse(NativeAreaCaptureBudget.mustStop(shots:75,sdkMaximum:250,rawBytes:269_999_999))
        XCTAssertTrue(NativeAreaCaptureBudget.mustStop(shots:76,sdkMaximum:250,rawBytes:270_000_000))
        XCTAssertTrue(NativeAreaCaptureBudget.mustStop(shots:127,sdkMaximum:250,rawBytes:1))
        XCTAssertTrue(NativeAreaCaptureBudget.mustStop(shots:39,sdkMaximum:40,rawBytes:1))
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        var job=try NativeAreaCaptureJob.create(in:root,sceneID:UUID(),revision:nil,replacing:true)
        XCTAssertNil(try JSONDecoder().decode(NativeAreaCaptureJob.self,from:JSONEncoder().encode(job)).stopReason)
        job.stopReason = .resourceLimit;job.imageCount=80;job.phase = .ready;try job.save(in:root)
        XCTAssertEqual(NativeAreaCaptureJob.latest(in:root,sceneID:job.sceneID,replacing:true)?.stopReason,.resourceLimit)
    }
}

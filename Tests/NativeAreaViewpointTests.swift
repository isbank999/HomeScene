import XCTest

private func viewpointSample(_ degrees:Double,session:UUID)->NativeAreaSampleInfo {
    let a=degrees*Double.pi/180
    return .init(camera:[1,0,0,0,0,cos(a),-sin(a),0,0,sin(a),cos(a),0,0,0,0,1],
                 intrinsics:[50,0,0,0,50,0,50,50,1],gravity:[0,-1,0],hasDepth:true,sessionID:session)
}

final class NativeAreaViewpointTests:XCTestCase {
    private let session=UUID()
    private struct Inspector:NativeAreaSampleInspecting {
        let session:UUID
        func inspect(_ url:URL)throws->NativeAreaSampleInfo {
            let bytes=try Data(contentsOf:url)
            guard let angle=bytes.first,angle != 0 else { throw NativeRoomFailure.insufficient }
            return viewpointSample(Double(angle),session:session)
        }
    }
    private func root()throws->URL {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("Viewpoints-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);return dir
    }
    func testOverheadOnlyCaptureRequestsSideViewsWithoutCallingItComplete()throws {
        let report=try XCTUnwrap(NativeAreaViewpointSummary.make((0..<16).map { _ in viewpointSample(45,session:session) }))
        XCTAssertEqual(report.views,16);XCTAssertEqual(report.downwardViews,16);XCTAssertEqual(report.sideViews,0)
        XCTAssertTrue(report.needsSideViews)
    }
    func testSeveralSideViewsRemovePitchHintButDoNotAssertCoverage()throws {
        let samples=(0..<12).map { _ in viewpointSample(45,session:session) }+(0..<3).map { _ in viewpointSample(10,session:session) }
        let report=try XCTUnwrap(NativeAreaViewpointSummary.make(samples))
        XCTAssertEqual(report.sideViews,3);XCTAssertFalse(report.needsSideViews)
        XCTAssertEqual(try JSONDecoder().decode(NativeAreaViewpointSummary.self,from:JSONEncoder().encode(report)),report)
    }
    func testUpwardViewsAreNotTreatedAsLookingUnderFurniture()throws {
        let samples=(0..<12).map { _ in viewpointSample(50,session:session) }+(0..<3).map { _ in viewpointSample(-60,session:session) }
        let report=try XCTUnwrap(NativeAreaViewpointSummary.make(samples))
        XCTAssertEqual(report.sideViews,0);XCTAssertTrue(report.needsSideViews)
    }
    func testMixedSessionsMissingMetadataAndSmallSamplesCannotRaiseFalseHint()throws {
        XCTAssertFalse(NativeAreaViewpointSummary(views:Int.max,downwardViews:Int.max,sideViews:0).needsSideViews)
        XCTAssertFalse(NativeAreaViewpointSummary(views:12,downwardViews:-1,sideViews:0).needsSideViews)
        let images=(0..<12).map { _ in viewpointSample(50,session:session) }
        XCTAssertNil(NativeAreaViewpointSummary.make(images+[viewpointSample(45,session:UUID())]))
        let missing=NativeAreaSampleInfo(camera:nil,intrinsics:nil,gravity:nil,hasDepth:false,sessionID:nil)
        XCTAssertNil(NativeAreaViewpointSummary.make([missing]))
        XCTAssertFalse(try XCTUnwrap(NativeAreaViewpointSummary.make(Array(images.prefix(6)))).needsSideViews)
        var invalid=images[0].camera!;invalid[9] = .nan
        let bad=NativeAreaSampleInfo(camera:invalid,intrinsics:images[0].intrinsics,gravity:images[0].gravity,hasDepth:true,sessionID:session)
        XCTAssertNil(NativeAreaViewpointSummary.make([NativeAreaSampleInfo](repeating:bad,count:12)))
    }
    func testIncrementalReadDeduplicatesAndRetriesUnfinishedPhotosWithoutWriting()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        for i in 0..<12 { try Data([i==0 ? 0:45]).write(to:dir.appendingPathComponent("\(i).HEIC")) }
        let inspector=Inspector(session:session),first=try NativeAreaViewpoints.read(images:dir,maximumNewSamples:3,inspector:inspector)
        XCTAssertEqual(first.samples.count,2)
        let partial=dir.appendingPathComponent("0.HEIC");try Data([45]).write(to:partial)
        let second=try NativeAreaViewpoints.read(images:dir,previous:first,inspector:inspector)
        let third=try NativeAreaViewpoints.read(images:dir,previous:second,inspector:inspector)
        XCTAssertEqual(second.samples.count,12);XCTAssertEqual(third.samples.count,12);XCTAssertTrue(second.summary?.needsSideViews==true)
        XCTAssertEqual(try Data(contentsOf:partial),Data([45]));XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:dir.path).count,12)
    }
    func testSymlinksAreIgnoredAndMetadataDoesNotLeakAcrossDirectories()throws {
        let a=try root(),b=try root();defer { try? FileManager.default.removeItem(at:a);try? FileManager.default.removeItem(at:b) }
        for i in 0..<12 { try Data([45]).write(to:a.appendingPathComponent("\(i).HEIC")) }
        let outside=b.appendingPathComponent("external.HEIC");try Data([45]).write(to:outside)
        try FileManager.default.createSymbolicLink(at:a.appendingPathComponent("link.HEIC"),withDestinationURL:outside)
        let value=try NativeAreaViewpoints.read(images:a,inspector:Inspector(session:session))
        XCTAssertEqual(value.samples.count,12)
        let other=try NativeAreaViewpoints.read(images:b,previous:value,inspector:Inspector(session:UUID()))
        XCTAssertEqual(other.samples.count,1);XCTAssertNil(other.summary)
    }
    func testInputLimitDoesNotChangeFiles()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        XCTAssertThrowsError(try NativeAreaViewpoints.read(images:dir,maximumNewSamples:0))
        for i in 0..<129 { try Data([45]).write(to:dir.appendingPathComponent("\(i).HEIC")) }
        XCTAssertThrowsError(try NativeAreaViewpoints.read(images:dir,inspector:Inspector(session:session)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:dir.path).count,129)
    }
    func testCancellationStopsBeforeInspection()async throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        try Data([45]).write(to:dir.appendingPathComponent("a.HEIC"))
        let inspector=Inspector(session:session)
        let task=Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try NativeAreaViewpoints.read(images:dir,inspector:inspector)
        }
        task.cancel()
        do { _=try await task.value;XCTFail("cancellation ignored") } catch is CancellationError {} catch { XCTFail("wrong error: \(error)") }
    }
}

import XCTest

final class NativeAreaStartupTests:XCTestCase {
    func testReadyEventAloneNeverStartsCapture() {
        var gate=NativeAreaStartupGate()
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:false,trackingNormal:false,foreground:true,now:0))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:false,trackingNormal:false,foreground:true,now:30))
        XCTAssertFalse(gate.issued)
    }
    func testAttachedPreviewAndFirstNormalFramesMustSettleTogether() {
        var gate=NativeAreaStartupGate()
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:false,foreground:true,now:0))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:1))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:1.3))
        XCTAssertTrue(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:1.5))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:2))
    }
    func testAllStartupEventOrdersRequireTheCompleteCurrentState() {
        func permutations(_ values:[Int])->[[Int]] { values.isEmpty ? [[]]:values.flatMap { i in permutations(values.filter { $0 != i }).map { [i]+$0 } } }
        for order in permutations([0,1,2,3]) {
            var gate=NativeAreaStartupGate(),ready=false,attached=false,tracking=false,foreground=false
            for (step,event) in order.enumerated() {
                switch event { case 0:ready=true;case 1:attached=true;case 2:tracking=true;default:foreground=true }
                XCTAssertFalse(gate.sample(state:ready ? .ready:.initializing,previewAttached:attached,trackingNormal:tracking,foreground:foreground,now:Double(step)))
            }
            XCTAssertTrue(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:4))
            for t in 5..<20 { XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:Double(t))) }
        }
    }
    func testTrackingLossViewRemovalAndBackgroundResetTheStableWindow() {
        for invalid in 0..<3 {
            var gate=NativeAreaStartupGate()
            XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:0))
            XCTAssertFalse(gate.sample(state:.ready,previewAttached:invalid != 0,trackingNormal:invalid != 1,foreground:invalid != 2,now:0.2))
            XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:10))
            XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:10.2))
            XCTAssertTrue(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:10.5))
        }
    }
    func testStaleReadyCannotStartAnAlreadyCapturingOrTerminatedSession() {
        for state in [NativeAreaStartupGate.State.capturing,.terminal] {
            var gate=NativeAreaStartupGate()
            XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:0))
            XCTAssertFalse(gate.sample(state:state,previewAttached:true,trackingNormal:true,foreground:true,now:5))
            XCTAssertFalse(gate.issued)
        }
    }
    func testCancellationAndInvalidClockNeverIssueAStart() {
        var gate=NativeAreaStartupGate()
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:.nan))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:4))
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:3))
        gate.cancel()
        XCTAssertFalse(gate.sample(state:.ready,previewAttached:true,trackingNormal:true,foreground:true,now:100))
        XCTAssertTrue(gate.cancelled);XCTAssertFalse(gate.issued)
    }
    func testEmptyStartupJobDoesNotBlockRetryAndRawImagesRemainRecoverable()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("AreaStartup-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id=UUID(),job=try NativeAreaCaptureJob.create(in:root,sceneID:id,revision:String(repeating:"a",count:64),replacing:true)
        let manifest=job.directory(in:root).appendingPathComponent("job.json"),original=try Data(contentsOf:manifest)
        XCTAssertNil(NativeAreaCaptureJob.latest(in:root,sceneID:id,replacing:true))
        XCTAssertEqual(try Data(contentsOf:manifest),original)
        let image=job.directory(in:root).appendingPathComponent("images/000.heic")
        try Data("retained sensor image".utf8).write(to:image)
        XCTAssertEqual(NativeAreaCaptureJob.latest(in:root,sceneID:id,replacing:true)?.id,job.id)
        XCTAssertEqual(try Data(contentsOf:image),Data("retained sensor image".utf8))
    }
}

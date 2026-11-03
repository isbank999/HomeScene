import XCTest

final class ScanLifecycleTests: XCTestCase {
    func testUnsupportedHardwareNeverEntersCameraState() {
        var state = ScanLifecycle()
        XCTAssertNil(state.begin(supported: false))
        XCTAssertEqual(state.phase, .failed)
        XCTAssertFalse(state.isBusy)
        XCTAssertTrue(state.canStart)
        XCTAssertNil(state.attempt)
    }
    func testDeniedCameraCanRetryWithFreshAttempt() throws {
        var state = ScanLifecycle()
        let first = try XCTUnwrap(state.begin(supported: true))
        XCTAssertFalse(state.permit(first, allowed: false))
        XCTAssertTrue(state.needsSettings)
        XCTAssertTrue(state.canStart)
        let retry = try XCTUnwrap(state.begin(supported: true))
        XCTAssertNotEqual(first, retry)
        XCTAssertFalse(state.needsSettings)
        XCTAssertFalse(state.permit(first, allowed: true))
        XCTAssertTrue(state.permit(retry, allowed: true))
        XCTAssertEqual(state.phase, .scanning)
    }
    func testSuccessfulScanRequiresStopProcessingExportAndCommit() throws {
        var state = ScanLifecycle()
        let attempt = try XCTUnwrap(state.begin(supported: true))
        XCTAssertNil(state.begin(supported: true))
        XCTAssertFalse(state.saved(attempt))
        XCTAssertTrue(state.permit(attempt, allowed: true))
        XCTAssertFalse(state.beginExport(attempt))
        XCTAssertEqual(state.stop(), attempt)
        XCTAssertNil(state.stop())
        XCTAssertTrue(state.isBusy)
        XCTAssertTrue(state.beginExport(attempt))
        XCTAssertFalse(state.beginExport(attempt))
        XCTAssertTrue(state.saved(attempt))
        XCTAssertFalse(state.isBusy)
        XCTAssertFalse(state.canStart)
        XCTAssertNil(state.attempt)
    }
    func testBackgroundInterruptionInvalidatesEveryBusyPhase() throws {
        for step in 0...3 {
            var state = ScanLifecycle()
            let attempt = try XCTUnwrap(state.begin(supported: true))
            if step >= 1 { XCTAssertTrue(state.permit(attempt, allowed: true)) }
            if step >= 2 { XCTAssertEqual(state.stop(), attempt) }
            if step >= 3 { XCTAssertTrue(state.beginExport(attempt)) }
            XCTAssertTrue(state.interrupt())
            XCTAssertEqual(state.phase, .failed)
            XCTAssertTrue(state.canStart)
            XCTAssertFalse(state.isBusy)
            XCTAssertFalse(state.saved(attempt))
            XCTAssertTrue(state.status.contains("原场景已保留"))
        }
    }
    func testRetiredCallbacksCannotFailOrSaveNewAttempt() throws {
        var state = ScanLifecycle()
        let old = try XCTUnwrap(state.begin(supported: true))
        XCTAssertTrue(state.permit(old, allowed: true))
        XCTAssertTrue(state.interrupt())
        let current = try XCTUnwrap(state.begin(supported: true))
        XCTAssertTrue(state.permit(current, allowed: true))
        XCTAssertFalse(state.fail(old, message: "late error"))
        XCTAssertFalse(state.beginExport(old))
        XCTAssertFalse(state.saved(old))
        XCTAssertEqual(state.attempt, current)
        XCTAssertEqual(state.phase, .scanning)
    }
    func testProcessingTimeoutUnlocksRetryAndRejectsLateResult() throws {
        var state = ScanLifecycle()
        let old = try XCTUnwrap(state.begin(supported: true))
        XCTAssertTrue(state.permit(old, allowed: true))
        XCTAssertEqual(state.stop(), old)
        XCTAssertTrue(state.fail(old, message: "处理超时"))
        XCTAssertFalse(state.beginExport(old))
        XCTAssertTrue(state.canStart)
        XCTAssertNotNil(state.begin(supported: true))
    }
    func testExportFailureDoesNotMarkSavedAndAllowsRetry() throws {
        var state = ScanLifecycle()
        let id = try XCTUnwrap(state.begin(supported: true))
        XCTAssertTrue(state.permit(id, allowed: true))
        _ = state.stop()
        XCTAssertTrue(state.beginExport(id))
        XCTAssertTrue(state.fail(id, message: "磁盘写入失败"))
        XCTAssertEqual(state.phase, .failed)
        XCTAssertFalse(state.saved(id))
        XCTAssertTrue(state.canStart)
    }
}

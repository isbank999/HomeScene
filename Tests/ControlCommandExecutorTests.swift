import XCTest

final class ControlCommandExecutorTests: XCTestCase {
    private func id() -> ControlID { ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()) }
    @MainActor func testToggleUsesFreshReadAndKeepsBusyUntilReadback() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "confirmed")
        var reads = 0, writes: [NSNumber] = [], phases: [ControlCommandPhase] = []
        XCTAssertTrue(executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: {
            XCTAssertTrue(executor.busy.contains(key))
            reads += 1
            return NSNumber(value: reads != 1)
        }, write: { writes.append($0) }, onPhase: { phases.append($0) }, completion: { result in
            XCTAssertFalse(executor.busy.contains(key))
            if case .success(let value) = result { XCTAssertEqual(value?.boolValue, true) } else { XCTFail() }
            done.fulfill()
        }))
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(reads, 2); XCTAssertEqual(writes.count, 1); XCTAssertEqual(writes.first?.boolValue, true)
        XCTAssertEqual(phases, [.reading, .writing, .confirming])
    }
    @MainActor func testRapidDuplicateDoesNotWriteTwiceAndActiveUsesInteger() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "confirmed")
        var writes = 0, reads = 0
        XCTAssertTrue(executor.submit(key, intent: .toggle(active: true), availability: { nil }, read: {
            reads += 1; return NSNumber(value: reads == 1 ? 0 : 1)
        }, write: { value in
            writes += 1
            XCTAssertEqual(value.intValue, 1)
            XCTAssertNotEqual(String(cString: value.objCType), "c")
        }, completion: { _ in done.fulfill() }))
        XCTAssertFalse(executor.submit(key, intent: .toggle(active: true), availability: { nil }, read: { nil }, write: { _ in XCTFail() }, completion: { _ in XCTFail() }))
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(writes, 1)
    }
    @MainActor func testReadFailureNeverWrites() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "read failed")
        executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: { throw NSError(domain: "read", code: 1) }, write: { _ in XCTFail() }, completion: { result in
            if case .failure(let error) = result { XCTAssertEqual((error as? ControlCommandFailure)?.phase, .reading) } else { XCTFail() }
            done.fulfill()
        })
        await fulfillment(of: [done], timeout: 2)
        XCTAssertTrue(executor.busy.isEmpty)
    }
    @MainActor func testWriteFailureDoesNotReportSuccessOrReadback() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "write failed")
        var reads = 0
        executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: { reads += 1; return false }, write: { _ in throw NSError(domain: "write", code: 1) }, completion: { result in
            if case .failure(let error) = result { XCTAssertEqual((error as? ControlCommandFailure)?.phase, .writing) } else { XCTFail() }
            done.fulfill()
        })
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(reads, 1)
    }
    @MainActor func testReadbackFailureReportsUnconfirmedOutcome() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "readback failed")
        var reads = 0, writes = 0
        executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: {
            reads += 1
            if reads == 2 { throw NSError(domain: "confirm", code: 1) }
            return false
        }, write: { _ in writes += 1 }, completion: { result in
            if case .failure(let error) = result { XCTAssertEqual((error as? ControlCommandFailure)?.phase, .confirming) } else { XCTFail() }
            done.fulfill()
        })
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(writes, 1)
    }
    @MainActor func testPermissionRevokedDuringReadPreventsWrite() async {
        let executor = ControlCommandExecutor(), key = id()
        let entered = expectation(description: "read entered"), done = expectation(description: "permission denied")
        var continuation: CheckedContinuation<NSNumber?, Error>?
        var allowed = true
        executor.submit(key, intent: .toggle(active: false), availability: { allowed ? nil : .permissionDenied }, read: {
            try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
        }, write: { _ in XCTFail() }, completion: { result in
            if case .failure(let error) = result { XCTAssertTrue(error.localizedDescription.contains("家庭权限")) } else { XCTFail() }
            done.fulfill()
        })
        await fulfillment(of: [entered], timeout: 2)
        allowed = false
        continuation?.resume(returning: false)
        await fulfillment(of: [done], timeout: 2)
    }
    @MainActor func testStaleRequestCannotFinishOrUnlockNewRequest() async {
        let executor = ControlCommandExecutor(), key = id()
        let oldEntered = expectation(description: "old read"), oldReturned = expectation(description: "old returned")
        let newEntered = expectation(description: "new read"), done = expectation(description: "new done")
        var old: CheckedContinuation<NSNumber?, Error>?, current: CheckedContinuation<NSNumber?, Error>?
        var oldCompleted = false, newReads = 0
        executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: {
            let result: NSNumber? = try await withCheckedThrowingContinuation { old = $0; oldEntered.fulfill() }
            oldReturned.fulfill(); return result
        }, write: { _ in XCTFail() }, completion: { _ in oldCompleted = true })
        await fulfillment(of: [oldEntered], timeout: 2)
        executor.cancelAll()
        executor.submit(key, intent: .toggle(active: false), availability: { nil }, read: {
            newReads += 1
            if newReads == 1 { return try await withCheckedThrowingContinuation { current = $0; newEntered.fulfill() } }
            return true
        }, write: { _ in }, completion: { _ in done.fulfill() })
        await fulfillment(of: [newEntered], timeout: 2)
        old?.resume(returning: false)
        await fulfillment(of: [oldReturned], timeout: 2)
        XCTAssertTrue(executor.busy.contains(key)); XCTAssertFalse(oldCompleted)
        current?.resume(returning: false)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertTrue(executor.busy.isEmpty)
    }
    @MainActor func testTimeoutReleasesBusyAndLateReadCannotWrite() async {
        let executor = ControlCommandExecutor(), key = id()
        let entered = expectation(description: "read entered"), expired = expectation(description: "timeout"), returned = expectation(description: "read returned")
        var continuation: CheckedContinuation<NSNumber?, Error>?
        executor.submit(key, intent: .toggle(active: false), timeoutSeconds: 0.05, availability: { nil }, read: {
            let result: NSNumber? = try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
            returned.fulfill(); return result
        }, write: { _ in XCTFail() }, completion: { result in
            if case .failure(let error) = result { XCTAssertTrue(error.localizedDescription.contains("超时")) } else { XCTFail() }
            expired.fulfill()
        })
        await fulfillment(of: [entered, expired], timeout: 2)
        XCTAssertTrue(executor.busy.isEmpty)
        continuation?.resume(returning: false)
        await fulfillment(of: [returned], timeout: 2)
    }
    @MainActor func testWriteOnlyNumberDoesNotPretendToConfirmState() async {
        let executor = ControlCommandExecutor(), key = id()
        let done = expectation(description: "sent")
        executor.submit(key, intent: .number(42), readable: false, availability: { nil }, read: { XCTFail(); return nil }, write: { XCTAssertEqual($0.doubleValue, 42) }, completion: { result in
            if case .success(let confirmed) = result { XCTAssertNil(confirmed) } else { XCTFail() }
            done.fulfill()
        })
        await fulfillment(of: [done], timeout: 2)
    }
    @MainActor func testOfflineAndInvalidSwitchStateNeverWrite() async {
        let executor = ControlCommandExecutor()
        let offline = expectation(description: "offline"), unknown = expectation(description: "invalid state")
        executor.submit(id(), intent: .toggle(active: false), availability: { .offline }, read: { XCTFail(); return nil }, write: { _ in XCTFail() }, completion: { result in
            if case .success = result { XCTFail() }; offline.fulfill()
        })
        executor.submit(id(), intent: .toggle(active: false), availability: { nil }, read: { NSNumber(value: 2) }, write: { _ in XCTFail() }, completion: { result in
            if case .success = result { XCTFail() }; unknown.fulfill()
        })
        await fulfillment(of: [offline, unknown], timeout: 2)
    }
}

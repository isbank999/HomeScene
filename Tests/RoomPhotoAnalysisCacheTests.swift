import XCTest

final class RoomPhotoAnalysisCacheTests: XCTestCase {
    private let identity: [Double] = [1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private enum Failure: Error { case expected }
    private final class Counter {
        private let lock = NSLock()
        private var storage = 0
        func increment() { lock.lock(); storage += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return storage }
    }

    private func frame(id: UUID = UUID(), timestamp: Double = 0, rotation: Int = 0,
                       camera: [Double]? = nil, jpeg: Data = Data([0xff,0xd8,0xff,0xd9]),
                       digest: String? = nil) -> ScanReferenceFrame {
        // Photo decoding is deliberately not part of cache tests; injected analysis lets us
        // vary real bytes and claimed digests independently, including corrupt input.
        ScanReferenceFrame(id: id, timestamp: timestamp, capturedAt: Date(timeIntervalSince1970: 123),
                           cameraTransform: camera ?? identity, intrinsics: [4,0,0,0,4,0,2,2,1],
                           width: 4, height: 4, nativeWidth: 4, nativeHeight: 4, displayRotation: rotation,
                           ambientColorTemperature: 5_000, jpeg: jpeg, digest: digest ?? ScanReferenceFrame.hash(jpeg))
    }

    private func source() -> SceneDocument {
        var scene = SceneDocument()
        scene.scanCapture = .init(sessionID: UUID(), roomSceneID: scene.id,
                                  scanDigest: String(repeating: "a", count: 64), frames: [frame()])
        return scene
    }

    private func result(_ scene: SceneDocument) -> RoomPhotoAnalysis {
        RoomPhotoAnalysis(colors: [.init(objectID: scene.id, hex: "#3F6789", confidence: 0.8,
                                        frameCount: 2, sampleCount: 40)], beds: [])
    }

    func testSameCompleteSourceHitsWithoutRetainingOrRecomputingPhotos() throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source()
        var computations = 0
        let compute: (SceneDocument) throws -> RoomPhotoAnalysis = { source in
            computations += 1; return self.result(source)
        }
        let first = try cache.estimate(scene: scene, compute: compute)
        let second = try cache.estimate(scene: scene, compute: compute)
        XCTAssertEqual(computations, 1); XCTAssertEqual(first.colors.first?.hex, second.colors.first?.hex)
        XCTAssertEqual(cache.statistics.hits, 1); XCTAssertEqual(cache.statistics.misses, 1)
        XCTAssertEqual(cache.statistics.entries, 1); XCTAssertGreaterThan(cache.statistics.retainedBytes, 0)
        XCTAssertLessThanOrEqual(cache.statistics.retainedBytes, 6 * 1_024 * 1_024)
    }

    func testCacheRetainsPartEvidenceAndMeasuredBoundaryTogetherWithColors() throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source()
        let frameID = try XCTUnwrap(scene.scanCapture?.frames.first?.id)
        let bed = BedPhotoEvidence(objectID: scene.id, sourceScanDigest: String(repeating: "a", count: 64),
                                  headboardHex: "#352C2A", beddingHex: "#A6AD79", frameHex: nil,
                                  topProfile: nil, frameIDs: [frameID], confidence: 0.8, headboardEnd: -1,
                                  headboardFrameIDs: [frameID], beddingFrameIDs: [frameID],
                                  headboardConfidence: 0.8, beddingConfidence: 0.8,
                                  visibleBoundary: [.init(normalizedX: 0, height: 0.4, frameIDs: [frameID])],
                                  samples: [.init(frameID: frameID, role: "headboard", localPoint: [0,0.3,-1],
                                                  uv: [0.4,0.5], hex: "#352C2A")])
        _ = try cache.estimate(scene: scene) { source in
            RoomPhotoAnalysis(colors: self.result(source).colors, beds: [bed])
        }
        let hit = try cache.estimate(scene: scene) { _ in XCTFail("Both analyses should have been retained."); throw Failure.expected }
        XCTAssertEqual(hit.colors.first?.hex, "#3F6789"); XCTAssertEqual(hit.beds.first?.beddingHex, "#A6AD79")
        XCTAssertEqual(hit.beds.first?.samples.first?.uv, [0.4,0.5])
        XCTAssertEqual(hit.beds.first?.visibleBoundary.first?.height, 0.4)
        XCTAssertEqual(cache.statistics.hits, 1)
    }

    func testDocumentMetadataCameraAndActualPhotoBytesEachInvalidate() throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source()
        var computations = 0
        let compute: (SceneDocument) throws -> RoomPhotoAnalysis = { source in
            computations += 1; return self.result(source)
        }
        _ = try cache.estimate(scene: scene, compute: compute)
        var changed = scene; changed.modelFile = "a-different-room.usdz"
        _ = try cache.estimate(scene: changed, compute: compute)
        changed = scene; changed.scanCapture?.coordinateSpace = "different-space"
        _ = try cache.estimate(scene: changed, compute: compute)
        let original = try XCTUnwrap(scene.scanCapture?.frames.first)
        changed = scene
        changed.scanCapture?.frames = [frame(id: original.id, rotation: 90, digest: original.digest)]
        _ = try cache.estimate(scene: changed, compute: compute)
        var camera = identity; camera[12] = 0.35
        changed = scene
        changed.scanCapture?.frames = [frame(id: original.id, camera: camera, digest: original.digest)]
        _ = try cache.estimate(scene: changed, compute: compute)
        changed = scene
        changed.scanCapture?.frames = [frame(id: original.id, jpeg: Data([0xff,0xd8,1,2,0xff,0xd9]),
                                             digest: original.digest)]
        _ = try cache.estimate(scene: changed, compute: compute)
        XCTAssertEqual(computations, 6, "An unchanged declared digest must not hide changed JPEG bytes.")
        XCTAssertEqual(cache.statistics.hits, 0); XCTAssertEqual(cache.statistics.entries, 3)
    }

    func testFailureAndNonEncodableEvidenceAreNotCached() throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source()
        var computations = 0
        XCTAssertThrowsError(try cache.estimate(scene: scene) { _ in computations += 1; throw Failure.expected })
        XCTAssertEqual(cache.statistics.entries, 0)
        _ = try cache.estimate(scene: scene) { source in computations += 1; return self.result(source) }
        XCTAssertEqual(computations, 2); XCTAssertEqual(cache.statistics.entries, 1)

        let invalid = RoomPhotoAnalysisCache.Storage()
        for _ in 0..<2 {
            _ = try invalid.estimate(scene: scene) { source in
                RoomPhotoAnalysis(colors: [.init(objectID: source.id, hex: "#123456", confidence: .nan,
                                                frameCount: 2, sampleCount: 20)], beds: [])
            }
        }
        XCTAssertEqual(invalid.statistics.entries, 0); XCTAssertEqual(invalid.statistics.misses, 2)
    }

    func testLeastRecentlyUsedAndResultBudgetEvict() throws {
        let cache = RoomPhotoAnalysisCache.Storage(maximumEntries: 2), a = source(), b = source(), c = source()
        var computations = 0
        let compute: (SceneDocument) throws -> RoomPhotoAnalysis = { source in
            computations += 1; return self.result(source)
        }
        _ = try cache.estimate(scene: a, compute: compute)
        _ = try cache.estimate(scene: b, compute: compute)
        _ = try cache.estimate(scene: a, compute: compute) // B is now oldest.
        _ = try cache.estimate(scene: c, compute: compute)
        _ = try cache.estimate(scene: b, compute: compute)
        XCTAssertEqual(computations, 4); XCTAssertEqual(cache.statistics.entries, 2)

        let probe = RoomPhotoAnalysisCache.Storage()
        _ = try probe.estimate(scene: a, compute: compute)
        let oneCost = probe.statistics.retainedBytes
        let budget = RoomPhotoAnalysisCache.Storage(maximumResultBytes: oneCost)
        _ = try budget.estimate(scene: a, compute: compute)
        _ = try budget.estimate(scene: b, compute: compute)
        XCTAssertEqual(budget.statistics.entries, 1); XCTAssertEqual(budget.statistics.retainedBytes, oneCost)
        _ = try budget.estimate(scene: a, compute: compute)
        XCTAssertEqual(budget.statistics.misses, 3)

        let tooSmall = RoomPhotoAnalysisCache.Storage(maximumResultBytes: oneCost - 1)
        _ = try tooSmall.estimate(scene: a, compute: compute)
        XCTAssertEqual(tooSmall.statistics.entries, 0); XCTAssertEqual(tooSmall.statistics.retainedBytes, 0)
        let clamped = RoomPhotoAnalysisCache.Storage(maximumEntries: 99, maximumResultBytes: Int.max)
        for scene in [a,b,c,source()] { _ = try clamped.estimate(scene: scene, compute: compute) }
        XCTAssertEqual(clamped.statistics.entries, 3)
        XCTAssertLessThanOrEqual(clamped.statistics.retainedBytes, 6 * 1_024 * 1_024)
    }

    func testCancelledComputationDoesNotEnterCacheEvenIfItReturnsEvidence() async throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source(), count = Counter()
        let started = expectation(description: "Computation started"), gate = DispatchSemaphore(value: 0)
        let pending = Task.detached { () throws -> RoomPhotoAnalysis in
            try cache.estimate(scene: scene) { source in
                count.increment(); started.fulfill(); gate.wait()
                return self.result(source) // A caller need not remember an extra cancellation check.
            }
        }
        await fulfillment(of: [started], timeout: 3)
        pending.cancel(); gate.signal()
        do { _ = try await pending.value; XCTFail("Cancelled analysis should throw.") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(cache.statistics.entries, 0)
        _ = try cache.estimate(scene: scene) { source in count.increment(); return self.result(source) }
        XCTAssertEqual(count.value, 2)
    }

    func testConcurrentRequestsHaveIndependentCancellationAndSuccessfulResultStillHits() async throws {
        let cache = RoomPhotoAnalysisCache.Storage(), scene = source(), count = Counter()
        let firstStarted = expectation(description: "First started"), secondStarted = expectation(description: "Second started")
        let firstGate = DispatchSemaphore(value: 0), secondGate = DispatchSemaphore(value: 0)
        let first = Task.detached { () throws -> RoomPhotoAnalysis in
            try cache.estimate(scene: scene) { source in
                count.increment(); firstStarted.fulfill(); firstGate.wait(); return self.result(source)
            }
        }
        let second = Task.detached { () throws -> RoomPhotoAnalysis in
            try cache.estimate(scene: scene) { source in
                count.increment(); secondStarted.fulfill(); secondGate.wait(); return self.result(source)
            }
        }
        await fulfillment(of: [firstStarted, secondStarted], timeout: 3)
        first.cancel(); secondGate.signal()
        _ = try await second.value
        firstGate.signal()
        do { _ = try await first.value; XCTFail("Only the first request was cancelled.") }
        catch { XCTAssertTrue(error is CancellationError) }
        _ = try cache.estimate(scene: scene) { source in count.increment(); return self.result(source) }
        XCTAssertEqual(count.value, 2); XCTAssertEqual(cache.statistics.entries, 1)
        XCTAssertEqual(cache.statistics.hits, 1)
    }
}

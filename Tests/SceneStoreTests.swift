import XCTest

final class SceneStoreTests: XCTestCase {
    @MainActor func testRoundTripAndRebind() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        let id = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        store.bind(id, x: 1, y: 2, z: 3)
        store.bind(id, x: 4, y: 5, z: 6)
        let reloaded = SceneStore(directory: directory)
        XCTAssertEqual(reloaded.document.points.count, 1)
        XCTAssertEqual(reloaded.document.points.first?.x, 4)
        reloaded.delete(try XCTUnwrap(reloaded.document.points.first))
        XCTAssertTrue(SceneStore(directory: directory).document.points.isEmpty)
    }
    @MainActor func testNewScanResetsBindingsAndKeepsOldOnCommitFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        store.bind(ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()), x: 0, y: 1, z: 0)
        let old = store.document.id
        try Data().write(to: directory.appendingPathComponent("new.usdz"))
        try store.installScan(modelFile: "new.usdz")
        XCTAssertNotEqual(old, store.document.id)
        XCTAssertTrue(store.document.points.isEmpty)
        let committed = store.document.id
        let manifest = directory.appendingPathComponent("scene.json")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.installScan(modelFile: "new.usdz"))
        XCTAssertEqual(committed, store.document.id)
    }
    @MainActor func testInvalidCoordinatesAndUnsafeModelPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        store.bind(ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()), x: .nan, y: 0, z: 0)
        XCTAssertTrue(store.document.points.isEmpty)
        try JSONEncoder().encode(SceneDocument(modelFile: "../outside.usdz")).write(to: directory.appendingPathComponent("scene.json"))
        let reloaded = SceneStore(directory: directory)
        XCTAssertNil(reloaded.modelURL)
        XCTAssertNotNil(reloaded.error)
    }
    @MainActor func testReviewPersistsAndMeasurementsKeepStructureAcceptance() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        try Data().write(to: directory.appendingPathComponent("room.usdz"))
        let wall = PlanSurface(id: UUID(), kind: .wall, startX: 0, startZ: 0, endX: 4, endZ: 0,
                               width: 4, height: 2.8, confidence: "high", curved: false)
        try store.installScan(modelFile: "room.usdz", geometry: ScanGeometry(surfaces: [wall]))
        let control = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        store.bind(control, x: 0, y: 1, z: 0)
        XCTAssertTrue(store.document.points.isEmpty)
        XCTAssertFalse(store.acceptScan())
        store.setMeasurement(wallID: wall.id, length: 4.05, height: 2.75)
        store.setStructureChecked(true)
        XCTAssertTrue(store.acceptScan())
        store.bind(control, x: 0, y: 1, z: 0)
        XCTAssertEqual(store.document.points.count, 1)
        let reloaded = SceneStore(directory: directory)
        XCTAssertNotNil(reloaded.document.review?.acceptedAt)
        reloaded.setMeasurement(wallID: wall.id, length: 4, height: 2.8)
        XCTAssertNotNil(reloaded.document.review?.acceptedAt)
        XCTAssertEqual(reloaded.document.points.count, 1)
        try reloaded.installScan(modelFile: "room.usdz", geometry: ScanGeometry(surfaces: [wall]))
        XCTAssertNil(reloaded.document.review?.acceptedAt)
        XCTAssertTrue(reloaded.document.points.isEmpty)
    }
    func testStructureConfirmationDoesNotRequireMeasurements() {
        let wall1 = PlanSurface(id: UUID(), kind: .wall, startX: 0, startZ: 0, endX: 4, endZ: 0,
                                width: 4, height: 2.8, confidence: "high", curved: false)
        let wall2 = PlanSurface(id: UUID(), kind: .wall, startX: 4, startZ: 0, endX: 4, endZ: 3,
                                width: 3, height: 2.8, confidence: "high", curved: false)
        let geometry = ScanGeometry(surfaces: [wall1, wall2])
        var review = ScanReview(structureChecked: true)
        XCTAssertTrue(review.canAccept(geometry))
        review.measurements[wall1.id.uuidString] = WallMeasurement(length: 4, height: 2.8)
        XCTAssertTrue(review.canAccept(geometry))
        review.measurements[wall2.id.uuidString] = WallMeasurement(length: 3, height: nil)
        XCTAssertTrue(review.canAccept(geometry))
        review.measurements[wall2.id.uuidString]?.length = .nan
        XCTAssertTrue(review.canAccept(geometry))
        review.structureChecked = false
        XCTAssertFalse(review.canAccept(geometry))
        XCTAssertFalse(ScanGeometry(surfaces: []).isValid)
        XCTAssertEqual(ScanReview.deviation(scanned: 4.1, measured: 4), "+10.0 cm（+2.5%）")
    }
    @MainActor func testLegacyManifestRemainsReadable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = "{\"schemaVersion\":1,\"id\":\"\(UUID())\",\"modelFile\":\"room.usdz\",\"points\":[]}"
        try Data(json.utf8).write(to: directory.appendingPathComponent("scene.json"))
        let store = SceneStore(directory: directory)
        XCTAssertNil(store.document.geometry)
        XCTAssertNil(store.document.review)
        XCTAssertTrue(store.document.points.isEmpty)
    }
    @MainActor func testLocalDeviceMappingPreservesOriginalAndReview() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        let original = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let macTarget = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let macContext = UUID().uuidString, phoneContext = UUID().uuidString
        store.bind(original, x: 1, y: 2, z: 3)
        let point = try XCTUnwrap(store.document.points.first)
        let sceneID = store.document.id
        XCTAssertTrue(store.mapExistingPoint(point.id, to: macTarget, contextID: macContext))
        XCTAssertEqual(store.document.id, sceneID)
        XCTAssertEqual(store.document.points[0].control, original)
        XCTAssertEqual(store.document.points[0].x, point.x)
        XCTAssertEqual(store.document.resolvedPoints(contextID: macContext)[0].control, macTarget)
        XCTAssertEqual(store.document.resolvedPoints(contextID: phoneContext)[0].control, original)
        XCTAssertNil(store.document.review?.acceptedAt)
        let reloaded = SceneStore(directory: directory)
        XCTAssertEqual(reloaded.document.resolvedPoints(contextID: macContext)[0].control, macTarget)
        store.bind(macTarget, x: 4, y: 5, z: 6, contextID: macContext)
        XCTAssertEqual(store.document.points.count, 1)
        XCTAssertEqual(store.document.points[0].id, point.id)
        XCTAssertEqual(store.document.points[0].control, original)
    }
    @MainActor func testLocalMappingRejectsDuplicateAndDoesNotRequireDimensionAcceptance() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SceneStore(directory: directory)
        let first = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let second = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let target = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let context = UUID().uuidString
        store.bind(first, x: 1, y: 2, z: 3)
        store.bind(second, x: 4, y: 5, z: 6)
        let points = store.document.points
        XCTAssertTrue(store.mapExistingPoint(points[0].id, to: target, contextID: context))
        XCTAssertFalse(store.mapExistingPoint(points[1].id, to: target, contextID: context))
        XCTAssertEqual(store.document.points[1].resolvedControl(contextID: context), second)
        XCTAssertFalse(store.mapExistingPoint(points[1].id, to: target, contextID: "bad-context"))
    }
}

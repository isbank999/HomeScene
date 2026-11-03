import XCTest

final class SceneObjectTests: XCTestCase {
    @MainActor private func fixture(_ root: URL) throws -> (SceneStore, [UUID]) {
        let store = SceneStore(directory: root)
        let ids = (0..<4).map { _ in UUID() }
        let kinds = ["wall", "floor", "window", "bed"]
        let keys = ["walls", "floors", "windows", "objects"]
        var json: [String: Any] = ["doors": [], "openings": []]
        for index in ids.indices {
            json[keys[index]] = [["identifier": ids[index].uuidString, "category": [kinds[index]: [:]],
                "dimensions": index == 1 ? [4.0, 0, 3] : [4.0, 2.8, index == 3 ? 2 : 0],
                "transform": [1.0,0,0,0, 0,1,0,0, 0,0,1,0, 2,1,3,1]]]
        }
        try Data([0x50,0x4b,0x03,0x04,0]).write(to: root.appendingPathComponent("room.usdz"))
        try JSONSerialization.data(withJSONObject: json).write(to: root.appendingPathComponent("room.usdz.json"))
        try store.installScan(modelFile: "room.usdz")
        return (store, ids)
    }
    @MainActor func testCatalogKeepsSourceIDsDimensionsAndTransforms() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, ids) = try fixture(root)
        let catalog = try XCTUnwrap(store.document.catalog)
        XCTAssertEqual(catalog.objects.map(\.id), ids)
        XCTAssertEqual(catalog.objects.map(\.kind), [.wall, .floor, .window, .furniture])
        XCTAssertEqual(catalog.objects[1].dimensions, [4,0,3])
        XCTAssertEqual(catalog.objects[3].transform[12...14], [2,1,3])
        XCTAssertEqual(catalog.sceneID, store.document.id)
    }
    @MainActor func testAppearancePersistsWithoutChangingSourceOrBindings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, ids) = try fixture(root)
        let bytes = try Data(contentsOf: store.modelURL!)
        let catalog = store.document.catalog?.objects
        let points = store.document.points, sceneID = store.document.id
        XCTAssertTrue(store.saveAppearance(SceneObjectAppearance(objectID: ids[3], tintHex: "#8B93A7", material: .fabric, roughness: 0.9)))
        let reloaded = SceneStore(directory: root)
        XCTAssertEqual(reloaded.document.appearanceForObject(ids[3])?.tintHex, "#8B93A7")
        XCTAssertEqual(reloaded.document.catalog?.objects, catalog)
        XCTAssertEqual(reloaded.document.points, points)
        XCTAssertEqual(reloaded.document.id, sceneID)
        XCTAssertEqual(try Data(contentsOf: reloaded.modelURL!), bytes)
        XCTAssertNil(reloaded.document.review?.acceptedAt)
        XCTAssertTrue(reloaded.resetAppearance(ids[3]))
        XCTAssertNil(reloaded.document.appearanceForObject(ids[3]))
    }
    @MainActor func testNewScanDoesNotReuseOldAppearance() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, ids) = try fixture(root)
        XCTAssertTrue(store.saveAppearance(SceneObjectAppearance(objectID: ids[0], tintHex: "#ffffff")))
        let oldScene = store.document.id
        try store.installScan(modelFile: "room.usdz")
        XCTAssertNotEqual(store.document.id, oldScene)
        XCTAssertTrue(store.document.appearance?.overrides.isEmpty == true)
        XCTAssertEqual(store.document.catalog?.sceneID, store.document.id)
    }
    @MainActor func testUnknownObjectAndInvalidParametersAreNotSaved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, ids) = try fixture(root)
        XCTAssertFalse(store.saveAppearance(SceneObjectAppearance(objectID: UUID(), tintHex: "#ffffff")))
        XCTAssertFalse(store.saveAppearance(SceneObjectAppearance(objectID: ids[0], tintHex: "white")))
        XCTAssertFalse(store.saveAppearance(SceneObjectAppearance(objectID: ids[0], roughness: .nan)))
        XCTAssertTrue(store.document.appearance?.overrides.isEmpty == true)
    }
    @MainActor func testWrongSceneLayerRejectedAndOrphanRetainedInactive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try fixture(root)
        var wrong = store.document
        wrong.appearance = SceneAppearanceLayer(sceneID: UUID(), scanDigest: try XCTUnwrap(wrong.assets?.scan))
        XCTAssertThrowsError(try wrong.validated())
        var orphaned = store.document
        let orphanID = UUID()
        orphaned.appearance?.overrides = [SceneObjectAppearance(objectID: orphanID, tintHex: "#ffffff")]
        let validated = try orphaned.validated()
        XCTAssertEqual(validated.orphanedAppearance.count, 1)
        XCTAssertNil(validated.appearanceForObject(orphanID))
    }
    @MainActor func testMalformedLegacyMetadataPreservesCurrentScene() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SceneStore(directory: root)
        let id = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        store.bind(id, x: 1, y: 2, z: 3)
        let original = store.document.points
        try Data().write(to: root.appendingPathComponent("room.usdz"))
        store.modelURL = root.appendingPathComponent("room.usdz")
        try Data("{}".utf8).write(to: root.appendingPathComponent("room.usdz.json"))
        let manifest = try Data(contentsOf: root.appendingPathComponent("scene.json"))
        store.recoverObjectCatalog()
        XCTAssertEqual(store.document.points, original)
        XCTAssertNil(store.document.catalog)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("scene.json")), manifest)
    }
    @MainActor func testCatalogAndAppearanceSurviveThreeFileImport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, ids) = try fixture(root.appendingPathComponent("source"))
        XCTAssertTrue(source.saveAppearance(SceneObjectAppearance(objectID: ids[1], material: .oak)))
        let destination = SceneStore(directory: root.appendingPathComponent("destination"))
        destination.prepareImport(source.exportFiles)
        let prepared = try XCTUnwrap(destination.pendingImport)
        XCTAssertTrue(destination.finishImport(prepared))
        XCTAssertEqual(destination.document.catalog?.objects, source.document.catalog?.objects)
        XCTAssertEqual(destination.document.appearanceForObject(ids[1])?.material, .oak)
        XCTAssertEqual(destination.document.catalog?.modelDigest, source.document.catalog?.modelDigest)
    }
}

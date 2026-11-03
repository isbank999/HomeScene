import XCTest

final class SceneTransferTests: XCTestCase {
    private func fixture(_ directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var document = SceneDocument(modelFile: "sample.usdz")
        document.points = [BindingPoint(control: ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()), x: 1, y: 2, z: 3)]
        let manifest = directory.appendingPathComponent("scene.json")
        let model = directory.appendingPathComponent(document.modelFile)
        let scan = directory.appendingPathComponent(document.modelFile + ".json")
        try JSONEncoder().encode(document).write(to: manifest)
        // File plumbing fixture only; RealityKit model decoding is separately checked by the preview UI.
        try Data([0x50, 0x4b, 0x03, 0x04, 0]).write(to: model)
        let surface: [String: Any] = ["category": ["wall": [:]], "identifier": UUID().uuidString, "dimensions": [4.0, 2.8, 0],
                                      "transform": [1.0,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]]
        try JSONSerialization.data(withJSONObject: ["walls": [surface], "doors": [], "windows": [], "openings": []]).write(to: scan)
        return [manifest, model, scan]
    }
    @MainActor func testAirDropRenamedFilesMatchByContentAndDigest() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let urls=try fixture(root.appendingPathComponent("input"))
        var document=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:urls[0]))
        document.assets=try SceneAssetDigests(modelURL:urls[1],scanURL:urls[2])
        try JSONEncoder().encode(document).write(to:urls[0])
        let renamed=zip(urls,["scene 3.json","sample 2.usdz","sample.usdz 2.json"]).map { old,name in old.deletingLastPathComponent().appendingPathComponent(name) }
        for (source,target) in zip(urls,renamed) { try FileManager.default.moveItem(at:source,to:target) }
        let store=SceneStore(directory:root.appendingPathComponent("store"))
        store.prepareImport(Array(renamed.reversed()))
        let candidate=try XCTUnwrap(store.pendingImport)
        XCTAssertTrue(store.finishImport(candidate));XCTAssertEqual(store.document.id,document.id)
        let manifestBefore=try Data(contentsOf:store.directory.appendingPathComponent("scene.json"))
        try Data([0x50,0x4b,0x03,0x04,99]).write(to:renamed[1])
        store.prepareImport(renamed)
        XCTAssertNil(store.pendingImport)
        XCTAssertTrue(store.error?.contains("不属于同一次导出") == true)
        XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("scene.json")),manifestBefore)
    }
    @MainActor func testImportRoundTripPreservesIdentityBindingsAndRawScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixture(root.appendingPathComponent("input"))
        let original = try JSONDecoder().decode(SceneDocument.self, from: Data(contentsOf: urls[0]))
        let store = SceneStore(directory: root.appendingPathComponent("store"))
        store.prepareImport(urls)
        let prepared = try XCTUnwrap(store.pendingImport)
        XCTAssertTrue(store.finishImport(prepared))
        XCTAssertEqual(store.document.id, original.id)
        XCTAssertEqual(store.document.points, original.points)
        XCTAssertNotEqual(store.document.modelFile, original.modelFile)
        XCTAssertNotNil(store.document.assets)
        XCTAssertEqual(store.exportFiles.count, 3)
        let reloaded = SceneStore(directory: store.directory)
        XCTAssertEqual(reloaded.document.points, original.points)
        XCTAssertEqual(try Data(contentsOf: reloaded.directory.appendingPathComponent(reloaded.document.modelFile + ".json")), try Data(contentsOf: urls[2]))
    }
    @MainActor func testMissingCorruptAndUnsafeInputsKeepCurrentScene() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixture(root.appendingPathComponent("input"))
        let store = SceneStore(directory: root.appendingPathComponent("store"))
        let id = store.document.id
        store.prepareImport(Array(urls.prefix(2)))
        XCTAssertNil(store.pendingImport)
        XCTAssertEqual(store.document.id, id)
        try Data("bad model".utf8).write(to: urls[1])
        store.prepareImport(urls)
        XCTAssertNil(store.pendingImport)
        XCTAssertEqual(store.document.id, id)
        var document = SceneDocument(modelFile: "../outside.usdz")
        XCTAssertThrowsError(try document.validated())
        document.modelFile = "safe.usdz"
        document.schemaVersion = 99
        XCTAssertThrowsError(try document.validated())
    }
    @MainActor func testFailedCommitKeepsPreviousManifestAndCancelCleansStage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixture(root.appendingPathComponent("input"))
        let store = SceneStore(directory: root.appendingPathComponent("store"))
        let oldID = store.document.id
        store.prepareImport(urls)
        let prepared = try XCTUnwrap(store.pendingImport)
        try FileManager.default.createDirectory(at: store.directory.appendingPathComponent("scene.json"), withIntermediateDirectories: false)
        XCTAssertFalse(store.finishImport(prepared))
        XCTAssertEqual(store.document.id, oldID)
        store.pendingImport = nil // SwiftUI can clear its sheet binding before onDismiss.
        store.discardImport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.directory.path))
        XCTAssertNil(store.pendingImport)
    }
    @MainActor func testChecksumRejectsChangedAssets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixture(root.appendingPathComponent("input"))
        var document = try JSONDecoder().decode(SceneDocument.self, from: Data(contentsOf: urls[0]))
        document.assets = try SceneAssetDigests(modelURL: urls[1], scanURL: urls[2])
        try JSONEncoder().encode(document).write(to: urls[0])
        let store = SceneStore(directory: root.appendingPathComponent("store"))
        store.prepareImport(urls)
        XCTAssertNotNil(store.pendingImport)
        store.discardImport()
        try Data([0x50, 0x4b, 0x03, 0x04, 1]).write(to: urls[1])
        store.prepareImport(urls)
        XCTAssertNil(store.pendingImport)
        XCTAssertNotNil(store.error)
    }
    @MainActor func testReimportSameSceneKeepsCurrentLocalMapping() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixture(root.appendingPathComponent("input"))
        let store = SceneStore(directory: root.appendingPathComponent("store"))
        store.prepareImport(urls)
        XCTAssertTrue(store.finishImport(try XCTUnwrap(store.pendingImport)))
        let point = try XCTUnwrap(store.document.points.first)
        let target = ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID())
        let context = UUID().uuidString
        XCTAssertTrue(store.mapExistingPoint(point.id, to: target, contextID: context))
        store.prepareImport(urls)
        XCTAssertTrue(store.finishImport(try XCTUnwrap(store.pendingImport), localContextID: context))
        XCTAssertEqual(store.document.points[0].control, point.control)
        XCTAssertEqual(store.document.resolvedPoints(contextID: context)[0].control, target)
    }
}

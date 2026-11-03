import XCTest

final class AppearanceDraftTests: XCTestCase {
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("AppearanceDraft-" + UUID().uuidString) }
    private func control() -> ControlID { ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()) }
    @MainActor private func fixture(_ directory: URL) throws -> SceneStore {
        _ = try ManualRoomDefinition().buildDraft(in: directory)
        let scene = SceneStore(directory: directory)
        scene.setStructureChecked(true)
        XCTAssertTrue(scene.acceptScan())
        scene.bind(control(), x: 1, y: 1.2, z: 2)
        XCTAssertEqual(scene.document.points.count, 1)
        return scene
    }
    private func pointBytes(_ document: SceneDocument) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(document.points)
    }

    @MainActor func testTextureSaveReopenAndClearPreserveRawAssetsAndBindings() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let scene = try fixture(root), model = try XCTUnwrap(scene.modelURL)
        let scan = root.appendingPathComponent(scene.document.modelFile + ".json")
        let rawModel = try Data(contentsOf: model), rawScan = try Data(contentsOf: scan)
        let points = try pointBytes(scene.document), object = try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .floor })
        let texture = SceneSurfaceTexture(pattern: .woodPlanks, repeatMeters: 0.48, rotationDegrees: 24)
        let appearance = SceneObjectAppearance(objectID: object.id, tintHex: "#A38A6D", material: .oak, roughness: 0.72, metallic: 0, texture: texture)
        XCTAssertTrue(scene.saveAppearanceDraft(appearance, objectID: object.id, expectedRevision: scene.rescanRevision))
        XCTAssertEqual(scene.document.schemaVersion, 2)
        let reopened = SceneStore(directory: root)
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.document.appearanceForObject(object.id)?.texture, texture)
        XCTAssertEqual(try pointBytes(reopened.document), points)
        XCTAssertEqual(try Data(contentsOf: model), rawModel)
        XCTAssertEqual(try Data(contentsOf: scan), rawScan)
        XCTAssertTrue(reopened.saveAppearanceDraft(nil, objectID: object.id, expectedRevision: reopened.rescanRevision))
        let restored = SceneStore(directory: root)
        XCTAssertEqual(restored.document.schemaVersion, 1)
        XCTAssertNil(restored.document.appearanceForObject(object.id))
        XCTAssertEqual(try pointBytes(restored.document), points)
        XCTAssertEqual(try Data(contentsOf: model), rawModel)
        XCTAssertEqual(try Data(contentsOf: scan), rawScan)
    }

    @MainActor func testStaleSecondWindowAndSameStoreBindingEditsCannotLoseControls() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let stale = try fixture(root), expected = stale.rescanRevision
        let object = try XCTUnwrap(stale.document.catalog?.objects.first?.id)
        let draft = SceneObjectAppearance(objectID: object, tintHex: "#ABCDEF")
        let other = SceneStore(directory: root)
        other.bind(control(), x: 2, y: 1, z: 3)
        let path = root.appendingPathComponent("scene.json"), newerBytes = try Data(contentsOf: path)
        XCTAssertFalse(stale.saveAppearanceDraft(draft, objectID: object, expectedRevision: expected))
        XCTAssertEqual(try Data(contentsOf: path), newerBytes)
        XCTAssertEqual(SceneStore(directory: root).document.points.count, 2)
        let current = SceneStore(directory: root), currentExpected = current.rescanRevision
        current.bind(control(), x: 3, y: 1, z: 4)
        let latest = try Data(contentsOf: path)
        XCTAssertFalse(current.saveAppearanceDraft(draft, objectID: object, expectedRevision: currentExpected))
        XCTAssertEqual(try Data(contentsOf: path), latest)
        XCTAssertEqual(SceneStore(directory: root).document.points.count, 3)
        XCTAssertNil(SceneStore(directory: root).document.appearanceForObject(object))
    }

    @MainActor func testChangedModelOrScanRejectsAppearanceWithoutChangingManifest() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        for changeModel in [true, false] {
            let directory = root.appendingPathComponent(changeModel ? "model" : "scan")
            let scene = try fixture(directory), expected = scene.rescanRevision
            let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id)
            let manifest = directory.appendingPathComponent("scene.json"), before = try Data(contentsOf: manifest)
            let target = directory.appendingPathComponent(scene.document.modelFile + (changeModel ? "" : ".json"))
            try Data([1, 2, 3]).write(to: target)
            XCTAssertFalse(scene.saveAppearanceDraft(SceneObjectAppearance(objectID: object, tintHex: "#123456"), objectID: object, expectedRevision: expected))
            XCTAssertEqual(try Data(contentsOf: manifest), before)
            XCTAssertEqual(try Data(contentsOf: target), Data([1, 2, 3]))
            XCTAssertNil(scene.document.appearanceForObject(object))
        }
    }
}

import XCTest
final class BindingLayoutTests: XCTestCase {
    private func point() -> BindingPoint {
        BindingPoint(control: ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:2,z:3,localControls:[UUID().uuidString:ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())])
    }
    func testMoveSnapUndoRedoPreservesIdentityAndMapping() {
        let point = point()
        let document = SceneDocument(points:[point])
        var draft = BindingLayoutDraft(document:document)
        draft.move(point.id,x:1.123,y:2.22,z:-0.079,snap:true)
        XCTAssertEqual(draft.points[0].x,1.1,accuracy:0.0001)
        XCTAssertEqual(draft.points[0].z,-0.1,accuracy:0.0001)
        XCTAssertEqual(draft.points[0].y,2.22)
        XCTAssertEqual(draft.points[0].localControls,point.localControls)
        XCTAssertEqual(draft.points[0].control,point.control)
        draft.undo(); XCTAssertEqual(draft.points,[point]); XCTAssertFalse(draft.hasChanges)
        draft.redo(); XCTAssertTrue(draft.hasChanges)
        draft.undo(); draft.move(point.id,x:1.123,y:2,z:3,snap:false)
        XCTAssertEqual(draft.points[0].x,1.123); XCTAssertFalse(draft.canRedo)
    }
    func testInvalidMoveAndUnknownPointDoNotCreateHistory() {
        let point = point(); var draft = BindingLayoutDraft(document:SceneDocument(points:[point]))
        draft.move(point.id,x:.nan,y:0,z:0,snap:true)
        draft.move(point.id,x:Float.greatestFiniteMagnitude,y:0,z:0,snap:true)
        draft.move(UUID(),x:0,y:0,z:0,snap:false)
        XCTAssertFalse(draft.hasChanges); XCTAssertFalse(draft.canUndo)
    }
    @MainActor func testSaveRejectsStaleSceneAndKeepsMappingsOnSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SceneStore(directory:root); let point = point()
        var initial = store.document; initial.points = [point]; XCTAssertTrue(store.commit(initial))
        var draft = BindingLayoutDraft(document:store.document)
        draft.move(point.id,x:4,y:2,z:3,snap:false)
        XCTAssertTrue(store.saveLayout(draft))
        XCTAssertEqual(SceneStore(directory:root).document.points[0].x,4)
        XCTAssertEqual(store.document.points[0].localControls,point.localControls)
        XCTAssertFalse(store.saveLayout(draft))
        XCTAssertEqual(store.document.points[0].x,4)
    }
    @MainActor func testReviewGateAndFailedSavePreserveOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SceneStore(directory:root); let point = point()
        var initial = store.document; initial.points = [point]; XCTAssertTrue(store.commit(initial))
        var draft = BindingLayoutDraft(document:store.document)
        draft.move(point.id,x:4,y:2,z:3,snap:false)
        store.modelURL = root.appendingPathComponent("room.usdz")
        XCTAssertFalse(store.saveLayout(draft)); XCTAssertEqual(store.document.points,[point])
        store.modelURL = nil
        try FileManager.default.removeItem(at:root.appendingPathComponent("scene.json"))
        try FileManager.default.createDirectory(at:root.appendingPathComponent("scene.json"),withIntermediateDirectories:true)
        XCTAssertFalse(store.saveLayout(draft)); XCTAssertEqual(store.document.points,[point])
        XCTAssertTrue(draft.hasChanges)
    }
}

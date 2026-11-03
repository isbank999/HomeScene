import XCTest

/// Local marker and manifest operations only; no HomeKit manager or writes.
final class SolidScanDevicePlacementTests: XCTestCase {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SolidScanPlacement-"+UUID().uuidString)
    }
    private func control() -> ControlID {
        .init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
    }
    @MainActor private func scene(_ directory: URL,solid: Bool) throws -> SceneStore {
        _ = try ManualRoomDefinition().buildDraft(in:directory)
        let store = SceneStore(directory:directory)
        if solid {
            let chunk = SolidMeshChunk(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],
                positions:[[-2,0,-2],[2,0,-2],[2,0,2],[-2,0,2]],indices:[0,2,1,0,3,2],
                faceColors:[0xBFA27A,0xBFA27A],faceClassifications:[2,2])
            try SolidScanSnapshot(chunks:[chunk]).exportUSDZ(to:XCTUnwrap(store.modelURL))
            try store.installScan(modelFile:store.document.modelFile,geometry:store.document.geometry,captureRepresentation:.solidMesh)
        }
        return store
    }
    @MainActor func testSolidMeshCanBindAndSavePositionsWithoutInventingStructureApproval() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at:root) }
        let store = try scene(root,solid:true),id = control()
        let model = try Data(contentsOf:XCTUnwrap(store.modelURL)),scan = try Data(contentsOf:root.appendingPathComponent(store.document.modelFile+".json"))
        XCTAssertTrue(store.document.allowsDevicePlacement)
        XCTAssertNil(store.document.review?.acceptedAt)
        XCTAssertFalse(store.document.review?.structureChecked ?? false)
        store.bind(id,x:0.3,y:1.2,z:-0.4)
        let point = try XCTUnwrap(store.document.points.first)
        XCTAssertEqual(point.control,id); XCTAssertNil(store.error)
        var draft = BindingLayoutDraft(document:store.document)
        draft.move(point.id,x:0.7,y:1.1,z:-0.2,snap:false)
        XCTAssertTrue(store.saveLayout(draft),store.error ?? "")
        let reopened = SceneStore(directory:root)
        XCTAssertEqual(reopened.document.points.first?.x,0.7)
        XCTAssertTrue(reopened.document.allowsDevicePlacement)
        XCTAssertNil(reopened.document.review?.acceptedAt)
        XCTAssertFalse(reopened.document.review?.structureChecked ?? false)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(reopened.modelURL)),model)
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent(store.document.modelFile+".json")),scan)
    }
    @MainActor func testLegacyRoomStillRequiresConfirmationAndEmptySceneKeepsExistingBehavior() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at:root) }
        let store = try scene(root.appendingPathComponent("legacy"),solid:false),id = control()
        XCTAssertFalse(store.document.allowsDevicePlacement)
        let before = try Data(contentsOf:store.directory.appendingPathComponent("scene.json"))
        store.bind(id,x:0,y:1,z:0)
        XCTAssertTrue(store.document.points.isEmpty)
        var draft = BindingLayoutDraft(document:store.document)
        draft.replace([.init(control:id,x:0,y:1,z:0)])
        XCTAssertFalse(store.saveLayout(draft))
        XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("scene.json")),before)
        store.setStructureChecked(true)
        XCTAssertTrue(store.acceptScan())
        XCTAssertTrue(store.document.allowsDevicePlacement)
        store.bind(id,x:0,y:1,z:0)
        XCTAssertEqual(store.document.points.count,1)
        let empty = SceneStore(directory:root.appendingPathComponent("empty"))
        empty.bind(control(),x:0,y:1,z:0)
        XCTAssertEqual(empty.document.points.count,1)
    }
    @MainActor func testSolidMeshPermissionDoesNotReactivateOldCoordinatesOrBypassStaleDraft() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at:root) }
        let store = try scene(root,solid:true)
        let old = BindingPoint(control:control(),x:1,y:1,z:1,positionNeedsReview:true)
        var document = store.document; document.points = [old]
        XCTAssertTrue(store.commit(document))
        XCTAssertTrue(store.document.allowsDevicePlacement)
        XCTAssertTrue(store.document.resolvedPoints(contextID:UUID().uuidString).isEmpty)
        let stale = BindingLayoutDraft(document:store.document)
        let new = control(); store.bind(new,x:0,y:1,z:0)
        XCTAssertTrue(store.document.points.first?.positionNeedsReview == true)
        XCTAssertEqual(store.document.resolvedPoints(contextID:UUID().uuidString).map(\.control),[new])
        XCTAssertFalse(store.saveLayout(stale))
        XCTAssertTrue(store.document.points.first?.positionNeedsReview == true)
        let explicitConfirmation = BindingLayoutDraft(document:store.document)
        XCTAssertTrue(store.saveLayout(explicitConfirmation),store.error ?? "")
        XCTAssertFalse(store.document.points.contains { $0.positionNeedsReview == true })
        XCTAssertNil(store.document.review?.acceptedAt)
    }
    @MainActor func testSolidMeshLampTargetsAndWorkspaceAreUsableWithoutLegacyReview() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at:root) }
        let scene = try scene(root.appendingPathComponent("scene"),solid:true)
        let project = WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"实景房间"),project.error ?? "")
        let roomID = project.document.rooms[0].id
        let added = try FurnitureAdditionDraft.prepare(scene:scene.document,
            recipe:.init(kind:.floorLamp,palette:.warmNeutral,dimensions: FurnitureCatalogKind.floorLamp.defaultDimensions),
            title:"本地测试灯",position:[0,0,0],heading:0,stagingParent:root)
        defer { added.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(added,roomID:roomID,expectedRevision:project.document.revision),project.error ?? "")
        let room = try XCTUnwrap(project.room(roomID)),objectID = try XCTUnwrap(room.furniturePlacements?.first?.objectID)
        let context = UUID().uuidString,id = control(),policy = FurnitureLampPolicy(powerType:"power",lightServiceType:"light")
        let device = DeviceControl(id:id,homeName:"本地测试",name:"测试灯",room:"实景房间",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:true)
        let proposal = try FurnitureLampProposal.prepare(scene:scene.document,room:room,objectID:objectID,selected:device,contextID:context,policy:policy)
        XCTAssertTrue(project.saveLampBinding(proposal,expectedRevision:project.document.revision),project.error ?? "")
        XCTAssertEqual(project.lampTargets(for:scene.document,contextID:context).map(\.control),[id])
        XCTAssertNil(project.lampPanelRooms(current:scene.document,contextID:context).first?.issue)
        let current = try XCTUnwrap(project.room(roomID))
        XCTAssertFalse(WorkspaceRoomSummary(room:current,scene:scene.document,problem:nil).needsAttention)
        var legacy = scene.document; legacy.captureRepresentation = nil; legacy = legacy.normalizedSchemaVersion()
        XCTAssertFalse(legacy.allowsDevicePlacement)
        XCTAssertTrue(project.lampTargets(for:legacy,contextID:context).isEmpty)
        XCTAssertNotNil(project.lampPanelRooms(current:legacy,contextID:context).first?.issue)
        XCTAssertNil(scene.document.review?.acceptedAt)
    }
}

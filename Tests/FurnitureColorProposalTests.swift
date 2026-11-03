import XCTest

final class FurnitureColorProposalTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("ColorProposal-"+UUID().uuidString) }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument) {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"配色测试空房").buildDraft(in:source)
        let scene=SceneStore(directory:source)
        var document=scene.document
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        document.points=[BindingPoint(control:id,x:0,y:1,z:0,localControls:[UUID().uuidString:id])]
        XCTAssertTrue(scene.commit(document))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"配色测试"))
        let roomID=project.document.rooms[0].id
        for (index,kind) in [FurnitureCatalogKind.chair,.desk,.floorLamp].enumerated() {
            let draft=try FurnitureAdditionDraft.prepare(scene:document,recipe:.init(kind:kind,palette:.warmNeutral,dimensions:kind.defaultDimensions),title:kind.title,position:[Double(index),0,0],heading:Double(index)*12,stagingParent:root)
            defer { draft.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:roomID,expectedRevision:project.document.revision))
        }
        var next=project.document
        next.layout=WholeHomeLayout(poses:[HomeRoomPose(roomID:roomID,sourceScanDigest:document.assets!.scan,x:1,y:0,z:2,heading:3)])
        next.renderStyle = .toonOutlined
        next.rooms[0].furniturePlacements?[0].shapeCorrection = .init(width:1.2,height:0.9,depth:1.1)
        next.rooms[0].furniturePlacements?[0].surfaceColor = .init(hex:"#AABBCC")
        next.rooms[0].furniturePlacements?[0].partColors=[.init(nodePath:[0],materialIndex:0,signature:String(repeating:"a",count:64),color:.init(hex:"#102030"))]
        XCTAssertTrue(project.commit(next));return (project,document)
    }
    private func assignments(_ room:HomeRoomRecord,clear:Bool=false,color:String?="#DDBB88")->[FurnitureColorAssignment] {
        (room.furniturePlacements ?? []).prefix(2).map { .init(objectID:$0.objectID,modelID:$0.modelID,color:color.map { .init(hex:$0) },clearPartColors:clear) }
    }
    private func bytes(_ project:WholeHomeStore)throws->Data { try Data(contentsOf:project.directory.appendingPathComponent("project.json")) }
    private func assets(_ project:WholeHomeStore)throws->[String:String] {
        var result:[String:String]=[:]
        for path in try FileManager.default.subpathsOfDirectory(atPath:project.directory.path) where path != "project.json" {
            let file=project.directory.appendingPathComponent(path)
            if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[path]=try SceneAssetDigests.hash(file) }
        };return result
    }
    @MainActor func testPreparePreviewAndSingleCommitChangeOnlySelectedColors()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],revision=project.document.revision,original=try bytes(project),asset=try assets(project)
        let proposal=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room))
        let items=project.furnitureItems(for:scene),preview=proposal.preview(items)
        XCTAssertTrue(proposal.hasChanges);XCTAssertEqual(try bytes(project),original)
        XCTAssertEqual(preview[0].placement.surfaceColor?.hex,"#DDBB88");XCTAssertEqual(preview[2],items[2])
        XCTAssertEqual(preview[0].addedObject,items[0].addedObject);XCTAssertEqual(preview[0].placement.partColors,items[0].placement.partColors)
        XCTAssertTrue(project.saveColorProposal(proposal,expectedRevision:revision));XCTAssertEqual(project.document.revision,revision+1)
        let reopened=WholeHomeStore(directory:project.directory),saved=reopened.document.rooms[0]
        for index in 0..<3 {
            var expected=room.furniturePlacements![index]
            if index<2 { expected.surfaceColor = .init(hex:"#DDBB88") }
            XCTAssertEqual(saved.furniturePlacements![index],expected)
        }
        XCTAssertEqual(saved.addedObjects,room.addedObjects);XCTAssertEqual(saved.furnitureModels,room.furnitureModels)
        XCTAssertEqual(reopened.document.layout,project.document.layout);XCTAssertEqual(reopened.document.renderStyle,.toonOutlined)
        XCTAssertEqual(try assets(reopened),asset)
        XCTAssertEqual(SceneStore(directory:reopened.roomDirectory(saved)).document.points,scene.points)
    }
    @MainActor func testExplicitPartOverrideAndRestorationPreserveGeometryAndUnselectedModels()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),before=project.document.rooms[0].furniturePlacements!
        var room=project.document.rooms[0]
        let color=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room,clear:true))
        XCTAssertTrue(project.saveColorProposal(color,expectedRevision:project.document.revision))
        XCTAssertNil(project.document.rooms[0].furniturePlacements![0].partColors)
        room=project.document.rooms[0]
        let restore=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room,clear:true,color:nil))
        XCTAssertTrue(project.saveColorProposal(restore,expectedRevision:project.document.revision))
        for i in 0..<2 {
            var expected=before[i];expected.surfaceColor=nil;expected.partColors=nil
            XCTAssertEqual(project.document.rooms[0].furniturePlacements![i],expected)
        }
        XCTAssertEqual(project.document.rooms[0].furniturePlacements![2],before[2])
    }
    @MainActor func testInvalidDuplicateHiddenAndHistoricalTargetsAreRejected()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],a=assignments(room)[0]
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:[]))
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:[a,a]))
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:[.init(objectID:a.objectID,modelID:UUID(),color:.init(hex:"#ABCDEF"))]))
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:[.init(objectID:a.objectID,modelID:a.modelID,color:.init(hex:"blue"))]))
        var hidden=room;hidden.furniturePlacements?.removeFirst()
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:scene,room:hidden,assignments:[a]))
        var old=scene;old.assets=nil;old.catalog=nil
        XCTAssertThrowsError(try FurnitureColorProposal.prepare(scene:old,room:room,assignments:[a]))
    }
    @MainActor func testUnchangedColorDoesNotCommitOrAdvanceRevision()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],p=room.furniturePlacements![0],revision=project.document.revision,before=try bytes(project)
        let proposal=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:[.init(objectID:p.objectID,modelID:p.modelID,color:p.surfaceColor)])
        XCTAssertFalse(proposal.hasChanges);XCTAssertFalse(project.saveColorProposal(proposal,expectedRevision:revision))
        XCTAssertEqual(project.document.revision,revision);XCTAssertEqual(try bytes(project),before)
    }
    @MainActor func testStaleProjectAndSceneCannotOverwriteBindingsOrOtherEdits()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<3 {
            let (project,scene)=try fixture(root.appendingPathComponent(String(mutation))),room=project.document.rooms[0],revision=project.document.revision
            let proposal=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room))
            if mutation==0 { var next=project.document;next.rooms[0].name="新名字";XCTAssertTrue(project.commit(next)) }
            if mutation==1 { let other=WholeHomeStore(directory:project.directory);var next=other.document;next.rooms[0].name="其他窗口";XCTAssertTrue(other.commit(next)) }
            if mutation==2 {
                let source=SceneStore(directory:project.roomDirectory(room));var next=source.document
                next.points[0].x=3;XCTAssertTrue(source.commit(next))
            }
            let before=try bytes(project),asset=try assets(project)
            XCTAssertFalse(project.saveColorProposal(proposal,expectedRevision:revision))
            XCTAssertEqual(try bytes(project),before);XCTAssertEqual(try assets(project),asset)
        }
    }
    @MainActor func testChangedModelScanOrSelectedUSDZRejectEntireBatch()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<3 {
            let (project,scene)=try fixture(root.appendingPathComponent(String(mutation))),room=project.document.rooms[0]
            let proposal=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room))
            let path:URL
            if mutation==0 { path=project.roomDirectory(room).appendingPathComponent(scene.modelFile) }
            else if mutation==1 { path=project.roomDirectory(room).appendingPathComponent(scene.modelFile+".json") }
            else { path=project.furnitureURL(room.furnitureModels![1]) }
            try Data("changed".utf8).write(to:path)
            let before=try bytes(project),asset=try assets(project)
            XCTAssertFalse(project.saveColorProposal(proposal,expectedRevision:project.document.revision))
            XCTAssertEqual(try bytes(project),before);XCTAssertEqual(try assets(project),asset)
            XCTAssertEqual(project.document.rooms[0].furniturePlacements,room.furniturePlacements)
        }
    }
    @MainActor func testExistingV11RoundTripCarriesColorsWithoutNewFormat()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0]
        let proposal=try FurnitureColorProposal.prepare(scene:scene,room:room,assignments:assignments(room,clear:true))
        XCTAssertTrue(project.saveColorProposal(proposal,expectedRevision:project.document.revision))
        let package=root.appendingPathComponent("colors.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
        XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent("extracted")).version,11)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(package)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        XCTAssertEqual(target.document.rooms[0].furniturePlacements,project.document.rooms[0].furniturePlacements)
        XCTAssertEqual(target.document.rooms[0].addedObjects,project.document.rooms[0].addedObjects)
        XCTAssertEqual(target.document.layout,project.document.layout);XCTAssertEqual(target.document.renderStyle,project.document.renderStyle)
        XCTAssertEqual(target.document.furnitureModels,project.document.furnitureModels)
        XCTAssertEqual(SceneStore(directory:target.roomDirectory(target.document.rooms[0])).document.points,scene.points)
    }
}

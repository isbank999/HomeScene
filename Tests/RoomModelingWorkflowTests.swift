import XCTest

final class RoomModelingWorkflowTests:XCTestCase {
    private func fixture()->(HomeRoomRecord,SceneDocument,FurnitureModelRecord) {
        let digest=String(repeating:"a",count:64),modelDigest=String(repeating:"b",count:64)
        var scene=SceneDocument();scene.assets=try! JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:["model":modelDigest,"scan":digest]))
        let transform:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0.5,0,1]
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:transform)
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[3,2.79,0.1],transform:transform)
        scene.catalog = .init(sceneID:scene.id,modelDigest:modelDigest,scanDigest:digest,objects:[object,wall]);XCTAssertTrue(scene.catalog!.isValid)
        let model=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:modelDigest,sourceDimensions:[1,1,1],imageCount:0,createdAt:Date())
        return (.init(id:UUID(),sceneID:scene.id,folder:UUID(),name:"客厅",furnitureModels:[model]),scene,model)
    }
    private func hashes(_ root:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) { let p=root.appendingPathComponent(name);if try p.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[name]=try SceneAssetDigests.hash(p) } };return result
    }
    func testDirtyRoomRequiresDecisionAndCleanRoomCanOpenTool() {
        XCTAssertEqual(RoomModelingTransition.evaluate(changed:true,stale:false,dragging:false,comparing:false),.confirmChanges)
        XCTAssertEqual(RoomModelingTransition.evaluate(changed:false,stale:false,dragging:false,comparing:false),.open)
    }
    func testStaleDraggingAndComparisonBlockBothCleanAndDirtyTransitions() {
        for changed in [false,true] {
            for state in [(true,false,false),(false,true,false),(false,false,true),(true,true,true)] {
                XCTAssertEqual(RoomModelingTransition.evaluate(changed:changed,stale:state.0,dragging:state.1,comparing:state.2),.blocked)
            }
        }
    }
    func testExactModelCanBeResolvedWithoutPlacementAndRequestsHaveFreshIdentity() {
        let (room,scene,model)=fixture(),a=RoomModelingRequest(roomID:room.id,tool:.refine(model.id),selectedObjectID:model.objectID),b=RoomModelingRequest(roomID:room.id,tool:.color(model.id),selectedObjectID:model.objectID)
        XCTAssertEqual(a.model(room:room,scene:scene)?.id,model.id);XCTAssertEqual(b.model(room:room,scene:scene)?.id,model.id);XCTAssertNotEqual(a.id,b.id)
        XCTAssertNil(RoomModelingRequest(roomID:room.id,tool:.add,selectedObjectID:nil).model(room:room,scene:scene))
    }
    func testSameNameAndSameObjectAlternateModelDoNotFallback() {
        var (room,scene,model)=fixture();let alternate=FurnitureModelRecord(id:UUID(),objectID:model.objectID,sourceScanDigest:model.sourceScanDigest,title:model.title,issue:.detail,digest:model.digest,sourceDimensions:model.sourceDimensions,imageCount:0,createdAt:Date())
        room.furnitureModels?.append(alternate)
        let request=RoomModelingRequest(roomID:room.id,tool:.refine(model.id),selectedObjectID:model.objectID)
        XCTAssertEqual(request.model(room:room,scene:scene)?.id,model.id)
        room.furnitureModels?.removeAll { $0.id==model.id };XCTAssertNil(request.model(room:room,scene:scene))
    }
    func testWrongRoomSceneOrObjectNeverSelectsCurrentRoomFallback() {
        let (room,scene,model)=fixture()
        XCTAssertNil(RoomModelingRequest(roomID:UUID(),tool:.refine(model.id),selectedObjectID:model.objectID).model(room:room,scene:scene))
        XCTAssertNil(RoomModelingRequest(roomID:room.id,tool:.refine(model.id),selectedObjectID:UUID()).model(room:room,scene:scene))
        XCTAssertNil(RoomModelingRequest(roomID:room.id,tool:.refine(model.id),selectedObjectID:nil).model(room:room,scene:scene))
        var other=scene;other.id=UUID();XCTAssertNil(RoomModelingRequest(roomID:room.id,tool:.refine(model.id),selectedObjectID:model.objectID).model(room:room,scene:other))
    }
    func testOldSourceOrDeletedObjectCannotEnterEditingFromSavedRequest() {
        var (room,scene,model)=fixture();let request=RoomModelingRequest(roomID:room.id,tool:.color(model.id),selectedObjectID:model.objectID)
        let catalog=scene.catalog!;scene.catalog = .init(sceneID:scene.id,modelDigest:catalog.modelDigest,scanDigest:catalog.scanDigest,objects:catalog.objects.filter { $0.id != model.objectID })
        XCTAssertNil(request.model(room:room,scene:scene))
        room.furnitureModels=[];XCTAssertNil(request.model(room:room,scene:scene))
    }
    @MainActor func testConsecutiveExplicitAdditionUsesNewRevisionAndCancelKeepsSavedModels() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("RoomWorkflow-"+UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        _=try ManualRoomDefinition(name:"连续添加",height:2.79).buildDraft(in:root.appendingPathComponent("source"))
        let scene=SceneStore(directory:root.appendingPathComponent("source")),project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"连续添加"))
        let roomID=project.document.rooms[0].id,initialRevision=project.document.revision,sourceBefore=try hashes(project.roomDirectory(project.document.rooms[0]))
        var ids:Set<UUID>=[],objectIDs:Set<UUID>=[]
        for i in 0..<3 {
            let draft=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:[0.5,0.85,0.5]),title:"同款椅子",position:[Double(i),0,0],heading:Double(i)*15,stagingParent:root);defer { draft.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:roomID,expectedRevision:project.document.revision));ids.insert(draft.record.id);objectIDs.insert(draft.addedObject.id)
        }
        XCTAssertEqual(ids.count,3);XCTAssertEqual(objectIDs.count,3);XCTAssertEqual(project.document.revision,initialRevision+3)
        let saved=try hashes(project.directory),cancelled=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.desk,palette:.warmNeutral,dimensions:[1,0.8,0.5]),title:"取消的桌子",position:[0,0,1],heading:0,stagingParent:root)
        cancelled.discard();XCTAssertEqual(try hashes(project.directory),saved)
        let reopened=WholeHomeStore(directory:project.directory);XCTAssertEqual(reopened.room(roomID)?.furnitureModels?.count,3);XCTAssertEqual(reopened.room(roomID)?.furniturePlacements?.count,3)
        XCTAssertEqual(try hashes(project.roomDirectory(project.document.rooms[0])),sourceBefore)
    }
    @MainActor func testStaleContinuationCannotAdoptAnotherWindowsRevisionOrDuplicateModel() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("RoomWorkflowStale-"+UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        _=try ManualRoomDefinition(name:"来源",height:2.79).buildDraft(in:root.appendingPathComponent("source"))
        let scene=SceneStore(directory:root.appendingPathComponent("source")),project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"来源"))
        let id=project.document.rooms[0].id,other=WholeHomeStore(directory:project.directory),old=other.document.revision
        let first=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:[0.5,0.85,0.5]),title:"椅子",position:[0,0,0],heading:0,stagingParent:root);defer { first.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(first,roomID:id,expectedRevision:project.document.revision))
        let second=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:[0.5,0.85,0.5]),title:"另一件",position:[1,0,0],heading:0,stagingParent:root);defer { second.discard() }
        let before=try hashes(project.directory);XCTAssertFalse(other.saveFurnitureAddition(second,roomID:id,expectedRevision:old));XCTAssertEqual(try hashes(project.directory),before)
        XCTAssertFalse(project.saveFurnitureAddition(first,roomID:id,expectedRevision:project.document.revision));XCTAssertEqual(try hashes(project.directory),before)
    }
}

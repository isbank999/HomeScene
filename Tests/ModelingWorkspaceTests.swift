import XCTest

final class ModelingWorkspaceTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("Workspace-"+UUID().uuidString) }
    private func assets(_ model:String,_ scan:String)->SceneAssetDigests { try! JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:["model":model,"scan":scan])) }
    private func fixture()->(HomeRoomRecord,SceneDocument,FurnitureModelRecord) {
        let digest=String(repeating:"a",count:64),modelDigest=String(repeating:"b",count:64)
        var scene=SceneDocument();scene.assets = assets(modelDigest,digest)
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0.5,0,1])
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[3,2.79,0.1],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,1.395,0,1])
        scene.catalog = .init(sceneID:scene.id,modelDigest:modelDigest,scanDigest:digest,objects:[object,wall])
        XCTAssertTrue(scene.catalog!.isValid)
        let model=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:modelDigest,sourceDimensions:[1,1,1],imageCount:0,createdAt:Date())
        let room=HomeRoomRecord(id:UUID(),sceneID:scene.id,folder:UUID(),name:"客厅",furnitureModels:[model])
        return (room,scene,model)
    }
    private func hashes(_ directory:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:directory.path) { let u=directory.appendingPathComponent(name);if try u.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[name]=try SceneAssetDigests.hash(u) } };return result
    }
    func testExactPlacedModelDoesNotMarkAlternateVersionPlaced() {
        var (room,scene,model)=fixture();var alternate=model;alternate = .init(id:UUID(),objectID:model.objectID,sourceScanDigest:model.sourceScanDigest,title:"备用椅子",issue:.detail,digest:model.digest,sourceDimensions:model.sourceDimensions,imageCount:0,createdAt:Date())
        room.furnitureModels?.append(alternate);room.furniturePlacements=[.init(objectID:model.objectID,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:0,y:0,z:0,heading:0,scale:1)]
        XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.placed)
        XCTAssertEqual(WorkspaceModelState.state(alternate,room:room,scene:scene),.unplaced)
        room.furniturePlacements=[];XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.unplaced)
        room.furniturePlacements=[.init(objectID:model.objectID,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:0,y:0,z:0,heading:0,scale:.nan)]
        XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.unplaced)
    }
    func testOldScanAndMissingObjectRemainHistoricalEvenWithPlacement() {
        var (room,scene,model)=fixture();room.furniturePlacements=[.init(objectID:model.objectID,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:0,y:0,z:0,heading:0,scale:1)]
        scene.assets = assets(model.digest,String(repeating:"c",count:64))
        XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.historical)
        (_,scene,_)=fixture();XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.historical)
    }
    func testIndependentAddedObjectAndOtherRoomIdentity() {
        var (room,scene,model)=fixture();let object=scene.catalog!.objects[0]
        scene.catalog = .init(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:scene.catalog!.objects.filter { $0.kind == .wall })
        room.addedObjects=[.init(object:object,sourceScanDigest:model.sourceScanDigest)]
        XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.unplaced)
        scene.id=UUID();XCTAssertEqual(WorkspaceModelState.state(model,room:room,scene:scene),.historical)
    }
    func testCurrentSnapshotComparisonIncludesCoordinatesAndAppearanceReview() {
        let (room,scene,_)=fixture(),summary=WorkspaceRoomSummary(room:room,scene:scene,problem:nil)
        XCTAssertTrue(summary.matchesCurrent(scene));var changed=scene;changed.review = .init(uniformHeight:2.79)
        XCTAssertFalse(summary.matchesCurrent(changed));changed=scene;changed.id=UUID();XCTAssertFalse(summary.matchesCurrent(changed))
    }
    func testAttentionDistinguishesOptionalDimensionsAndPendingPositions() {
        let (room,raw,_)=fixture();var scene=raw;scene.review = .init(structureChecked:true,acceptedAt:Date())
        var summary=WorkspaceRoomSummary(room:room,scene:scene,problem:nil)
        XCTAssertFalse(summary.needsAttention);XCTAssertEqual(summary.states[.unplaced],1)
        scene.points=[.init(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0,positionNeedsReview:true)]
        summary = .init(room:room,scene:scene,problem:nil);XCTAssertTrue(summary.needsAttention);XCTAssertEqual(summary.pendingPositions,1)
        XCTAssertTrue(WorkspaceRoomSummary(room:room,scene:nil,problem:"missing").needsAttention)
    }
    func testSearchIncludesModelsWithoutChangingOrderOrIdentity() {
        let (room,scene,_)=fixture(),a=WorkspaceRoomSummary(room:room,scene:scene,problem:nil)
        var second=room;second.name="书房";let b=WorkspaceRoomSummary(room:second,scene:nil,problem:"missing")
        XCTAssertEqual(WorkspaceInventory.filtered([a,b],search:"  椅子 ",attentionOnly:false).count,2)
        XCTAssertEqual(WorkspaceInventory.filtered([a,b],search:"书房",attentionOnly:true).map(\.room.name),["书房"])
        XCTAssertTrue(WorkspaceInventory.filtered([a,b],search:"不存在",attentionOnly:false).isEmpty)
    }
    func testMissingSnapshotReadNeverCreatesFolders() {
        let directory=root();let (room,_,_)=fixture();let summary=WorkspaceInventory.load(room:room,directory:directory)
        XCTAssertNotNil(summary.problem);XCTAssertNil(summary.scene);XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
    }
    @MainActor func testNavigationSceneStoreDoesNotCreateMissingDirectory() {
        let directory=root();let store=SceneStore(directory:directory,createDirectory:false)
        XCTAssertNil(store.modelURL);XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
    }
    @MainActor func testReadOnlyInventoryValidSnapshotMissingFileAndWrongIdentity() throws {
        let directory=root();defer { try? FileManager.default.removeItem(at:directory) }
        _=try ManualRoomDefinition(name:"房间",height:2.79).buildDraft(in:directory.appendingPathComponent("source"))
        let source=SceneStore(directory:directory.appendingPathComponent("source")),project=WholeHomeStore(directory:directory.appendingPathComponent("project"));XCTAssertTrue(project.collect(source,name:"房间"))
        let room=project.document.rooms[0],before=try hashes(project.directory),summary=WorkspaceInventory.load(room:room,directory:project.directory)
        XCTAssertNil(summary.problem);XCTAssertEqual(summary.scene?.id,room.sceneID);XCTAssertEqual(try hashes(project.directory),before)
        let wrong=HomeRoomRecord(id:room.id,sceneID:UUID(),folder:room.folder,name:room.name)
        XCTAssertNotNil(WorkspaceInventory.load(room:wrong,directory:project.directory).problem)
        let file=project.roomDirectory(room).appendingPathComponent(summary.scene!.modelFile);try FileManager.default.removeItem(at:file)
        let missingBefore=try hashes(project.directory);XCTAssertNotNil(WorkspaceInventory.load(room:room,directory:project.directory).problem);XCTAssertEqual(try hashes(project.directory),missingBefore)
    }
    @MainActor func testSymlinkAndCorruptManifestRejectedWithoutRepair() throws {
        let directory=root();defer { try? FileManager.default.removeItem(at:directory) }
        let (room,_,_)=fixture(),folder=directory.appendingPathComponent("rooms/"+room.folder.uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let manifest=folder.appendingPathComponent("scene.json");try Data("not json".utf8).write(to:manifest)
        XCTAssertNotNil(WorkspaceInventory.load(room:room,directory:directory).problem)
        try FileManager.default.removeItem(at:manifest);let other=directory.appendingPathComponent("external.json");try Data("{}".utf8).write(to:other)
        try FileManager.default.createSymbolicLink(at:manifest,withDestinationURL:other)
        XCTAssertNotNil(WorkspaceInventory.load(room:room,directory:directory).problem)
        XCTAssertEqual(try Data(contentsOf:other),Data("{}".utf8));XCTAssertTrue(try manifest.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink==true)
    }
}

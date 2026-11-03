import XCTest

final class CuteHomeModelingTests:XCTestCase {
    private let scan=String(repeating:"a",count:64)
    private let model=String(repeating:"b",count:64)
    private func object(_ category:String,dimensions:[Double]=[0.6,0.9,0.7],kind:SceneObjectKind = .furniture)->SceneObject {
        .init(id:UUID(),kind:kind,category:category,dimensions:dimensions,transform:ManualPlanBuilder.matrix(x:1,y:dimensions[1]/2,z:-0.6))
    }
    private func scene(_ objects:[SceneObject])throws->(SceneDocument,HomeRoomRecord) {
        let id=UUID(),assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(model)\",\"scan\":\"\(scan)\"}".utf8))
        let catalog=SceneObjectCatalog(sceneID:id,modelDigest:model,scanDigest:scan,objects:[object("wall",dimensions:[4,2.8,0.1],kind:.wall)]+objects)
        let document=SceneDocument(id:id,assets:assets,catalog:catalog)
        return (document,.init(id:UUID(),sceneID:id,folder:UUID(),name:"客厅"))
    }
    private func record(_ object:SceneObject,digest:String?=nil)->FurnitureModelRecord {
        .init(id:UUID(),objectID:object.id,sourceScanDigest:digest ?? scan,title:"已保存家具",issue:.shape,digest:model,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date(timeIntervalSince1970:1),imported:true)
    }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("CuteHomeTest-"+UUID().uuidString) }
    @MainActor private func storedFixture(_ root:URL)throws->(WholeHomeStore,SceneDocument,HomeRoomRecord) {
        let folder=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"客厅").buildDraft(in:folder)
        let store=SceneStore(directory:folder),scanURL=folder.appendingPathComponent(store.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scanURL)) as? [String:Any])
        let objects=[object("chair"),object("sofa",dimensions:[2,0.9,0.8])]
        raw["objects"]=objects.map { ["identifier":$0.id.uuidString,"category":[$0.category:[:]],"dimensions":$0.dimensions,"transform":$0.transform] as [String:Any] }
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scanURL)
        try store.installScan(modelFile:store.document.modelFile,geometry:store.document.geometry)
        var current=store.document
        current.points=[BindingPoint(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0.3,y:1.4,z:-0.2)]
        XCTAssertTrue(store.commit(current))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(store,name:"客厅"))
        return (project,store.document,project.document.rooms[0])
    }
    func testRecognizedScanObjectsBecomeDeterministicSoftWarmRecipes()throws {
        let objects=[object("chair"),object("sofa"),object("table"),object("bed"),object("storage"),object("shelf")]
        let (document,room)=try scene(objects),plan=CuteHomePlan.prepare(scene:document,room:room),again=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertEqual(plan.selections.map(\.objectID),objects.map(\.id))
        XCTAssertEqual(plan.selections.map(\.recipe.kind),[.chair,.sofa,.table,.bed,.cabinet,.shelf])
        XCTAssertEqual(plan.selections.map(\.recipe),again.selections.map(\.recipe))
        XCTAssertEqual(plan.skippedCount,0);XCTAssertEqual(plan.existingCount,0)
        for (selection,object) in zip(plan.selections,objects) {
            XCTAssertEqual(selection.recipe.dimensions,object.dimensions)
            XCTAssertEqual(selection.recipe.palette,.warmNeutral);XCTAssertEqual(selection.recipe.silhouette,.soft)
            XCTAssertNil(selection.surfaceColor)
        }
    }
    func testSavedCurrentModelsRemainProtectedEvenWhenHiddenOrUnplaced()throws {
        let objects=[object("chair"),object("table"),object("sofa")]
        var (document,room)=try scene(objects)
        room.furnitureModels=[record(objects[0]),record(objects[1])]
        // No placements: these models may have intentionally been hidden.
        room.furniturePlacements=nil
        let plan=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertEqual(plan.selections.map(\.objectID),[objects[2].id]);XCTAssertEqual(plan.existingCount,2);XCTAssertEqual(plan.skippedCount,0)
        document.review=nil
        XCTAssertEqual(CuteHomePlan.prepare(scene:document,room:room).selections.map(\.objectID),[objects[2].id])
    }
    func testHistoricalModelsDoNotBlockNewScanAndCurrentPlacementDoes()throws {
        let objects=[object("chair"),object("table")]
        var (document,room)=try scene(objects)
        let historical=record(objects[0],digest:String(repeating:"c",count:64)),current=record(objects[1])
        room.furnitureModels=[historical]
        room.furniturePlacements=[FurniturePlacement(objectID:objects[1].id,modelID:current.id,sourceScanDigest:scan,x:1,y:0,z:0,heading:0,scale:1)]
        let plan=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertEqual(plan.selections.map(\.objectID),[objects[0].id]);XCTAssertEqual(plan.existingCount,1)
        document.review=nil;XCTAssertEqual(plan.skippedCount,0)
    }
    func testUnsupportedAndUnusableDimensionsStayInOriginalScan()throws {
        let objects=[object("chair"),object("toilet"),object("television"),object("chair",dimensions:[0,0.9,0.7]),object("table",dimensions:[21,0.8,1])]
        let (document,room)=try scene(objects),encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let before=try encoder.encode(document),plan=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertEqual(plan.selections.map(\.objectID),[objects[0].id]);XCTAssertEqual(plan.skippedCount,4);XCTAssertEqual(plan.existingCount,0)
        XCTAssertEqual(try encoder.encode(document),before)
    }
    func testAutomaticGenerationDoesNotRequireMeasurementAcceptance()throws {
        let (document,room)=try scene([object("chair")])
        XCTAssertNil(document.review);XCTAssertNil(document.geometry)
        XCTAssertEqual(CuteHomePlan.prepare(scene:document,room:room).selections.count,1)
    }
    func testAddedObjectsAndUnrelatedRoomAreNotAutomaticallyModeled()throws {
        let scanned=object("chair"),added=object("floorLamp")
        var (document,room)=try scene([scanned]);room.addedObjects=[AddedRoomObject(object:added,sourceScanDigest:scan)]
        XCTAssertEqual(CuteHomePlan.prepare(scene:document,room:room).selections.map(\.objectID),[scanned.id])
        document.id=UUID();let invalid=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertTrue(invalid.selections.isEmpty);XCTAssertEqual(invalid.skippedCount,1)
    }
    func testInvalidIdentityDigestAndSceneNeverProduceAssets()throws {
        let (document,room)=try scene([object("chair")])
        var wrongRoom=room
        wrongRoom=HomeRoomRecord(id:wrongRoom.id,sceneID:UUID(),folder:wrongRoom.folder,name:wrongRoom.name)
        XCTAssertTrue(CuteHomePlan.prepare(scene:document,room:wrongRoom).selections.isEmpty)
        var changed=document;changed.catalog=SceneObjectCatalog(sceneID:document.id,modelDigest:model,scanDigest:String(repeating:"c",count:64),objects:document.catalog!.objects)
        XCTAssertTrue(CuteHomePlan.prepare(scene:changed,room:room).selections.isEmpty)
        changed=document;changed.schemaVersion=999
        XCTAssertTrue(CuteHomePlan.prepare(scene:changed,room:room).selections.isEmpty)
    }
    func testAutomaticBatchIsBoundedAndReportsRemainingObjects()throws {
        let objects=(0..<102).map { _ in object("chair") },(document,room)=try scene(objects),plan=CuteHomePlan.prepare(scene:document,room:room)
        XCTAssertEqual(plan.selections.count,100);XCTAssertEqual(plan.skippedCount,2)
        XCTAssertEqual(plan.selections.map(\.objectID),Array(objects.prefix(100)).map(\.id))
    }
    @MainActor func testOneCommitSavesCuteModelsAndStyleWithoutRewritingSourceOrBindings()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,document,room)=try storedFixture(root),folder=project.roomDirectory(room)
        let names=["scene.json",document.modelFile,document.modelFile+".json"],before=try names.map { try Data(contentsOf:folder.appendingPathComponent($0)) }
        let plan=CuteHomePlan.prepare(scene:document,room:room),revision=project.document.revision
        let draft=try FurnitureQuickModelDraft.prepare(scene:document,selections:plan.selections,stagingParent:root,room:room)
        defer { draft.discard() }
        XCTAssertNil(project.document.renderStyle);XCTAssertTrue(project.document.furnitureModels.isEmpty)
        XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision,renderStyle:.toonOutlined,lighting:.day),project.error ?? "")
        XCTAssertEqual(project.document.revision,revision+1);XCTAssertEqual(project.document.renderStyle,.toonOutlined);XCTAssertEqual(project.document.presentationLighting,.day)
        XCTAssertEqual(project.document.furnitureModels.count,2)
        XCTAssertEqual(try names.map { try Data(contentsOf:folder.appendingPathComponent($0)) },before)
        let reopened=WholeHomeStore(directory:project.directory)
        XCTAssertEqual(reopened.document.renderStyle,.toonOutlined);XCTAssertEqual(reopened.document.presentationLighting,.day);XCTAssertEqual(reopened.document.revision,revision+1)
        XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,draft.entries.map(\.placement))
        let source=SceneStore(directory:folder)
        XCTAssertEqual(source.document.points,document.points)
        XCTAssertEqual(CuteHomePlan.prepare(scene:source.document,room:reopened.document.rooms[0]).existingCount,2)
    }
    @MainActor func testFailedStaleSaveCannotPublishStyleOrModels()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,document,room)=try storedFixture(root),plan=CuteHomePlan.prepare(scene:document,room:room),revision=project.document.revision
        let draft=try FurnitureQuickModelDraft.prepare(scene:document,selections:plan.selections,stagingParent:root,room:room)
        defer { draft.discard() }
        XCTAssertTrue(project.saveRenderStyle(.softCartoon,expectedRevision:revision))
        let bytes=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision,renderStyle:.toonOutlined))
        XCTAssertEqual(project.document.renderStyle,.softCartoon);XCTAssertTrue(project.document.furnitureModels.isEmpty)
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),bytes)
    }
    @MainActor func testOptionalStylePreservesExistingAndExplicitOriginalClearsIt()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for clear in [false,true] {
            let (project,document,room)=try storedFixture(root.appendingPathComponent(clear ? "clear":"keep")),plan=CuteHomePlan.prepare(scene:document,room:room)
            XCTAssertTrue(project.saveRenderStyle(.toonOutlined,expectedRevision:project.document.revision))
            let draft=try FurnitureQuickModelDraft.prepare(scene:document,selections:plan.selections,stagingParent:root,room:room)
            defer { draft.discard() }
            XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:project.document.revision,renderStyle:clear ? .original:nil))
            XCTAssertEqual(project.document.renderStyle,clear ? nil:.toonOutlined)
        }
    }
}

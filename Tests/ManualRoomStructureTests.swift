import XCTest
import ImageIO
import UniformTypeIdentifiers

final class ManualRoomStructureTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("ManualEdit-"+UUID().uuidString) }
    private func bytes<T:Encodable>(_ v:T)throws->Data { try ManualRoomEditSource.fingerprint(v) }
    private func files(_ root:URL)throws->[String:String] {
        var values:[String:String]=[:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) { let u=root.appendingPathComponent(name);if (try FileManager.default.attributesOfItem(atPath:u.path))[.type] as? FileAttributeType == .typeRegular { values[name]=try SceneAssetDigests.hash(u) } };return values
    }
    private func jpeg()throws->Data {
        let c=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)),data=NSMutableData()
        let out=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil));CGImageDestinationAddImage(out,try XCTUnwrap(c.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(out));return data as Data
    }
    @MainActor private func fixture(_ root:URL,legacy:Bool=false)throws->(WholeHomeStore,UUID) {
        let source=root.appendingPathComponent("source");var plan=ManualRoomPlan.lShape()
        plan.openings=[try XCTUnwrap(plan.newOpening(kind:.door,wallID:plan.vertices[0].id,height:2.79))]
        _=try ManualRoomDefinition(name:"原房间",height:2.79,plan:legacy ? nil:plan).buildDraft(in:source)
        let scene=SceneStore(directory:source);scene.setStructureChecked(true);XCTAssertTrue(scene.acceptScan())
        var d=scene.document;d.review?.uniformHeight=2.79;d.points=[.init(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:1,z:0)]
        let floor=try XCTUnwrap(d.catalog?.objects.first { $0.kind == .floor });d.appearance?.overrides=[.init(objectID:floor.id,tintHex:"#BB9977",material:.oak,texture:.init(pattern:.woodPlanks,repeatMeters:0.3,rotationDegrees:35))]
        XCTAssertTrue(scene.commit(d));d=scene.document
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"原房间"));let id=project.document.rooms[0].id
        for (i,kind) in [FurnitureCatalogKind.chair,.floorLamp].enumerated() {
            let value=try FurnitureAdditionDraft.prepare(scene:d,recipe:.init(kind:kind,palette:.naturalWood,dimensions:kind.defaultDimensions),title:kind.title,position:[Double(i)-0.5,0,0],heading:12.3,stagingParent:root);defer { value.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(value,roomID:id,expectedRevision:project.document.revision))
        }
        var next=project.document;next.rooms[0].furniturePlacements?[0].surfaceColor = .init(hex:"#AABBCC");next.rooms[0].furniturePlacements?[0].shapeCorrection = .init(tiltX:5,width:1.1)
        let m=next.rooms[0].furnitureModels![1],control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),context=UUID().uuidString
        next.rooms[0].lampBindings=[.init(objectID:m.objectID,sourceScanDigest:m.sourceScanDigest,control:control,localControls:[context:control],circuitApprovals:[context:control])]
        next.layout = .init(poses:[.init(roomID:id,sourceScanDigest:d.assets!.scan,x:2,y:0,z:3,heading:12.3)])
        XCTAssertTrue(project.commit(next));XCTAssertTrue(project.addPhoto(try jpeg(),roomID:id,objectID:m.objectID,note:"家具实物"));return (project,id)
    }
    private func definition(_ s:ManualRoomEditSource,height:Double?=nil,plan:ManualRoomPlan?=nil,name:String?=nil)->ManualRoomDefinition {
        let p=plan ?? s.plan;return .init(name:name ?? s.room.name,width:p.width,depth:p.depth,height:height ?? s.scene.origin!.height+0.1,reference:s.scene.origin?.reference,plan:p)
    }
    @MainActor func testCaptureAndPreviewCancelAreReadOnly()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r);let before=try files(p.directory)
        let s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r)
        XCTAssertEqual(try files(p.directory),before);XCTAssertEqual(d.document.id,s.scene.id);XCTAssertNil(d.document.review?.acceptedAt);d.discard();XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testPreservesModelSettingsMappingsTexturesAndMarksPointsBeforeCommit()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        XCTAssertTrue(d.geometryChanged);XCTAssertEqual(d.room.id,s.room.id);XCTAssertEqual(d.room.sceneID,s.room.sceneID)
        XCTAssertEqual(d.room.furnitureModels?.map(\.id),s.room.furnitureModels?.map(\.id));XCTAssertEqual(d.room.furnitureModels?.map(\.digest),s.room.furnitureModels?.map(\.digest))
        XCTAssertEqual(d.room.furniturePlacements?.map(\.shapeCorrection),s.room.furniturePlacements?.map(\.shapeCorrection));XCTAssertEqual(d.room.furniturePlacements?.map(\.surfaceColor),s.room.furniturePlacements?.map(\.surfaceColor))
        XCTAssertEqual(d.room.lampBindings?.first?.localControls,s.room.lampBindings?.first?.localControls);XCTAssertEqual(d.room.lampBindings?.first?.circuitApprovals,s.room.lampBindings?.first?.circuitApprovals)
        XCTAssertEqual(d.document.appearance?.overrides,s.scene.appearance?.overrides);XCTAssertEqual(d.document.points.first?.control,s.scene.points.first?.control);XCTAssertEqual(d.document.points.first?.positionNeedsReview,true)
        XCTAssertEqual(d.document.previousScanReview?.uniformHeight,2.79);XCTAssertNil(d.document.review?.uniformHeight)
        XCTAssertTrue(d.room.validAddedObjects(in:d.document));XCTAssertTrue(d.room.validLampBindings(in:d.document));XCTAssertEqual(FurnitureRenderItem.items(room:d.room,document:d.document,directory:p.directory).count,2)
    }
    @MainActor func testExplicitSaveKeepsOldFolderBacksUpExactProjectAndReopens()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),before=try files(p.directory)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
        XCTAssertEqual(p.document.revision,s.project.revision+1);XCTAssertNotEqual(p.room(id)?.folder,s.room.folder)
        let old=p.directory.appendingPathComponent("rooms/"+s.room.folder.uuidString);XCTAssertTrue(FileManager.default.fileExists(atPath:old.path))
        for (file,digest) in before where file != "project.json" { XCTAssertEqual(try SceneAssetDigests.hash(p.directory.appendingPathComponent(file)),digest) }
        let latest=try String(contentsOf:p.directory.appendingPathComponent(".saved-projects/latest.txt"));XCTAssertEqual(try Data(contentsOf:p.directory.appendingPathComponent(".saved-projects/"+latest+".json")),s.projectData)
        let reopened=WholeHomeStore(directory:p.directory),room=try XCTUnwrap(reopened.room(id)),scene=SceneStore(directory:reopened.roomDirectory(room),createDirectory:false)
        XCTAssertEqual(scene.document.id,s.scene.id);XCTAssertNotNil(scene.document.review?.acceptedAt);XCTAssertTrue(scene.document.resolvedPoints(contextID:UUID().uuidString).isEmpty);XCTAssertEqual(try XCTUnwrap(scene.document.origin?.height),2.89,accuracy:0.000001)
        XCTAssertEqual(reopened.document.layout,s.project.layout);XCTAssertNotEqual(reopened.document.layout?.poses[0].sourceScanDigest,scene.document.assets?.scan)
    }
    @MainActor func testUnconfirmedSaveDoesNotCreateBackupOrChangeFiles()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        let before=try files(p.directory);XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:false));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testProjectChangeAndOtherWindowRejectWithoutChangingNewerData()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        let other=WholeHomeStore(directory:p.directory);var next=other.document;next.rooms[0].name="别处更新";XCTAssertTrue(other.commit(next));let before=try files(p.directory)
        XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testSourceResourceChangesReject()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        let model=p.furnitureURL(s.room.furnitureModels![0]);var data=try Data(contentsOf:model);data.append(0);try data.write(to:model)
        let before=try files(p.directory);XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testCorruptPreparedModelRejectsWithoutProjectWrites()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        try Data("damaged".utf8).write(to:d.directory.appendingPathComponent(d.document.modelFile));let before=try files(p.directory)
        XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testLegacyConversionPreservesWallAndFloorIDs()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r,legacy:true),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory)
        XCTAssertTrue(s.legacyRectangle);XCTAssertEqual(s.plan.vertices.map(\.id),s.scene.catalog?.objects.filter { $0.kind == .wall }.map(\.id))
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() };XCTAssertEqual(d.document.schemaVersion,3);XCTAssertEqual(d.document.origin?.plan?.floorID,s.plan.floorID)
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
    }
    @MainActor func testUnchangedAndInvalidPlansDoNotCreatePersistentDrafts()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),before=try files(p.directory)
        XCTAssertThrowsError(try ManualRoomStructureDraft.prepare(source:s,definition:definition(s,height:s.scene.origin!.height),stagingParent:r))
        var bad=s.plan;bad.vertices[0].x = .nan;XCTAssertThrowsError(try ManualRoomStructureDraft.prepare(source:s,definition:definition(s,plan:bad),stagingParent:r));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testNameOnlyRetainsMeasurementsAndDoesNotFlagCoordinates()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s,height:s.scene.origin!.height,name:"改名"),stagingParent:r);defer { d.discard() }
        XCTAssertFalse(d.geometryChanged);XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
        let scene=SceneStore(directory:p.roomDirectory(p.room(id)!),createDirectory:false);XCTAssertEqual(scene.document.review?.uniformHeight,2.79);XCTAssertNotEqual(scene.document.points[0].positionNeedsReview,true)
    }
    @MainActor func testOutsideCentersWarnWithoutAutomaticallyMovingFurniture()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory)
        var plan=s.plan;for i in plan.vertices.indices { plan.vertices[i].x += 10 }
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s,plan:plan),stagingParent:r);defer { d.discard() }
        XCTAssertEqual(d.outsideObjectIDs.count,2);XCTAssertEqual(d.room.furniturePlacements?.map(\.x),s.room.furniturePlacements?.map(\.x))
    }
    @MainActor func testBackupDirectorySymlinkRejectsWithoutTouchingOutsideTarget()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        let outside=r.appendingPathComponent("outside");try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true);try FileManager.default.createSymbolicLink(at:p.directory.appendingPathComponent(".saved-projects"),withDestinationURL:outside)
        let before=try files(p.directory);XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before);XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:outside.path).isEmpty)
    }
    @MainActor func testFullProjectBackupCanBePreviewedAndCancelledAfterUpdate()async throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "");let before=try bytes(p.document)
        await p.preparePreviousProject(contextID:nil);let old=try XCTUnwrap(p.pendingProjectImport);XCTAssertEqual(old.document.rooms.first?.furnitureModels?.map(\.sourceScanDigest),s.room.furnitureModels?.map(\.sourceScanDigest));p.discardProjectImport();XCTAssertEqual(try bytes(p.document),before)
    }
    @MainActor func testSameRevisionManifestChangeIsRejectedByContentFingerprint()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source),stagingParent:r);defer { d.discard() }
        var changed=p.document;changed.rooms[0].name="未推进修订的外部修改";try JSONEncoder().encode(changed).write(to:p.directory.appendingPathComponent("project.json"),options:.atomic)
        let before=try files(p.directory);XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testHistoricalModelStaysHistoricalWhileCurrentModelsFollowStructure()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r);var next=p.document;let current=next.rooms[0].furnitureModels![0]
        let old=FurnitureModelRecord(id:UUID(),objectID:current.objectID,sourceScanDigest:String(repeating:"c",count:64),title:"旧模型",issue:.shape,digest:current.digest,sourceDimensions:current.sourceDimensions,imageCount:0,createdAt:Date())
        try FileManager.default.copyItem(at:p.furnitureURL(current),to:p.furnitureURL(old));next.rooms[0].furnitureModels?.append(old);XCTAssertTrue(p.commit(next))
        let source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source),stagingParent:r);defer { d.discard() }
        XCTAssertEqual(d.room.furnitureModels?.last,old);XCTAssertEqual(FurnitureRenderItem.items(room:d.room,document:d.document,directory:p.directory).count,2)
        XCTAssertEqual(WorkspaceModelState.state(old,room:d.room,scene:d.document),.historical)
    }
    @MainActor func testRemovedWallAppearanceAndPhotoRemainWithoutRemapping()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),room=p.room(id)!,scene=SceneStore(directory:p.roomDirectory(room),createDirectory:false),wall=scene.document.origin!.plan!.vertices[0].id
        XCTAssertTrue(scene.saveAppearance(.init(objectID:wall,tintHex:"#223344",material:.walnut)))
        XCTAssertTrue(p.addPhoto(try jpeg(),roomID:id,objectID:wall,note:"被移除的墙"))
        let source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory);var plan=source.plan;plan.vertices.removeFirst();plan.openings.removeAll { $0.wallID==wall }
        let d=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source,plan:plan),stagingParent:r);defer { d.discard() }
        XCTAssertEqual(d.orphanAppearanceCount,1);XCTAssertEqual(d.room.photos.last?.objectID,wall);XCTAssertNil(d.room.object(id:wall,in:d.document));XCTAssertEqual(d.document.orphanedAppearance.first?.objectID,wall)
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
    }
    @MainActor func testUnsupportedSourceAndMissingFolderNeverCreateRoomData()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),room=p.room(id)!,scene=SceneStore(directory:p.roomDirectory(room),createDirectory:false)
        var doc=scene.document;doc.origin=nil;XCTAssertTrue(scene.commit(doc));let before=try files(p.directory)
        XCTAssertThrowsError(try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory));XCTAssertEqual(try files(p.directory),before)
        let missing=r.appendingPathComponent("absent");XCTAssertThrowsError(try ManualRoomEditSource(project:p.document,roomID:id,directory:missing));XCTAssertFalse(FileManager.default.fileExists(atPath:missing.path))
    }
    @MainActor func testDanglingBackupPointerIsRejectedAndNotReplaced()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory),d=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source),stagingParent:r);defer { d.discard() }
        let history=p.directory.appendingPathComponent(".saved-projects"),pointer=history.appendingPathComponent("latest.txt"),missing=r.appendingPathComponent("never-created")
        try FileManager.default.createDirectory(at:history,withIntermediateDirectories:false);try FileManager.default.createSymbolicLink(at:pointer,withDestinationURL:missing)
        let before=try files(p.directory);XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),before)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:pointer.path))[.type] as? FileAttributeType,.typeSymbolicLink);XCTAssertFalse(FileManager.default.fileExists(atPath:missing.path))
    }
}

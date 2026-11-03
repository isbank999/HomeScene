import XCTest
import ImageIO
import UniformTypeIdentifiers
import RealityKit

final class FloorPlanTracingTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("PlanTrace-"+UUID().uuidString) }
    private func reference()throws->FloorPlanReference {
        let c=try XCTUnwrap(CGContext(data:nil,width:900,height:600,bitsPerComponent:8,bytesPerRow:3600,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(CGRect(x:0,y:0,width:900,height:600))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil));CGImageDestinationAddImage(destination,try XCTUnwrap(c.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        return .init(name:"图纸.jpg",jpeg:data as Data)
    }
    private func calibrated(_ reference:FloorPlanReference)throws->FloorPlanTraceDraft {
        var d=FloorPlanTraceDraft(reference:reference,plan:.rectangle());try d.markRuler(.init(u:0.2,v:0.2));try d.markRuler(.init(u:0.8,v:0.2));try d.calibrate(meters:6,width:900,height:600);return d
    }
    private func traced()throws->(FloorPlanReference,FloorPlanTraceDraft,ManualRoomPlan) {
        var ref=try reference(),draft=try calibrated(ref)
        for (u,v) in [(0.2,0.2),(0.8,0.2),(0.8,0.65),(0.5,0.65),(0.5,0.8),(0.2,0.8)] { try draft.add(.init(u:u,v:v)) }
        try draft.close(width:900,height:600,roomHeight:2.8);ref.calibration=draft.state.calibration
        return (ref,draft,try draft.plan(width:900,height:600,roomHeight:2.8))
    }
    func testCalibrationUsesPixelAspectAndKnownDistanceInAnyDirection()throws {
        for (a,b) in [(FloorPlanImagePoint(u:0.1,v:0.2),FloorPlanImagePoint(u:0.8,v:0.2)),(.init(u:0.4,v:0.1),.init(u:0.4,v:0.8)),(.init(u:0.1,v:0.2),.init(u:0.8,v:0.7))] {
            let c=FloorPlanCalibration(start:a,end:b,meters:5.23),x=try c.world(a,width:900,height:600),y=try c.world(b,width:900,height:600)
            XCTAssertEqual(hypot(x.x-y.x,x.z-y.z),5.23,accuracy:1e-10)
            let roundtrip=try c.image(x,width:900,height:600);XCTAssertEqual(roundtrip.id,a.id);XCTAssertEqual(roundtrip.u,a.u,accuracy:1e-12);XCTAssertEqual(roundtrip.v,a.v,accuracy:1e-12)
        }
    }
    func testCalibrationRejectsInvalidAnchorsLengthsVersionsAndOversizedMap()throws {
        let a=FloorPlanImagePoint(u:0.2,v:0.2),b=FloorPlanImagePoint(u:0.8,v:0.2)
        for length in [Double.nan,.infinity,0,0.24,50.1] { XCTAssertThrowsError(try FloorPlanCalibration(start:a,end:b,meters:length).metersPerPixel(width:900,height:600)) }
        for p in [FloorPlanImagePoint(u:-0.1,v:0.5),.init(u:.nan,v:0.5),a] { XCTAssertThrowsError(try FloorPlanCalibration(start:a,end:p,meters:5).metersPerPixel(width:900,height:600)) }
        var future=FloorPlanCalibration(start:a,end:b,meters:5);future.version=2;XCTAssertThrowsError(try future.metersPerPixel(width:900,height:600))
        XCTAssertThrowsError(try FloorPlanCalibration(start:a,end:.init(u:0.201,v:0.2),meters:5).metersPerPixel(width:900,height:600))
        XCTAssertThrowsError(try FloorPlanCalibration(start:a,end:.init(u:0.21,v:0.2),meters:50).metersPerPixel(width:900,height:600))
    }
    func testViewportRejectsLetterboxAndKeepsExactNormalizedPointThroughZoomAndPan()throws {
        let p=FloorPlanImagePoint(u:0.31,v:0.73)
        for (w,h) in [(720.0,420.0),(300,600),(1000,250)] { for zoom in [1.0,3.5,6] {
            let v=FloorPlanViewport(imageWidth:900,imageHeight:600,viewWidth:w,viewHeight:h,zoom:zoom,panX:23,panY:-35),screen=try XCTUnwrap(v.screen(p)),back=try XCTUnwrap(v.image(x:screen.0,y:screen.1))
            XCTAssertEqual(back.u,p.u,accuracy:1e-12);XCTAssertEqual(back.v,p.v,accuracy:1e-12)
        } }
        let letterbox=FloorPlanViewport(imageWidth:900,imageHeight:600,viewWidth:300,viewHeight:600)
        XCTAssertNil(letterbox.image(x:150,y:10));XCTAssertNotNil(letterbox.image(x:150,y:300))
        XCTAssertNil(FloorPlanViewport(imageWidth:0,imageHeight:600,viewWidth:300,viewHeight:600).scale)
        XCTAssertNil(FloorPlanViewport(imageWidth:900,imageHeight:600,viewWidth:300,viewHeight:600,zoom:7).scale)
    }
    func testNewTraceStartsEmptyAndCannotGuessOrCloseWithoutCalibration()throws {
        let ref=try reference();var d=FloorPlanTraceDraft(reference:ref,plan:.rectangle())
        XCTAssertTrue(d.state.corners.isEmpty);XCTAssertNil(d.state.calibration);XCTAssertFalse(d.state.closed)
        XCTAssertThrowsError(try d.add(.init(u:0.2,v:0.2)));XCTAssertThrowsError(try d.plan(width:900,height:600,roomHeight:2.8))
        XCTAssertThrowsError(try d.calibrate(meters:4,width:900,height:600))
    }
    func testConcaveTraceClosesWithoutConvexHullAndPreservesFloorAndCornerIDs()throws {
        let (_,d,p)=try traced();XCTAssertEqual(p.vertices.count,6);XCTAssertEqual(p.width,6,accuracy:1e-10);XCTAssertEqual(p.depth,4,accuracy:1e-10)
        XCTAssertEqual(abs(p.signedArea),21,accuracy:1e-9);XCTAssertEqual(p.vertices.map(\.id),d.state.corners.map(\.id));XCTAssertEqual(p.floorID,d.floorID)
        XCTAssertFalse(p.contains(x:2,z:1.5));XCTAssertTrue(p.contains(x:-2,z:1.5))
    }
    func testThirdRulerTapAndRulerDraggingInvalidateScaleWithoutDroppingOutline()throws {
        let (_,initial,p)=try traced();var d=initial
        try d.markRuler(.init(u:0.1,v:0.1));XCTAssertEqual(d.state.ruler.count,1);XCTAssertNil(d.state.calibration);XCTAssertEqual(d.state.corners,initial.state.corners)
        d.undo();XCTAssertEqual(try d.plan(width:900,height:600,roomHeight:2.8),p)
        try d.move(d.state.ruler[0].id,to:.init(u:0.15,v:0.15));XCTAssertNil(d.state.calibration);XCTAssertEqual(d.state.corners,initial.state.corners)
        XCTAssertThrowsError(try d.plan(width:900,height:600,roomHeight:2.8));d.undo();XCTAssertEqual(d.state,initial.state)
    }
    func testWrongOrderAndTooShortWallRejectWithoutSettingClosed()throws {
        var d=try calibrated(reference())
        for (u,v) in [(0.2,0.2),(0.8,0.8),(0.8,0.2),(0.2,0.8)] { try d.add(.init(u:u,v:v)) }
        XCTAssertThrowsError(try d.close(width:900,height:600,roomHeight:2.8));XCTAssertFalse(d.state.closed)
        d.clearOutline();for (u,v) in [(0.2,0.2),(0.201,0.2),(0.8,0.8),(0.2,0.8)] { try d.add(.init(u:u,v:v)) }
        XCTAssertThrowsError(try d.close(width:900,height:600,roomHeight:2.8));XCTAssertFalse(d.state.closed)
    }
    func testDraftRejectsDuplicatesTooManyAndClosedAppendButCanReopen()throws {
        var d=try calibrated(reference());let p=FloorPlanImagePoint(u:0.2,v:0.2);try d.add(p)
        XCTAssertThrowsError(try d.add(p));XCTAssertThrowsError(try d.add(.init(u:0.2,v:0.2)))
        for i in 1..<24 { try d.add(.init(u:0.2+Double(i)/100,v:0.8)) };XCTAssertThrowsError(try d.add(.init(u:0.9,v:0.9)))
        let (_,closed,_)=try traced();d=closed;XCTAssertThrowsError(try d.add(.init(u:0.1,v:0.1)));d.reopen();try d.add(.init(u:0.1,v:0.1));XCTAssertEqual(d.state.corners.count,7)
    }
    func testUndoRedoRestoresAllRulerOutlineAndOpeningStateAndIsBounded()throws {
        let (_,initial,_)=try traced();var d=initial;let before=d.state
        d.clearOutline();XCTAssertTrue(d.state.corners.isEmpty);d.undo();XCTAssertEqual(d.state,before);d.redo();XCTAssertTrue(d.state.corners.isEmpty)
        d.undo();for i in 0..<120 { try d.move(d.state.corners[0].id,to:.init(u:0.2+Double(i)/1000,v:0.2)) };for _ in 0..<120 { d.undo() };XCTAssertFalse(d.canUndo)
    }
    func testExistingCalibratedRoomReopensWithIDsAndDoorDimensionsAndRefusesSilentDeletion()throws {
        let (ref,_,initial)=try traced();var p=initial;p.openings=[try XCTUnwrap(p.newOpening(kind:.door,wallID:p.vertices[0].id,height:2.8))]
        var d=FloorPlanTraceDraft(reference:ref,plan:p);let before=d.state
        XCTAssertTrue(d.state.closed);XCTAssertEqual(try d.plan(width:900,height:600,roomHeight:2.8).openings,p.openings)
        XCTAssertThrowsError(try d.remove(p.vertices[0].id));XCTAssertThrowsError(try d.remove(p.vertices[1].id));XCTAssertEqual(d.state,before)
        try d.move(p.vertices[0].id,to:.init(u:0.18,v:0.2));XCTAssertEqual(try d.plan(width:900,height:600,roomHeight:2.8).openings,p.openings)
        d.clearOutline();XCTAssertTrue(d.state.openings.isEmpty);d.undo();XCTAssertEqual(d.state.openings,p.openings)
    }
    func testOutsideImageAndUnknownCornerDoNotMutateDraft()throws {
        let (_,initial,_)=try traced();var d=initial;let before=d.state
        XCTAssertThrowsError(try d.move(before.corners[0].id,to:.init(u:1.1,v:0.5)));XCTAssertThrowsError(try d.move(UUID(),to:.init(u:0.5,v:0.5)));XCTAssertEqual(d.state,before)
    }
    func testOptionalMetadataRoundTripsAndLegacyMissingCalibrationRemainsValid()throws {
        let old=try reference(),legacy=try JSONDecoder().decode(FloorPlanReference.self,from:JSONEncoder().encode(old));XCTAssertNil(legacy.calibration);XCTAssertTrue(legacy.isValid)
        let (ref,_,_)=try traced();XCTAssertEqual(try JSONDecoder().decode(FloorPlanReference.self,from:JSONEncoder().encode(ref)),ref)
        var invalid=ref;invalid.calibration = .init(start:.init(u:0.2,v:0.2),end:.init(u:0.21,v:0.2),meters:50);XCTAssertFalse(invalid.isValid)
    }
    @MainActor func testActualUSDZMatchesCalibratedConcavePlanAndReopens()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (ref,_,plan)=try traced(),doc=try ManualRoomDefinition(name:"描图",width:plan.width,depth:plan.depth,height:2.8,reference:ref,plan:plan).buildDraft(in:r)
        XCTAssertEqual(doc.schemaVersion,3);XCTAssertEqual(doc.origin?.reference,ref);XCTAssertEqual(SceneStore(directory:r).document.origin?.plan,plan)
        let model=try Entity.load(contentsOf:r.appendingPathComponent(doc.modelFile));XCTAssertEqual(model.visualBounds(relativeTo:nil).max.y,2.8,accuracy:0.0001)
        XCTAssertTrue(try ManualPlanBuilder.matches(plan:plan,height:2.8,catalog:doc.catalog!,geometry:doc.geometry!))
    }
    @MainActor func testScenePackageCancelConfirmAndBackupPreserveCalibrationAndOldPoints()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (ref,_,plan)=try traced(),folder=r.appendingPathComponent("new"),doc=try ManualRoomDefinition(name:"描图",width:plan.width,depth:plan.depth,height:2.8,reference:ref,plan:plan).buildDraft(in:folder)
        let package=r.appendingPathComponent("new.homescene");try ScenePackage.create(document:doc,directory:folder,output:package)
        let current=SceneStore(directory:r.appendingPathComponent("current"));let original=current.document;let files=try ScenePackage.extract(package,to:r.appendingPathComponent("import"))
        current.prepareImport(files);current.discardImport();XCTAssertEqual(current.document.id,original.id)
        current.prepareImport(files);XCTAssertTrue(current.finishImport(try XCTUnwrap(current.pendingImport)),current.error ?? "");XCTAssertEqual(current.document.origin?.reference,ref)
        XCTAssertEqual(current.document.origin?.plan,plan);XCTAssertTrue(current.document.points.isEmpty)
    }
    @MainActor func testWholeHomePackageRoundTripKeepsCalibrationImageAndPlan()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (ref,_,plan)=try traced(),folder=r.appendingPathComponent("new")
        _=try ManualRoomDefinition(name:"描图",width:plan.width,depth:plan.depth,height:2.8,reference:ref,plan:plan).buildDraft(in:folder)
        let project=WholeHomeStore(directory:r.appendingPathComponent("project"));XCTAssertTrue(project.collect(SceneStore(directory:folder),name:"描图"))
        let package=r.appendingPathComponent("home.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
        let extracted=try WholeHomePackage.extract(package,to:r.appendingPathComponent("extract")),room=extracted.project.rooms[0]
        let doc=try ScenePackage.manifest(in:r.appendingPathComponent("extract/room-"+room.id.uuidString));XCTAssertEqual(doc.origin?.reference,ref);XCTAssertEqual(doc.origin?.plan,plan)
    }
    @MainActor func testExistingRoomCalibrationOnlyEditBacksUpWithoutChangingGeometryAndRejectsDifferentImage()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (ref,_,plan)=try traced(),folder=r.appendingPathComponent("new")
        _=try ManualRoomDefinition(name:"描图",width:plan.width,depth:plan.depth,height:2.8,reference:ref,plan:plan).buildDraft(in:folder)
        let project=WholeHomeStore(directory:r.appendingPathComponent("project"));XCTAssertTrue(project.collect(SceneStore(directory:folder),name:"描图"))
        let source=try ManualRoomEditSource(project:project.document,roomID:project.document.rooms[0].id,directory:project.directory)
        var next=ref;next.calibration = .init(start:ref.calibration!.start,end:ref.calibration!.end,meters:6.1)
        let definition=ManualRoomDefinition(name:source.room.name,width:plan.width,depth:plan.depth,height:2.8,reference:next,plan:plan)
        let draft=try ManualRoomStructureDraft.prepare(source:source,definition:definition,stagingParent:r);defer { draft.discard() }
        XCTAssertFalse(draft.geometryChanged);XCTAssertEqual(draft.document.assets?.scan,source.scene.assets?.scan);XCTAssertEqual(draft.document.origin?.reference,next)
        XCTAssertTrue(project.saveManualRoomStructure(draft,confirmed:true),project.error ?? "")
        let reopen=try ManualRoomEditSource(project:project.document,roomID:source.room.id,directory:project.directory);XCTAssertEqual(reopen.scene.origin?.reference,next)
        var other=next;other=FloorPlanReference(name:"另一个名字",jpeg:other.jpeg,calibration:other.calibration)
        XCTAssertThrowsError(try ManualRoomStructureDraft.prepare(source:reopen,definition:.init(name:reopen.room.name,width:plan.width,depth:plan.depth,height:2.8,reference:other,plan:plan),stagingParent:r))
    }
    func testReopenedTraceKeepsExactUnchangedWorldCoordinatesDespiteInverseRounding()throws {
        let (ref,_,initial)=try traced();var plan=initial;plan.vertices[0].x = -2.2345678901234
        var draft=FloorPlanTraceDraft(reference:ref,plan:plan)
        XCTAssertEqual(try draft.plan(width:900,height:600,roomHeight:2.8),plan)
        let p=draft.state.corners[1];try draft.move(p.id,to:.init(u:p.u+0.01,v:p.v))
        let after=try draft.plan(width:900,height:600,roomHeight:2.8)
        for i in plan.vertices.indices where i != 1 { XCTAssertEqual(after.vertices[i],plan.vertices[i]) }
        draft.undo();XCTAssertEqual(try draft.plan(width:900,height:600,roomHeight:2.8),plan)
    }

}

extension FloorPlanTracingTests {
    func testRetracingKeepsInteriorCoordinatesAndSuppressionLedger()throws {
        let (ref,_,original)=try traced();var plan=original
        plan.partitions=[try XCTUnwrap(plan.suggestedPartition(height:2.4))];plan.suppressedScanWalls=[UUID()]
        var draft=FloorPlanTraceDraft(reference:ref,plan:plan)
        XCTAssertEqual(try draft.plan(width:900,height:600,roomHeight:2.8),plan)
        var c=draft.state.corners[0];c.u -= 0.01;try draft.move(c.id,to:c)
        let next=try draft.plan(width:900,height:600,roomHeight:2.8)
        XCTAssertEqual(next.partitions,plan.partitions);XCTAssertEqual(next.suppressedScanWalls,plan.suppressedScanWalls)
        draft.undo();XCTAssertEqual(try draft.plan(width:900,height:600,roomHeight:2.8),plan)
    }
}

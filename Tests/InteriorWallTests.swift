import XCTest
import SceneKit
import CryptoKit

final class InteriorWallTests:XCTestCase {
    private func plan()->ManualRoomPlan { var p=ManualRoomPlan.rectangle();p.partitions=[.init(startX:-1.5,startZ:0,endX:1.5,endZ:0,height:2.6)];return p }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("InteriorTest-"+UUID().uuidString) }
    private func disguise(_ input:URL,version:Int,to output:URL)throws {
        let data=try Data(contentsOf:input),n=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset*8) }
        let offset=data.prefix(8)==Data("HSHOME01".utf8) ? 44:12
        var header=try XCTUnwrap(JSONSerialization.jsonObject(with:data.subdata(in:offset..<offset+n)) as? [String:Any]);header["version"]=version
        let encoded=try JSONSerialization.data(withJSONObject:header),length=Data((0..<4).map { UInt8((encoded.count >> ($0*8)) & 255) })
        let checksum=offset==44 ? Data(SHA256.hash(data:encoded)):Data()
        try (data.prefix(8)+length+checksum+encoded+data.dropFirst(offset+n)).write(to:output)
    }
    func testIndependentHeightAndCatalog()throws {
        let p=plan(),g=try ManualPlanBuilder.geometry(plan:p,height:2.79),w=p.partitions![0],o=try XCTUnwrap(g.objects.first { $0.id==w.id })
        XCTAssertEqual(o.dimensions,[3,2.6,0.1]);XCTAssertEqual(o.transform[13],1.3);XCTAssertEqual(g.surfaces.filter { $0.kind == .wall }.count,5)
        XCTAssertEqual(Set(g.meshes.map(\.name)).count,g.meshes.count)
    }
    func testDoorCutsBothWallFacesAndNoDoorBlock()throws {
        var p=plan(),w=p.partitions![0];w.openings=[try XCTUnwrap(w.newOpening(.door))];p.partitions=[w]
        let g=try ManualPlanBuilder.geometry(plan:p,height:2.8),m=try XCTUnwrap(g.meshes.first { $0.name=="Wall4" })
        var area=0.0
        for i in stride(from:0,to:m.points.count,by:3) { let a=m.points[i],b=m.points[i+1],c=m.points[i+2];if abs(a.z-0.05)<1e-6,abs(b.z-0.05)<1e-6,abs(c.z-0.05)<1e-6 { area += abs((b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x))/2 } }
        XCTAssertEqual(area,3*2.6-0.9*2.1,accuracy:1e-6);XCTAssertFalse(g.meshes.contains { $0.name.hasPrefix("Door") })
    }
    func testWindowFrameSillAndDistinctNames()throws {
        var p=plan(),w=p.partitions![0];w.openings=[try XCTUnwrap(w.newOpening(.window))];p.partitions=[w]
        p.openings=[try XCTUnwrap(p.newOpening(kind:.window,wallID:p.vertices[0].id,height:2.8))]
        let g=try ManualPlanBuilder.geometry(plan:p,height:2.8)
        XCTAssertEqual(g.meshes.filter { $0.name.hasPrefix("Window") }.count,4);XCTAssertEqual(Set(g.meshes.map(\.name)).count,g.meshes.count)
        XCTAssertEqual(g.objects.first { $0.id==w.openings[0].id }?.transform[13],w.openings[0].sill+w.openings[0].height/2)
    }
    func testConcaveCrossingAndOutOfBoundsReject()throws {
        var p=ManualRoomPlan.lShape();p.partitions=[.init(startX:1.7,startZ:0.2,endX:0.3,endZ:1.3,height:2.8)]
        XCTAssertThrowsError(try p.validated(height:2.8));p=plan();p.partitions![0].endX=2.1;XCTAssertThrowsError(try p.validated(height:2.8))
    }
    func testCollinearOverlapRejectsButTJunctionAccepts()throws {
        var p=plan(),w=p.partitions![0];w.id=UUID();w.startX=0;w.endX=1;p.partitions!.append(w);XCTAssertThrowsError(try p.validated(height:2.8))
        p.partitions![1].endX=0;p.partitions![1].endZ=1;XCTAssertNoThrow(try p.validated(height:2.8))
        p.partitions![1].startX = -2;p.partitions![1].endX = -2;p.partitions![1].startZ = -1;p.partitions![1].endZ=1;XCTAssertThrowsError(try p.validated(height:2.8))
    }
    func testInvalidIDsCountsDimensionsAndOpeningsReject()throws {
        let baseline=plan()
        for mode in 0..<6 { var p=baseline;switch mode {
        case 0:p.partitions![0].id=p.floorID
        case 1:p.partitions![0].height = .nan
        case 2:p.partitions![0].thickness=0.01
        case 3:p.partitions![0].endX=p.partitions![0].startX
        case 4:var o=p.partitions![0].newOpening(.door)!;o.wallID=UUID();p.partitions![0].openings=[o]
        default:p.partitions![0].openings=[p.partitions![0].newOpening(.door)!];p.partitions![0].height=1
        };XCTAssertThrowsError(try p.validated(height:2.8),"mode \(mode)") }
    }
    func testOverlappingOpeningsRejectAndDefaultsFindVacancy()throws {
        var p=plan(),w=p.partitions![0];let a=try XCTUnwrap(w.newOpening(.door));w.openings=[a];let b=try XCTUnwrap(w.newOpening(.opening));w.openings.append(b);p.partitions=[w];XCTAssertNoThrow(try p.validated(height:2.8))
        p.partitions![0].openings[1].position=a.position;XCTAssertThrowsError(try p.validated(height:2.8))
    }
    func testSuggestedWallsStayWithinDifferentOutlines()throws {
        for template in [ManualRoomPlan.rectangle(),.lShape(),.bay()] { var p=template
            for _ in 0..<3 { let wall=try XCTUnwrap(p.suggestedPartition(height:2.79));p.setPartition(wall);XCTAssertNoThrow(try p.validated(height:2.79)) }
        }
    }
    func testUndoRedoRestoresExactWallAndOpening()throws {
        var p=plan();p.partitions![0].openings=[p.partitions![0].newOpening(.door)!];var d=ManualRoomDesignDraft(p)
        var next=p;next.partitions![0].startZ=0.2;d.set(next);d.undo();XCTAssertEqual(d.plan,p);d.redo();XCTAssertEqual(d.plan,next)
    }
    func testLegacyJSONStillDecodesAndDoesNotRequireVersionFour()throws {
        let p=ManualRoomPlan.rectangle(),data=try JSONEncoder().encode(p),decoded=try JSONDecoder().decode(ManualRoomPlan.self,from:data)
        XCTAssertNil(decoded.partitions);XCTAssertNil(decoded.suppressedScanWalls);XCTAssertFalse(decoded.hasInteriorEdits)
        let r=root();defer { try? FileManager.default.removeItem(at:r) };XCTAssertEqual(try ManualRoomDefinition(plan:p).buildDraft(in:r).schemaVersion,3)
    }
    func testSceneFourAndPackageRoundTripRejectDisguisedVersionThree()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=plan(),d=try ManualRoomDefinition(plan:p).buildDraft(in:r)
        XCTAssertEqual(d.schemaVersion,4);XCTAssertEqual(d.normalizedSchemaVersion().schemaVersion,4)
        var bad=d;bad.schemaVersion=3;XCTAssertThrowsError(try bad.validated())
        let pkg=r.appendingPathComponent("test.homescene");try ScenePackage.create(document:d,directory:r,output:pkg)
        XCTAssertEqual(try ScenePackage.manifest(in:pkg).origin?.plan,p)
        XCTAssertEqual(try ScenePackage.extract(pkg,to:r.appendingPathComponent("extracted")).count,3)
        let forged=r.appendingPathComponent("old.homescene");try disguise(pkg,version:3,to:forged);XCTAssertThrowsError(try ScenePackage.manifest(in:forged))
        let future=r.appendingPathComponent("future.homescene");try disguise(pkg,version:6,to:future);XCTAssertThrowsError(try ScenePackage.manifest(in:future))
    }
    @MainActor func testWholeHomeVersionSeventeenRoundTrip()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let current=r.appendingPathComponent("scene");_=try ManualRoomDefinition(plan:plan()).buildDraft(in:current)
        let store=WholeHomeStore(directory:r.appendingPathComponent("home"));XCTAssertTrue(store.collect(SceneStore(directory:current),name:"内墙房间"))
        let output=r.appendingPathComponent("home.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:output)
        let data=try Data(contentsOf:output),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset*8) }
        let header=try XCTUnwrap(JSONSerialization.jsonObject(with:data.subdata(in:44..<44+length)) as? [String:Any]);XCTAssertEqual(header["version"] as? Int,17)
        let extracted=try WholeHomePackage.extract(output,to:r.appendingPathComponent("extract"));XCTAssertEqual(extracted.project.rooms.count,1)
        let forged=r.appendingPathComponent("old.homescene");try disguise(output,version:16,to:forged);XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:r.appendingPathComponent("forged")))
    }
    func testSuppressionForbiddenInAuthoredRoom()throws {
        var p=plan();p.suppressedScanWalls=[UUID()];XCTAssertFalse(ManualRoomDefinition(plan:p).origin.isValid)
    }
    func testRetainedConversionDeletionRestorationOneStepUndo()throws {
        let p=plan(),w=p.partitions![0],g=try InteriorWallBuilder.geometry([w],wallOffset:4,windowOffset:0),group=ScanRetainedWall(group:"Wall_4_grp",objects:g.objects,surfaces:g.surfaces)
        var start=p;start.partitions=nil;var d=ManualRoomDesignDraft(start),converted=start;try converted.convertScanWall(group,floorY:0);d.set(converted)
        XCTAssertEqual(d.plan.partitions?.first?.id,w.id);XCTAssertEqual(d.plan.suppressedScanWalls,[w.id]);d.undo();XCTAssertEqual(d.plan,start);d.redo()
        var removed=d.plan;removed.removePartition(w.id);d.set(removed);XCTAssertNil(d.plan.partitions);XCTAssertEqual(d.plan.suppressedScanWalls,[w.id])
        var restored=d.plan;restored.restoreScanWall(w.id);d.set(restored);XCTAssertEqual(d.plan,start);d.undo();XCTAssertEqual(d.plan,removed)
    }
    func testConversionRejectsFloatingOriginalWall()throws {
        let w=plan().partitions![0],g=try InteriorWallBuilder.geometry([w],wallOffset:4,windowOffset:0),group=ScanRetainedWall(group:"Wall_4_grp",objects:g.objects,surfaces:g.surfaces)
        XCTAssertThrowsError(try InteriorWall.convert(group,floorY:1))
    }
}

import XCTest
import RealityKit

final class HomeWindowDetailsTests:XCTestCase {
    func source(kind:ManualOpeningKind = .window)throws->(HomeFloorRoom,SceneObjectCatalog,[ScanReferenceFrame]) {
        var plan=ManualRoomPlan.rectangle()
        plan.openings=[.init(wallID:plan.vertices[0].id,kind:kind,width:1.6,height:1.5,sill:kind == .door ? 0:0.5)]
        let geometry=try ManualPlanBuilder.geometry(plan:plan,height:2.8),id=UUID(),digest=String(repeating:"a",count:64)
        let room=HomeFloorRoom(id:id,name:"Test",plan:plan,height:2.8,sourceObjects:geometry.objects)
        let catalog=SceneObjectCatalog(sceneID:id,modelDigest:digest,scanDigest:digest,objects:geometry.objects)
        let jpeg=HomeFloorTestFixture.jpeg()
        let frames=(0..<2).map { i in ScanReferenceFrame(id:UUID(),timestamp:Double(i),capturedAt:Date(),cameraTransform:ManualPlanBuilder.matrix(x:Double(i)*0.2,y:1.2,z:1),intrinsics:[40,0,0,0,40,0,32,24,1],width:64,height:48,nativeWidth:64,nativeHeight:48,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)) }
        return (room,catalog,frames)
    }
    func testAcceptedAngledBayUsesItsActualRecessAndPlainWallDoesNotBecomeBay()throws {
        var plan=ManualRoomPlan.bay()
        plan.openings=[.init(wallID:plan.vertices[2].id,kind:.window,width:1.1,height:1.4,sill:0.6)]
        let geometry=try ManualPlanBuilder.geometry(plan:plan,height:2.8),id=UUID(),digest=String(repeating:"a",count:64)
        let room=HomeFloorRoom(id:id,name:"Bay",plan:plan,height:2.8,sourceObjects:geometry.objects)
        let catalog=SceneObjectCatalog(sceneID:id,modelDigest:digest,scanDigest:digest,objects:geometry.objects)
        let record=try XCTUnwrap(HomeWindowDetails.estimate(room:room,catalog:catalog,frames:[]).first)
        XCTAssertEqual(record.sillBasis,"accepted-contour-recess");XCTAssertEqual(record.sillDepth,0.6,accuracy:1e-8)
        XCTAssertEqual(record.sillPolygon?.count,4);XCTAssertEqual(record.supportingWallIDs.count,2)
        let anchor=try XCTUnwrap(HomeWindowDetails.anchors(room:room).first),mesh=try XCTUnwrap(HomeWindowMeshes.make(anchor:anchor,record:record,room:room).meshes.first{$0.name.hasSuffix("Sill")})
        let transform=try XCTUnwrap(ScanPhotoProjection.matrix(anchor.transform))
        for point in mesh.points { let p=transform*SIMD4(point,1);XCTAssertTrue(room.plan.contains(x:p.x,z:p.z)) }
        let (plain,catalog2,_) = try source()
        let thin=try XCTUnwrap(HomeWindowDetails.estimate(room:plain,catalog:catalog2,frames:[]).first)
        XCTAssertNil(thin.sillPolygon);XCTAssertEqual(thin.sillDepth,0.08)
    }
    func testProjectedCurtainNeedsSemanticEvidenceAndIndependentViews()throws {
        let (room,catalog,frames)=try source()
        let accepted=try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:frames,classify:{_,_ in 0.9})
        XCTAssertEqual(accepted.count,1)
        XCTAssertEqual(accepted[0].curtain?.frameIDs.count,2)
        XCTAssertGreaterThan(accepted[0].curtain?.minimumRecognition ?? 0,0.2)
        XCTAssertEqual(accepted[0].sillBasis,"standard-thin-ledge-not-measured")
        XCTAssertLessThanOrEqual(accepted[0].sillDepth,0.08)
        XCTAssertNil(try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:frames,classify:{_,_ in 0.01})[0].curtain)
        XCTAssertNil(try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:[frames[0]],classify:{_,_ in 0.9})[0].curtain)
        XCTAssertNil(try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:[frames[0],frames[0]],classify:{_,_ in 0.9})[0].curtain)
    }
    func testDoorIsNeverPromotedAndNoPhotosOrClassifierFailureDoesNotBlock()throws {
        let (door,catalog,frames)=try source(kind:.door)
        XCTAssertTrue(try HomeWindowDetails.estimate(room:door,catalog:catalog,frames:frames,classify:{_,_ in 1}).isEmpty)
        let (window,catalog2,frames2)=try source()
        XCTAssertNil(try HomeWindowDetails.estimate(room:window,catalog:catalog2,frames:[])[0].curtain)
        XCTAssertNil(try HomeWindowDetails.estimate(room:window,catalog:catalog2,frames:frames2,classify:{_,_ in throw CocoaError(.fileReadUnknown)})[0].curtain)
    }
    @MainActor func testWindowMeshIsPortableAndAllPartsFollowCutawayAndRestore()throws {
        let (room,catalog,frames)=try source(),anchor=try XCTUnwrap(HomeWindowDetails.anchors(room:room).first)
        let record=try XCTUnwrap(HomeWindowDetails.estimate(room:room,catalog:catalog,frames:frames,classify:{_,_ in 0.9}).first)
        let details=try HomeWindowMeshes.make(anchor:anchor,record:record,room:room)
        XCTAssertEqual(details.meshes.filter{$0.name.contains("Curtain")}.count,3)
        XCTAssertTrue(details.meshes.allSatisfy{OpeningFixtureBuilder.objectID(in:$0.name)==anchor.id})
        for mesh in details.meshes {
            XCTAssertFalse(mesh.points.isEmpty);XCTAssertTrue(mesh.points.allSatisfy{$0.x.isFinite && $0.y.isFinite && $0.z.isFinite})
        }
        let parent=Entity(),wall=ModelEntity(mesh:.generateBox(size:[4,2.8,0.1]),materials:[SimpleMaterial()])
        wall.name="Wall0";wall.position=[0,1.4,-1.5];parent.addChild(wall)
        let window=SceneObject(id:anchor.id,kind:.window,category:"window",dimensions:[anchor.width,anchor.height,0.1],transform:anchor.transform)
        let wallObject=SceneObject(id:room.plan.vertices[0].id,kind:.wall,category:"wall",dimensions:[4,2.8,0.1],transform:ManualPlanBuilder.matrix(x:0,y:1.4,z:-1.5))
        let display=SceneObjectCatalog(sceneID:room.id,modelDigest:catalog.modelDigest,scanDigest:catalog.scanDigest,objects:catalog.objects.filter{$0.kind == .wall && $0.id != wallObject.id}+[wallObject,window])
        var parts=[Entity]()
        for mesh in details.meshes { let entity=ModelEntity(mesh:.generateBox(size:0.1),materials:[SimpleMaterial()]);entity.name=mesh.name;parent.addChild(entity);parts.append(entity) }
        let renderer=SceneWallVisibilityRenderer();renderer.capture(parent);renderer.apply(catalog:display,camera:[0,3,-5],cutaway:true)
        XCTAssertTrue(parts.allSatisfy{!$0.isEnabled});XCTAssertFalse(wall.isEnabled)
        renderer.restore();XCTAssertTrue(parts.allSatisfy(\.isEnabled));XCTAssertTrue(wall.isEnabled)
    }
    func testCurtainClearanceAndThinLedgeStayInAcceptedRoom()throws {
        let (room,catalog,frames)=try source(),before=room.plan
        let records=try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:frames,classify:{_,_ in 0.9})
        let anchor=try XCTUnwrap(HomeWindowDetails.anchors(room:room).first),geometry=try HomeWindowMeshes.make(anchor:anchor,record:records.first,room:room)
        let floor=try XCTUnwrap(HomeDesignGeometry.floorElevation(room)),bottom=floor+0.06,top=floor+room.height
        for mesh in geometry.meshes where mesh.name.contains("Curtain") {
            let t=try XCTUnwrap(ScanPhotoProjection.matrix(mesh.transform))
            for point in mesh.points { let p=t*SIMD4(point,1);XCTAssertGreaterThanOrEqual(p.y,bottom);XCTAssertLessThan(p.y,top) }
        }
        XCTAssertEqual(room.plan,before)
    }
}

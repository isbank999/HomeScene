import XCTest

final class CuteHomeReferencePlanTests:XCTestCase {
    private let scan=String(repeating:"a",count:64),model=String(repeating:"b",count:64)
    private func fixture()throws->(SceneDocument,HomeRoomRecord,[SceneObject]) {
        let id=UUID(),assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(model)\",\"scan\":\"\(scan)\"}".utf8))
        let objects:[SceneObject]=[(SceneObjectKind.wall,"wall"),(.floor,"floor"),(.furniture,"chair"),(.furniture,"cabinet")].map { kind,category in
            .init(id:UUID(),kind:kind,category:category,dimensions:kind == .furniture ? [0.6,0.9,0.7]:[2,2,0.6],transform:ManualPlanBuilder.matrix(x:0,y:1,z:-3))
        }
        return (.init(id:id,assets:assets,catalog:.init(sceneID:id,modelDigest:model,scanDigest:scan,objects:objects)),.init(id:UUID(),sceneID:id,folder:UUID(),name:"家"),objects)
    }
    private func estimate(_ object:SceneObject,_ hex:String,confidence:Double=0.8)->ScanObjectColorEstimate {
        .init(objectID:object.id,hex:hex,confidence:confidence,frameCount:3,sampleCount:36)
    }
    func testIndependentWallAndFurnitureColorsRetainTexturesAndRecipeRoles()throws {
        var (scene,room,objects)=try fixture()
        let texture=SceneSurfaceTexture(pattern:.woodPlanks,repeatMeters:0.4,rotationDegrees:10)
        scene.appearance = .init(sceneID:scene.id,scanDigest:scan,overrides:[.init(objectID:objects[0].id,tintHex:"#FFFFFF",material:.oak,roughness:0.7,texture:texture)])
        scene=scene.normalizedSchemaVersion();_ = try scene.validated()
        room.cartoonAppearance = .init(sceneID:scene.id,scanDigest:scan,overrides:[.init(objectID:objects[1].id,tintHex:"#888888")])
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate(objects[0],"#EDCCAC"),estimate(objects[2],"#204C90")])
        XCTAssertEqual(result.wallCount,1);XCTAssertEqual(result.furnitureCount,1)
        let wall=try XCTUnwrap(result.appearance?.overrides.first { $0.objectID==objects[0].id })
        XCTAssertEqual(wall.tintHex,CartoonReferenceColor.softened("#EDCCAC"));XCTAssertEqual(wall.texture,texture);XCTAssertEqual(wall.material,.oak)
        XCTAssertEqual(result.appearance?.overrides.first { $0.objectID==objects[1].id }?.tintHex,"#888888")
        let recipe=try XCTUnwrap(result.selections.first { $0.objectID==objects[2].id })
        XCTAssertEqual(recipe.recipe.referenceColor?.hex,"#204C90");XCTAssertNil(recipe.surfaceColor)
        XCTAssertNil(result.selections.first { $0.objectID==objects[3].id }?.recipe.referenceColor)
        XCTAssertEqual(scene.appearance?.overrides.first?.tintHex,"#FFFFFF")
    }
    func testExistingModelKeepsPoseCorrectionAndPartColorsWhileTintChanges()throws {
        let (scene,initial,objects)=try fixture();var room=initial
        let object=objects[2],record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:scan,title:"原家具",issue:.shape,digest:model,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date(timeIntervalSince1970:1),imported:true)
        var placement=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:scan,x:1.4,y:0.1,z:-2,heading:14.2,scale:1.3)
        placement.shapeCorrection = .init(tiltX:3,width:1.1)
        placement.partColors=[.init(nodePath:[0],materialIndex:0,signature:model,color:.init(hex:"#EECC99"))]
        room.furnitureModels=[record];room.furniturePlacements=[placement]
        let item=FurnitureRenderItem(record:record,placement:placement,url:URL(fileURLWithPath:"/unused/chair.usdz"))
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate(object,"#2E3440")])
        XCTAssertFalse(result.selections.contains { $0.objectID==object.id })
        placement.surfaceColor = .init(hex:try XCTUnwrap(CartoonReferenceColor.softened("#2E3440")))
        XCTAssertEqual(result.preview([item]).first?.placement,placement)
        XCTAssertEqual(result.preview([item]).first?.record,record);XCTAssertEqual(result.preview([item]).first?.url,item.url)
        XCTAssertNil(item.placement.surfaceColor)
    }
    func testAmbiguousUnreliableAndUnknownEstimatesCannotColorObjects()throws {
        let (scene,room,objects)=try fixture()
        let unknown=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:objects[2].transform)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate(objects[0],"#FFFFFF"),estimate(objects[0],"#AAAAAA"),estimate(objects[1],"#FF0000",confidence:0.54),estimate(objects[2],"invalid"),estimate(unknown,"#112233"),estimate(objects[3],"#112233",confidence:.nan)])
        XCTAssertNil(result.appearance);XCTAssertTrue(result.estimates.isEmpty);XCTAssertTrue(result.furnitureColors.isEmpty)
        XCTAssertTrue(result.selections.allSatisfy { $0.recipe.referenceColor==nil })
    }
    func testNoReferencesRetainsCurrentLayerAndIgnoresHistoricalLayer()throws {
        let (scene,initial,objects)=try fixture();var room=initial
        room.cartoonAppearance = .init(sceneID:scene.id,scanDigest:scan,overrides:[.init(objectID:objects[0].id,tintHex:"#123456")])
        XCTAssertEqual(CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[]).appearance?.overrides.first?.tintHex,"#123456")
        room.cartoonAppearance = .init(sceneID:scene.id,scanDigest:String(repeating:"c",count:64),overrides:[.init(objectID:objects[0].id,tintHex:"#123456")])
        XCTAssertNil(CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[]).appearance)
    }
    func testMismatchedRoomAndCatalogCannotProduceColorProposal()throws {
        var (scene,room,objects)=try fixture()
        scene.catalog = .init(sceneID:UUID(),modelDigest:model,scanDigest:scan,objects:objects)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate(objects[0],"#123456")])
        XCTAssertNil(result.appearance);XCTAssertTrue(result.selections.isEmpty)
        room=HomeRoomRecord(id:room.id,sceneID:UUID(),folder:room.folder,name:room.name)
        XCTAssertNil(CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate(objects[0],"#123456")]).appearance)
    }
}

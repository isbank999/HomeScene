import XCTest
import simd

final class FurnitureSafetySceneTests:XCTestCase {
    private let digest=String(repeating:"a",count:64)
    private func assets(model:String?=nil,scan:String?=nil)->SceneAssetDigests { try! JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:["model":model ?? digest,"scan":scan ?? digest])) }
    private func makeScene(_ plan:ManualRoomPlan=ManualRoomPlan.rectangle())throws->SceneDocument {
        let generated=try ManualPlanBuilder.geometry(plan:plan,height:2.8)
        var scene=SceneDocument(geometry:.init(surfaces:generated.surfaces),assets:assets())
        scene.origin = .init(kind:"manualOutline",name:"测试房间",width:plan.width,depth:plan.depth,height:2.8,plan:plan)
        scene.catalog = .init(sceneID:scene.id,modelDigest:digest,scanDigest:digest,objects:generated.objects)
        return scene
    }
    private func withObjects(_ objects:[SceneObject],in scene:SceneDocument)->SceneDocument {
        var scene=scene;scene.catalog = .init(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:objects);return scene
    }
    private func object(_ kind:SceneObjectKind,dimensions:[Double],position:[Double],heading:Double=0)->SceneObject {
        let a=heading * .pi/180,c=cos(a),s=sin(a)
        return .init(id:UUID(),kind:kind,category:kind == .furniture ? "chair":kind.rawValue,dimensions:dimensions,transform:[c,0,s,0,0,1,0,0,-s,0,c,0,position[0],position[1],position[2],1])
    }
    private func renderItem(_ source:SceneObject)->FurnitureRenderItem {
        let record=FurnitureModelRecord(id:UUID(),objectID:source.id,sourceScanDigest:digest,title:"独立椅子",issue:.shape,digest:digest,sourceDimensions:source.dimensions,imageCount:0,createdAt:Date())
        let pose=FurniturePlacement(objectID:source.id,modelID:record.id,sourceScanDigest:digest,x:1,y:0.1,z:0,heading:90,scale:0.5)
        return .init(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz"))
    }
    private func measured(_ item:FurnitureRenderItem)->FurnitureVisibleGeometry {
        .init(modelID:item.record.id,digest:item.record.digest,placement:item.placement,localBounds:.init(min:[-2,0.4,-0.5],max:[0,2,0.5]),uncleanedBounds:.init(min:[-3,0,-1],max:[3,3,1]))
    }
    func testMeasuredVolumeIncludesOffsetScaleRotationAndActualVerticalInterval()throws {
        let source=object(.furniture,dimensions:[2,2,2],position:[0,1,0]),item=renderItem(source),bounds=measured(item).localBounds
        let box=try XCTUnwrap(FurnitureSafetyScene.volume(pose:item.placement,footprint:.init(bounds:bounds),title:"椅子"))
        XCTAssertEqual(box.minY,0.3,accuracy:1e-12);XCTAssertEqual(box.maxY,1.1,accuracy:1e-12)
        XCTAssertEqual(box.polygon.map(\.x).min()!,0.75,accuracy:1e-12);XCTAssertEqual(box.polygon.map(\.x).max()!,1.25,accuracy:1e-12)
        XCTAssertEqual(box.polygon.map(\.y).min()!,-1,accuracy:1e-12);XCTAssertEqual(box.polygon.map(\.y).max()!,0,accuracy:1e-12)
        var invalid=item.placement;invalid.x = .nan
        XCTAssertNil(FurnitureSafetyScene.volume(pose:invalid,footprint:.init(bounds:bounds),title:"无效"))
    }
    func testActiveReplacementUsesVisibleBoundsAndHiddenPlacementRestoresScannedObstacle()throws {
        let base=try makeScene(),raw=object(.furniture,dimensions:[3,2,2],position:[-1,1,0]),item=renderItem(raw),scene=withObjects(base.catalog!.objects+[raw],in:base)
        let active=FurnitureSafetyScene.context(scene:scene,items:[item],geometry:[item.record.id:measured(item)],excluding:[])
        let furniture=active.obstacles.filter { $0.kind == .furniture }
        XCTAssertEqual(furniture.count,1);XCTAssertEqual(furniture[0].polygon.map(\.x).min()!,0.75,accuracy:1e-12);XCTAssertTrue(active.canSuggest)
        let hidden=FurnitureSafetyScene.context(scene:scene,items:[],geometry:[:],excluding:[])
        XCTAssertEqual(hidden.obstacles.filter { $0.kind == .furniture }.first!.polygon.map(\.x).min()!,-2.5,accuracy:1e-12)
        let moving=FurnitureSafetyScene.context(scene:scene,items:[item],geometry:[:],excluding:[raw.id])
        XCTAssertTrue(moving.obstacles.filter { $0.kind == .furniture }.isEmpty);XCTAssertTrue(moving.canSuggest)
    }
    func testMissingOrStaleIndependentGeometryDisablesSuggestionsInsteadOfUsingOriginalScanBox()throws {
        let base=try makeScene(),raw=object(.furniture,dimensions:[2,2,2],position:[0,1,0]),item=renderItem(raw),scene=withObjects(base.catalog!.objects+[raw],in:base)
        let missing=FurnitureSafetyScene.context(scene:scene,items:[item],geometry:[:],excluding:[])
        XCTAssertFalse(missing.canSuggest);XCTAssertNotNil(missing.boundary);XCTAssertFalse(missing.notes.isEmpty)
        XCTAssertTrue(missing.obstacles.filter { $0.kind == .furniture }.isEmpty)
        var moved=item.placement;moved.x += 0.1
        let next=FurnitureRenderItem(record:item.record,placement:moved,url:item.url)
        XCTAssertFalse(FurnitureSafetyScene.context(scene:scene,items:[next],geometry:[item.record.id:measured(item)],excluding:[]).canSuggest)
    }
    func testDoorCutsWallButHasKeepClearAndWindowKeepsPhysicalGlassWithoutDoorZone()throws {
        var plan=ManualRoomPlan.rectangle();let wallID=plan.vertices[0].id
        let door=ManualPlanOpening(wallID:wallID,kind:.door,position:0.25,width:0.8,height:2.1)
        let window=ManualPlanOpening(wallID:wallID,kind:.window,position:0.75,width:0.8,height:1,sill:1)
        plan.openings=[door,window];let doc=try makeScene(plan),context=FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[])
        XCTAssertTrue(context.canSuggest)
        let zone=try XCTUnwrap(context.obstacles.first { $0.id==door.id && $0.kind == .doorway })
        XCTAssertEqual(zone.maxY,2.1,accuracy:1e-12);XCTAssertEqual(zone.minY,0,accuracy:1e-12)
        XCTAssertGreaterThan(zone.polygon.map(\.y).max()!-zone.polygon.map(\.y).min()!,0.9)
        XCTAssertFalse(context.obstacles.contains { $0.id==window.id && $0.kind == .doorway })
        XCTAssertTrue(context.obstacles.contains { $0.id==window.id && $0.kind == .wall })
        let lowWall=context.obstacles.filter { $0.id==wallID && $0.minY<1 && $0.maxY>0.1 }
        // The exact local door interval is [-1.4,-0.6]; no low wall cell spans it.
        XCTAssertTrue(lowWall.allSatisfy { $0.polygon.map(\.x).max()! <= -1.4+1e-9 || $0.polygon.map(\.x).min()! >= -0.6-1e-9 })
    }
    func testProjectedScanFurnitureUsesAllTransformedCornersIncludingTiltAndHeight()throws {
        let base=try makeScene(),a=Double.pi/4,c=cos(a),s=sin(a)
        let raw=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[2,2,1],transform:[c,s,0,0,-s,c,0,0,0,0,1,0,3,2,-1,1])
        let doc=withObjects(base.catalog!.objects+[raw],in:base),context=FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[])
        let volume=try XCTUnwrap(context.obstacles.first { $0.id==raw.id })
        XCTAssertEqual(volume.polygon.map(\.x).min()!,3-sqrt(2),accuracy:1e-12);XCTAssertEqual(volume.minY,2-sqrt(2),accuracy:1e-12)
        XCTAssertEqual(volume.maxY,2+sqrt(2),accuracy:1e-12);XCTAssertTrue(context.canSuggest)
    }
    func testConcaveAuthoredBoundaryIncludesInteriorsWithoutTurningThemIntoOuterBoundary()throws {
        var plan=ManualRoomPlan.lShape();plan.partitions=[.init(startX:-1,startZ:-1,endX:-1,endZ:1,height:2.5)]
        let doc=try makeScene(plan),context=FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[])
        XCTAssertEqual(context.boundary,plan.vertices.map { SIMD2($0.x,$0.z) });XCTAssertTrue(context.canSuggest)
        XCTAssertTrue(context.obstacles.contains { $0.id==plan.partitions![0].id })
    }
    func testUnorderedClosedScanCycleAcceptedButGapBranchCrossingAndCurveRefused()throws {
        var doc=try makeScene();doc.origin=nil
        let original=doc.geometry!.walls
        let shuffled=[original[2],original[0],original[3],original[1]]
        doc.geometry = .init(surfaces:shuffled)
        XCTAssertNotNil(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[]).boundary)
        let w=shuffled[0],gapped=PlanSurface(id:w.id,kind:.wall,startX:w.startX+0.01,startZ:w.startZ,endX:w.endX,endZ:w.endZ,width:w.width,height:w.height,confidence:w.confidence,curved:false)
        doc.geometry = .init(surfaces:[gapped]+Array(shuffled.dropFirst()))
        XCTAssertNil(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[]).boundary)
        doc.geometry = .init(surfaces:shuffled+[.init(id:UUID(),kind:.wall,startX:0,startZ:-1.5,endX:0,endZ:1.5,width:3,height:2.8,confidence:"测试",curved:false)])
        XCTAssertNil(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[]).boundary)
        let curved=PlanSurface(id:w.id,kind:.wall,startX:w.startX,startZ:w.startZ,endX:w.endX,endZ:w.endZ,width:w.width,height:w.height,confidence:w.confidence,curved:true)
        doc.geometry = .init(surfaces:[curved]+Array(shuffled.dropFirst()))
        let curveContext=FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[])
        XCTAssertNil(curveContext.boundary);XCTAssertFalse(curveContext.canSuggest)
    }
    func testMismatchedAssetsRefuseAllAdvice()throws {
        var doc=try makeScene();doc.assets = assets(model:String(repeating:"b",count:64))
        let context=FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[])
        XCTAssertNil(context.boundary);XCTAssertTrue(context.obstacles.isEmpty);XCTAssertFalse(context.canSuggest)
    }
    func testStoredEditedScanBoundaryRequiresDigestAndMatchingActiveStructureAndRejectsSymlink()throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("SafetySource-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);defer { try? FileManager.default.removeItem(at:directory) }
        var plan=ManualRoomPlan.rectangle();plan.partitions=[.init(startX:0,startZ:-1,endX:0,endZ:1,height:2.5)]
        let record=ScanStructurePlan(version:3,originalAssets:assets(),originalEntry:"original.usda",floorY:0.2,height:2.8,plan:plan)
        let expected=try ScanRoomStructureSource.geometry(record)
        let raw:[String:Any]=["homeSceneStructurePlan":try JSONSerialization.jsonObject(with:JSONEncoder().encode(record))]
        let data=try JSONSerialization.data(withJSONObject:raw),scanDigest=ScanReferenceFrame.hash(data),url=directory.appendingPathComponent("fixture.usdz.json")
        try data.write(to:url)
        var doc=SceneDocument(modelFile:"fixture.usdz",geometry:.init(surfaces:expected.surfaces),assets:assets(scan:scanDigest))
        doc.catalog = .init(sceneID:doc.id,modelDigest:digest,scanDigest:scanDigest,objects:expected.objects)
        XCTAssertNil(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[]).boundary)
        let boundary=try XCTUnwrap(FurnitureSafetyScene.storedBoundary(scene:doc,directory:directory))
        XCTAssertEqual(boundary,plan.vertices.map { SIMD2($0.x,$0.z) })
        XCTAssertTrue(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[],boundary:boundary).canSuggest)
        var mismatched=doc;mismatched.geometry = .init(surfaces:Array(expected.surfaces.dropLast()))
        XCTAssertNil(FurnitureSafetyScene.storedBoundary(scene:mismatched,directory:directory))
        try Data("changed".utf8).write(to:url)
        XCTAssertNil(FurnitureSafetyScene.storedBoundary(scene:doc,directory:directory))
        try data.write(to:directory.appendingPathComponent("real.json"));try FileManager.default.removeItem(at:url)
        try FileManager.default.createSymbolicLink(at:url,withDestinationURL:directory.appendingPathComponent("real.json"))
        XCTAssertNil(FurnitureSafetyScene.storedBoundary(scene:doc,directory:directory))
    }
    func testAuthoredSillAndAngledDoorBecomeKnownObstaclesAndIncompleteReadBlocksSuggestions()throws {
        var plan=ManualRoomPlan.rectangle()
        var window=try XCTUnwrap(plan.newOpening(kind:.window,wallID:plan.vertices[0].id,height:2.8))
        window.fixture = .init(style:.windowSill,palette:.wood,projection:0.45);plan.openings.append(window)
        var door=try XCTUnwrap(plan.newOpening(kind:.door,wallID:plan.vertices[1].id,height:2.8))
        door.fixture = .init(style:.doorPanel,doorAngle:60);plan.openings.append(door)
        let doc=try makeScene(plan)
        let extra=try XCTUnwrap(FurnitureSafetyScene.fixtureObstacles(scene:doc))
        XCTAssertTrue(extra.contains { $0.id==window.id && $0.minY<window.sill && $0.maxY<=window.sill+1e-8 })
        let doorBoxes=extra.filter { $0.id==door.id }
        XCTAssertTrue(doorBoxes.contains { box in
            let xs=box.polygon.map(\.x)
            return (xs.max() ?? 0)-(xs.min() ?? 0)>0.2
        })
        XCTAssertTrue(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[],fixtures:extra).canSuggest)
        XCTAssertFalse(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[]).canSuggest)
        XCTAssertFalse(FurnitureSafetyScene.context(scene:doc,items:[],geometry:[:],excluding:[],fixtures:extra,fixturesReady:false).canSuggest)
    }

}

import XCTest
import RealityKit

final class FurnitureQuickLayoutTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("QuickLayout-"+UUID().uuidString) }
    private func pose()->FurniturePlacement { .init(objectID:UUID(),modelID:UUID(),sourceScanDigest:String(repeating:"a",count:64),x:0,y:1,z:0,heading:0,scale:1) }
    private func footprint()->FurniturePlanFootprint { .init(bounds:.init(min:[-0.5,0,-0.2],max:[0.5,1.2,0.2])) }
    private func canonical<T:Encodable>(_ value:T)throws->Data { let e=JSONEncoder();e.outputFormatting = .sortedKeys;return try e.encode(value) }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument) {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"摆放测试",height:2.79).buildDraft(in:source)
        let scene=SceneStore(directory:source);var doc=scene.document
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        doc.points=[BindingPoint(control:control,x:0,y:1.5,z:1,localControls:[UUID().uuidString:control])];XCTAssertTrue(scene.commit(doc))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"摆放测试"))
        for (i,kind) in [FurnitureCatalogKind.chair,.desk,.floorLamp].enumerated() {
            let draft=try FurnitureAdditionDraft.prepare(scene:doc,recipe:.init(kind:kind,palette:.naturalWood,dimensions:kind.defaultDimensions),title:kind.title,position:[Double(i)-1,0,0],heading:Double(i)*15,stagingParent:root);defer { draft.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:project.document.rooms[0].id,expectedRevision:project.document.revision))
        }
        var next=project.document
        next.rooms[0].furniturePlacements?[0].surfaceColor = .init(hex:"#AABBCC")
        next.rooms[0].furniturePlacements?[0].shapeCorrection = .init(tiltX:12,width:1.1)
        next.rooms[0].furniturePlacements?[0].meshCleanup = .init(lower:[0.1,0,0],upper:[1,1,1])
        next.rooms[0].furniturePlacements?[0].partColors=[.init(nodePath:[0],materialIndex:0,signature:String(repeating:"c",count:64),color:.init(hex:"#112233"))]
        next.renderStyle = .softCartoon;next.presentationLighting = .night
        next.layout = .init(poses:[.init(roomID:next.rooms[0].id,sourceScanDigest:doc.assets!.scan,x:1,y:0,z:2,heading:3)])
        XCTAssertTrue(project.commit(next));return (project,doc)
    }
    private func files(_ root:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) {
            let file=root.appendingPathComponent(name)
            if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[name]=try SceneAssetDigests.hash(file) }
        };return result
    }
    func testMultiObjectHistoryAndPoseOnlyGuardPreserveAllOtherParameters() {
        var a=pose();a.scale=0.01;a.shapeCorrection = .init(tiltX:-90);a.surfaceColor = .init(hex:"#ABCDEF");let b=pose()
        var draft=FurnitureQuickLayoutDraft([a,b]),changed=a;changed.x += 0.35;changed.heading=23.7;draft.set(changed)
        var second=b;second.y=2;draft.set(second)
        XCTAssertEqual(draft.changedCount,2);draft.undo();XCTAssertEqual(draft.placements,[changed,b]);draft.undo();XCTAssertFalse(draft.hasChanges)
        draft.redo();XCTAssertEqual(draft.placements,[changed,b]);draft.set(changed);XCTAssertTrue(draft.canRedo)
        var invalid=changed;invalid.scale=2;draft.set(invalid);XCTAssertEqual(draft.placements,[changed,b])
        invalid=changed;invalid.meshCleanup = .init(lower:[0.1,0,0],upper:[1,1,1]);draft.set(invalid);XCTAssertEqual(draft.placements,[changed,b])
        invalid=changed;invalid.x = .nan;draft.set(invalid);XCTAssertEqual(draft.placements,[changed,b])
        second.z=0.1;draft.set(second);XCTAssertFalse(draft.canRedo)
    }
    func testHistoryLimitAndGridRoundingHandleNegativeAndInvalidInputs() {
        let initial=pose();var draft=FurnitureQuickLayoutDraft([initial])
        for i in 1...120 { var next=initial;next.x=Double(i)/100;draft.set(next) }
        for _ in 0..<110 { draft.undo() };XCTAssertEqual(draft.placements[0].x,0.2,accuracy:1e-12);XCTAssertFalse(draft.canUndo)
        XCTAssertEqual(FurnitureLayoutAssist.snapped(-0.126,step:0.05),-0.15,accuracy:1e-10)
        XCTAssertEqual(FurnitureLayoutAssist.snapped(0.124,step:0.01),0.12,accuracy:1e-10)
        for step in [0,-1,.nan,.infinity,2] { XCTAssertEqual(FurnitureLayoutAssist.snapped(0.124,step:step),0.124) }
    }
    func testFootprintUsesActualBoundsOffsetYawAndScaleForCornersAndHitDistance() {
        let shape=FurniturePlanFootprint(bounds:.init(min:[20,10,-40],max:[100,142,0]));var p=pose();p.x=2;p.z=3;p.scale=0.01;p.heading=90
        let center=shape.center(p);XCTAssertEqual(center.x,2.2,accuracy:1e-12);XCTAssertEqual(center.y,3.6,accuracy:1e-12)
        XCTAssertEqual(shape.distance(to:center,pose:p),0);XCTAssertEqual(shape.distance(to:[2.7,3.6],pose:p),0.3,accuracy:1e-12)
        let corners=shape.corners(p);XCTAssertEqual(corners.count,4);XCTAssertEqual(corners.map(\.x).min()!,2,accuracy:1e-12);XCTAssertEqual(corners.map(\.y).max()!,4,accuracy:1e-12)
    }
    func testRotationKeepsVisibleCenterIncludingAsymmetricCleanupAndUnitConversion() throws {
        let shape=FurniturePlanFootprint(bounds:.init(min:[-40,15,-20],max:[10,132,20]));var p=pose();p.scale=0.01;p.heading = -37;p.x=1.2;p.z = -2.3
        let next=try XCTUnwrap(shape.rotated(p,to:213.7)),a=shape.center(p),b=shape.center(next)
        XCTAssertEqual(a.x,b.x,accuracy:1e-12);XCTAssertEqual(a.y,b.y,accuracy:1e-12);XCTAssertEqual(next.heading,-146.3,accuracy:1e-10)
        XCTAssertEqual(next.y,p.y);XCTAssertTrue(FurnitureQuickLayoutDraft.isPoseOnly(next,from:p));XCTAssertNil(shape.rotated(p,to:.nan))
    }
    @MainActor func testFloorUsesThinAxisTopSurfaceAndRejectsOutsideAmbiguousOrTiltedPlanes() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (_,scene)=try fixture(root)
        XCTAssertEqual(try XCTUnwrap(FurnitureLayoutAssist.floorHeight(scene:scene,at:[0,0])),0,accuracy:1e-12)
        XCTAssertNil(FurnitureLayoutAssist.floorHeight(scene:scene,at:[10,0]))
        let original=scene.catalog!.objects.first { $0.kind == .floor }!
        var transform=original.transform;transform[13] += 1
        let raised=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:original.dimensions,transform:transform)
        var changed=scene;changed.catalog = .init(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:scene.catalog!.objects+[raised])
        XCTAssertNil(FurnitureLayoutAssist.floorHeight(scene:changed,at:[0,0]))
        transform=[1,0,0,0,0,0,-1,0,0,1,0,0,0,1.4,0,1]
        let scanned=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[4,3,0],transform:transform)
        changed.catalog = .init(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:scene.catalog!.objects.filter { $0.kind != .floor }+[scanned])
        XCTAssertEqual(try XCTUnwrap(FurnitureLayoutAssist.floorHeight(scene:changed,at:[0,0])),1.4,accuracy:1e-12)
        transform=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
        let upright=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[4,3,0],transform:transform)
        changed.catalog = .init(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:scene.catalog!.objects.filter { $0.kind != .floor }+[upright])
        XCTAssertNil(FurnitureLayoutAssist.floorHeight(scene:changed,at:[0,0]))
    }
    @MainActor func testFloorUsesVisibleBottomAfterCleanupWithoutChangingScaleOrShape()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (_,scene)=try fixture(root)
        let shape=FurniturePlanFootprint(bounds:.init(min:[-40,15,-20],max:[40,132,20]));var p=pose();p.scale=0.01;p.y=4;p.shapeCorrection = .init(tiltX:-90)
        let next=try XCTUnwrap(FurnitureLayoutAssist.onFloor(p,footprint:shape,scene:scene))
        XCTAssertEqual(next.y,-0.15,accuracy:1e-12);XCTAssertEqual(next.y+shape.bounds.min[1]*next.scale,0,accuracy:1e-12)
        XCTAssertEqual(next.x,p.x);XCTAssertEqual(next.z,p.z);XCTAssertEqual(next.scale,p.scale);XCTAssertEqual(next.shapeCorrection,p.shapeCorrection)
    }
    @MainActor func testWallUsesThicknessGapSameSideFiniteSegmentAndReversedEndpoint()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (_,scene)=try fixture(root)
        let wall=scene.geometry!.walls[0];var p=pose();p.x=100;p.heading=17.3
        let next=try XCTUnwrap(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:wall,scene:scene))
        XCTAssertEqual(next.z,-1.25,accuracy:1e-10);XCTAssertEqual(next.x,1.6,accuracy:1e-10);XCTAssertEqual(next.heading,0,accuracy:1e-10);XCTAssertEqual(next.y,p.y)
        let reversed=PlanSurface(id:wall.id,kind:.wall,startX:wall.endX,startZ:wall.endZ,endX:wall.startX,endZ:wall.startZ,width:wall.width,height:wall.height,confidence:wall.confidence,curved:false)
        let other=try XCTUnwrap(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:reversed,scene:scene))
        XCTAssertEqual(other.x,next.x,accuracy:1e-10);XCTAssertEqual(other.z,next.z,accuracy:1e-10);XCTAssertEqual(other.heading,next.heading,accuracy:1e-10)
        p.x=0;p.z = -3;let outside=try XCTUnwrap(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:wall,scene:scene,gap:0.1));XCTAssertEqual(outside.z,-1.9,accuracy:1e-10)
    }
    @MainActor func testWallGeneralRotationAndAsymmetricFootprintRetainCenterAndYawChoice()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (_,scene)=try fixture(root)
        let wall=PlanSurface(id:UUID(),kind:.wall,startX:-2,startZ:-2,endX:2,endZ:2,width:sqrt(32),height:2.8,confidence:"test",curved:false)
        let shape=FurniturePlanFootprint(bounds:.init(min:[-40,0,-20],max:[10,132,20]));var p=pose();p.x=0;p.z=1;p.scale=0.01;p.heading=200-360
        let next=try XCTUnwrap(FurnitureLayoutAssist.againstWall(p,footprint:shape,wall:wall,scene:scene,gap:0.05)),center=shape.center(next),normal=SIMD2<Double>(-1/sqrt(2),1/sqrt(2))
        XCTAssertEqual(next.heading,-135,accuracy:1e-10);XCTAssertEqual(simd_dot(center,normal),0.25,accuracy:1e-10)
        XCTAssertEqual(shape.corners(next).map { simd_dot($0,normal) }.min()!,0.05,accuracy:1e-10)
    }
    @MainActor func testWallRefusesCurvesOversizeCenterlineAndInvalidGap()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (_,scene)=try fixture(root),wall=scene.geometry!.walls[0]
        var p=pose();p.z=wall.startZ;XCTAssertNil(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:wall,scene:scene))
        p.z=0
        for gap in [-1,.nan,.infinity,0.51] { XCTAssertNil(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:wall,scene:scene,gap:gap)) }
        let big=FurniturePlanFootprint(bounds:.init(min:[-5,0,-1],max:[5,1,1]));XCTAssertNil(FurnitureLayoutAssist.againstWall(p,footprint:big,wall:wall,scene:scene))
        let curved=PlanSurface(id:wall.id,kind:.wall,startX:wall.startX,startZ:wall.startZ,endX:wall.endX,endZ:wall.endZ,width:wall.width,height:wall.height,confidence:"test",curved:true)
        XCTAssertNil(FurnitureLayoutAssist.againstWall(p,footprint:footprint(),wall:curved,scene:scene))
    }
    @MainActor func testSingleCommitReopenChangesOnlyTwoPosesAndPreservesAssetsBindingsAndAppearance()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),room=project.document.rooms[0],initial=project.document,revision=initial.revision,bytes=try files(project.directory)
        let items=project.furnitureItems(for:scene);var draft=FurnitureQuickLayoutDraft(items.map(\.placement))
        for old in draft.placements.prefix(2) { var next=old;next.x += 0.2;next.z -= 0.3;next.heading=HomeRoomPose.normalizedHeading(next.heading+17.3);draft.set(next) }
        let preview=draft.preview(items);XCTAssertEqual(preview[2],items[2]);XCTAssertEqual(preview[0].placement.partColors,items[0].placement.partColors)
        XCTAssertEqual(try files(project.directory),bytes)
        let proposal=try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:draft.placements);XCTAssertEqual(proposal.changes.count,2)
        XCTAssertTrue(project.saveFurnitureLayout(proposal,expectedRevision:revision),project.error ?? "");XCTAssertEqual(project.document.revision,revision+1)
        let reopened=WholeHomeStore(directory:project.directory);XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,draft.placements)
        var normalized=reopened.document.rooms[0];normalized.furniturePlacements=room.furniturePlacements;XCTAssertEqual(try canonical(normalized),try canonical(room))
        XCTAssertEqual(reopened.document.layout,initial.layout);XCTAssertEqual(reopened.document.renderStyle,initial.renderStyle);XCTAssertEqual(reopened.document.presentationLighting,initial.presentationLighting)
        XCTAssertEqual(try files(reopened.directory).filter { $0.key != "project.json" },bytes.filter { $0.key != "project.json" })
        XCTAssertEqual(SceneStore(directory:reopened.roomDirectory(room)).document.points,scene.points)
    }
    @MainActor func testInvalidHiddenHistoricalDuplicateAndNonPoseChangesRejectWithoutWrite()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),room=project.document.rooms[0],pose=room.furniturePlacements![0],bytes=try files(project.directory)
        var next=pose;next.x += 1
        XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[]))
        XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[pose]))
        XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[next,next]))
        var hidden=room;hidden.furniturePlacements?.removeFirst();XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:hidden,placements:[next]))
        var invalid=next;invalid.surfaceColor = .init(hex:"#FFFFFF");XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[invalid]))
        invalid=next;invalid.scale *= 2;XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[invalid]))
        var historical=scene;historical.assets=nil;historical.catalog=nil;XCTAssertThrowsError(try FurnitureLayoutProposal.prepare(scene:historical,room:room,placements:[next]))
        XCTAssertEqual(try files(project.directory),bytes)
    }
    @MainActor func testStaleRoomSceneScanModelAndUnselectedUSDZRejectWholeBatch()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<7 {
            let (project,scene)=try fixture(root.appendingPathComponent("\(mutation)")),room=project.document.rooms[0],revision=project.document.revision
            var pose=room.furniturePlacements![0];pose.x += 0.2;let proposal=try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:[pose])
            switch mutation {
            case 0:var doc=project.document;doc.rooms[0].name="新名称";XCTAssertTrue(project.commit(doc))
            case 1:let other=WholeHomeStore(directory:project.directory);var doc=other.document;doc.rooms[0].name="另一窗口";XCTAssertTrue(other.commit(doc))
            case 2:let source=SceneStore(directory:project.roomDirectory(room));var doc=source.document;doc.points[0].x += 1;XCTAssertTrue(source.commit(doc))
            default:
                let file=mutation==3 ? project.roomDirectory(room).appendingPathComponent(scene.modelFile):mutation==4 ? project.roomDirectory(room).appendingPathComponent(scene.modelFile+".json"):project.furnitureURL(room.furnitureModels![mutation==5 ? 0:2])
                try Data("changed".utf8).write(to:file)
            }
            let bytes=try files(project.directory);XCTAssertFalse(project.saveFurnitureLayout(proposal,expectedRevision:revision));XCTAssertEqual(try files(project.directory),bytes)
        }
    }
    @MainActor func testExistingV12AndOrientedV13RoundTripsPreservePosesAndRawImportedModel()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),roomID=project.document.rooms[0].id
        for oriented in [false,true] {
            if oriented {
                let source=try XCTUnwrap(Bundle(for:Self.self).url(forResource:"FreeImport-CentimeterLying",withExtension:"usdz")),asset=try FurnitureImportAsset.stage(source,parent:root);defer { asset.discard() }
                let measured=try await asset.inspect(),draft=try FurnitureAdditionDraft.prepareImported(scene:scene,asset:asset,inspection:measured,orientation:.zUp,scale:0.01,title:"厘米模型",kind:nil,position:[0,0,0],heading:12.3,stagingParent:root);defer { draft.discard() }
                XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:roomID,expectedRevision:project.document.revision))
            }
            let room=project.room(roomID)!;var moved=room.furniturePlacements!
            for i in moved.indices { moved[i].x += 0.1;moved[i].heading=HomeRoomPose.normalizedHeading(moved[i].heading+3.7) }
            let proposal=try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:moved);XCTAssertTrue(project.saveFurnitureLayout(proposal,expectedRevision:project.document.revision))
            let package=root.appendingPathComponent("\(oriented).homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
            XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent("extract-\(oriented)")).version,oriented ? 13:12)
            let target=WholeHomeStore(directory:root.appendingPathComponent("target-\(oriented)"));await target.prepareProjectPackage(package);XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
            XCTAssertEqual(target.document.rooms[0].furniturePlacements,moved);XCTAssertEqual(target.document.rooms[0].addedObjects,project.room(roomID)!.addedObjects)
            XCTAssertEqual(target.document.furnitureModels,project.document.furnitureModels);XCTAssertEqual(target.document.layout,project.document.layout)
            XCTAssertEqual(SceneStore(directory:target.roomDirectory(target.document.rooms[0])).document.points,scene.points)
            for record in project.document.furnitureModels { XCTAssertEqual(try Data(contentsOf:project.furnitureURL(record)),try Data(contentsOf:target.furnitureURL(record))) }
        }
    }
    @MainActor func testGroupPoseOperationsSaveOneRevisionAndKeepUnselectedMetadataAndFiles()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),room=project.document.rooms[0],before=project.document,bytes=try files(project.directory)
        let poses=room.furniturePlacements!,selected=Set(poses.prefix(2).map(\.objectID)),shapes=Dictionary(uniqueKeysWithValues:poses.map { ($0.objectID,footprint()) })
        let group=try FurnitureGroupLayout(placements:poses,selected:selected,footprints:shapes);var draft=FurnitureQuickLayoutDraft(poses)
        XCTAssertTrue(draft.setBatch(try group.rotated(degrees:23.7)));let proposed=draft.placements;draft.undo();XCTAssertEqual(draft.placements,poses);draft.redo();XCTAssertEqual(draft.placements,proposed)
        XCTAssertEqual(try files(project.directory),bytes)
        let proposal=try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:proposed);XCTAssertTrue(project.saveFurnitureLayout(proposal,expectedRevision:before.revision))
        let reopened=WholeHomeStore(directory:project.directory);XCTAssertEqual(reopened.document.revision,before.revision+1);XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,proposed)
        XCTAssertEqual(proposed[2],poses[2]);XCTAssertEqual(try files(project.directory).filter { $0.key != "project.json" },bytes.filter { $0.key != "project.json" })
        var expected=before;expected.revision += 1;expected.rooms[0].furniturePlacements=proposed
        XCTAssertEqual(try canonical(reopened.document),try canonical(expected))
    }
    @MainActor func testGroupBatchCannotOverrideLaterProjectOrModelChanges()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),room=project.document.rooms[0],revision=project.document.revision,poses=room.furniturePlacements!
        let group=try FurnitureGroupLayout(placements:poses,selected:Set(poses.prefix(2).map(\.objectID)),footprints:Dictionary(uniqueKeysWithValues:poses.map { ($0.objectID,footprint()) }))
        var draft=FurnitureQuickLayoutDraft(poses);XCTAssertTrue(draft.setBatch(try group.translated(dx:0.2,dz:0.3)))
        let proposal=try FurnitureLayoutProposal.prepare(scene:scene,room:room,placements:draft.placements)
        let other=WholeHomeStore(directory:project.directory);var newer=other.document;newer.rooms[0].name="较新记录";XCTAssertTrue(other.commit(newer))
        let bytes=try files(project.directory);XCTAssertFalse(project.saveFurnitureLayout(proposal,expectedRevision:revision));XCTAssertEqual(try files(project.directory),bytes)
    }
}

import XCTest
import RealityKit

final class HomeRefinedModelTests:XCTestCase {
    @MainActor func testRetainedWallHeightMigrationPreservesFootprintsFurnitureAndTextures()async throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let output=workspace.appendingPathComponent("work/unified-wall-height-20261104"),directory=output.appendingPathComponent("model-release")
        guard FileManager.default.fileExists(atPath:directory.appendingPathComponent("normalization.json").path) else { throw XCTSkip("Retained wall-height migration fixture is absent") }
        let support=workspace.appendingPathComponent("work/universal-room-20261104/phone-final/after-support/HomeScene")
        let state=try JSONDecoder().decode(HomeRefinedModelFiles.State.self,from:Data(contentsOf:support.appendingPathComponent("RefinedModels/selection.json")))
        let capture=HomeStructureDraftFiles(root:support.appendingPathComponent("CreationDrafts")),draft=try capture.load(state.candidate.draftID),layout=try HomeFloorPlanFiles(capture:capture).load(draft:draft).plan
        let file=directory.appendingPathComponent("model.usdz"),root=try Entity.load(contentsOf:file),before=try Entity.load(contentsOf:workspace.appendingPathComponent("outputs/HomeScene-Double-Window-3D-v4.usdz"))
        let room=try XCTUnwrap(layout.rooms.first),ceiling=try XCTUnwrap(HomeDesignGeometry.floorElevation(room))+room.height
        func bounds(_ entity:Entity)->(SIMD3<Float>,SIMD3<Float>) {
            var low=SIMD3<Float>(repeating:.infinity),high=SIMD3<Float>(repeating:-.infinity)
            func visit(_ node:Entity) {
                if let mesh=node.components[ModelComponent.self] {
                    let matrix=node.transformMatrix(relativeTo:nil)
                    for model in mesh.mesh.contents.models { for part in model.parts { for v in part.positions { let p=matrix*SIMD4<Float>(v,1),q=SIMD3(p.x,p.y,p.z);low=simd_min(low,q);high=simd_max(high,q) } } }
                };for child in node.children{visit(child)}
            };visit(entity);return(low,high)
        }
        let report=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:directory.appendingPathComponent("normalization.json"))) as? [String:Any])
        let changed=try XCTUnwrap(report["changedWalls"] as? [[String:Any]]);XCTAssertEqual(changed.count,3)
        for item in changed {
            let name=try XCTUnwrap(item["name"] as? String),a=bounds(try XCTUnwrap(before.findEntity(named:name))),b=bounds(try XCTUnwrap(root.findEntity(named:name)))
            XCTAssertEqual(Double(b.1.y),ceiling,accuracy:0.002)
            XCTAssertEqual(a.0.y,b.0.y,accuracy:0.002)
            for axis in [0,2] { XCTAssertEqual(a.0[axis],b.0[axis],accuracy:0.002);XCTAssertEqual(a.1[axis],b.1[axis],accuracy:0.002) }
        }
        func textureCount(_ e:Entity)->Int {
            let own=e.components[ModelComponent.self]?.materials.filter{($0 as? PhysicallyBasedMaterial)?.baseColor.texture != nil}.count ?? 0
            return own+e.children.reduce(0){$0+textureCount($1)}
        }
        let textured=textureCount(root),originalTextured=textureCount(before)
        XCTAssertGreaterThan(originalTextured,0);XCTAssertEqual(textured,originalTextured)
        for name in ["Floor0"]+room.furniture.indices.map({"R0_Furniture\($0)"}) {
            guard let a=before.findEntity(named:name) else{continue};let b=try XCTUnwrap(root.findEntity(named:name)),old=bounds(a),new=bounds(b)
            XCTAssertLessThan(simd_length(old.0-new.0),0.002);XCTAssertLessThan(simd_length(old.1-new.1),0.002)
        }
        try await HomeGeneratedPresentation.inspectGroups(file,layout:layout)
        let digest=try HomeDesignRunFiles.fileDigest(file),old=state.candidate.catalog
        let catalog=SceneObjectCatalog(sceneID:old.sceneID,modelDigest:digest,scanDigest:old.scanDigest,objects:old.objects),names=HomeGeneratedPresentation.wallNames(layout:layout)
        let cut=SceneWallVisibilityRenderer();cut.capture(root);cut.apply(catalog:catalog,camera:[-7,8,7],cutaway:true,names:names)
        XCTAssertGreaterThan(cut.hiddenCount,0);cut.restore()
        let payload=UnifiedDeliveryPayload(title:state.candidate.title,draftID:draft.id,layoutDigest:layout.digest,modelDigest:digest,catalog:catalog,wallNames:names)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];try encoder.encode(payload).write(to:output.appendingPathComponent("refined-incoming.json"),options:.atomic)
        let proof:[String:Any]=["actualRealityKit":true,"changedWalls":changed.count,"confirmedWallHeight":room.height,"ceilingY":ceiling,"texturedMaterialSlots":textured,"footprintsAndBasesPreserved":true,"furnitureAndFloorBoundsPreserved":true,"wallGroupsAndCutawayPassed":true,"modelDigest":digest,"layoutDigest":layout.digest]
        try JSONSerialization.data(withJSONObject:proof,options:[.sortedKeys,.prettyPrinted]).write(to:output.appendingPathComponent("apple-load.json"),options:.atomic)
    }
    private struct UnifiedDeliveryPayload:Codable { let title:String;let draftID:UUID;let layoutDigest:String;let modelDigest:String;let catalog:SceneObjectCatalog;let wallNames:[UUID:String] }
    func testGeneratedWallMapRejectionAndReplacementArchive()throws {
        let root=HomeFloorTestFixture.root();defer{try? FileManager.default.removeItem(at:root)}
        let (capture,draft)=try HomeFloorTestFixture.capture(root.appendingPathComponent("Drafts"),plans:[.rectangle()])
        let floor=HomeFloorPlanFiles(capture:capture),layout=try floor.confirm(floor.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let source=root.appendingPathComponent("incoming.usdz");try Data("model A".utf8).write(to:source)
        let digest=HomeStructureDraft.digest(try Data(contentsOf:source)),catalog=try HomeGeneratedPresentation.catalog(layout:layout,modelDigest:digest)
        let names=HomeGeneratedPresentation.wallNames(layout:layout),files=HomeRefinedModelFiles(root:root.appendingPathComponent("Refined"),capture:capture)
        let original=try files.install(source:source,expectedModelDigest:digest,title:"原小屋",draftID:draft.id,expectedLayoutDigest:layout.digest,sourceSceneID:nil,catalog:catalog,wallNames:names)
        let context=UUID().uuidString,lamp=HomeRefinedLamp(id:UUID(),roomID:layout.rooms[0].id,contextID:context,control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),name:"原灯",kind:.ceiling,position:[0,2.6,0],circuitConfirmed:false)
        let bound=try files.save(lamps:[lamp],contextID:context,expected:original,sourceSceneID:nil)
        let before=try Data(contentsOf:files.root.appendingPathComponent("selection.json"))
        var invalid=names;invalid[UUID()]="HSWall_foreign"
        XCTAssertThrowsError(try files.install(source:source,expectedModelDigest:digest,title:"无效",draftID:draft.id,expectedLayoutDigest:layout.digest,sourceSceneID:nil,catalog:catalog,wallNames:invalid))
        XCTAssertEqual(before,try Data(contentsOf:files.root.appendingPathComponent("selection.json")))
        try Data("model B".utf8).write(to:source)
        let nextDigest=HomeStructureDraft.digest(try Data(contentsOf:source)),nextCatalog=try HomeGeneratedPresentation.catalog(layout:layout,modelDigest:nextDigest)
        let next=try files.install(source:source,expectedModelDigest:nextDigest,title:"新小屋",draftID:draft.id,expectedLayoutDigest:layout.digest,sourceSceneID:nil,catalog:nextCatalog,wallNames:names)
        XCTAssertNotEqual(next.state.candidate.id,bound.state.candidate.id);XCTAssertEqual(next.state.lamps,[lamp])
        let archives=try FileManager.default.contentsOfDirectory(at:files.root.appendingPathComponent("History"),includingPropertiesForKeys:nil)
        XCTAssertEqual(archives.count,1);XCTAssertEqual(try Data(contentsOf:archives[0]),before)
        XCTAssertEqual(try JSONDecoder().decode(HomeRefinedModelFiles.State.self,from:before).lamps,[lamp])
        XCTAssertTrue(FileManager.default.fileExists(atPath:bound.url.path));XCTAssertEqual(next.state.candidate.wallNames,names)
    }
    func testSelectionPersistsRestoresAndRejectsStaleLayoutAndDamagedAsset()throws {
        // New captures have no saved Scene yet; their ephemeral in-memory UUID
        // must not make the installed model disappear on the next app launch.
        for sceneID in [nil,UUID()] { try verifySelection(sourceSceneID:sceneID) }
    }
    private func verifySelection(sourceSceneID sceneID:UUID?)throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (capture,draft)=try HomeFloorTestFixture.capture(root.appendingPathComponent("Drafts"),plans:[.rectangle()])
        let floor=HomeFloorPlanFiles(capture:capture),layout=try floor.confirm(floor.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let source=root.appendingPathComponent("incoming.usdz"),bytes=Data("test model".utf8);try bytes.write(to:source)
        let sha=HomeStructureDraft.digest(bytes),catalog=SceneObjectCatalog(sceneID:layout.id,modelDigest:sha,scanDigest:layout.digest,objects:try HomeLocalMiniature.render(layout:layout).displayCatalog.objects)
        let files=HomeRefinedModelFiles(root:root.appendingPathComponent("Refined"),capture:capture)
        let original=try Data(contentsOf:capture.directory(draft.id).appendingPathComponent("layout.json"))
        let installed=try files.install(source:source,expectedModelDigest:sha,title:"精修小屋",draftID:draft.id,expectedLayoutDigest:layout.digest,sourceSceneID:sceneID,catalog:catalog)
        XCTAssertFalse(installed.state.active)
        let selected=try files.select(active:true,expected:installed,sourceSceneID:sceneID)
        XCTAssertTrue(try XCTUnwrap(files.load(sourceSceneID:sceneID)).state.active)
        XCTAssertThrowsError(try files.select(active:false,expected:installed,sourceSceneID:sceneID))
        let restored=try files.select(active:false,expected:selected,sourceSceneID:sceneID)
        XCTAssertFalse(try XCTUnwrap(files.load(sourceSceneID:sceneID)).state.active)
        XCTAssertNil(try files.load(sourceSceneID:UUID()))
        XCTAssertEqual(original,try Data(contentsOf:capture.directory(draft.id).appendingPathComponent("layout.json")))
        let context=UUID().uuidString,other=UUID().uuidString
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        func lamp(_ context:String)->HomeRefinedLamp { .init(id:UUID(),roomID:layout.rooms[0].id,contextID:context,control:control,name:"主灯",kind:.ceiling,position:[0,2.6,0],circuitConfirmed:false) }
        let first=lamp(context),second=HomeRefinedLamp(id:UUID(),roomID:layout.rooms[0].id,contextID:context,control:control,name:"灯带",kind:.strip,position:[0.2,2.6,0.2],circuitConfirmed:false,stripPath:[[0.2,2.6,0.2],[1.2,2.6,0.2],[1.2,2.6,0.8]],stripLevel:.ceiling)
        let bound=try files.save(lamps:[first,second],contextID:context,expected:restored,sourceSceneID:sceneID)
        XCTAssertEqual(try files.load(sourceSceneID:sceneID)?.state.lamps,[first,second])
        let mapped=try files.save(lamps:[lamp(other)],contextID:other,expected:bound,sourceSceneID:sceneID)
        let cleared=try files.save(lamps:[],contextID:context,expected:mapped,sourceSceneID:sceneID)
        XCTAssertEqual(cleared.state.lamps.count,1);XCTAssertEqual(cleared.state.lamps.first?.contextID,other)
        XCTAssertThrowsError(try files.save(lamps:[],contextID:context,expected:bound,sourceSceneID:sceneID))
        var outside=first
        outside = .init(id:first.id,roomID:first.roomID,contextID:context,control:control,name:first.name,kind:first.kind,position:[900,2.6,900],circuitConfirmed:false)
        XCTAssertThrowsError(try files.save(lamps:[outside],contextID:context,expected:cleared,sourceSceneID:sceneID))
        XCTAssertThrowsError(try files.save(lamps:[first],contextID:other,expected:cleared,sourceSceneID:sceneID))
        var legacy=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(cleared.state)) as? [String:Any]);legacy.removeValue(forKey:"lamps")
        XCTAssertTrue(try JSONDecoder().decode(HomeRefinedModelFiles.State.self,from:JSONSerialization.data(withJSONObject:legacy)).lamps.isEmpty)
        XCTAssertEqual(original,try Data(contentsOf:capture.directory(draft.id).appendingPathComponent("layout.json")))
        let same=try files.install(source:source,expectedModelDigest:sha,title:"精修小屋",draftID:draft.id,expectedLayoutDigest:layout.digest,sourceSceneID:sceneID,catalog:catalog)
        XCTAssertEqual(same.state.candidate.id,installed.state.candidate.id)
        _=try floor.confirm(layout,draft:draft,expectedDigest:HomeStructureDraft.digest(original))
        XCTAssertNil(try files.load(sourceSceneID:sceneID))
        XCTAssertThrowsError(try files.select(active:true,expected:restored,sourceSceneID:sceneID))
        try Data("damaged model".utf8).write(to:installed.url)
        XCTAssertThrowsError(try files.load(sourceSceneID:sceneID))
    }

    /// Local developer integration fixture; no private residential asset is
    /// checked into this repository. Uses Apple's loader on the exact delivered file.
    @available(macOS 15.0, *) @MainActor func testRetainedRefinedAssetAndPrepareDelivery()async throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source=workspace.appendingPathComponent("outputs/HomeScene-Double-Window-3D-v4.usdz"),captureRoot=workspace.appendingPathComponent("work/double-window-refine-v4/phone-final-reconnected/after-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:source.path),FileManager.default.fileExists(atPath:captureRoot.path) else { throw XCTSkip("Private development candidate is not present") }
        let capture=HomeStructureDraftFiles(root:captureRoot),draft=try XCTUnwrap(capture.recent().first),layout=try HomeFloorPlanFiles(capture:capture).load(draft:draft).plan
        XCTAssertEqual(layout.revision,4)
        let sha=HomeStructureDraft.digest(try Data(contentsOf:source))
        let originalCatalog=try HomeLocalMiniature.render(layout:layout).displayCatalog
        let catalog=SceneObjectCatalog(sceneID:layout.id,modelDigest:sha,scanDigest:layout.digest,objects:originalCatalog.objects)
        let model=Entity();model.addChild(try await Entity(contentsOf:source))
        let authoredLightsRemoved=HomeMiniatureStudio.removeAuthoredLights(from:model)
        var nodes=[SceneRenderNode](),entities=[String:[Entity]](),meshCount=0,triangles=0,materialKinds:[String:Int]=[:]
        func visit(_ entity:Entity) {
            if let mesh=entity.components[ModelComponent.self] {
                entities[entity.name,default:[]].append(entity)
                meshCount+=1
                for material in mesh.materials { materialKinds[String(describing:type(of:material)),default:0]+=1 }
                triangles+=mesh.mesh.contents.models.reduce(0) { $0+$1.parts.reduce(0) { $0+($1.triangleIndices?.count ?? 0)/3 } }
                let t=entity.transformMatrix(relativeTo:model)
                nodes.append(.init(key:String(nodes.count),name:entity.name,transform:(0..<4).flatMap { c in (0..<4).map { Double(t[c][$0]) } }))
            }
            for child in entity.children { visit(child) }
        }
        visit(model)
        let walls=catalog.objects.filter{$0.kind == .wall},wallNames=HomeRefinedModel.wallNames(catalog)
        for wall in walls {
            let name=try XCTUnwrap(wallNames[wall.id]),entity=try XCTUnwrap(entities[name]?.first),mesh=try XCTUnwrap(entity.components[ModelComponent.self])
            XCTAssertEqual(nodes.filter{$0.name==name}.count,1)
            let matrix=entity.transformMatrix(relativeTo:model),inverse=try XCTUnwrap(ScanPhotoProjection.matrix(wall.transform)?.inverse)
            let positions=mesh.mesh.contents.models.flatMap{$0.parts.flatMap{Array($0.positions)}}.map { v -> SIMD3<Double> in
                let p=matrix*SIMD4<Float>(v,1),q=inverse*SIMD4<Double>(Double(p.x),Double(p.y),Double(p.z),1)
                return .init(q.x,q.y,q.z)
            }
            XCTAssertFalse(positions.isEmpty)
            XCTAssertEqual(try XCTUnwrap(positions.map(\.x).min()),-wall.dimensions[0]/2,accuracy:0.003)
            XCTAssertEqual(try XCTUnwrap(positions.map(\.x).max()),wall.dimensions[0]/2,accuracy:0.003)
            XCTAssertEqual(try XCTUnwrap(positions.map(\.y).min()),0,accuracy:0.003)
            XCTAssertEqual(try XCTUnwrap(positions.map(\.y).max()),wall.dimensions[1],accuracy:0.003)
            XCTAssertTrue(positions.allSatisfy{abs($0.z)<=wall.dimensions[2]/2+0.003})
        }
        let visibility=SceneWallVisibilityRenderer();visibility.capture(model)
        let camera=[-7.0,8.0,7.0]
        let hidden=SceneCutawayGeometry.hiddenObjects(catalog:catalog,camera:camera,eligibleWalls:Set(wallNames.keys))
        visibility.apply(catalog:catalog,camera:camera,cutaway:true,names:wallNames)
        XCTAssertGreaterThan(visibility.hiddenCount,0)
        for wall in walls { XCTAssertEqual(entities[try XCTUnwrap(wallNames[wall.id])]?.first?.isEnabled,!hidden.contains(wall.id)) }
        visibility.restore()
        XCTAssertTrue(walls.allSatisfy{entities[wallNames[$0.id]!]?.first?.isEnabled==true})
        XCTAssertEqual(meshCount,161);XCTAssertEqual(triangles,66752)
        let out=workspace.appendingPathComponent("work/refined-app-install-20261104")
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        let payload=DeliveryPayload(title:"卧室与卫生间",draftID:draft.id,layoutDigest:layout.digest,modelDigest:sha,catalog:catalog)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        try encoder.encode(payload).write(to:out.appendingPathComponent("refined-incoming.json"),options:.atomic)
        let report:[String:Any]=["meshes":meshCount,"triangles":triangles,"materialKinds":materialKinds,"walls":walls.count,"matchedWalls":wallNames.count,"actualRealityKitLoad":true,"authoredLightsRemoved":authoredLightsRemoved,"wallBoundsAudited":true,"cutawayAndRestoreVerified":true,"modelDigest":sha,"layoutDigest":layout.digest,"nodeNames":nodes.map(\.name)]
        try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys,.prettyPrinted]).write(to:out.appendingPathComponent("apple-load.json"),options:.atomic)
    }
    private struct DeliveryPayload:Codable {
        let title:String;let draftID:UUID;let layoutDigest:String;let modelDigest:String;let catalog:SceneObjectCatalog
    }
}

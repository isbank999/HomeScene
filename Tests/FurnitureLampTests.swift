import XCTest
import RealityKit
import CryptoKit
import simd

final class FurnitureLampTests:XCTestCase {
    private let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light")
    private func control(_ id:ControlID?=nil,value:NSNumber?=true,reachable:Bool=true,type:String="power",service:String="light",readable:Bool=true,writable:Bool=true)->DeviceControl {
        .init(id:id ?? .init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),homeName:"测试家庭",name:"同名灯",room:"测试房间",type:type,serviceType:service,reachable:reachable,readable:readable,writable:writable,value:value)
    }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("LampTest-"+UUID().uuidString) }
    private func bytes(_ root:URL)throws->[String:String] { var result:[String:String]=[:];for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) { let file=root.appendingPathComponent(name);if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[name]=try SceneAssetDigests.hash(file) } };return result }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument) {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition().buildDraft(in:source)
        let scene=SceneStore(directory:source);scene.setStructureChecked(true);XCTAssertTrue(scene.acceptScan());scene.bind(control().id,x:0,y:1,z:0)
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"测试房间"))
        for (i,kind) in [FurnitureCatalogKind.floorLamp,.pendantLamp,.chair].enumerated() {
            let draft=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:kind,palette:.naturalWood,dimensions:kind.defaultDimensions),title:kind.title,position:[Double(i)-1,kind == .pendantLamp ? 1.8:0,0],heading:17.3,stagingParent:root);defer { draft.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:project.document.rooms[0].id,expectedRevision:project.document.revision))
        };return (project,scene.document)
    }
    @MainActor private func bind(_ project:WholeHomeStore,_ scene:SceneDocument,index:Int=0,device:DeviceControl,context:String)throws {
        let room=project.document.rooms[0],id=room.furniturePlacements![index].objectID
        let proposal=try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:id,selected:device,contextID:context,policy:policy)
        XCTAssertTrue(project.saveLampBinding(proposal,expectedRevision:project.document.revision),project.error ?? "")
    }
    func testStateChecksPermissionTypeOfflineBusyErrorsAndUnknownBeforeKnownValue() {
        func state(_ device:DeviceControl?,authorized:Bool=true,busy:Bool=false,error:String?=nil)->FurnitureLampState { .evaluate(control:device,authorized:authorized,busy:busy,error:error,policy:policy) }
        XCTAssertEqual(state(control()).status,.on);XCTAssertEqual(state(control(value:false)).status,.off)
        XCTAssertEqual(state(nil).status,.unmatched);XCTAssertFalse(state(nil).canToggle)
        XCTAssertEqual(state(control(),authorized:false).status,.denied);XCTAssertFalse(state(control(),authorized:false).canToggle)
        XCTAssertEqual(state(control(reachable:false)).status,.offline);XCTAssertFalse(state(control(reachable:false)).canToggle)
        XCTAssertEqual(state(control(),busy:true).status,.busy);XCTAssertFalse(state(control(),busy:true).canToggle)
        for bad in [control(type:"brightness"),control(service:"socket"),control(readable:false),control(writable:false)] { XCTAssertEqual(state(bad).status,.unsupported);XCTAssertFalse(state(bad).canToggle) }
        XCTAssertEqual(state(control(value:nil)).status,.unknown);XCTAssertTrue(state(control(value:nil)).canToggle)
        XCTAssertEqual(state(control(value:.init(value:Double.nan))).status,.unknown)
        XCTAssertEqual(state(control(),error:"write failed").status,.failed);XCTAssertTrue(state(control(),error:"failed").canToggle)
    }
    func testLocalMappingKeepsOriginalAndOtherContextsAndRejectsInvalidContext()throws {
        let original=control().id,mac=control().id,other=control().id,a=UUID().uuidString,b=UUID().uuidString
        let binding=FurnitureLampBinding(objectID:UUID(),sourceScanDigest:String(repeating:"a",count:64),control:original)
        let changed=try binding.mapped(to:mac,contextID:a).mapped(to:other,contextID:b)
        XCTAssertEqual(changed.control,original);XCTAssertEqual(changed.resolved(contextID:a),mac);XCTAssertEqual(changed.resolved(contextID:b),other);XCTAssertEqual(changed.resolved(contextID:UUID().uuidString),original)
        XCTAssertThrowsError(try binding.mapped(to:mac,contextID:"bad"))
    }
    @MainActor func testSaveReopenAndUnbindChangesOnlyOneManifestAndKeepsMarkersAssetsAndPose()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),before=project.document,files=try bytes(project.directory),device=control(),context=UUID().uuidString
        try bind(project,scene,device:device,context:context)
        XCTAssertEqual(project.document.revision,before.revision+1);XCTAssertEqual(try bytes(project.directory).filter { $0.key != "project.json" },files.filter { $0.key != "project.json" })
        let reopened=WholeHomeStore(directory:project.directory),room=reopened.document.rooms[0];XCTAssertEqual(room.lampBindings?.first?.resolved(contextID:context),device.id)
        var expected=before;expected.revision += 1;expected.rooms[0].lampBindings=room.lampBindings
        XCTAssertEqual(try LampBindingFingerprint.encode(reopened.document),try LampBindingFingerprint.encode(expected))
        XCTAssertEqual(reopened.lampTargets(for:scene,contextID:context).count,1)
        let proposal=try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:room.lampBindings![0].objectID,selected:nil,contextID:context,policy:policy)
        XCTAssertTrue(reopened.saveLampBinding(proposal,expectedRevision:reopened.document.revision));XCTAssertNil(reopened.document.rooms[0].lampBindings)
        XCTAssertEqual(SceneStore(directory:reopened.roomDirectory(room)).document.points,scene.points)
    }
    @MainActor func testHiddenRestoredRemovedAndUnacceptedRoomTargetsCannotLeak()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),context=UUID().uuidString
        try bind(project,scene,device:control(),context:context);let room=project.document.rooms[0],pose=room.furniturePlacements![0]
        XCTAssertTrue(project.saveFurniturePlacement(nil,objectID:pose.objectID,roomID:room.id,expectedRevision:project.document.revision));XCTAssertTrue(project.lampTargets(for:scene,contextID:context).isEmpty);XCTAssertNotNil(project.document.rooms[0].lampBindings)
        XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:pose.objectID,roomID:room.id,expectedRevision:project.document.revision));XCTAssertEqual(project.lampTargets(for:scene,contextID:context).count,1)
        var unchecked=scene;unchecked.review?.acceptedAt=nil;XCTAssertTrue(project.lampTargets(for:unchecked,contextID:context).isEmpty)
        var newScan=scene;newScan.id=UUID();XCTAssertTrue(project.lampTargets(for:newScan,contextID:context).isEmpty)
        XCTAssertTrue(project.removeAddedObject(objectID:pose.objectID,roomID:room.id,expectedRevision:project.document.revision));XCTAssertNil(project.document.rooms[0].lampBindings)
    }
    @MainActor func testWrongDeviceHiddenAndUnknownModelCannotBeBound()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),room=project.document.rooms[0],id=room.furniturePlacements![0].objectID,context=UUID().uuidString,files=try bytes(project.directory)
        for invalid in [control(service:"socket"),control(type:"brightness"),control(writable:false)] { XCTAssertThrowsError(try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:id,selected:invalid,contextID:context,policy:policy)) }
        XCTAssertThrowsError(try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:UUID(),selected:control(),contextID:context,policy:policy))
        var hidden=room;hidden.furniturePlacements=[];XCTAssertThrowsError(try FurnitureLampProposal.prepare(scene:scene,room:hidden,objectID:id,selected:control(),contextID:context,policy:policy))
        XCTAssertEqual(try bytes(project.directory),files)
    }
    @MainActor func testSamePhysicalLightMayExplicitlyDriveTwoModelsWithoutIDNameMatching()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),device=control(),context=UUID().uuidString
        try bind(project,scene,device:device,context:context);try bind(project,scene,index:1,device:device,context:context)
        XCTAssertEqual(project.lampTargets(for:scene,contextID:context).map(\.control),[device.id,device.id])
        let sameName=control();XCTAssertNotEqual(device.id,sameName.id)
        XCTAssertEqual(FurnitureLampState.evaluate(control:[sameName].first { $0.id==device.id },authorized:true,busy:false,error:nil,policy:policy).status,.unmatched)
    }
    @MainActor func testRoomAssetModelAndOtherWindowChangesRejectWholeBindingSave()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<5 {
            let (project,scene)=try fixture(root.appendingPathComponent("\(mutation)")),room=project.document.rooms[0],revision=project.document.revision
            let proposal=try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:room.furniturePlacements![0].objectID,selected:control(),contextID:UUID().uuidString,policy:policy)
            if mutation==0 { let other=WholeHomeStore(directory:project.directory);var next=other.document;next.rooms[0].name="新记录";XCTAssertTrue(other.commit(next)) }
            else {
                let file=mutation==1 ? project.roomDirectory(room).appendingPathComponent("scene.json"):mutation==2 ? project.roomDirectory(room).appendingPathComponent(scene.modelFile):mutation==3 ? project.roomDirectory(room).appendingPathComponent(scene.modelFile+".json"):project.furnitureURL(room.furnitureModels![0])
                try Data("changed".utf8).write(to:file)
            }
            let before=try bytes(project.directory);XCTAssertFalse(project.saveLampBinding(proposal,expectedRevision:revision));XCTAssertEqual(try bytes(project.directory),before)
        }
    }
    @MainActor func testValidationRejectsInvalidDigestUnknownModelDuplicateOrInvalidContexts()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root),record=project.document.furnitureModels[0],device=control()
        let binding=FurnitureLampBinding(objectID:record.objectID,sourceScanDigest:record.sourceScanDigest,control:device.id)
        var doc=project.document;doc.rooms[0].lampBindings=[binding,binding];XCTAssertFalse(doc.isValid)
        doc=project.document;doc.rooms[0].lampBindings=[.init(objectID:UUID(),sourceScanDigest:record.sourceScanDigest,control:device.id)];XCTAssertFalse(doc.isValid)
        doc=project.document;doc.rooms[0].lampBindings=[.init(objectID:record.objectID,sourceScanDigest:"bad",control:device.id)];XCTAssertFalse(doc.isValid)
        doc=project.document;var bad=binding;bad.localControls=["bad":device.id];doc.rooms[0].lampBindings=[bad];XCTAssertFalse(doc.isValid)
        XCTAssertEqual(scene.schemaVersion,1)
    }
    @MainActor func testV15RoundTripPreservesAndLocalMappingWinsOnReimport()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (source,scene)=try fixture(root),phone=control(),mac=control(),context=UUID().uuidString
        try bind(source,scene,device:phone,context:UUID().uuidString)
        let package=root.appendingPathComponent("v15.homescene");try WholeHomePackage.create(document:source.document,directory:source.directory,output:package)
        XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent("extract")).version,15)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(package,contextID:context);XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let importedScene=SceneStore(directory:target.roomDirectory(target.document.rooms[0])).document;try bind(target,importedScene,device:mac,context:context)
        await target.prepareProjectPackage(package,contextID:context);XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        XCTAssertEqual(target.lampTargets(for:importedScene,contextID:context).first?.control,mac.id);XCTAssertEqual(target.document.rooms[0].lampBindings?.first?.control,phone.id)
        let binding=try XCTUnwrap(source.document.rooms[0].lampBindings?.first),remove=try FurnitureLampProposal.prepare(scene:scene,room:source.document.rooms[0],objectID:binding.objectID,selected:nil,contextID:context,policy:policy)
        XCTAssertTrue(source.saveLampBinding(remove,expectedRevision:source.document.revision));let cleared=root.appendingPathComponent("cleared.homescene");try WholeHomePackage.create(document:source.document,directory:source.directory,output:cleared);XCTAssertEqual(try WholeHomePackage.extract(cleared,to:root.appendingPathComponent("clear-extract")).version,11)
    }
    @MainActor func testForgedV14HeaderRejectsBindingsAndLeavesDestinationAbsent()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let (project,scene)=try fixture(root);try bind(project,scene,device:control(),context:UUID().uuidString)
        let package=root.appendingPathComponent("original.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
        let data=try Data(contentsOf:package),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) }
        var header=try JSONDecoder().decode(WholeHomePackage.Header.self,from:data[44..<(44+length)]);header = .init(version:14,project:header.project,entries:header.entries)
        let encoded=try JSONEncoder().encode(header);var forged=Data(data.prefix(8));forged.append(contentsOf:(0..<4).map { UInt8((encoded.count >> ($0*8))&255) });forged.append(Data(SHA256.hash(data:encoded)));forged.append(encoded);forged.append(data[(44+length)...])
        let file=root.appendingPathComponent("forged.homescene"),destination=root.appendingPathComponent("extract");try forged.write(to:file)
        XCTAssertThrowsError(try WholeHomePackage.extract(file,to:destination));XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
    }
    func testRayTrianglesAndBoundsRespectFiniteRaysAndHoles() {
        let ray=FurnitureLampRay(origin:[0,0,3],direction:[0,0,-1]);XCTAssertEqual(ray.triangle([-1,-1,0],[1,-1,0],[0,1,0]),3)
        XCTAssertNil(ray.triangle([2,-1,0],[4,-1,0],[3,1,0]));XCTAssertNil(FurnitureLampRay(origin:[0,0,-1],direction:[0,0,-1]).triangle([-1,-1,0],[1,-1,0],[0,1,0]))
        XCTAssertTrue(ray.intersects(min:[-1,-1,-1],max:[1,1,1],before:4));XCTAssertFalse(ray.intersects(min:[2,-1,-1],max:[4,1,1],before:4));XCTAssertFalse(FurnitureLampRay(origin:[0,0,0],direction:[0,0,0]).isValid)
    }
    func testForegroundLampOrWallCannotBeBypassedByMarkerBehindIt()throws {
        let ray=FurnitureLampRay(origin:[0,0,3],direction:[0,0,-1])
        XCTAssertEqual(try XCTUnwrap(ray.sphere(center:[0,0,0],radius:0.16)),2.84,accuracy:1e-8)
        XCTAssertFalse(FurnitureLampRay.prefersMarker(distance:2.84,surface:2.0))
        XCTAssertFalse(FurnitureLampRay.prefersMarker(distance:2.84,surface:2.84))
        XCTAssertTrue(FurnitureLampRay.prefersMarker(distance:1.0,surface:2.0));XCTAssertTrue(FurnitureLampRay.prefersMarker(distance:2.84,surface:nil))
        XCTAssertFalse(FurnitureLampRay.prefersMarker(distance:nil,surface:2));XCTAssertNil(ray.sphere(center:[2,0,0],radius:0.16))
    }
    @MainActor func testActualRayOcclusionHiddenNodesAndSpoofedWrapperNames()throws {
        let root=Entity(),model=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]),id=UUID();root.addChild(model)
        let caster=FurnitureLampRaycaster(),ray=FurnitureLampRay(origin:[0,0,3],direction:[0,0,-1]);XCTAssertEqual(try caster.hit(ray:ray,root:root,models:[id:model])?.modelID,id)
        let wall=ModelEntity(mesh:.generateBox(size:0.5),materials:[SimpleMaterial()]);wall.position.z=1;wall.name="HomeSceneFurniture-"+id.uuidString;root.addChild(wall)
        XCTAssertNil(try caster.hit(ray:ray,root:root,models:[id:model])?.modelID)
        wall.isEnabled=false;XCTAssertEqual(try caster.hit(ray:ray,root:root,models:[id:model])?.modelID,id)
        wall.isEnabled=true;XCTAssertEqual(try caster.hit(ray:ray,root:root,models:[id:model],excluding:[ObjectIdentifier(wall)])?.modelID,id)
        model.scale=[0.01,0.01,0.01];wall.isEnabled=false;XCTAssertEqual(try caster.hit(ray:ray,root:root,models:[id:model])?.modelID,id)
    }
    @MainActor func testAuthoredDoorHoleAllowsActualRayButSolidWallOccludes()throws {
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) };var plan=ManualRoomPlan.rectangle();plan.openings=[try XCTUnwrap(plan.newOpening(kind:.door,wallID:plan.vertices[0].id,height:2.8))]
        let doc=try ManualRoomDefinition(width:plan.width,depth:plan.depth,plan:plan).buildDraft(in:folder),root=try Entity.load(contentsOf:folder.appendingPathComponent(doc.modelFile))
        let lamp=ModelEntity(mesh:.generateBox(size:0.25),materials:[SimpleMaterial()]),id=UUID();lamp.position=[0,1,0];root.addChild(lamp)
        let caster=FurnitureLampRaycaster();XCTAssertEqual(try caster.hit(ray:.init(origin:[0,1,-3],direction:[0,0,1]),root:root,models:[id:lamp])?.modelID,id)
        XCTAssertNil(try caster.hit(ray:.init(origin:[1,1,-3],direction:[0,0,1]),root:root,models:[id:lamp])?.modelID)
    }
    @MainActor func testStatusRendererUpdatesBusyOfflineAndPermissionWithoutChangingDisplayGeometry()async throws {
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) };let (project,scene)=try fixture(folder),items=project.furnitureItems(for:scene),root=Entity(),renderer=FurnitureSceneRenderer();renderer.capture(root)
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in renderer.apply(items,catalog:scene.catalog,to:root) { busy,error in if !busy { if let error { continuation.resume(throwing:NSError(domain:error,code:1)) } else { continuation.resume() } } } }
        let initial=renderer.visibleGeometry,device=control(),targets=items.prefix(2).map { FurnitureLampTarget(objectID:$0.record.objectID,modelID:$0.record.id,control:device.id) },status=FurnitureLampRenderer()
        status.apply(targets:targets,controls:[device],authorized:true,busy:[],errors:[:],policy:policy,furniture:renderer,to:root)
        XCTAssertEqual(status.states.count,2);XCTAssertEqual(status.activeLights.count,1);XCTAssertEqual(status.control(for:items[0].record.id),device.id)
        status.apply(targets:targets,controls:[device],authorized:true,busy:[device.id],errors:[:],policy:policy,furniture:renderer,to:root);XCTAssertEqual(status.states[items[0].record.id]?.status,.busy);XCTAssertNil(status.control(for:items[0].record.id))
        status.apply(targets:targets,controls:[control(device.id,reachable:false)],authorized:true,busy:[],errors:[:],policy:policy,furniture:renderer,to:root);XCTAssertEqual(status.states[items[0].record.id]?.status,.offline);XCTAssertTrue(status.activeLights.isEmpty)
        status.apply(targets:targets,controls:[device],authorized:false,busy:[],errors:[:],policy:policy,furniture:renderer,to:root);XCTAssertEqual(status.states[items[0].record.id]?.status,.denied);XCTAssertNil(status.control(for:items[0].record.id));XCTAssertEqual(renderer.visibleGeometry,initial)
        status.clear();XCTAssertTrue(status.states.isEmpty);XCTAssertEqual(renderer.activeCount,3)
    }
}

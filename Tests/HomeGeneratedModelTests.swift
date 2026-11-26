import XCTest
import Foundation
import RealityKit

final class HomeGeneratedModelTests:XCTestCase {
    func testPrepareRetainedUniversalSubmissionWithoutNetwork()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let support=workspace.appendingPathComponent("work/unified-wall-height-20261104/phone-after-model/HomeScene")
        guard FileManager.default.fileExists(atPath:support.path) else{throw XCTSkip("Private current source backup is absent")}
        let state=try JSONDecoder().decode(HomeRefinedModelFiles.State.self,from:Data(contentsOf:support.appendingPathComponent("RefinedModels/selection.json")))
        let capture=HomeStructureDraftFiles(root:support.appendingPathComponent("CreationDrafts")),draft=try capture.load(state.candidate.draftID),layout=try HomeFloorPlanFiles(capture:capture).load(draft:draft).plan
        let submission=try HomeDesignSubmission.make(files:capture,draft:draft,layout:layout)
        XCTAssertEqual(submission.layout.rooms.count,1);XCTAssertEqual(submission.photos.count,24);XCTAssertEqual(layout.digest,state.candidate.layoutDigest)
        let output=workspace.appendingPathComponent("work/universal-room-20261104/submission-preparation-check")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let request=HomeDesignRequest(id:UUID(),inputDigest:submission.inputs.digest)
        let packet=SubmissionPayload(version:1,inputs:submission.inputs,request:request,layoutData:submission.layoutData,photosData:submission.photosData)
        try encoder.encode(packet).write(to:output.appendingPathComponent("submission.json"),options:.atomic)
        try JSONSerialization.data(withJSONObject:submission.estimateBody(),options:[.sortedKeys]).write(to:output.appendingPathComponent("estimate-body.json"),options:.atomic)
        try JSONSerialization.data(withJSONObject:Dictionary(uniqueKeysWithValues:submission.paths.map{($0.key.uuidString,$0.value.path)}),options:[.sortedKeys]).write(to:output.appendingPathComponent("photo-paths.json"),options:.atomic)
    }
    private struct SubmissionPayload:Encodable { let version:Int;let inputs:HomeDesignInputs;let request:HomeDesignRequest;let layoutData:Data;let photosData:Data }
    @MainActor func testWindowTreatmentMeshesLoadAndRemainInSourceWallGroups()async throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory=workspace.appendingPathComponent("work/window-appearance-20261104/compiler-fixtures")
        guard FileManager.default.fileExists(atPath:directory.appendingPathComponent("verification.json").path) else { throw XCTSkip("Run the window-treatment compiler fixture first") }
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:Data(contentsOf:directory.appendingPathComponent("layout.json")))
        let delivery=directory.appendingPathComponent("delivery"),manifest=try JSONDecoder().decode(HomeGeneratedManifest.self,from:Data(contentsOf:delivery.appendingPathComponent("manifest.json")))
        try await HomeGeneratedRealityAudit.inspect(delivery.appendingPathComponent("model.usdz"),manifest:manifest,layout:layout)
        let root=try Entity.load(contentsOf:delivery.appendingPathComponent("model.usdz"))
        var curtainCount=0,railCount=0
        func modelCount(_ entity:Entity)->Int {
            (entity.components[ModelComponent.self] == nil ? 0:1)+entity.children.reduce(0){$0+modelCount($1)}
        }
        func visit(_ entity:Entity) {
            if entity.name.hasPrefix("HSFixture_"),entity.name.contains("curtain") {
                curtainCount+=1;XCTAssertTrue(entity.parent?.name.hasPrefix("HSWall_")==true)
                XCTAssertGreaterThan(modelCount(entity),0)
            }
            if entity.name.hasPrefix("HSFixture_"),entity.name.hasSuffix("rail") { railCount+=1 }
            for child in entity.children { visit(child) }
        }
        visit(root);XCTAssertEqual(curtainCount,3);XCTAssertEqual(railCount,2)
    }
    @MainActor func testUniversalCompilerRoomsLoadWithActualWallGroupsAndTextures()async throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory=workspace.appendingPathComponent("work/universal-room-20261104/compiler-fixtures-release")
        guard FileManager.default.fileExists(atPath:directory.appendingPathComponent("verification.json").path) else { throw XCTSkip("Run the offline universal room compiler fixture first") }
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:Data(contentsOf:directory.appendingPathComponent("layout.json")))
        let delivery=directory.appendingPathComponent("delivery"),manifest=try JSONDecoder().decode(HomeGeneratedManifest.self,from:Data(contentsOf:delivery.appendingPathComponent("manifest.json")))
        let url=delivery.appendingPathComponent("model.usdz")
        try await HomeGeneratedRealityAudit.inspect(url,manifest:manifest,layout:layout)
        let catalog=try HomeGeneratedPresentation.catalog(layout:layout,modelDigest:try HomeDesignRunFiles.fileDigest(url))
        XCTAssertEqual(HomeGeneratedPresentation.wallNames(layout:layout).count,10)
        let root=try Entity.load(contentsOf:url)
        var textured=0,names:[String:Int]=[:]
        func visit(_ entity:Entity) {
            names[entity.name,default:0]+=1
            if let mesh=entity.components[ModelComponent.self] { textured+=mesh.materials.filter{ ($0 as? PhysicallyBasedMaterial)?.baseColor.texture != nil }.count }
            for child in entity.children{visit(child)}
        };visit(root);XCTAssertGreaterThan(textured,0)
        try JSONSerialization.data(withJSONObject:names,options:[.sortedKeys,.prettyPrinted]).write(to:directory.appendingPathComponent("apple-node-names.json"),options:.atomic)
        try await HomeGeneratedPresentation.inspectGroups(url,layout:layout)
        let visibility=SceneWallVisibilityRenderer();visibility.capture(root)
        visibility.apply(catalog:catalog,camera:[10,6,10],cutaway:true,names:HomeGeneratedPresentation.wallNames(layout:layout))
        XCTAssertGreaterThan(visibility.hiddenCount,0);visibility.restore()
    }
    struct Fixture:Decodable { let directory:String;let coordinatorDirectory:String;let modelJob:UUID;let approvalID:UUID;let previewJob:UUID }
    func fixture()throws->(Fixture,HomeDesignRun,HomeDesignSubmission,HomeGeneratedManifest,URL) {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path=root.appendingPathComponent("work/whole-home-delivery/integration.json")
        guard FileManager.default.fileExists(atPath:path.path) else { throw XCTSkip("Actual Blender whole-home fixture absent") }
        let f=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:path)),directory=URL(fileURLWithPath:f.directory)
        struct Submission:Decodable { let inputs:HomeDesignInputs;let request:HomeDesignRequest;let layoutData:Data;let photosData:Data }
        let c=URL(fileURLWithPath:f.coordinatorDirectory),source=try JSONDecoder().decode(Submission.self,from:Data(contentsOf:c.appendingPathComponent("submission.json")))
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:source.layoutData).validated(),photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:source.photosData)
        let snapshot=HomeDesignSubmission(inputs:source.inputs,layout:layout,layoutData:source.layoutData,photosData:source.photosData,photos:photos,paths:[:])
        let result=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:c.appendingPathComponent("status.json"))) as? [String:Any])["result"]!
        let rawResult=try XCTUnwrap(result as? [String:Any])
        let preview:[String:Any]=["id":rawResult["id"]!,"request":["id":source.request.id.uuidString,"inputDigest":source.inputs.digest],"imageDigest":rawResult["imageDigest"]!,"designDigest":rawResult["designDigest"]!]
        // Controlled test approval, independent of the user's production tasks.
        let flow:[String:Any]=["inputs":try JSONSerialization.jsonObject(with:JSONEncoder().encode(source.inputs)),"preview":preview,
            "approval":["id":UUID().uuidString,"preview":preview],"generationRequest":["id":f.modelJob.uuidString,"inputDigest":source.inputs.digest]]
        let workflow=try JSONDecoder().decode(HomeDesignWorkflow.self,from:JSONSerialization.data(withJSONObject:flow))
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:c.appendingPathComponent("quote.json")))
        var run=HomeDesignRun(workflow:workflow,request:source.request,estimate:quote,servicePin:String(repeating:"a",count:64),status:"done",serverApprovalID:f.approvalID)
        run.model=HomeGeneratedRun(request:.init(id:f.modelJob,inputDigest:source.inputs.digest))
        let manifest=try JSONDecoder().decode(HomeGeneratedManifest.self,from:Data(contentsOf:directory.appendingPathComponent("manifest.json")))
        return (f,run,snapshot,manifest,directory)
    }
    func testWholeHomeManifestBindsFrozenApprovalAllRoomsAndAllFurniture()throws {
        let (fixture,run,snapshot,m,folder)=try fixture()
        struct Design:Decodable {
            struct Audit:Decodable { let compilerDigest:String;let wallCells:[HomeGeneratedManifest.WallCell] }
            let planDigest:String
            let renderAudit:Audit
        }
        let data=try Data(contentsOf:URL(fileURLWithPath:fixture.coordinatorDirectory).appendingPathComponent("design.json"))
        XCTAssertEqual(HomeStructureDraft.digest(data),run.workflow.preview?.designDigest)
        let design=try JSONDecoder().decode(Design.self,from:data)
        XCTAssertEqual(m.rooms.count,2);XCTAssertEqual(m.objects.count,11);XCTAssertEqual(m.geometryObjects,133)
        XCTAssertEqual(m.triangles,125120);XCTAssertEqual(m.structureNodes.count,42);XCTAssertEqual(m.wallCells.count,40)
        let context=(design.planDigest,design.renderAudit.compilerDigest,design.renderAudit.wallCells)
        XCTAssertNoThrow(try m.validate(run:run,snapshot:snapshot,context:context))
        XCTAssertEqual(try HomeDesignRunFiles.fileDigest(folder.appendingPathComponent("model.usdz")),m.files["model.usdz"]?.digest)
        var wrong=run;wrong.serverApprovalID=UUID();XCTAssertThrowsError(try m.validate(run:wrong,snapshot:snapshot,context:context))
        XCTAssertThrowsError(try m.validate(run:run,snapshot:snapshot,context:(String(repeating:"b",count:64),m.compilerDigest,m.wallCells)))
        XCTAssertThrowsError(try m.validate(run:run,snapshot:snapshot,context:(m.planDigest,String(repeating:"b",count:64),m.wallCells)))
        XCTAssertThrowsError(try m.validate(run:run,snapshot:snapshot,context:(m.planDigest,m.compilerDigest,Array(m.wallCells.dropFirst()))))
    }
    @MainActor func testActualRealityKitPreservesFullMeshCountsRoomsTransformsAndFloorVertices()async throws {
        let (_,_,snapshot,m,folder)=try fixture()
        let url=folder.appendingPathComponent("model.usdz")
        try await HomeGeneratedRealityAudit.inspect(url,manifest:m,layout:snapshot.layout)
        let root=try Entity.load(contentsOf:url)
        let record=try XCTUnwrap(m.structureNodes.first { $0.role=="wall" })
        let wall=try XCTUnwrap(root.findEntity(named:record.name))
        wall.position.x += 0.25
        XCTAssertThrowsError(try HomeGeneratedRealityAudit.inspectWalls(root,manifest:m,layout:snapshot.layout))
    }
    func testStreamingHashDetectsChangedCopyWithoutChangingTheRetainedAsset()throws {
        let (_,_,_,m,folder)=try fixture(),original=folder.appendingPathComponent("model.usdz")
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let copy=root.appendingPathComponent("copy.usdz");try FileManager.default.copyItem(at:original,to:copy)
        let handle=try FileHandle(forWritingTo:copy);try handle.seek(toOffset:32);try handle.write(contentsOf:Data([0xFA,0xCE,0x00,0x01]));try handle.close()
        XCTAssertNotEqual(try HomeDesignRunFiles.fileDigest(copy),m.files["model.usdz"]?.digest)
        XCTAssertEqual(try HomeDesignRunFiles.fileDigest(original),m.files["model.usdz"]?.digest)
    }
    func testRetryChangesOnlyTheModelRequestAndRejectsLateOldResult()throws {
        let (_,run,_,_,_)=try fixture();var flow=run.workflow
        let old=try XCTUnwrap(flow.generationRequest),next=try flow.retryGeneration()
        XCTAssertNotEqual(old.id,next.id);XCTAssertEqual(flow.preview,run.workflow.preview);XCTAssertEqual(flow.approval,run.workflow.approval)
        XCTAssertFalse(flow.receiveModel(request:old,digest:String(repeating:"c",count:64)))
        XCTAssertTrue(flow.receiveModel(request:next,digest:String(repeating:"c",count:64)))
        XCTAssertThrowsError(try flow.retryGeneration())
    }
    func testPinnedActualWholeHomeDownloadRejectsWrongCertificateAndDigest()async throws {
        let (f,run,_,m,_)=try fixture()
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file=root.appendingPathComponent("work/whole-home-delivery/controlled-tls/connection.homescene-generator")
        guard FileManager.default.fileExists(atPath:file.path),FileManager.default.fileExists(atPath:root.appendingPathComponent("work/whole-home-delivery/controlled-tls/enable-download-test").path) else { throw XCTSkip("Controlled loopback TLS server test is not explicitly enabled") }
        let connection=try HomeGeneratorConnection.decode(Data(contentsOf:file)),client=HomeDesignClient(connection);defer { client.close() }
        let status=try await client.json(HomeGeneratedStatus.self,"v1/models/"+f.modelJob.uuidString);try status.validate(run:run)
        let returned=try await client.json(HomeGeneratedManifest.self,"v1/models/"+f.modelJob.uuidString+"/manifest.json")
        XCTAssertEqual(returned.files,m.files);XCTAssertEqual(returned.planDigest,m.planDigest)
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        let asset=try XCTUnwrap(m.files["model.usdz"]),url=temp.appendingPathComponent("model.usdz")
        try await client.downloadModel(f.modelJob,to:url,expectedBytes:asset.bytes,expectedDigest:asset.digest)
        XCTAssertEqual(try HomeDesignRunFiles.fileDigest(url),asset.digest)
        do { try await client.downloadModel(f.modelJob,to:temp.appendingPathComponent("wrong-digest.usdz"),expectedBytes:asset.bytes,expectedDigest:String(repeating:"b",count:64));XCTFail("Wrong asset digest accepted") } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath:temp.appendingPathComponent("wrong-digest.usdz").path))
        let wrong=HomeDesignClient(.init(url:connection.url,certificatePin:String(repeating:"b",count:64),token:connection.token));defer { wrong.close() }
        do { try await wrong.downloadModel(f.modelJob,to:temp.appendingPathComponent("wrong-pin.usdz"),expectedBytes:asset.bytes,expectedDigest:asset.digest);XCTFail("Wrong TLS pin accepted") } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath:temp.appendingPathComponent("wrong-pin.usdz").path))
    }

}

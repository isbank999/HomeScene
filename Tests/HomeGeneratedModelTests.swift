import XCTest
import Foundation

final class HomeGeneratedModelTests:XCTestCase {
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
        let (_,run,snapshot,m,folder)=try fixture()
        XCTAssertEqual(m.rooms.count,2);XCTAssertEqual(m.objects.count,11);XCTAssertEqual(m.geometryObjects,133)
        XCTAssertEqual(m.triangles,125120);XCTAssertEqual(m.structureNodes.count,42)
        XCTAssertNoThrow(try m.validate(run:run,snapshot:snapshot,context:(m.planDigest,m.compilerDigest)))
        XCTAssertEqual(try HomeDesignRunFiles.fileDigest(folder.appendingPathComponent("model.usdz")),m.files["model.usdz"]?.digest)
        var wrong=run;wrong.serverApprovalID=UUID();XCTAssertThrowsError(try m.validate(run:wrong,snapshot:snapshot,context:(m.planDigest,m.compilerDigest)))
        XCTAssertThrowsError(try m.validate(run:run,snapshot:snapshot,context:(String(repeating:"b",count:64),m.compilerDigest)))
        XCTAssertThrowsError(try m.validate(run:run,snapshot:snapshot,context:(m.planDigest,String(repeating:"b",count:64))))
    }
    @MainActor func testActualRealityKitPreservesFullMeshCountsRoomsTransformsAndFloorVertices()async throws {
        let (_,_,_,m,folder)=try fixture()
        try await HomeGeneratedRealityAudit.inspect(folder.appendingPathComponent("model.usdz"),manifest:m)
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

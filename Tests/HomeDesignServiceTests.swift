import XCTest
import ImageIO
import UniformTypeIdentifiers

final class HomeDesignServiceTests:XCTestCase {
    func testRetainedCompleteRoomPreviewIsAcceptedWithSourceBoundMaterialsWithoutAdopting()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder=workspace.appendingPathComponent("work/universal-room-20261104/authorized-real-pilot-v3")
        guard FileManager.default.fileExists(atPath:folder.appendingPathComponent("service-design.json").path) else { throw XCTSkip("Private complete room preview is unavailable") }
        struct Submission:Decodable { let inputs:HomeDesignInputs;let layoutData:Data;let photosData:Data;let request:HomeDesignRequest }
        let submission=try JSONDecoder().decode(Submission.self,from:Data(contentsOf:folder.appendingPathComponent("submission.json")))
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.copyItem(at:workspace.appendingPathComponent("work/unified-wall-height-20261104/phone-after-model/HomeScene/CreationDrafts"),to:root)
        let files=HomeStructureDraftFiles(root:root),draft=try files.load(submission.inputs.projectID)
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:submission.layoutData),photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:submission.photosData)
        let snapshot=HomeDesignSubmission(inputs:submission.inputs,layout:layout,layoutData:submission.layoutData,photosData:submission.photosData,photos:photos,paths:[:])
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:folder.appendingPathComponent("quote.json")))
        let image=try Data(contentsOf:folder.appendingPathComponent("service-preview.png")),design=try Data(contentsOf:folder.appendingPathComponent("service-design.json"))
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        func store(_ data:Data)throws { try storage.storeArtifacts(image:image,design:data,result:.init(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(data),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:submission.request,estimate:quote) }
        try store(design);XCTAssertEqual(photos.count,24);XCTAssertEqual(snapshot.objectCount,10)
        XCTAssertEqual(HomeDesignRunFiles.unplacedArtworkCount(in:design),0);XCTAssertEqual(HomeDesignRunFiles.simplifiedObjectCount(in:design),2)
        let raw=try XCTUnwrap(JSONSerialization.jsonObject(with:design) as? [String:Any]),audit=try XCTUnwrap(raw["renderAudit"] as? [String:Any])
        let assets=try XCTUnwrap(audit["photoMaterials"] as? [[String:Any]]);XCTAssertEqual(assets.count,3)
        for key in ["sourceDigest","roomID","photoID","appearanceColor"] {
            var bad=raw,changedAudit=audit,changed=assets,receipt=try XCTUnwrap(assets[0]["receipt"] as? [String:Any])
            receipt[key]="changed";changed[0]["receipt"]=receipt;changedAudit["photoMaterials"]=changed;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
        }
        var bad=raw,changedAudit=audit;changedAudit["wallFinishes"]=[];bad["renderAudit"]=changedAudit
        XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
    }
    func testSavedAnalysisResumeHintIsOptionalAndPersistsWithOriginalRequest()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var workflow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try workflow.beginPreview()
        var run=HomeDesignRun(workflow:workflow,request:request,estimate:estimate(snapshot),servicePin:String(repeating:"a",count:64))
        run.status="failed";run.canResumeLocalRender=true
        let restored=try JSONDecoder().decode(HomeDesignRun.self,from:JSONEncoder().encode(run))
        XCTAssertEqual(restored.canResumeLocalRender,true);XCTAssertEqual(restored.request.id,request.id)
        var legacy=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(run)) as? [String:Any]);legacy.removeValue(forKey:"canResumeLocalRender")
        XCTAssertNil(try JSONDecoder().decode(HomeDesignRun.self,from:JSONSerialization.data(withJSONObject:legacy)).canResumeLocalRender)
        var body:[String:Any] = ["id":request.id.uuidString,"inputDigest":snapshot.inputs.digest,"status":"failed","stage":"","completed":1,"total":1]
        XCTAssertNil(try JSONDecoder().decode(HomeDesignServiceStatus.self,from:JSONSerialization.data(withJSONObject:body)).canResumeLocalRender)
        body["canResumeLocalRender"]=true
        XCTAssertEqual(try JSONDecoder().decode(HomeDesignServiceStatus.self,from:JSONSerialization.data(withJSONObject:body)).canResumeLocalRender,true)
    }
    func testMiniatureQuoteBindsOneSceneRequestAndItsOwnPurpose()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var q=miniatureEstimate(snapshot);try q.validate(snapshot:snapshot)
        q.maximumProviderCalls=2;XCTAssertThrowsError(try q.validate(snapshot:snapshot))
        q=miniatureEstimate(snapshot);q.presentation="top-down";XCTAssertThrowsError(try q.validate(snapshot:snapshot))
        q=miniatureEstimate(snapshot);q.generationMode="experimental-per-object";XCTAssertThrowsError(try q.validate(snapshot:snapshot))
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(miniatureEstimate(snapshot))) as? [String:Any])
        raw["estimatedUSD"]=NSNull();raw["billingMode"]="proxy_unpriced";raw["providerRoute"]="local-proxy"
        let unpriced=try JSONDecoder().decode(HomeDesignEstimate.self,from:JSONSerialization.data(withJSONObject:raw));try unpriced.validate(snapshot:snapshot)
        let request=HomeDesignRequest(id:UUID(),inputDigest:snapshot.inputs.digest)
        let body=try XCTUnwrap(JSONSerialization.jsonObject(with:snapshot.jobBody(request:request,estimate:unpriced)) as? [String:Any])
        XCTAssertTrue(body["acceptedEstimateUSD"] is NSNull)
        XCTAssertEqual((body["consent"] as? [String:Any])?["acknowledgeUnpricedProxy"] as? Bool,true)
    }
    func testRetainedTwoRoomMiniatureContractFromPythonWithoutModelInference()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder=workspace.appendingPathComponent("work/miniature-preview/retained-contract-v2"),file=folder.appendingPathComponent("source.json")
        guard FileManager.default.fileExists(atPath:file.path) else { throw XCTSkip("Local retained composite contract fixture is not present") }
        struct Source:Decodable { let inputs:HomeDesignInputs;let layoutData:Data;let photosData:Data }
        let source=try JSONDecoder().decode(Source.self,from:Data(contentsOf:file))
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:source.layoutData).validated()
        let photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:source.photosData)
        let snapshot=HomeDesignSubmission(inputs:source.inputs,layout:layout,layoutData:source.layoutData,photosData:source.photosData,photos:photos,paths:[:])
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:folder.appendingPathComponent("estimate.json")))
        if quote.expiresAt>Date().timeIntervalSince1970 { try quote.validate(snapshot:snapshot) }
        else { XCTAssertThrowsError(try quote.validate(snapshot:snapshot),"An archived fixture quote does not authorize a new request") }
        let image=try Data(contentsOf:folder.appendingPathComponent("preview.png")),design=try Data(contentsOf:folder.appendingPathComponent("design.json"))
        try HomeMiniaturePreviewDesign.validate(design,imageDigest:HomeStructureDraft.digest(image),snapshot:snapshot,estimate:quote,width:1536,height:1024)
        XCTAssertEqual(snapshot.layout.rooms.count,2);XCTAssertEqual(snapshot.photos.count,36);XCTAssertEqual(quote.maximumProviderCalls,1)
    }
    func testCompositeMiniatureImageStoresWithoutFurnitureMeshesOrSquareCanvas()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root),image=try png(width:1448,height:1086)
        let q=miniatureEstimate(snapshot),body=try miniatureDesign(snapshot,imageDigest:HomeStructureDraft.digest(image))
        let design=try JSONSerialization.data(withJSONObject:body,options:.sortedKeys)
        let request=HomeDesignRequest(id:UUID(),inputDigest:snapshot.inputs.digest)
        let result=HomeDesignServiceResult(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(design),inputDigest:snapshot.inputs.digest,provider:"openai")
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        try storage.storeArtifacts(image:image,design:design,result:result,snapshot:snapshot,request:request,estimate:q)
        XCTAssertEqual(try Data(contentsOf:storage.directory(request).appendingPathComponent("preview.png")),image)
        var invalid=body;invalid["threeDGenerated"]=true
        XCTAssertThrowsError(try HomeMiniaturePreviewDesign.validate(JSONSerialization.data(withJSONObject:invalid),imageDigest:result.imageDigest,snapshot:snapshot,estimate:q,width:1448,height:1086))
        invalid=body;invalid["referencePhotoIDs"]=[]
        XCTAssertThrowsError(try HomeMiniaturePreviewDesign.validate(JSONSerialization.data(withJSONObject:invalid),imageDigest:result.imageDigest,snapshot:snapshot,estimate:q,width:1448,height:1086))
    }
    func testPreviousMiniatureReferenceRemainsReadableButCannotAuthorizeNewGeneration()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root),image=try png(width:1448,height:1086),digest=HomeStructureDraft.digest(image)
        var quote=miniatureEstimate(snapshot),design=try miniatureDesign(snapshot,imageDigest:digest)
        quote.sceneReferenceVersion="miniature-reference-v1";design["sceneReferenceVersion"]="miniature-reference-v1"
        XCTAssertThrowsError(try quote.validate(snapshot:snapshot))
        XCTAssertNoThrow(try HomeMiniaturePreviewDesign.validate(JSONSerialization.data(withJSONObject:design),imageDigest:digest,snapshot:snapshot,estimate:quote,width:1448,height:1086))
        design["sceneReferenceVersion"]="unknown"
        XCTAssertThrowsError(try HomeMiniaturePreviewDesign.validate(JSONSerialization.data(withJSONObject:design),imageDigest:digest,snapshot:snapshot,estimate:quote,width:1448,height:1086))
    }
    private func miniatureEstimate(_ snapshot:HomeDesignSubmission)->HomeDesignEstimate {
        var q=estimate(snapshot);q.generationMode=HomeMiniaturePreviewContract.mode;q.scenePreviewVersion=HomeMiniaturePreviewContract.version
        q.sceneReferenceVersion=HomeMiniaturePreviewContract.referenceVersion;q.sceneGenerationUnit=snapshot.layout.rooms.count==1 ? "room":"home"
        q.presentation="oblique-cutaway";q.imageCount=1;q.pricingImageUnits=1;q.maximumProviderCalls=1;return q
    }
    private func miniatureDesign(_ snapshot:HomeDesignSubmission,imageDigest:String)throws->[String:Any] {
        ["version":1,"generationMode":HomeMiniaturePreviewContract.mode,"layout":try JSONSerialization.jsonObject(with:snapshot.layoutData),
         "layoutDigest":snapshot.inputs.layoutDigest,"photosDigest":snapshot.inputs.photosDigest,"styleDigest":snapshot.inputs.styleDigest,
         "scenePreviewVersion":HomeMiniaturePreviewContract.version,"sceneReferenceVersion":HomeMiniaturePreviewContract.referenceVersion,
         "blueprint":["version":HomeMiniaturePreviewContract.version,"generationUnit":snapshot.layout.rooms.count==1 ? "room":"home","presentation":"oblique-cutaway",
                       "roomIDs":snapshot.layout.rooms.map { $0.id.uuidString },"spatialFidelity":"approximate-miniature","requiresSeparateFurnitureMeshes":false,
                       "requiresOneToOneDimensions":false,"requiresHumanReview":true],
         "referencePhotoIDs":snapshot.photos.map { $0.id.uuidString },"selectedPhotoIDs":snapshot.photos.prefix(8).map { $0.id.uuidString },
         "previewImageDigest":imageDigest,"provider":"openai","requiresHumanReview":true,"threeDGenerated":false,"spatialQualityVerified":false]
    }
    func testGeometryQuoteRequiresItsOwnPurposeVersionsAndCallLimit()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var q=estimate(snapshot);q.generationMode="experimental-geometry-recipe";q.roomObjectCounts=[1]
        q.geometryRecipeVersion="blender-room-plan-v1";q.rendererVersion="fixed-layout-preview-v1"
        q.maximumProviderCalls=1;q.imageCount=0;q.pricingImageUnits=0
        XCTAssertNoThrow(try q.validate(snapshot:snapshot));XCTAssertEqual(snapshot.estimateBody()["supportsGeometryRecipe"] as? Bool,true)
        var bad=q;bad.maximumProviderCalls=2;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.imageCount=1;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.rendererVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.generationMode="experimental-room-atlas";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.analysisReuseVersion="retained-analysis-v1";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
    }
    func testRoomPhotoAppearanceQuoteIsVersionedAndNotAnOldImageConsent()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var q=estimate(snapshot);q.generationMode="experimental-geometry-recipe";q.roomObjectCounts=[1]
        q.geometryRecipeVersion="blender-room-plan-v1";q.rendererVersion=HomeRoomAppearanceContract.rendererVersion
        q.maximumProviderCalls=1;q.imageCount=0;q.pricingImageUnits=0;q.roomAppearanceVersion=HomeRoomAppearanceContract.version
        XCTAssertNoThrow(try q.validate(snapshot:snapshot));XCTAssertTrue(HomeRoomAppearanceContract.supports(q))
        XCTAssertEqual(snapshot.estimateBody()["supportsRoomPhotoAppearance"] as? String,HomeRoomAppearanceContract.version)
        var bad=q;bad.roomAppearanceVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.roomAppearanceVersion=nil;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.roomAppearanceVersion="room-photo-appearance-v1"
        XCTAssertTrue(HomeRoomAppearanceContract.readable(bad));XCTAssertFalse(HomeRoomAppearanceContract.supports(bad));XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.generationMode=HomeMiniaturePreviewContract.mode;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
    }
    func testActualRoomPhotoSurfacePreviewRejectsMissingOrChangedSourceReceipts()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let finishFixture=workspace.appendingPathComponent("work/room-finish-20261030/fixture")
        let hasFinishes=FileManager.default.fileExists(atPath:finishFixture.appendingPathComponent("design.json").path)
        let current=hasFinishes ? finishFixture:workspace.appendingPathComponent("work/scene-preview-20261030/fixture")
        let hasCurrent=FileManager.default.fileExists(atPath:current.appendingPathComponent("design.json").path)
        let fixture=hasCurrent ? current:workspace.appendingPathComponent("work/room-appearance-integration-20261029/fixture")
        guard FileManager.default.fileExists(atPath:fixture.appendingPathComponent("design.json").path) else { throw XCTSkip("Actual photo-surface renderer fixture unavailable") }
        struct Submission:Decodable { let inputs:HomeDesignInputs;let layoutData:Data;let photosData:Data;let request:HomeDesignRequest }
        let submission=try JSONDecoder().decode(Submission.self,from:Data(contentsOf:fixture.appendingPathComponent("submission.json")))
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.copyItem(at:workspace.appendingPathComponent("work/interior-structure-20261029/confirmed-support/HomeScene/CreationDrafts"),to:root)
        let files=HomeStructureDraftFiles(root:root),draft=try files.load(submission.inputs.projectID)
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:submission.layoutData),photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:submission.photosData)
        let snapshot=HomeDesignSubmission(inputs:submission.inputs,layout:layout,layoutData:submission.layoutData,photosData:submission.photosData,photos:photos,paths:[:])
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:fixture.appendingPathComponent("quote.json")))
        let image=try Data(contentsOf:fixture.appendingPathComponent("preview.png")),design=try Data(contentsOf:fixture.appendingPathComponent("design.json"))
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        func store(_ data:Data)throws { try storage.storeArtifacts(image:image,design:data,result:.init(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(data),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:submission.request,estimate:quote) }
        try store(design);XCTAssertEqual(photos.count,24);XCTAssertEqual(snapshot.objectCount,10)
        let raw=try XCTUnwrap(JSONSerialization.jsonObject(with:design) as? [String:Any]),audit=try XCTUnwrap(raw["renderAudit"] as? [String:Any])
        let surfaces=try XCTUnwrap(audit["photoSurfaces"] as? [[String:Any]]);XCTAssertEqual(surfaces.count,hasCurrent ? 3:2)
        XCTAssertEqual(HomeDesignRunFiles.unplacedArtworkCount(in:design),hasCurrent ? 1:0)
        var bad=raw,changedAudit=audit;changedAudit["photoSurfaces"]=[];bad["renderAudit"]=changedAudit
        XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
        for key in ["sourcePhotoDigest","layoutID"] {
            var changed=surfaces,receipt=try XCTUnwrap(changed[0]["receipt"] as? [String:Any]);receipt[key]="changed";changed[0]["receipt"]=receipt
            changedAudit=audit;changedAudit["photoSurfaces"]=changed;bad=raw;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
        }
        if hasCurrent {
            let unplaced=try XCTUnwrap(surfaces.firstIndex { ($0["receipt"] as? [String:Any])?["placementStatus"] as? String=="unplaced" })
            var changed=surfaces,receipt=try XCTUnwrap(changed[unplaced]["receipt"] as? [String:Any]);receipt["centerYUp"]=[0,1,0];changed[unplaced]["receipt"]=receipt
            changedAudit=audit;changedAudit["photoSurfaces"]=changed;bad=raw;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
            let camera=try XCTUnwrap(audit["camera"] as? [String:Any])
            for key in ["candidateIndex","span","positionYUp","shiftedFrame"] {
                var changedCamera=camera
                if key=="candidateIndex" { changedCamera[key]=8 }
                else if key=="span" { changedCamera[key]=(try XCTUnwrap(camera[key] as? Double))*0.9 }
                else {
                    var eye=try XCTUnwrap(camera["positionYUp"] as? [Double]);eye[0]+=1;changedCamera["positionYUp"]=eye
                    if key=="shiftedFrame" {
                        var target=try XCTUnwrap(camera["targetYUp"] as? [Double]);target[0]+=1
                        changedCamera["targetYUp"]=target;changedCamera["x"]=target[0]
                    }
                }
                changedAudit=audit;changedAudit["camera"]=changedCamera;bad=raw;bad["renderAudit"]=changedAudit
                XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
            }
            changedAudit=audit;changedAudit["cutawayWalls"]=[];bad=raw;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
        }
        if hasFinishes {
            let floors=try XCTUnwrap(audit["floorRegions"] as? [[String:Any]]);XCTAssertEqual(floors.count,6)
            XCTAssertEqual(Set(floors.compactMap { $0["material"] as? String }),["floor","bath_floor"])
            var changed=floors,polygons=try XCTUnwrap(changed[0]["polygons"] as? [[[Double]]]);polygons[0][0][0]+=0.1;changed[0]["polygons"]=polygons
            changedAudit=audit;changedAudit["floorRegions"]=changed;bad=raw;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
            var objects=try XCTUnwrap(audit["objects"] as? [[String:Any]])
            let index=try XCTUnwrap(objects.firstIndex { $0["fitMode"] as? String=="photo-proportions" })
            let dimensions=try XCTUnwrap(objects[index]["sourceDimensions"] as? [Double]),size=try XCTUnwrap(objects[index]["localExtentsZUp"] as? [Double])
            XCTAssertEqual(size[0],dimensions[0],accuracy:0.00001);XCTAssertEqual(size[1],dimensions[2],accuracy:0.00001);XCTAssertGreaterThan(size[2],dimensions[1]*1.5)
            var center=try XCTUnwrap(objects[index]["localCenterZUp"] as? [Double]);center[2]+=0.1;objects[index]["localCenterZUp"]=center
            changedAudit=audit;changedAudit["objects"]=objects;bad=raw;bad["renderAudit"]=changedAudit
            XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:bad)))
        }
        XCTAssertEqual(try Data(contentsOf:storage.directory(submission.request).appendingPathComponent("design.json")),design)
    }
    func testActualBlenderPreviewKeepsAllRetainedRoomsAndFurnitureAndRejectsChangedAudit()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let work=workspace.appendingPathComponent("work/fixed-layout-preview"),latest=work.appendingPathComponent("latest-coordinator.txt")
        guard FileManager.default.fileExists(atPath:latest.path) else { throw XCTSkip("Actual local Blender fixture not generated") }
        let run=URL(fileURLWithPath:try String(contentsOf:latest,encoding:.utf8))
        struct Submission:Decodable { let inputs:HomeDesignInputs;let layoutData:Data;let photosData:Data;let request:HomeDesignRequest }
        let source=try JSONDecoder().decode(Submission.self,from:Data(contentsOf:run.appendingPathComponent("submission.json")))
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let copied=root.appendingPathComponent("capture")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:workspace.appendingPathComponent("work/analysis-reuse/mac-fixtures"),to:copied)
        let files=HomeStructureDraftFiles(root:copied),draft=try files.load(source.inputs.projectID)
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:source.layoutData).validated()
        let photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:source.photosData)
        let snapshot=HomeDesignSubmission(inputs:source.inputs,layout:layout,layoutData:source.layoutData,photosData:source.photosData,photos:photos,paths:[:])
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:run.appendingPathComponent("quote.json")))
        let image=try Data(contentsOf:run.appendingPathComponent("preview.png")),design=try Data(contentsOf:run.appendingPathComponent("design.json"))
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        func store(_ bytes:Data)throws { try storage.storeArtifacts(image:image,design:bytes,result:.init(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(bytes),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:source.request,estimate:quote) }
        if quote.expiresAt>Date().timeIntervalSince1970 { try quote.validate(snapshot:snapshot) }
        else { XCTAssertThrowsError(try quote.validate(snapshot:snapshot),"Historical fixture quotes cannot grant new generation") }
        try store(design)
        XCTAssertEqual(layout.rooms.count,2);XCTAssertEqual(snapshot.objectCount,11);XCTAssertEqual(photos.count,36)
        let raw=try XCTUnwrap(JSONSerialization.jsonObject(with:design) as? [String:Any])
        for key in ["planDigest","rendererVersion"] {
            var changed=raw;changed[key]="changed";XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:changed)))
        }
        var changed=raw,audit=try XCTUnwrap(raw["renderAudit"] as? [String:Any]);audit["objects"]=[];changed["renderAudit"]=audit
        XCTAssertThrowsError(try store(JSONSerialization.data(withJSONObject:changed)))
        XCTAssertEqual(try Data(contentsOf:storage.directory(source.request).appendingPathComponent("design.json")),design)
        var workflow=try HomeDesignWorkflow(inputs:source.inputs);_ = try workflow.beginPreview()
        XCTAssertNil(workflow.approval);XCTAssertNil(workflow.generationRequest)
    }
    func testReadOnlyQuoteProbeCannotBeMistakenForOrdinaryGenerationMode() {
        XCTAssertTrue(HomeDesignProbePolicy.readOnly(arguments:["HomeScene","--analysis-quote-only"]))
        XCTAssertTrue(HomeDesignProbePolicy.readOnly(arguments:["HomeScene","--analysis-resume-page"]))
        XCTAssertFalse(HomeDesignProbePolicy.readOnly(arguments:["HomeScene"]))
        XCTAssertFalse(HomeDesignProbePolicy.readOnly(arguments:["HomeScene","--analysis-quote-only-extra"]))
    }
    func testRetainedSourceProofAndOptionalLiveQuoteAcrossFoundationAndPython()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder=workspace.appendingPathComponent("work/analysis-reuse"),file=folder.appendingPathComponent("real-submission-fixture.json")
        guard FileManager.default.fileExists(atPath:file.path) else { throw XCTSkip("Local retained-source proof fixture is not present") }
        struct Fixture:Decodable { let inputs:HomeDesignInputs;let layoutData:Data;let photosData:Data;let expectedProofDigest:String }
        let fixture=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:file))
        let layout=try JSONDecoder().decode(HomeFloorPlan.self,from:fixture.layoutData).validated()
        let photos=try JSONDecoder().decode([HomeDesignPhotoDescriptor].self,from:fixture.photosData)
        let snapshot=HomeDesignSubmission(inputs:fixture.inputs,layout:layout,layoutData:fixture.layoutData,photosData:fixture.photosData,photos:photos,paths:[:])
        let proof=try XCTUnwrap(snapshot.analysisSourceProof()),encoded=try JSONSerialization.data(withJSONObject:proof,options:.sortedKeys)
        XCTAssertEqual(HomeStructureDraft.digest(encoded),fixture.expectedProofDigest)
        try JSONSerialization.data(withJSONObject:snapshot.estimateBody(),options:.sortedKeys).write(to:folder.appendingPathComponent("native-estimate-body.json"))
        var quoteChecked=false
        let quoteURL=folder.appendingPathComponent("live-native-quote.json")
        if FileManager.default.fileExists(atPath:quoteURL.path) {
            let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:Data(contentsOf:quoteURL))
            if quote.expiresAt>Date().timeIntervalSince1970 {
                try quote.validate(snapshot:snapshot);XCTAssertEqual(quote.maximumProviderCalls,7);XCTAssertEqual(quote.analysisReuses?.count,1);quoteChecked=true
            } else { XCTAssertThrowsError(try quote.validate(snapshot:snapshot),"Expired diagnostic quotes must remain rejected") }
        }
        try JSONSerialization.data(withJSONObject:["proofMatchesPython":true,"photoCount":photos.count,"liveQuoteValidated":quoteChecked,"modelRequests":0],options:.sortedKeys).write(to:folder.appendingPathComponent("native-proof-result.json"))
    }
    func testPhotoRecordFingerprintMatchesPythonWithBooleansNumbersAndUnicode()throws {
        let data=Data(#"{"id":"A","timestamp":1.25,"pose":null,"values":[-0.0,0.1,true],"note":"奶油"}"#.utf8)
        let value=try JSONSerialization.jsonObject(with:data)
        XCTAssertEqual(try HomeDesignSubmission.photoRecordFingerprint(value),"b5ddbc919cea5c15417793540f1513cb70a09bef34d8ec135ac068324481c938")
        XCTAssertEqual(try HomeDesignSubmission.photoRecordFingerprint(["x":1]),try HomeDesignSubmission.photoRecordFingerprint(["x":1.0]))
        XCTAssertNotEqual(try HomeDesignSubmission.photoRecordFingerprint(["x":true]),try HomeDesignSubmission.photoRecordFingerprint(["x":1]))
    }
    func testAnalysisQuoteProofUsesFingerprintsWithoutUploadingPoseOrImages()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root),proof=try XCTUnwrap(snapshot.analysisSourceProof())
        let encoded=String(decoding:try JSONSerialization.data(withJSONObject:proof,options:.sortedKeys),as:UTF8.self)
        for word in ["transform","intrinsics","timestamp","layoutData","photosData"] { XCTAssertFalse(encoded.contains(word),word) }
        let photos=try XCTUnwrap(proof["photos"] as? [[String:Any]])
        XCTAssertEqual(photos.count,snapshot.photos.count);XCTAssertNotNil(photos.first?["recordDigest"])
        XCTAssertNotNil(snapshot.estimateBody()["analysisSource"])
    }
    func testRetainedAnalysisQuoteReducesCallsAndRejectsForeignOrIncompleteReceipts()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var q=estimate(snapshot);q.generationMode="experimental-room-atlas";q.roomObjectCounts=[1];q.imageCount=1;q.pricingImageUnits=1
        q.atlasCapacity=9;q.compositionVersion="layout-atlas-v1";q.atlasExtractionVersion="isolated-subjects-v1";q.appearanceRepresentationVersion="surface-aware-v2"
        q.sourceContextVersion="source-context-v1";q.photoSelectionVersion="album-views-v1";q.atlasCameraVersion=HomeDesignGeometry.cameraVersion;q.roomViewCounts=[[1,0]]
        q.analysisReuseVersion="retained-analysis-v1";q.analysisCallCount=0;q.maximumProviderCalls=2
        let receipt=HomeDesignAnalysisReuse(roomID:snapshot.layout.rooms[0].id,sourceJobID:UUID(),sourceInputDigest:String(repeating:"b",count:64),analysisDigest:String(repeating:"c",count:64),referencePhotoIDs:[snapshot.photos[0].id],retainedPhotoCount:1)
        q.analysisReuses=[receipt];q.analysisProofDigest=HomeStructureDraft.digest(try JSONSerialization.data(withJSONObject:XCTUnwrap(snapshot.analysisSourceProof()),options:.sortedKeys))
        XCTAssertNoThrow(try q.validate(snapshot:snapshot))
        var bad=q;bad.maximumProviderCalls=3;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.analysisReuses=[receipt,receipt];XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.analysisProofDigest=String(repeating:"f",count:64);XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.analysisReuseVersion=nil;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=q;bad.analysisReuses=[.init(roomID:UUID(),sourceJobID:UUID(),sourceInputDigest:receipt.sourceInputDigest,analysisDigest:receipt.analysisDigest,referencePhotoIDs:receipt.referencePhotoIDs,retainedPhotoCount:1)]
        XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
    }
    func testPhotoNeedsBindToCurrentSourceAndPersistWithoutBecomingAPreview()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,plan,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs)
        let request=try flow.beginPreview(),room=plan.rooms[0]
        let review=HomeDesignPhotoReview(version:1,requestID:request.id,inputDigest:snapshot.inputs.digest,layoutDigest:snapshot.inputs.layoutDigest,
            rooms:[.init(roomID:room.id,objectIDs:room.furniture.map(\.id),referencePhotoIDs:snapshot.photos.map(\.id))])
        XCTAssertNoThrow(try review.validate(snapshot:snapshot,request:request))
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        var run=HomeDesignRun(workflow:flow,request:request,estimate:estimate(snapshot),servicePin:String(repeating:"a",count:64))
        run.status="failed";run.photoReview=review;_ = try storage.save(run,expected:nil)
        XCTAssertEqual(try storage.load()?.0.photoReview,review);XCTAssertNil(try storage.load()?.0.workflow.preview)
        XCTAssertThrowsError(try flow.approve(previewID:UUID()))
        let encoded=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(review)) as? [String:Any])
        for field in ["room","object","photo","input","request","empty","duplicate"] {
            var candidate=encoded,entry=(encoded["rooms"] as! [[String:Any]])[0]
            switch field {
            case "room":entry["roomID"]=UUID().uuidString
            case "object":entry["objectIDs"]=[UUID().uuidString]
            case "photo":entry["referencePhotoIDs"]=[UUID().uuidString]
            case "input":candidate["inputDigest"]=String(repeating:"f",count:64)
            case "request":candidate["requestID"]=UUID().uuidString
            case "empty":entry["objectIDs"]=[]
            default:entry["objectIDs"]=[room.furniture[0].id.uuidString,room.furniture[0].id.uuidString]
            }
            candidate["rooms"]=[entry]
            let invalid=try JSONDecoder().decode(HomeDesignPhotoReview.self,from:JSONSerialization.data(withJSONObject:candidate))
            XCTAssertThrowsError(try invalid.validate(snapshot:snapshot,request:request),field)
        }
        _=try HomeRoomPhotoFiles(capture:files).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:room.id,layout:plan,draft:draft,expectedRevision:1)
        let changed=try HomeDesignSubmission.make(files:files,draft:draft,layout:plan)
        XCTAssertThrowsError(try review.validate(snapshot:changed,request:request))
    }
    func testHomeContinuationUsesCurrentLayoutPhotosAndNeverStartsOrRewritesGeneration()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let files=HomeStructureDraftFiles(root:root);XCTAssertNil(try HomeCreationResume.latest(files:files))
        let (_,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),plans=HomeFloorPlanFiles(capture:files)
        let unconfirmed=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertNil(unconfirmed.layout);XCTAssertFalse(unconfirmed.readyForDesign)
        XCTAssertEqual(unconfirmed.title,"继续核对户型");XCTAssertEqual(unconfirmed.summary,"1 个房间 · 扫描已保存")
        XCTAssertFalse(FileManager.default.fileExists(atPath:files.directory(draft.id).appendingPathComponent("layout.json").path),"Reading a continuation must not build or confirm a layout")
        let first=try plans.confirm(plans.load(draft:draft).plan,draft:draft,expectedDigest:nil)
        let missing=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertFalse(missing.readyForDesign);XCTAssertEqual(missing.photoCount,0);XCTAssertNil(missing.jobStatus)
        _=try HomeRoomPhotoFiles(capture:files).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:first.plan.rooms[0].id,layout:first.plan,draft:draft,expectedRevision:0)
        let ready=try XCTUnwrap(HomeCreationResume.latest(files:files));XCTAssertTrue(ready.readyForDesign);XCTAssertEqual(ready.photoCount,1)
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        XCTAssertFalse(FileManager.default.fileExists(atPath:storage.file.path))
        let snapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:first.plan)
        var workflow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try workflow.beginPreview()
        var run=HomeDesignRun(workflow:workflow,request:request,estimate:miniatureEstimate(snapshot),servicePin:String(repeating:"a",count:64));run.status="failed"
        _=try storage.save(run,expected:nil);let original=try Data(contentsOf:storage.file)
        XCTAssertEqual(try HomeCreationResume.latest(files:files)?.jobStatus,"failed")
        XCTAssertEqual(try Data(contentsOf:storage.file),original)
        var adjusted=first.plan;adjusted.moveWall(roomID:adjusted.rooms[0].id,wallID:adjusted.rooms[0].plan.vertices[0].id,dx:0,dz:-0.1)
        _=try plans.confirm(adjusted,draft:draft,expectedDigest:first.savedDigest)
        let changed=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertFalse(changed.readyForDesign);XCTAssertEqual(changed.photoCount,0);XCTAssertNil(changed.jobStatus)
        XCTAssertEqual(try Data(contentsOf:storage.file),original)
    }
    func testNewRoomReturnsToLayoutReviewWithoutReusingOldPhotosOrGeneration()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,_)=try prepared(root)
        let second=try HomeFloorTestFixture.json(.rectangle(),furniture:true)
        let extended=try files.append(data:second,to:draft,id:draft.id,sessionID:draft.coordinateSessionID,name:"新房间")
        let layoutFile=files.directory(draft.id).appendingPathComponent("layout.json"),before=try Data(contentsOf:layoutFile)
        let resume=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertEqual(resume.draft,extended);XCTAssertNil(resume.layout)
        XCTAssertFalse(resume.readyForDesign);XCTAssertNil(resume.jobStatus);XCTAssertEqual(resume.summary,"2 个房间 · 扫描已保存")
        XCTAssertEqual(try Data(contentsOf:layoutFile),before)
    }
    func testArchivedUploadingTaskDoesNotClaimThatNewMiniatureIsGenerating()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root)
        var workflow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try workflow.beginPreview()
        let run=HomeDesignRun(workflow:workflow,request:request,estimate:estimate(snapshot),servicePin:String(repeating:"a",count:64))
        let storage=HomeDesignRunFiles(capture:files,draft:draft);_=try storage.save(run,expected:nil)
        let before=try Data(contentsOf:storage.file),resume=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertEqual(resume.jobStatus,"archived");XCTAssertEqual(resume.title,"继续创建小屋")
        XCTAssertTrue(resume.detail.contains("旧方案资料已保留"));XCTAssertEqual(try Data(contentsOf:storage.file),before)
    }
    func testRetainedPhoneContinuationDoesNotRewriteStoredTask()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root=workspace.appendingPathComponent("work/home-resume-20261029/ios-deployment-unlocked/after-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:root.path) else { throw XCTSkip("Local retained device fixture is not present") }
        let files=HomeStructureDraftFiles(root:root),draft=try XCTUnwrap(files.recent().first)
        let storage=HomeDesignRunFiles(capture:files,draft:draft),before=try Data(contentsOf:storage.file)
        let resume=try XCTUnwrap(HomeCreationResume.latest(files:files))
        XCTAssertEqual(resume.draft,draft);XCTAssertEqual(resume.draft.rooms.count,2)
        XCTAssertNotEqual(resume.title,"查看小屋生成进度")
        XCTAssertEqual(try Data(contentsOf:storage.file),before)
    }
    func testRejectedAppearanceIsKeptSeparatelyAndCannotBecomeAnApprovedPlan()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs)
        let request=try flow.beginPreview(),room=snapshot.layout.rooms[0],image=try png(size:1536)
        let review=HomeDesignAppearanceReview(version:1,requestID:request.id,inputDigest:snapshot.inputs.digest,layoutDigest:snapshot.inputs.layoutDigest,roomID:room.id,pageIndex:0,objectIDs:room.furniture.map(\.id),imageDigest:HomeStructureDraft.digest(image),guideDigest:String(repeating:"a",count:64),size:1536,issues:["atlas_cell_overlap"])
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        try storage.storeRejectedAppearance(image:image,review:review,snapshot:snapshot,request:request)
        var quote=estimate(snapshot);quote.generationMode="experimental-room-atlas"
        var run=HomeDesignRun(workflow:flow,request:request,estimate:quote,servicePin:String(repeating:"b",count:64))
        run.status="failed";run.rejectedAppearanceCandidate=review
        _=try storage.save(run,expected:nil)
        let loaded=try XCTUnwrap(storage.load()?.0)
        XCTAssertEqual(loaded.rejectedAppearanceCandidate,review);XCTAssertEqual(storage.rejectedAppearanceImage(loaded),image)
        XCTAssertNil(storage.image(loaded));XCTAssertNil(storage.rejectedImage(loaded));XCTAssertNil(loaded.workflow.preview)
        XCTAssertThrowsError(try flow.approve(previewID:UUID()))
        XCTAssertFalse(FileManager.default.fileExists(atPath:storage.directory(request).appendingPathComponent("preview.png").path))
        let encoded=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(review)) as? [String:Any])
        for key in ["foreign_room","foreign_object","wrong_page","wrong_input","wrong_size","unknown_issue","wrong_image"] {
            var bad=encoded
            switch key {
            case "foreign_room":bad["roomID"]=UUID().uuidString
            case "foreign_object":bad["objectIDs"]=[UUID().uuidString]
            case "wrong_page":bad["pageIndex"]=1
            case "wrong_input":bad["inputDigest"]=String(repeating:"c",count:64)
            case "wrong_size":bad["size"]=1024
            case "unknown_issue":bad["issues"]=["arbitrary provider prose"]
            default:bad["imageDigest"]=String(repeating:"d",count:64)
            }
            let invalid=try JSONDecoder().decode(HomeDesignAppearanceReview.self,from:JSONSerialization.data(withJSONObject:bad))
            XCTAssertThrowsError(try storage.storeRejectedAppearance(image:image,review:invalid,snapshot:snapshot,request:request))
            XCTAssertEqual(storage.rejectedAppearanceImage(loaded),image)
        }
        try Data("corrupt".utf8).write(to:storage.directory(request).appendingPathComponent("appearance-candidate.png"))
        XCTAssertNil(storage.rejectedAppearanceImage(loaded))
    }
    func testProvidedDeviceConnectionIsReviewedWithoutFilesSharingOrAutomaticTrust()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        XCTAssertNil(try HomeGeneratorConnection.provided(in:root))
        let value=HomeGeneratorConnection(url:URL(string:"https://test-mac.local:17445")!,certificatePin:String(repeating:"a",count:64),token:String(repeating:"b",count:64))
        let file=root.appendingPathComponent("HomeScene-Connection.homescene-generator")
        try JSONEncoder().encode(value).write(to:file)
        XCTAssertEqual(try HomeGeneratorConnection.provided(in:root),value)
        try Data(repeating:1,count:8193).write(to:file)
        XCTAssertThrowsError(try HomeGeneratorConnection.provided(in:root))
        try FileManager.default.removeItem(at:file)
        let external=root.appendingPathComponent("elsewhere.json");try JSONEncoder().encode(value).write(to:external)
        try FileManager.default.createSymbolicLink(at:file,withDestinationURL:external)
        XCTAssertThrowsError(try HomeGeneratorConnection.provided(in:root))
    }
    private func prepared(_ root:URL)throws->(HomeStructureDraftFiles,HomeStructureDraft,HomeFloorPlan,HomeDesignSubmission) {
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files)
        let plan=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        _ = try HomeRoomPhotoFiles(capture:files).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:plan.rooms[0].id,layout:plan,draft:draft,expectedRevision:0)
        return (files,draft,plan,try HomeDesignSubmission.make(files:files,draft:draft,layout:plan))
    }
    func testConnectionRejectsPlaintextProviderKeysAndUnpinnedOrAmbiguousURLs()throws {
        let good=HomeGeneratorConnection(url:URL(string:"https://localhost:7443")!,certificatePin:String(repeating:"a",count:64),token:String(repeating:"b",count:64))
        XCTAssertTrue(good.isValid);XCTAssertEqual(try HomeGeneratorConnection.decode(JSONEncoder().encode(good)),good)
        for url in ["http://localhost:7443","https://user@localhost:7443","https://localhost:7443/path","https://localhost:7443/?a=b"] {
            XCTAssertFalse(HomeGeneratorConnection(url:URL(string:url)!,certificatePin:good.certificatePin,token:good.token).isValid)
        }
        XCTAssertFalse(HomeGeneratorConnection(url:good.url,certificatePin:"",token:good.token).isValid)
        XCTAssertFalse(HomeGeneratorConnection(url:good.url,certificatePin:good.certificatePin,token:"provider-key-is-never-a-device-connection").isValid)
    }
    func testPreparedPayloadCarriesActualPhotoHashesAndNoFilesystemPaths()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        XCTAssertEqual(snapshot.photos.count,1);XCTAssertEqual(snapshot.objectCount,1)
        XCTAssertEqual(snapshot.inputs.layoutDigest,HomeStructureDraft.digest(snapshot.layoutData))
        XCTAssertEqual(snapshot.inputs.photosDigest,HomeStructureDraft.digest(snapshot.photosData))
        XCTAssertFalse(String(data:snapshot.photosData,encoding:.utf8)!.contains(root.path))
        XCTAssertEqual(snapshot.inputs.styleDigest,"cb58b5a238ddf32f92c84110be4036e1ef462616e80694fe528f23bee62c0f04")
    }
    func testLayoutOrPhotoChangeInvalidatesPreparedInput()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,plan,snapshot)=try prepared(root)
        _ = try HomeRoomPhotoFiles(capture:files).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:plan.rooms[0].id,layout:plan,draft:draft,expectedRevision:1)
        let changed=try HomeDesignSubmission.make(files:files,draft:draft,layout:plan)
        XCTAssertNotEqual(changed.inputs.photosDigest,snapshot.inputs.photosDigest);XCTAssertEqual(changed.inputs.layoutDigest,snapshot.inputs.layoutDigest)
    }
    private func estimate(_ snapshot:HomeDesignSubmission,expires:Double=Date().timeIntervalSince1970+300)->HomeDesignEstimate {
        .init(id:UUID(),inputDigest:snapshot.inputs.digest,roomCount:snapshot.layout.rooms.count,objectCount:snapshot.objectCount,photoCount:snapshot.photos.count,photoBytes:snapshot.photoBytes,estimatedUSD:0.5,expiresAt:expires,provider:"openai",visionModel:"unit-vision",imageModel:"unit-image",styleDigest:HomeDesignSubmission.styleDigest,disclosure:"Controlled contract test")
    }
    func testEstimateExpiryCannotAuthorizeUploadAndConsentIsExplicitlyEncoded()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        XCTAssertThrowsError(try snapshot.jobBody(request:request,estimate:estimate(snapshot,expires:1)))
        let data=try snapshot.jobBody(request:request,estimate:estimate(snapshot)),json=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any]),consent=try XCTUnwrap(json["consent"] as? [String:Any])
        XCTAssertEqual(consent["upload"] as? Bool,true);XCTAssertEqual(consent["providerProcessing"] as? Bool,true);XCTAssertEqual(consent["estimatedUSD"] as? Double,0.5)
    }
    func testConcurrentEditorCannotOverwriteNewRunAndOldJournalIsRetained()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        var run=HomeDesignRun(workflow:flow,request:request,estimate:estimate(snapshot),servicePin:String(repeating:"a",count:64))
        let storage=HomeDesignRunFiles(capture:files,draft:draft),first=try storage.save(run,expected:nil)
        XCTAssertThrowsError(try storage.save(run,expected:nil))
        run.status="working";let next=try storage.save(run,expected:first)
        XCTAssertThrowsError(try storage.save(run,expected:first));XCTAssertEqual(try storage.load()?.1,next)
        XCTAssertTrue(FileManager.default.fileExists(atPath:storage.directory(request).appendingPathComponent("run.json").path))
    }
    func testArtifactsWithoutMatchingManifestAreRejectedBeforePublishing()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        let image=try png(),design=Data("{}".utf8),result=HomeDesignServiceResult(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(design),inputDigest:snapshot.inputs.digest,provider:"openai")
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        XCTAssertThrowsError(try storage.storeArtifacts(image:image,design:design,result:result,snapshot:snapshot,request:request))
        XCTAssertFalse(FileManager.default.fileExists(atPath:storage.directory(request).path))
    }
    private func png(size:Int?=nil,width:Int?=nil,height:Int?=nil)throws->Data {
        let source=try XCTUnwrap(CGImageSourceCreateWithData(HomeFloorTestFixture.jpeg() as CFData,nil)),image=try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil)),data=NSMutableData()
        let rendered:CGImage
        if let w=width ?? size,let h=height ?? size {
            let context=try XCTUnwrap(CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image,in:.init(x:0,y:0,width:w,height:h));rendered=try XCTUnwrap(context.makeImage())
        } else { rendered=image }
        let writer=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil));CGImageDestinationAddImage(writer,rendered,nil);XCTAssertTrue(CGImageDestinationFinalize(writer));return data as Data
    }
    func testMissingAppearanceCannotReplaceAnAlreadyValidatedPreview()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview(),room=snapshot.layout.rooms[0],item=room.furniture[0]
        let image=try png(),storage=HomeDesignRunFiles(capture:files,draft:draft)
        let appearance:[String:Any]=["wall":["color":"#FFFFFF","material":"paint"],"floor":["color":"#AABBCC","material":"wood"],"objects":[["id":item.id.uuidString,"color":"#AABBCC","material":"leather","style":"controlled fixture"]]]
        var manifest:[String:Any]=["layout":try JSONSerialization.jsonObject(with:snapshot.layoutData),"layoutDigest":snapshot.inputs.layoutDigest,"photosDigest":snapshot.inputs.photosDigest,"styleDigest":snapshot.inputs.styleDigest,"provider":"openai","appearances":[room.id.uuidString:appearance],"referencePhotoIDs":[room.id.uuidString:[snapshot.photos[0].id.uuidString]],"assets":[room.id.uuidString+"/"+item.id.uuidString:["file":room.id.uuidString+"-"+item.id.uuidString+".png","digest":String(repeating:"a",count:64)]]]
        let valid=try JSONSerialization.data(withJSONObject:manifest),previewID=UUID()
        try storage.storeArtifacts(image:image,design:valid,result:.init(id:previewID,imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(valid),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:request)
        manifest["appearances"]=[room.id.uuidString:["wall":appearance["wall"]!,"floor":appearance["floor"]!,"objects":[]]]
        let incomplete=try JSONSerialization.data(withJSONObject:manifest)
        XCTAssertThrowsError(try storage.storeArtifacts(image:image,design:incomplete,result:.init(id:previewID,imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(incomplete),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:request))
        XCTAssertEqual(try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json")),valid)
    }
    func testRoomBatchRequiresMatchingFramesAndCompleteInspectionBeforeReplacingPreview()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs)
        let request=try flow.beginPreview(),room=snapshot.layout.rooms[0],item=room.furniture[0],rid=room.id.uuidString
        let minX=room.plan.vertices.map(\.x).min()!,maxX=room.plan.vertices.map(\.x).max()!
        let minZ=room.plan.vertices.map(\.z).min()!,maxZ=room.plan.vertices.map(\.z).max()!
        let scale=928/max(maxX-minX,maxZ-minZ),ox=(minX+maxX)/2-512/scale,oz=(minZ+maxZ)/2-512/scale
        let t=item.transform,w=item.dimensions[0]/2,d=item.dimensions[2]/2,corners=[(-w,-d),(w,-d),(w,d),(-w,d)]
        let xs=corners.map { (t[12]+t[0]*$0.0+t[8]*$0.1-ox)*scale/1024 }
        let zs=corners.map { (t[14]+t[2]*$0.0+t[10]*$0.1-oz)*scale/1024 }
        let visible:[String:Any]=["id":item.id.uuidString,"visible":true,"appearanceMatchesReferences":true,"box":[xs.min()!,zs.min()!,xs.max()!,zs.max()!]]
        let check:[String:Any]=["topDown":true,"sameRoomShape":true,"extraMajorObjects":0,"labelsOrGridVisible":false,"objects":[visible]]
        let asset:[String:Any]=["file":rid+"-room.png","digest":String(repeating:"a",count:64),"guideDigest":String(repeating:"b",count:64),"frame":["size":1024,"scale":scale,"originX":ox,"originZ":oz]]
        let appearance:[String:Any]=["wall":["color":"#FFFFFF","material":"paint"],"floor":["color":"#AABBCC","material":"wood"],"objects":[["id":item.id.uuidString,"color":"#AABBCC","material":"leather","style":"controlled fixture"]]]
        let manifest:[String:Any]=["layout":try JSONSerialization.jsonObject(with:snapshot.layoutData),"layoutDigest":snapshot.inputs.layoutDigest,"photosDigest":snapshot.inputs.photosDigest,"styleDigest":snapshot.inputs.styleDigest,"provider":"openai","appearances":[rid:appearance],"referencePhotoIDs":[rid:[snapshot.photos[0].id.uuidString]],"assets":[:],"generationMode":"experimental-room-batch","roomPreviews":[rid:asset],"roomInspections":[rid:check]]
        let image=try png(),storage=HomeDesignRunFiles(capture:files,draft:draft),previewID=UUID()
        func store(_ value:[String:Any])throws {
            let design=try JSONSerialization.data(withJSONObject:value)
            try storage.storeArtifacts(image:image,design:design,result:.init(id:previewID,imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(design),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:request)
        }
        try store(manifest)
        let saved=try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json"))
        var cases=[[String:Any]]()
        var bad=manifest;bad["roomPreviews"]=[:];cases.append(bad)
        bad=manifest;bad["generationMode"]="unknown";cases.append(bad)
        var wrong=check;wrong["objects"]=[];bad=manifest;bad["roomInspections"]=[rid:wrong];cases.append(bad)
        wrong=check;wrong["topDown"]=false;bad=manifest;bad["roomInspections"]=[rid:wrong];cases.append(bad)
        var shifted=visible;shifted["box"]=[0.7,0.7,0.8,0.8];wrong=check;wrong["objects"]=[shifted];bad=manifest;bad["roomInspections"]=[rid:wrong];cases.append(bad)
        var wrongAsset=asset;wrongAsset["frame"]=["size":1024,"scale":scale,"originX":ox+1,"originZ":oz];bad=manifest;bad["roomPreviews"]=[rid:wrongAsset];cases.append(bad)
        for value in cases {
            XCTAssertThrowsError(try store(value))
            XCTAssertEqual(try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json")),saved)
        }
    }
    func testAtlasEstimateBindsRoomCountsImageGroupsAndMaximumCalls()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var quote=estimate(snapshot);quote.generationMode="experimental-room-atlas";quote.roomObjectCounts=[1]
        quote.imageCount=1;quote.maximumProviderCalls=3;quote.atlasCapacity=9;quote.pricingImageUnits=1;quote.compositionVersion="layout-atlas-v1"
        XCTAssertNoThrow(try quote.validate(snapshot:snapshot))
        var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        XCTAssertNoThrow(try snapshot.jobBody(request:request,estimate:quote))
        var bad=quote;bad.imageCount=0;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.roomObjectCounts=[0,1];XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.maximumProviderCalls=1;XCTAssertThrowsError(try snapshot.jobBody(request:request,estimate:bad))
        bad=quote;bad.compositionVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.atlasCapacity=20;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.generationMode="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        XCTAssertEqual(snapshot.estimateBody()["roomObjectCounts"] as? [Int],[1])
        XCTAssertEqual(snapshot.estimateBody()["supportsSurfaceAwareAtlas"] as? Bool,true)
        XCTAssertEqual(snapshot.estimateBody()["supportsSourceContext"] as? Bool,true)
        quote.atlasExtractionVersion="isolated-subjects-v1";quote.appearanceRepresentationVersion="surface-aware-v1"
        XCTAssertNoThrow(try quote.validate(snapshot:snapshot))
        bad=quote;bad.atlasExtractionVersion=nil;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.appearanceRepresentationVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        quote.photoSelectionVersion="album-views-v1";XCTAssertNoThrow(try quote.validate(snapshot:snapshot))
        bad=quote;bad.photoSelectionVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        quote.appearanceRepresentationVersion="surface-aware-v2"
        XCTAssertThrowsError(try quote.validate(snapshot:snapshot))
        quote.sourceContextVersion="source-context-v1";XCTAssertNoThrow(try quote.validate(snapshot:snapshot))
        bad=quote;bad.sourceContextVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
    }
    func testUnpricedProxyIsNeverEncodedAsFreeAndRequiresSeparateAcknowledgement()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,snapshot)=try prepared(root)
        var encoded=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(estimate(snapshot))) as? [String:Any])
        encoded["estimatedUSD"]=NSNull();encoded["billingMode"]="proxy_unpriced";encoded["providerRoute"]="local-proxy"
        encoded["generationMode"]="experimental-room-atlas";encoded["roomObjectCounts"]=[1];encoded["imageCount"]=1
        encoded["maximumProviderCalls"]=3;encoded["atlasCapacity"]=9;encoded["pricingImageUnits"]=1;encoded["compositionVersion"]="layout-atlas-v1"
        let quote=try JSONDecoder().decode(HomeDesignEstimate.self,from:JSONSerialization.data(withJSONObject:encoded))
        XCTAssertNoThrow(try quote.validate(snapshot:snapshot));XCTAssertNil(quote.estimatedUSD)
        var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        let body=try XCTUnwrap(JSONSerialization.jsonObject(with:snapshot.jobBody(request:request,estimate:quote)) as? [String:Any])
        let consent=try XCTUnwrap(body["consent"] as? [String:Any])
        XCTAssertTrue(body["acceptedEstimateUSD"] is NSNull);XCTAssertTrue(consent["estimatedUSD"] is NSNull)
        XCTAssertEqual(consent["acknowledgeUnpricedProxy"] as? Bool,true)
        var bad=encoded;bad["estimatedUSD"]=0
        XCTAssertThrowsError(try JSONDecoder().decode(HomeDesignEstimate.self,from:JSONSerialization.data(withJSONObject:bad)).validate(snapshot:snapshot))
        bad=encoded;bad["billingMode"]="estimated-usd"
        XCTAssertThrowsError(try JSONDecoder().decode(HomeDesignEstimate.self,from:JSONSerialization.data(withJSONObject:bad)).validate(snapshot:snapshot))
        bad=encoded;bad["providerRoute"]="official"
        XCTAssertThrowsError(try JSONDecoder().decode(HomeDesignEstimate.self,from:JSONSerialization.data(withJSONObject:bad)).validate(snapshot:snapshot))
    }
    func testCameraBatchesKeepMixedRoomObjectsAndBindExtraPageCostAndRejectedHistory()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,_,_,original)=try prepared(root),base=original.layout.rooms[0]
        let facade=SceneObject(id:UUID(),kind:.furniture,category:"storage",dimensions:[1.5,2.4,0.02],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,1.2,-1.49,1])
        let room=HomeFloorRoom(id:base.id,name:base.name,plan:base.plan,height:base.height,sourceObjects:base.sourceObjects+[facade])
        var layout=original.layout;layout.rooms=[room]
        let snapshot=HomeDesignSubmission(inputs:original.inputs,layout:layout,layoutData:try JSONEncoder().encode(layout),photosData:original.photosData,photos:original.photos,paths:original.paths)
        XCTAssertEqual(HomeDesignGeometry.viewCounts(room),[1,1])
        let groups=HomeDesignGeometry.atlasGroups(room,cameraSeparated:true)
        XCTAssertEqual(groups.count,2);XCTAssertEqual(groups[0].map(\.id),base.furniture.map(\.id));XCTAssertEqual(groups[1].map(\.id),[facade.id])
        XCTAssertEqual(HomeDesignGeometry.atlasGroups(room,cameraSeparated:false).count,1,"Old results keep the original mixed-page mapping")
        XCTAssertEqual(snapshot.estimateBody()["roomViewCounts"] as? [[Int]],[[1,1]])
        XCTAssertEqual(snapshot.estimateBody()["supportsCameraBatches"] as? Bool,true)
        var quote=estimate(snapshot);quote.generationMode="experimental-room-atlas";quote.roomObjectCounts=[2]
        quote.imageCount=2;quote.pricingImageUnits=2;quote.maximumProviderCalls=5;quote.atlasCapacity=9;quote.compositionVersion="layout-atlas-v1"
        quote.atlasExtractionVersion="isolated-subjects-v1";quote.appearanceRepresentationVersion="surface-aware-v2";quote.sourceContextVersion="source-context-v1"
        quote.atlasCameraVersion=HomeDesignGeometry.cameraVersion;quote.roomViewCounts=[[1,1]]
        XCTAssertNoThrow(try quote.validate(snapshot:snapshot))
        var bad=quote;bad.roomViewCounts=[[2,0]];XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.imageCount=1;bad.pricingImageUnits=1;bad.maximumProviderCalls=3;XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        bad=quote;bad.atlasCameraVersion="unknown";XCTAssertThrowsError(try bad.validate(snapshot:snapshot))
        var flow=try HomeDesignWorkflow(inputs:snapshot.inputs);let request=try flow.beginPreview()
        var review=HomeDesignAppearanceReview(version:1,requestID:request.id,inputDigest:snapshot.inputs.digest,layoutDigest:snapshot.inputs.layoutDigest,roomID:room.id,pageIndex:1,objectIDs:[facade.id],imageDigest:String(repeating:"a",count:64),guideDigest:String(repeating:"b",count:64),size:1536,issues:["atlas_visual_review"],atlasCameraVersion:HomeDesignGeometry.cameraVersion)
        XCTAssertNoThrow(try review.validate(snapshot:snapshot,request:request))
        review.atlasCameraVersion=nil;XCTAssertThrowsError(try review.validate(snapshot:snapshot,request:request),"The legacy one-page mapping cannot describe a new second page")
        XCTAssertEqual(room.sourceObjects.last?.dimensions,[1.5,2.4,0.02]);XCTAssertEqual(room.plan,base.plan)
    }
    func testAtlasRequiresCompleteCellInspectionAndExactPlacementBeforePublishing()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs)
        let request=try flow.beginPreview(),room=snapshot.layout.rooms[0],item=room.furniture[0],rid=room.id.uuidString,iid=item.id.uuidString
        let minX=room.plan.vertices.map(\.x).min()!,maxX=room.plan.vertices.map(\.x).max()!,minZ=room.plan.vertices.map(\.z).min()!,maxZ=room.plan.vertices.map(\.z).max()!
        let scale=min(3800/max(1,maxX-minX),3800/max(1,maxZ-minZ)),ox=minX-70/scale,oz=minZ-70/scale
        let width=max(512,Int((maxX-minX)*scale)+140),height=max(512,Int((maxZ-minZ)*scale)+140)
        let t=item.transform,w=item.dimensions[0]/2,d=item.dimensions[2]/2
        let corners=[(-w,-d),(w,-d),(w,d),(-w,d)].map { [(t[12]+t[0]*$0.0+t[8]*$0.1-ox)*scale,(t[14]+t[2]*$0.0+t[10]*$0.1-oz)*scale] }
        let appearance:[String:Any]=["wall":["color":"#FFFFFF","material":"paint"],"floor":["color":"#AABBCC","material":"wood"],"objects":[["id":iid,"color":"#AABBCC","material":"leather","style":"synthetic fixture"]]]
        let check:[String:Any]=["id":iid,"objectCount":1,"visible":true,"categoryMatches":true,"appearanceMatchesReferences":true,"topDown":true,"frontFacesBottom":true,"isolated":true]
        let page:[String:Any]=["roomID":rid,"index":0,"gridSide":1,"objectIDs":[iid],"file":rid+"-atlas-0.png","digest":String(repeating:"a",count:64),"guideDigest":String(repeating:"b",count:64),"sourceImage":["format":"PNG","width":1536,"height":1536],"bounds":[iid:[0.2,0.2,0.8,0.8]],"inspection":["noLabels":true,"objects":[check]]]
        let composition:[String:Any]=["version":"layout-atlas-v1","frame":["width":width,"height":height,"scale":scale,"originX":ox,"originZ":oz],"placements":[rid+"/"+iid:["corners":corners]]]
        let manifest:[String:Any]=["layout":try JSONSerialization.jsonObject(with:snapshot.layoutData),"layoutDigest":snapshot.inputs.layoutDigest,"photosDigest":snapshot.inputs.photosDigest,"styleDigest":snapshot.inputs.styleDigest,"provider":"openai","appearances":[rid:appearance],"referencePhotoIDs":[rid:[snapshot.photos[0].id.uuidString]],"assets":[rid+"/"+iid:["file":rid+"-"+iid+".png","digest":String(repeating:"c",count:64)]],"generationMode":"experimental-room-atlas","roomPreviews":[:],"roomInspections":[:],"atlasPages":[rid+"/0":page],"compositionVersion":"layout-atlas-v1","composition":composition]
        let image=try png(width:width,height:height),storage=HomeDesignRunFiles(capture:files,draft:draft)
        var quote=estimate(snapshot);quote.generationMode="experimental-room-atlas"
        func store(_ value:[String:Any],estimate:HomeDesignEstimate?=nil)throws {
            let design=try JSONSerialization.data(withJSONObject:value)
            try storage.storeArtifacts(image:image,design:design,result:.init(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(design),inputDigest:snapshot.inputs.digest,provider:"openai"),snapshot:snapshot,request:request,estimate:estimate)
        }
        try store(manifest,estimate:quote)
        let accepted=try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json"))
        var cases=[[String:Any]]()
        var bad=manifest;bad["atlasPages"]=[:];cases.append(bad)
        bad=manifest;bad["compositionVersion"]="unknown";cases.append(bad)
        var badPage=page;badPage["objectIDs"]=[UUID().uuidString];bad=manifest;bad["atlasPages"]=[rid+"/0":badPage];cases.append(bad)
        badPage=page;badPage["bounds"]=[iid:[0,0,0.8,0.8]];bad=manifest;bad["atlasPages"]=[rid+"/0":badPage];cases.append(bad)
        var badCheck=check;badCheck["frontFacesBottom"]=false;badPage=page;badPage["inspection"]=["noLabels":true,"objects":[badCheck]];bad=manifest;bad["atlasPages"]=[rid+"/0":badPage];cases.append(bad)
        badPage=page;badPage["inspection"]=["noLabels":true,"objects":[check,check]];bad=manifest;bad["atlasPages"]=[rid+"/0":badPage];cases.append(bad)
        badPage=page;badPage["sourceImage"]=["format":"JPEG","width":1536,"height":1536];bad=manifest;bad["atlasPages"]=[rid+"/0":badPage];cases.append(bad)
        var moved=corners;moved[0][0] += 40
        var badComposition=composition;badComposition["placements"]=[rid+"/"+iid:["corners":moved]];bad=manifest;bad["composition"]=badComposition;cases.append(bad)
        badComposition=composition;badComposition["frame"]=["width":width,"height":height,"scale":scale,"originX":ox+1,"originZ":oz];bad=manifest;bad["composition"]=badComposition;cases.append(bad)
        bad=manifest;bad["generationMode"]="experimental-per-object";cases.append(bad)
        for candidate in cases {
            XCTAssertThrowsError(try store(candidate))
            XCTAssertEqual(try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json")),accepted)
        }
        XCTAssertThrowsError(try store(manifest,estimate:estimate(snapshot)))

        // Current extraction may cross a guide cell, but still needs complete,
        // independently identified subjects, photo evidence and exact geometry.
        var currentCheck=check;currentCheck["expectedViewMatches"]=true;currentCheck["identityMatches"]=true
        let representation:[String:Any]=["kind":"floor_furniture","evidenceSufficient":true,"evidencePhotoIDs":[snapshot.photos[0].id.uuidString]]
        var currentObject=(appearance["objects"] as! [[String:Any]])[0];currentObject["representation"]=representation
        var currentAppearance=appearance;currentAppearance["objects"]=[currentObject]
        let extraction:[String:Any]=["imageDigest":page["digest"]!,"objects":[iid:["bounds":[0.2,0.2,0.8,0.8],"pixels":200000]],"ignoredTinyPixels":0,"requiresVisualInspection":true,"inspectionComplete":true,"canPublish":true]
        var currentPage=page;currentPage["inspection"]=["noLabels":true,"objects":[currentCheck]]
        currentPage["extractionVersion"]="isolated-subjects-v1";currentPage["extraction"]=extraction
        var currentComposition=composition;currentComposition["placements"]=[rid+"/"+iid:["corners":corners,"renderKind":"floor_asset"]]
        var current=manifest;current["appearanceRepresentationVersion"]="surface-aware-v1"
        current["photoSelectionVersion"]="album-views-v1"
        current["appearances"]=[rid:currentAppearance];current["atlasPages"]=[rid+"/0":currentPage];current["composition"]=currentComposition
        quote.atlasExtractionVersion="isolated-subjects-v1";quote.appearanceRepresentationVersion="surface-aware-v1"
        quote.photoSelectionVersion="album-views-v1"
        try store(current,estimate:quote)
        let latest=try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json"))
        for variant in ["facade_for_chair","uncertain","foreign_photo","identity","camera","view","uninspected","wrong_digest","mismatched_bounds","empty_subject","border","wrong_placement","wrong_recipe"] {
            var candidate=current,object=currentObject,rep=representation,p=currentPage,proof=extraction,report=currentCheck
            switch variant {
            case "facade_for_chair":rep["kind"]="wall_facade"
            case "uncertain":rep["evidenceSufficient"]=false
            case "foreign_photo":rep["evidencePhotoIDs"]=[UUID().uuidString]
            case "identity":report["identityMatches"]=false
            case "camera":report["topDown"]=false
            case "view":report["expectedViewMatches"]=false
            case "uninspected":proof["canPublish"]=false
            case "wrong_digest":proof["imageDigest"]=String(repeating:"d",count:64)
            case "mismatched_bounds":proof["objects"]=[iid:["bounds":[0.1,0.1,0.8,0.8],"pixels":200000]]
            case "empty_subject":proof["objects"]=[iid:["bounds":[0.2,0.2,0.8,0.8],"pixels":10]]
            case "border":p["bounds"]=[iid:[0,0.2,0.8,0.8]];proof["objects"]=[iid:["bounds":[0,0.2,0.8,0.8],"pixels":200000]]
            case "wrong_placement":var placement=currentComposition;placement["placements"]=[rid+"/"+iid:["corners":corners,"renderKind":"wall_facade"]];candidate["composition"]=placement
            default:p["extractionVersion"]="unknown"
            }
            object["representation"]=rep;var finish=currentAppearance;finish["objects"]=[object];candidate["appearances"]=[rid:finish]
            p["inspection"]=["noLabels":true,"objects":[report]];p["extraction"]=proof;candidate["atlasPages"]=[rid+"/0":p]
            XCTAssertThrowsError(try store(candidate,estimate:quote),variant)
            XCTAssertEqual(try Data(contentsOf:storage.directory(request).appendingPathComponent("design.json")),latest,variant)
        }
        XCTAssertThrowsError(try store(manifest,estimate:quote),"A new recipe cannot silently accept an old result")
        var oldQuote=quote;oldQuote.atlasExtractionVersion=nil;oldQuote.appearanceRepresentationVersion=nil
        oldQuote.photoSelectionVersion=nil
        XCTAssertThrowsError(try store(current,estimate:oldQuote))

        var contextual=current,contextQuote=quote,upperObject=currentObject,upperRepresentation=representation
        contextual["appearanceRepresentationVersion"]="surface-aware-v2";contextual["sourceContextVersion"]="source-context-v1"
        contextQuote.appearanceRepresentationVersion="surface-aware-v2";contextQuote.sourceContextVersion="source-context-v1"
        // This synthetic chair was deliberately placed above the fixture floor.
        upperRepresentation["kind"]="elevated_furniture";upperObject["representation"]=upperRepresentation
        var upperAppearance=currentAppearance;upperAppearance["objects"]=[upperObject];contextual["appearances"]=[rid:upperAppearance]
        var upperComposition=currentComposition;upperComposition["placements"]=[rid+"/"+iid:["corners":corners,"renderKind":"elevated_asset"]];contextual["composition"]=upperComposition
        XCTAssertTrue(HomeDesignGeometry.elevated(item,room:room))
        XCTAssertNoThrow(try store(contextual,estimate:contextQuote))
        var mismatched=contextual;mismatched["appearances"]=[rid:currentAppearance]
        XCTAssertThrowsError(try store(mismatched,estimate:contextQuote),"An elevated object cannot borrow a floor object identity")
        mismatched=contextual;mismatched.removeValue(forKey:"sourceContextVersion")
        XCTAssertThrowsError(try store(mismatched,estimate:contextQuote))
        mismatched=contextual;mismatched["composition"]=currentComposition
        XCTAssertThrowsError(try store(mismatched,estimate:contextQuote))
        XCTAssertThrowsError(try store(contextual,estimate:quote))

        var cameraManifest=contextual,cameraQuote=contextQuote,cameraPage=currentPage
        cameraManifest["atlasCameraVersion"]=HomeDesignGeometry.cameraVersion;cameraPage["cameraView"]="overhead"
        cameraManifest["atlasPages"]=[rid+"/0":cameraPage]
        cameraQuote.atlasCameraVersion=HomeDesignGeometry.cameraVersion;cameraQuote.roomViewCounts=[[1,0]]
        XCTAssertNoThrow(try store(cameraManifest,estimate:cameraQuote))
        XCTAssertThrowsError(try store(contextual,estimate:cameraQuote),"A camera-batched quote cannot accept an older manifest")
        cameraPage["cameraView"]="front_elevation";cameraManifest["atlasPages"]=[rid+"/0":cameraPage]
        XCTAssertThrowsError(try store(cameraManifest,estimate:cameraQuote),"A chair sheet cannot claim a facade camera")

        cameraPage["cameraView"]="overhead";cameraManifest["atlasPages"]=[rid+"/0":cameraPage]
        var reuseQuote=cameraQuote,reuseManifest=cameraManifest
        let receipt=HomeDesignAnalysisReuse(roomID:room.id,sourceJobID:UUID(),sourceInputDigest:String(repeating:"b",count:64),analysisDigest:String(repeating:"c",count:64),referencePhotoIDs:[snapshot.photos[0].id],retainedPhotoCount:1)
        reuseQuote.analysisReuseVersion="retained-analysis-v1";reuseQuote.analysisReuses=[receipt];reuseQuote.analysisCallCount=0;reuseQuote.maximumProviderCalls=2
        reuseQuote.analysisProofDigest=HomeStructureDraft.digest(try JSONSerialization.data(withJSONObject:XCTUnwrap(snapshot.analysisSourceProof()),options:.sortedKeys))
        reuseManifest["analysisReuseVersion"]=reuseQuote.analysisReuseVersion;reuseManifest["analysisCallCount"]=0;reuseManifest["analysisProofDigest"]=reuseQuote.analysisProofDigest
        reuseManifest["analysisReuses"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode([receipt]))
        XCTAssertNoThrow(try store(reuseManifest,estimate:reuseQuote))
        XCTAssertThrowsError(try store(cameraManifest,estimate:reuseQuote),"Reused understanding must remain in result provenance")
        XCTAssertThrowsError(try store(reuseManifest,estimate:cameraQuote),"A result cannot silently introduce unquoted reuse")

        // A bounded overview may cite more source photos than its detail slots.
        for index in 0..<8 { _=try HomeRoomPhotoFiles(capture:files).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:room.id,layout:snapshot.layout,draft:draft,expectedRevision:index+1) }
        let albumSnapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:snapshot.layout)
        var albumFlow=try HomeDesignWorkflow(inputs:albumSnapshot.inputs);let albumRequest=try albumFlow.beginPreview()
        var albumManifest=current;albumManifest["photosDigest"]=albumSnapshot.inputs.photosDigest
        albumManifest["referencePhotoIDs"]=[rid:albumSnapshot.photos.map { $0.id.uuidString }]
        var albumQuote=estimate(albumSnapshot);albumQuote.generationMode="experimental-room-atlas"
        albumQuote.atlasExtractionVersion="isolated-subjects-v1";albumQuote.appearanceRepresentationVersion="surface-aware-v1";albumQuote.photoSelectionVersion="album-views-v1"
        let albumDesign=try JSONSerialization.data(withJSONObject:albumManifest)
        XCTAssertNoThrow(try storage.storeArtifacts(image:image,design:albumDesign,result:.init(id:UUID(),imageDigest:HomeStructureDraft.digest(image),designDigest:HomeStructureDraft.digest(albumDesign),inputDigest:albumSnapshot.inputs.digest,provider:"openai"),snapshot:albumSnapshot,request:albumRequest,estimate:albumQuote))
    }
    func testFacadeEligibilityUsesExistingWallWithoutInventingCabinetDepth()throws {
        let room=HomeFloorRoom(id:UUID(),name:"Fixture",plan:.rectangle(),height:2.8,sourceObjects:[])
        let transform:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,1.2,-1.49,1]
        let thin=SceneObject(id:UUID(),kind:.furniture,category:"storage",dimensions:[1.5,2.4,0.02],transform:transform)
        XCTAssertTrue(HomeDesignGeometry.facadeEligible(thin,room:room))
        var centered=transform;centered[14]=0
        XCTAssertFalse(HomeDesignGeometry.facadeEligible(.init(id:thin.id,kind:thin.kind,category:thin.category,dimensions:thin.dimensions,transform:centered),room:room))
        XCTAssertFalse(HomeDesignGeometry.facadeEligible(.init(id:thin.id,kind:thin.kind,category:thin.category,dimensions:[1.5,2.4,0.5],transform:transform),room:room))
        XCTAssertFalse(HomeDesignGeometry.facadeEligible(.init(id:thin.id,kind:thin.kind,category:"chair",dimensions:thin.dimensions,transform:transform),room:room))
        XCTAssertEqual(thin.dimensions,[1.5,2.4,0.02]);XCTAssertEqual(thin.transform,transform)
    }
    func testElevatedObjectsUseActualFloorAxesAndKeepTheirOriginalTransforms()throws {
        let floor=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[4,3,0],transform:[1,0,0,0,0,0,-1,0,0,1,0,0,0,-1.45,0,1])
        let cabinet=SceneObject(id:UUID(),kind:.furniture,category:"storage",dimensions:[0.8,0.8,0.3],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0.35,0,1])
        let room=HomeFloorRoom(id:UUID(),name:"Fixture",plan:.rectangle(),height:2.8,sourceObjects:[floor,cabinet])
        XCTAssertEqual(try XCTUnwrap(HomeDesignGeometry.floorElevation(room)),-1.45,accuracy:1e-8)
        XCTAssertTrue(HomeDesignGeometry.elevated(cabinet,room:room))
        XCTAssertEqual(HomeDesignGeometry.representation(cabinet,room:room,contextual:true),"elevated_furniture")
        XCTAssertEqual(HomeDesignGeometry.representation(cabinet,room:room,contextual:false),"floor_furniture")
        let unknown=HomeFloorRoom(id:room.id,name:room.name,plan:room.plan,height:room.height,sourceObjects:[cabinet])
        XCTAssertNil(HomeDesignGeometry.floorElevation(unknown));XCTAssertFalse(HomeDesignGeometry.elevated(cabinet,room:unknown))
        XCTAssertEqual(cabinet.transform[13],0.35);XCTAssertEqual(cabinet.dimensions,[0.8,0.8,0.3])
    }
    func testRealSourcePlacementsAgreeWithIndependentServerGeometryContext()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file=workspace.appendingPathComponent("work/source-context/real-geometry-fixture.json")
        guard FileManager.default.fileExists(atPath:file.path) else { throw XCTSkip("Local real-room context is not present") }
        struct Fixture:Decodable {
            struct Expected:Decodable { let floorY:Double?;let representations:[String:String] }
            let layout:HomeFloorPlan;let expected:[String:Expected]
        }
        let fixture=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:file))
        XCTAssertNoThrow(try fixture.layout.validated())
        var elevated=0
        for room in fixture.layout.rooms {
            let expected=try XCTUnwrap(fixture.expected[room.id.uuidString])
            if let y=expected.floorY { XCTAssertEqual(try XCTUnwrap(HomeDesignGeometry.floorElevation(room)),y,accuracy:1e-8) }
            else { XCTAssertNil(HomeDesignGeometry.floorElevation(room)) }
            for item in room.furniture {
                let kind=HomeDesignGeometry.representation(item,room:room,contextual:true)
                XCTAssertEqual(kind,expected.representations[item.id.uuidString])
                if kind=="elevated_furniture" { elevated+=1 }
            }
        }
        XCTAssertGreaterThan(elevated,0)
    }
    func testRealCameraBatchesAgreeWithServerAndRetainAllElevenObjects()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file=workspace.appendingPathComponent("work/camera-batches/real-batches-fixture.json")
        guard FileManager.default.fileExists(atPath:file.path) else { throw XCTSkip("Local real-room camera batches are not present") }
        struct Fixture:Decodable {
            struct Expected:Decodable { let counts:[Int];let groups:[[UUID]] }
            let layout:HomeFloorPlan;let expected:[String:Expected]
        }
        let fixture=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:file));var count=0,pages=0
        for room in fixture.layout.rooms {
            let expected=try XCTUnwrap(fixture.expected[room.id.uuidString])
            XCTAssertEqual(HomeDesignGeometry.viewCounts(room),expected.counts)
            let groups=HomeDesignGeometry.atlasGroups(room,cameraSeparated:true)
            XCTAssertEqual(groups.map { $0.map(\.id) },expected.groups)
            XCTAssertEqual(Set(groups.flatMap { $0.map(\.id) }),Set(room.furniture.map(\.id)))
            count+=room.furniture.count;pages+=groups.count
        }
        XCTAssertEqual(count,11);XCTAssertEqual(pages,3)
    }
    func testRejectedRoomIsStoredSeparatelyAndCannotBecomeApprovedPreview()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft,_,snapshot)=try prepared(root);var flow=try HomeDesignWorkflow(inputs:snapshot.inputs)
        let request=try flow.beginPreview(),room=snapshot.layout.rooms[0],image=try png(size:1024)
        let minX=room.plan.vertices.map(\.x).min()!,maxX=room.plan.vertices.map(\.x).max()!,minZ=room.plan.vertices.map(\.z).min()!,maxZ=room.plan.vertices.map(\.z).max()!
        let scale=928/max(maxX-minX,maxZ-minZ)
        let review=HomeDesignReview(version:1,requestID:request.id,inputDigest:snapshot.inputs.digest,layoutDigest:snapshot.inputs.layoutDigest,roomID:room.id,imageDigest:HomeStructureDraft.digest(image),guideDigest:String(repeating:"a",count:64),frame:.init(size:1024,scale:scale,originX:(minX+maxX)/2-512/scale,originZ:(minZ+maxZ)/2-512/scale),issues:[.init(code:"position",objectID:room.furniture[0].id)])
        let storage=HomeDesignRunFiles(capture:files,draft:draft)
        try storage.storeRejectedReview(image:image,review:review,snapshot:snapshot,request:request)
        var run=HomeDesignRun(workflow:flow,request:request,estimate:estimate(snapshot),servicePin:String(repeating:"b",count:64))
        run.status="failed";run.rejectedCandidate=review
        _ = try storage.save(run,expected:nil)
        let loaded=try XCTUnwrap(storage.load()?.0)
        XCTAssertEqual(storage.rejectedImage(loaded),image);XCTAssertNil(storage.image(loaded));XCTAssertNil(loaded.workflow.preview)
        XCTAssertThrowsError(try flow.approve(previewID:UUID()))
        XCTAssertFalse(FileManager.default.fileExists(atPath:storage.directory(request).appendingPathComponent("preview.png").path))
        var encoded=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(review)) as? [String:Any])
        for wrong in ["foreign_id","bad_frame","wrong_input","unknown_reason"] {
            var value=encoded
            switch wrong {
            case "foreign_id":value["issues"]=[["code":"position","objectID":UUID().uuidString]]
            case "bad_frame":value["frame"]=["size":1024,"scale":scale,"originX":5,"originZ":6]
            case "wrong_input":value["inputDigest"]=String(repeating:"c",count:64)
            default:value["issues"]=[["code":"provider supplied untrusted prose"]]
            }
            let bad=try JSONDecoder().decode(HomeDesignReview.self,from:JSONSerialization.data(withJSONObject:value))
            XCTAssertThrowsError(try storage.storeRejectedReview(image:image,review:bad,snapshot:snapshot,request:request))
            XCTAssertEqual(storage.rejectedImage(loaded),image)
        }
        encoded["roomID"]=UUID().uuidString
        let foreign=try JSONDecoder().decode(HomeDesignReview.self,from:JSONSerialization.data(withJSONObject:encoded))
        XCTAssertThrowsError(try storage.storeRejectedReview(image:image,review:foreign,snapshot:snapshot,request:request))
    }
    func testControlledClientFixtureForCrossLanguageVerification()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let work=workspace.appendingPathComponent("work/design-preview-service")
        guard FileManager.default.fileExists(atPath:work.appendingPathComponent("prepare-native-fixture").path) else { throw XCTSkip("Explicit service integration fixture is not requested") }
        let root=work.appendingPathComponent("native-fixtures/"+UUID().uuidString),result=try prepared(root)
        struct Fixture:Encodable { let captureRoot:URL;let draftID:UUID;let layoutID:UUID }
        try JSONEncoder().encode(Fixture(captureRoot:result.0.root,draftID:result.1.id,layoutID:result.2.id)).write(to:work.appendingPathComponent("native-fixture.json"),options:.atomic)
        var workflow=try HomeDesignWorkflow(inputs:result.3.inputs);let request=try workflow.beginPreview()
        struct Raw:Encodable { let version=1;let inputs:HomeDesignInputs;let request:HomeDesignRequest;let layoutData:Data;let photosData:Data }
        try JSONEncoder().encode(Raw(inputs:result.3.inputs,request:request,layoutData:result.3.layoutData,photosData:result.3.photosData)).write(to:work.appendingPathComponent("native-submission.json"),options:.atomic)
        XCTAssertEqual(result.3.photos.count,1)
    }
}

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class CuteHomeBedReferenceTests:XCTestCase {
    private let scan=String(repeating:"a",count:64),model=String(repeating:"b",count:64)
    private func fixture()throws->(SceneDocument,HomeRoomRecord,SceneObject) {
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.3,green:0.5,blue:0.8,alpha:1));context.fill(CGRect(x:0,y:0,width:4,height:4))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg=bytes as Data,id=UUID(),pose=ManualPlanBuilder.matrix(x:0,y:0,z:-3)
        let assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(model)\",\"scan\":\"\(scan)\"}".utf8))
        let bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[1.8,0.6,2.2],transform:pose)
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],transform:ManualPlanBuilder.matrix(x:0,y:0,z:-5))
        let frames=(0..<2).map { index in ScanReferenceFrame(id:UUID(),timestamp:Double(index)*2,capturedAt:Date(timeIntervalSince1970:Double(index)),cameraTransform:ManualPlanBuilder.matrix(x:Double(index)*0.15,y:1,z:0),intrinsics:[4,0,0,0,4,0,2,2,1],width:4,height:4,nativeWidth:4,nativeHeight:4,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)) }
        var scene=SceneDocument(id:id,assets:assets,catalog:.init(sceneID:id,modelDigest:model,scanDigest:scan,objects:[bed,wall]))
        scene.scanCapture = .init(sessionID:UUID(),roomSceneID:id,scanDigest:scan,frames:frames)
        scene=scene.normalizedSchemaVersion();_ = try scene.validated()
        return (scene,.init(id:UUID(),sceneID:id,folder:UUID(),name:"房间"),bed)
    }
    private func evidence(_ scene:SceneDocument,_ bed:SceneObject,scanDigest:String?=nil,confidence:Double=0.8,end:Int = -1,frames:[UUID]?=nil,profile:[Double]?=nil)->BedPhotoEvidence {
        let ids=frames ?? scene.scanCapture!.frames.map(\.id)
        return .init(objectID:bed.id,sourceScanDigest:scanDigest ?? scan,headboardHex:"#352C2A",beddingHex:"#A6AD79",frameHex:nil,topProfile:profile,frameIDs:ids,confidence:confidence,headboardEnd:end,headboardFrameIDs:ids,beddingFrameIDs:ids,headboardConfidence:0.8,beddingConfidence:0.8,visibleBoundary:[],samples:[])
    }
    private func placed(_ scene:SceneDocument,_ initial:HomeRoomRecord,_ bed:SceneObject)->HomeRoomRecord {
        var room=initial
        let record=FurnitureModelRecord(id:UUID(),objectID:bed.id,sourceScanDigest:scan,title:"标准床",issue:.shape,digest:model,sourceDimensions:bed.dimensions,imageCount:0,createdAt:Date(timeIntervalSince1970:1),imported:true)
        room.furnitureModels=[record]
        room.furniturePlacements=[.init(objectID:bed.id,modelID:record.id,sourceScanDigest:scan,x:1.2,y:0.1,z:-2.1,heading:23.4,scale:1.2)]
        return room
    }
    func testNewBedUsesSeparateMaterialsInsteadOfWholeObjectTint()throws {
        let (scene,room,bed)=try fixture(),proof=evidence(scene,bed)
        let whole=ScanObjectColorEstimate(objectID:bed.id,hex:"#FF0000",confidence:0.9,frameCount:2,sampleCount:40)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[whole],bedEvidence:[proof])
        XCTAssertEqual(result.photoBedCount,1);XCTAssertEqual(result.updatedBedCount,0)
        let selection=try XCTUnwrap(result.selections.first)
        XCTAssertEqual(selection.recipe.bedAppearance?.headboardHex,"#352C2A")
        XCTAssertEqual(selection.recipe.bedAppearance?.beddingHex,"#A6AD79")
        XCTAssertNil(selection.recipe.bedAppearance?.frameHex);XCTAssertNil(selection.recipe.referenceColor)
        XCTAssertNil(selection.surfaceColor);XCTAssertTrue(result.furnitureColors.isEmpty)
        XCTAssertEqual(selection.referenceFrameIDs,proof.frameIDs)
    }
    func testPositiveHeadEndCannotPaintTheOppositeHeadboard()throws {
        let (scene,room,bed)=try fixture()
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[evidence(scene,bed,end:1)])
        XCTAssertNil(result.selections.first?.recipe.bedAppearance?.headboardHex)
        XCTAssertEqual(result.selections.first?.recipe.bedAppearance?.beddingHex,"#A6AD79")
    }
    func testRejectsStaleConflictingUnreliableAndUnknownPhotographs()throws {
        let (scene,room,bed)=try fixture(),proof=evidence(scene,bed),ids=scene.scanCapture!.frames.map(\.id)
        for bad in [[proof,proof],[evidence(scene,bed,scanDigest:model)],[evidence(scene,bed,confidence:0.54)],
                    [evidence(scene,bed,frames:[ids[0],ids[0]])],[evidence(scene,bed,frames:[ids[0],UUID()])]] {
            let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:bad)
            XCTAssertEqual(result.photoBedCount,0);XCTAssertNil(result.selections.first?.recipe.bedAppearance)
        }
    }
    func testOnlyRecognizedUnmodifiedPlacedStandardBedCanRefresh()throws {
        let (scene,initial,bed)=try fixture(),room=placed(scene,initial,bed),proof=evidence(scene,bed)
        let known=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:bed.dimensions)
        func plan(_ room:HomeRoomRecord,_ recognized:[UUID:FurnitureCatalogRecipe])->CuteHomeReferencePlan {
            .prepare(scene:scene,room:room,estimates:[],bedEvidence:[proof],recognizedBeds:recognized)
        }
        XCTAssertTrue(plan(room,[:]).selections.isEmpty)
        let differentPalette=FurnitureCatalogRecipe(kind:.bed,palette:.coolNeutral,dimensions:bed.dimensions)
        XCTAssertTrue(plan(room,[bed.id:differentPalette]).selections.isEmpty,"Unobserved roles must not silently change palette.")
        let result=plan(room,[bed.id:known]);XCTAssertEqual(result.allowReplacing,[bed.id]);XCTAssertEqual(result.updatedBedCount,1)
        XCTAssertEqual(result.models.selections.count,1)
        var hidden=room;hidden.furniturePlacements=[];XCTAssertTrue(plan(hidden,[bed.id:known]).selections.isEmpty)
        var shaped=room;shaped.furniturePlacements?[0].shapeCorrection = .init(tiltX:2)
        XCTAssertTrue(plan(shaped,[bed.id:known]).selections.isEmpty)
        var colored=room;colored.furniturePlacements?[0].partColors=[.init(nodePath:[0],materialIndex:0,signature:model,color:.init(hex:"#112233"))]
        XCTAssertTrue(plan(colored,[bed.id:known]).selections.isEmpty)
    }
    func testSameSavedRecipeDoesNotGenerateAnotherModel()throws {
        let (scene,initial,bed)=try fixture();var room=placed(scene,initial,bed)
        let parts=BedAppearanceRecipe(headboardHex:"#352C2A",beddingHex:"#A6AD79")
        room.furnitureModels?[0].photoAppearance=parts
        let known=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:bed.dimensions,silhouette:.soft,bedAppearance:parts)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[evidence(scene,bed)],recognizedBeds:[bed.id:known])
        XCTAssertTrue(result.selections.isEmpty);XCTAssertTrue(result.allowReplacing.isEmpty);XCTAssertEqual(result.photoBedCount,1)
    }
    func testDraftKeepsPoseAndScaleAndCancelLeavesOldModelAlone()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("BedReferenceDraft-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (scene,initial,bed)=try fixture(),room=placed(scene,initial,bed)
        let known=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:bed.dimensions)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[evidence(scene,bed)],recognizedBeds:[bed.id:known])
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:result.selections,stagingParent:root,allowReplacing:result.allowReplacing,room:room)
        let after=try XCTUnwrap(draft.entries.first),before=try XCTUnwrap(room.furniturePlacements?.first)
        XCTAssertEqual(after.placement.x,before.x);XCTAssertEqual(after.placement.y,before.y);XCTAssertEqual(after.placement.z,before.z)
        XCTAssertEqual(after.placement.heading,before.heading);XCTAssertEqual(after.placement.scale,before.scale)
        XCTAssertNotEqual(after.record.id,before.modelID);XCTAssertEqual(after.record.imageCount,2)
        XCTAssertNotNil(after.record.photoAppearance);XCTAssertNil(after.placement.surfaceColor)
        draft.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:after.url.path))
        XCTAssertEqual(room.furniturePlacements?.first,before)
    }
    private func style(_ scene:SceneDocument)throws->BedHeadboardStyleEvidence {
        let values=(scene.scanCapture?.frames ?? []).map { frame in
            BedHeadboardStyleObservation(frameID:frame.id,cameraTransform:frame.cameraTransform,end:-1,
                diagnostic:.init(columnCount:27,spanPixels:160,lineRMSE:1.5,curveRMSE:0.45,sagPixels:4.8,
                                 normalizedSag:0.03,heightQuadratic:0.05,heightBow:0.028125,normalizedXRange:[-0.75,0.75],improvement:0.7))
        }
        return try XCTUnwrap(BedHeadboardStyle.consensus(values))
    }
    func testPhotoMatchedDippedStyleEntersSamePreviewWithoutPretendingFullProfile()throws {
        let (scene,initial,bed)=try fixture(),room=placed(scene,initial,bed)
        var proof=evidence(scene,bed);proof.headboardStyle=try style(scene)
        let known=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:bed.dimensions)
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[proof],recognizedBeds:[bed.id:known])
        let parts=try XCTUnwrap(result.selections.first?.recipe.bedAppearance)
        XCTAssertEqual(parts.headboardStyleHint,.dipped);XCTAssertNil(parts.topProfile)
        XCTAssertEqual(result.allowReplacing,[bed.id]);XCTAssertEqual(parts.headboardHex,"#352C2A")
        var saved=room;saved.furnitureModels?[0].photoAppearance=parts
        let baked=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:bed.dimensions,silhouette:.soft,bedAppearance:parts)
        let reopen=CuteHomeReferencePlan.prepare(scene:scene,room:saved,estimates:[],bedEvidence:[proof],recognizedBeds:[bed.id:baked])
        XCTAssertTrue(reopen.selections.isEmpty)
    }
    func testStyleNeedsIndependentCurrentViewProofWhileColorRemainsAvailable()throws {
        let (scene,room,bed)=try fixture(),valid=try style(scene)
        var shifted=valid.observations[0].cameraTransform;shifted[12]+=1
        let changed=BedHeadboardStyleObservation(frameID:valid.frameIDs[0],cameraTransform:shifted,end:-1,diagnostic:valid.observations[0].diagnostic)
        let bad:[BedHeadboardStyleEvidence]=[
            .init(style:.dipped,confidence:0.69,frameIDs:valid.frameIDs,observations:valid.observations),
            .init(style:.dipped,confidence:0.85,frameIDs:[UUID(),valid.frameIDs[1]],observations:valid.observations),
            .init(style:.dipped,confidence:0.85,frameIDs:valid.frameIDs,observations:[changed,valid.observations[1]]),
            .init(style:.arched,confidence:0.85,frameIDs:valid.frameIDs,observations:valid.observations)]
        for candidate in bad {
            var proof=evidence(scene,bed);proof.headboardStyle=candidate
            let plan=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[proof])
            XCTAssertNil(plan.selections.first?.recipe.bedAppearance?.headboardStyleHint)
            XCTAssertEqual(plan.selections.first?.recipe.bedAppearance?.headboardHex,"#352C2A")
        }
    }
    func testFullWidthProfileTakesPrecedenceAndOppositeHeadDoesNotAcquireStyle()throws {
        let (scene,room,bed)=try fixture(),valid=try style(scene)
        var full=evidence(scene,bed,profile:Array(repeating:1,count:9));full.headboardStyle=valid
        let first=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[full])
        XCTAssertEqual(first.selections.first?.recipe.bedAppearance?.topProfile,Array(repeating:1,count:9))
        XCTAssertNil(first.selections.first?.recipe.bedAppearance?.headboardStyleHint)
        var opposite=evidence(scene,bed,end:1);opposite.headboardStyle=valid
        XCTAssertNil(CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],bedEvidence:[opposite]).selections.first?.recipe.bedAppearance?.headboardStyleHint)
    }
}

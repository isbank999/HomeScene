import XCTest
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class CuteHomeSeatingReferenceTests:XCTestCase {
    private let scan=String(repeating:"a",count:64),model=String(repeating:"b",count:64)
    private func fixture()throws->(SceneDocument,HomeRoomRecord,SceneObject) {
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.3,green:0.5,blue:0.8,alpha:1));context.fill(CGRect(x:0,y:0,width:4,height:4))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg=bytes as Data,id=UUID(),pose=ManualPlanBuilder.matrix(x:0,y:0,z:-3)
        let assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(model)\",\"scan\":\"\(scan)\"}".utf8))
        let bed=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[0.7,1.1,0.7],transform:pose)
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],transform:ManualPlanBuilder.matrix(x:0,y:0,z:-5))
        let frames=(0..<2).map { index in ScanReferenceFrame(id:UUID(),timestamp:Double(index)*2,capturedAt:Date(timeIntervalSince1970:Double(index)),cameraTransform:ManualPlanBuilder.matrix(x:Double(index)*0.15,y:1,z:0),intrinsics:[4,0,0,0,4,0,2,2,1],width:4,height:4,nativeWidth:4,nativeHeight:4,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)) }
        var scene=SceneDocument(id:id,assets:assets,catalog:.init(sceneID:id,modelDigest:model,scanDigest:scan,objects:[bed,wall]))
        scene.scanCapture = .init(sessionID:UUID(),roomSceneID:id,scanDigest:scan,frames:frames)
        scene=scene.normalizedSchemaVersion();_ = try scene.validated()
        return (scene,.init(id:UUID(),sceneID:id,folder:UUID(),name:"房间"),bed)
    }

    private func evidence(_ scene:SceneDocument,_ object:SceneObject)->SeatingPhotoEvidence {
        let ids=scene.scanCapture!.frames.map(\.id)
        return .init(objectID:object.id,sourceScanDigest:scan,
            recipe:.init(kind:.chair,seatHex:"#A76635",backHex:"#AA703E",chairStyle:.paddedBack),
            frameIDs:ids,confidence:0.8,partFrameIDs:["seat":[ids[0]],"back":ids],samples:[],styleEvidence:["seatViewCount":1])
    }
    private func placed(_ scene:SceneDocument,_ initial:HomeRoomRecord,_ object:SceneObject)->HomeRoomRecord {
        var room=initial
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:scan,title:"标准椅子",issue:.shape,digest:model,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date(),imported:true)
        var placement=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:scan,x:1.2,y:0.1,z:-2.1,heading:23.4,scale:1.2)
        placement.surfaceColor = .init(hex:"#FF0000")
        room.furnitureModels=[record];room.furniturePlacements=[placement];return room
    }
    func testSeparateSeatAndBackDoNotBecomeWholeObjectTint() throws {
        let (scene,room,object)=try fixture(),proof=evidence(scene,object)
        let flat=ScanObjectColorEstimate(objectID:object.id,hex:"#112233",confidence:0.9,frameCount:2,sampleCount:30)
        let plan=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[flat],seatingEvidence:[proof])
        XCTAssertEqual(plan.photoSeatingCount,1);XCTAssertEqual(plan.photoBedCount,0)
        let selected=try XCTUnwrap(plan.selections.first { $0.objectID==object.id })
        XCTAssertEqual(selected.recipe.seatingAppearance,proof.recipe);XCTAssertNil(selected.recipe.referenceColor)
        XCTAssertTrue(plan.furnitureColors.isEmpty);XCTAssertNil(selected.surfaceColor)
        XCTAssertEqual(plan.paletteWallCount,1,"Missing/poorly lit walls use a clearly separate cream theme base")
        XCTAssertEqual(plan.appearance?.overrides.first { $0.objectID != object.id }?.tintHex,"#F2EDE8")
    }
    func testOnlyByteRecognizedUneditedVisibleModelRefreshesAndCancelPreservesPose() throws {
        let (scene,initial,object)=try fixture(),room=placed(scene,initial,object),proof=evidence(scene,object)
        let known=FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:object.dimensions)
        func plan(_ room:HomeRoomRecord,_ recognized:[UUID:FurnitureCatalogRecipe])->CuteHomeReferencePlan {
            .prepare(scene:scene,room:room,estimates:[],seatingEvidence:[proof],recognizedSeating:recognized)
        }
        XCTAssertTrue(plan(room,[:]).selections.isEmpty)
        var hidden=room;hidden.furniturePlacements=[];XCTAssertTrue(plan(hidden,[object.id:known]).selections.isEmpty)
        var edited=room;edited.furniturePlacements?[0].shapeCorrection = .init(tiltX:4)
        XCTAssertTrue(plan(edited,[object.id:known]).selections.isEmpty)
        let result=plan(room,[object.id:known]);XCTAssertEqual(result.updatedSeatingCount,1);XCTAssertEqual(result.updatedBedCount,0)
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:result.selections,allowReplacing:result.allowReplacing,room:room)
        defer { draft.discard() }
        let item=try XCTUnwrap(draft.entries.first),old=try XCTUnwrap(room.furniturePlacements?.first)
        XCTAssertEqual(item.record.seatingAppearance,proof.recipe);XCTAssertEqual(item.record.imageCount,2)
        XCTAssertEqual(item.placement.x,old.x);XCTAssertEqual(item.placement.y,old.y);XCTAssertEqual(item.placement.z,old.z)
        XCTAssertEqual(item.placement.heading,old.heading);XCTAssertEqual(item.placement.scale,old.scale);XCTAssertNil(item.placement.surfaceColor)
        XCTAssertEqual(try CatalogModelRecognition.recognizedRecipe(record:item.record,url:item.url)?.seatingAppearance,proof.recipe)
        var same=room;same.furnitureModels?[0].seatingAppearance=proof.recipe
        let baked=FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:object.dimensions,silhouette:.soft,seatingAppearance:proof.recipe)
        XCTAssertTrue(plan(same,[object.id:baked]).selections.isEmpty,"Reopening the same proposal must not make endless new copies")
    }
    func testWrongScanUnknownFramesAndConflictingProofNeverReplace() throws {
        let (scene,room,object)=try fixture(),good=evidence(scene,object)
        let bad=SeatingPhotoEvidence(objectID:object.id,sourceScanDigest:model,recipe:good.recipe,frameIDs:good.frameIDs,confidence:0.9,partFrameIDs:good.partFrameIDs,samples:[],styleEvidence:[:])
        let unknown=SeatingPhotoEvidence(objectID:object.id,sourceScanDigest:scan,recipe:good.recipe,frameIDs:[UUID(),UUID()],confidence:0.9,partFrameIDs:good.partFrameIDs,samples:[],styleEvidence:[:])
        for proofs in [[bad],[unknown],[good,good]] {
            let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[],seatingEvidence:proofs)
            XCTAssertEqual(result.photoSeatingCount,0);XCTAssertTrue(result.selections.allSatisfy { $0.recipe.seatingAppearance==nil })
        }
    }
    func testManualWallFinishIsRetainedAndWoodHintEntersExistingTextureLayer() throws {
        var (scene,room,object)=try fixture();let wall=scene.catalog!.objects[1]
        let texture=SceneSurfaceTexture(pattern:.tiles,repeatMeters:0.5)
        scene.appearance = .init(sceneID:scene.id,scanDigest:scan,overrides:[.init(objectID:wall.id,tintHex:"#98AABB",material:.tile,texture:texture)])
        scene=scene.normalizedSchemaVersion()
        let paint=ScanObjectColorEstimate(objectID:wall.id,hex:"#332211",confidence:0.9,frameCount:2,sampleCount:40,source:.roomPalette,cartoonHex:"#F2ECE4")
        let result=CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[paint])
        XCTAssertEqual(CuteHomeAppearance.merged(base:scene.appearance,automatic:result.appearance,scene:scene)?.overrides.first?.tintHex,"#98AABB")
        XCTAssertEqual(result.paletteWallCount,0)
        let floor=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[3,4,0],transform:wall.transform)
        scene.catalog = .init(sceneID:scene.id,modelDigest:model,scanDigest:scan,objects:[object,wall,floor]);room.cartoonAppearance=nil
        let estimate=ScanObjectColorEstimate(objectID:floor.id,hex:"#68442C",confidence:0.8,frameCount:4,sampleCount:100,textureHint:.woodPlanks)
        let value=try XCTUnwrap(CuteHomeReferencePlan.prepare(scene:scene,room:room,estimates:[estimate]).appearance?.overrides.first { $0.objectID==floor.id })
        XCTAssertEqual(value.texture?.pattern,.woodPlanks);XCTAssertEqual(value.material,.oak)
    }
}

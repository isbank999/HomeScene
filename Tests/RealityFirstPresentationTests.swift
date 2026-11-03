import XCTest
import RealityKit
import CoreGraphics

final class RealityFirstPresentationTests:XCTestCase {
    func testPrimaryEntryDoesNotGenerateTemplatesForLegacyOrSolidScans()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("RealityFirst-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        _=try ManualRoomDefinition().buildDraft(in:root)
        let document=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:root.appendingPathComponent("scene.json")))
        let room=HomeRoomRecord(id:UUID(),sceneID:document.id,folder:UUID(),name:"原房间")
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let before=try encoder.encode(document)
        for solid in [false,true] {
            var source=document;if solid { source.captureRepresentation = .solidMesh }
            let plan=CuteHomePlan.preservingScan(scene:source,room:room)
            XCTAssertTrue(plan.selections.isEmpty)
        }
        XCTAssertEqual(try encoder.encode(document),before)
        XCTAssertEqual(SceneRealityPresentation.style,.softCartoon)
        XCTAssertEqual(SceneRealityPresentation.lighting,.original)
        XCTAssertFalse(SceneRealityPresentation.style.usesToonShader)
        XCTAssertEqual(SceneRealityPresentation.artisticIntensity,0.45)
    }
    func testScanPreservingViewKeepsAddedObjectsButDoesNotCoverScanWithOldReplacements()throws {
        let id=UUID(),scan=String(repeating:"1",count:64)
        let record=FurnitureModelRecord(id:UUID(),objectID:id,sourceScanDigest:scan,title:"用户可任意改名",issue:.shape,digest:scan,sourceDimensions:[1,1,1],imageCount:0,createdAt:Date(),imported:true)
        let placement=FurniturePlacement(objectID:id,modelID:record.id,sourceScanDigest:scan,x:0,y:0,z:0,heading:0,scale:1)
        let item=FurnitureRenderItem(record:record,placement:placement,url:URL(fileURLWithPath:"/unused.usdz"))
        XCTAssertTrue(SceneRealityPresentation.furniture([item],preserveSolidScan:true).isEmpty)
        XCTAssertEqual(SceneRealityPresentation.furniture([item],preserveSolidScan:false),[item])
        var added=item
        added.addedObject=SceneObject(id:id,kind:.furniture,category:"chair",dimensions:[1,1,1],transform:ManualPlanBuilder.matrix(x:0,y:0,z:0))
        XCTAssertEqual(SceneRealityPresentation.furniture([item,added],preserveSolidScan:true),[added])
        XCTAssertEqual(item.record,record);XCTAssertEqual(item.placement,placement)
    }
    @MainActor func testGentleFinishKeepsPaintingPixelsTintUVAndMetalWhileAvoidingToonShader()throws {
        let space=try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:0.8,green:0.1,blue:0.2,alpha:1));context.fill(CGRect(x:0,y:0,width:4,height:4))
        context.setFillColor(CGColor(red:0.1,green:0.3,blue:0.9,alpha:1));context.fill(CGRect(x:0,y:0,width:2,height:2))
        let texture=try TextureResource.generate(from:XCTUnwrap(context.makeImage()),options:.init(semantic:.color))
        var original=PhysicallyBasedMaterial()
        original.baseColor = .init(tint:.init(red:0.9,green:0.8,blue:0.7,alpha:1),texture:.init(texture))
        original.textureCoordinateTransform = .init(offset:[0.1,0.2],scale:[2,1],rotation:0.3)
        original.metallic = .init(floatLiteral:0.7);original.roughness = .init(floatLiteral:0.2)
        let result=try XCTUnwrap(SceneStyleMaterials.apply(SceneRealityPresentation.style,to:[original],lighting:.original)[0] as? PhysicallyBasedMaterial)
        XCTAssertEqual(result.baseColor.tint,original.baseColor.tint)
        if #available(macOS 15,iOS 18,macCatalyst 18,*) { XCTAssertEqual(result.baseColor.texture?.resource,texture) }
        else { XCTAssertEqual(result.baseColor.texture?.resource.width,texture.width);XCTAssertEqual(result.baseColor.texture?.resource.height,texture.height) }
        XCTAssertEqual(result.textureCoordinateTransform.offset,original.textureCoordinateTransform.offset)
        XCTAssertEqual(result.textureCoordinateTransform.scale,original.textureCoordinateTransform.scale)
        XCTAssertEqual(result.textureCoordinateTransform.rotation,original.textureCoordinateTransform.rotation)
        XCTAssertEqual(result.metallic.scale,original.metallic.scale)
        XCTAssertEqual(result.roughness.scale,0.2+(0.65-0.2)*0.45*0.6,accuracy:0.0001)
        XCTAssertFalse(SceneToonMaterials.isConverted(result));XCTAssertFalse(SceneToonMaterials.isOutline(result))
        XCTAssertEqual(original.roughness.scale,0.2)
    }
    @MainActor func testTexturedRoughnessAndSpecialMaterialsKeepTheirAuthoredMeaning()throws {
        let context=try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let texture=try TextureResource.generate(from:XCTUnwrap(context.makeImage()),options:.init(semantic:.raw))
        var pbr=PhysicallyBasedMaterial();pbr.roughness = .init(texture:.init(texture));pbr.baseColor.tint = .red
        let result=try XCTUnwrap(SceneStyleMaterials.apply(.softCartoon,to:[pbr])[0] as? PhysicallyBasedMaterial)
        if #available(macOS 15,iOS 18,macCatalyst 18,*) { XCTAssertEqual(result.roughness.texture?.resource,texture) }
        else { XCTAssertEqual(result.roughness.texture?.resource.width,texture.width) }
        let unlit=UnlitMaterial(color:.blue)
        XCTAssertTrue(SceneStyleMaterials.apply(.softCartoon,to:[unlit])[0] is UnlitMaterial)
    }
}

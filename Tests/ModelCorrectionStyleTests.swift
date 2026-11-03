import XCTest
import RealityKit
import CoreGraphics

final class ModelCorrectionStyleTests:XCTestCase {
    private let digest=String(repeating:"a",count:64)
    func testCorrectionBoundsRotationLimitsLegacyAndUndo() throws {
        let bounds=FurnitureModelBounds(min:[2,3,-4],max:[4,7,-2])
        let c=FurnitureShapeCorrection(tiltX:90,tiltZ:0,width:1.5,height:0.5,depth:1)
        let adjusted=try XCTUnwrap(c.bounds(of:bounds))
        XCTAssertEqual(adjusted.size[0],3,accuracy:0.00001)
        XCTAssertEqual(adjusted.size[1],1,accuracy:0.00001)
        XCTAssertEqual(adjusted.size[2],4,accuracy:0.00001)
        var invalid=c;invalid.width=0;XCTAssertFalse(invalid.isValid);XCTAssertNil(invalid.bounds(of:bounds))
        invalid=c;invalid.tiltX = .nan;XCTAssertFalse(invalid.isValid)
        let pose=FurniturePlacement(objectID:UUID(),modelID:UUID(),sourceScanDigest:digest,x:0,y:0,z:0,heading:0,scale:1)
        let old=try JSONEncoder().encode(pose)
        XCTAssertNil(try JSONDecoder().decode(FurniturePlacement.self,from:old).shapeCorrection)
        var corrected=pose;corrected.shapeCorrection=c
        var draft=FurniturePlacementDraft(pose);draft.set(corrected);draft.undo();XCTAssertEqual(draft.value,pose)
        draft.redo();XCTAssertEqual(draft.value,corrected)
        corrected.shapeCorrection=invalid;draft.set(corrected);XCTAssertEqual(draft.value.shapeCorrection,c)
    }
    @MainActor func testCorrectionKeepsBottomPivotAndTemplateAcrossStyleSwitches() throws {
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[2,4,2],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,2,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        let root=Entity(),original=ModelEntity(mesh:.generateBox(size:[2,4,2]),materials:[SimpleMaterial()])
        original.name="Chair0";original.position=[0,2,0];root.addChild(original)
        var material=PhysicallyBasedMaterial();material.baseColor.tint = .blue;material.metallic = .init(floatLiteral:1)
        let template=ModelEntity(mesh:.generateBox(size:[2,4,2]),materials:[material]);template.position=[5,7,-3]
        let before=template.transform
        var calls=0
        let renderer=FurnitureSceneRenderer { _,completion in calls += 1;completion(.success(template)) };renderer.capture(root)
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:3,y:0.25,z:-2,heading:31.2,scale:0.5,shapeCorrection:FurnitureShapeCorrection(tiltX:90,width:1.5,height:0.5,depth:1))
        let item=FurnitureRenderItem(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz"))
        let catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object])
        renderer.apply([item],catalog:catalog,to:root,style:.softCartoon) { _,error in XCTAssertNil(error) }
        let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+record.id.uuidString)),b=wrapper.visualBounds(relativeTo:root)
        XCTAssertEqual(b.min.y,0.25,accuracy:0.0001);XCTAssertEqual(b.center.x,3,accuracy:0.0001);XCTAssertEqual(b.center.z,-2,accuracy:0.0001)
        XCTAssertEqual(b.extents.y,0.5,accuracy:0.0001);XCTAssertEqual(renderer.activeCount,1);XCTAssertFalse(original.isEnabled)
        XCTAssertEqual(template.transform,before);XCTAssertEqual((template.model!.materials[0] as! PhysicallyBasedMaterial).metallic.scale,1)
        renderer.apply([item],catalog:catalog,to:root,style:.original) { _,error in XCTAssertNil(error) }
        XCTAssertEqual(calls,1);XCTAssertEqual(renderer.activeCount,1)
        renderer.clear();XCTAssertTrue(original.isEnabled);XCTAssertEqual(renderer.activeCount,0)
    }
    @MainActor func testStylePreservesTextureAlphaRestoresOriginalAndDoesNotAccumulate() throws {
        let colorSpace=CGColorSpaceCreateDeviceRGB()
        let context=try XCTUnwrap(CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:colorSpace,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let texture=try TextureResource.generate(from:try XCTUnwrap(context.makeImage()),options:.init(semantic:.color))
        var original=PhysicallyBasedMaterial()
        original.baseColor = .init(tint:SceneRenderColor(red:0.2,green:0.4,blue:0.8,alpha:0.65),texture:.init(texture))
        original.roughness = .init(floatLiteral:0.1);original.metallic = .init(floatLiteral:1)
        let entity=ModelEntity(mesh:.generateBox(size:1),materials:[original]),root=Entity();root.addChild(entity)
        let renderer=SceneMaterialRenderer();renderer.capture(root)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,style:.softCartoon)
        let soft=try XCTUnwrap(entity.model?.materials[0] as? PhysicallyBasedMaterial)
        XCTAssertEqual(soft.baseColor.texture?.resource,texture);XCTAssertEqual(soft.baseColor.tint.alphaComponent,0.65,accuracy:0.0001)
        XCTAssertEqual(soft.roughness.scale,0.9,accuracy:0.0001);XCTAssertEqual(soft.metallic.scale,0)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,style:.softCartoon)
        XCTAssertEqual((entity.model!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint,soft.baseColor.tint)
        let cutMesh=MeshResource.generateBox(size:[1,2,0.1]);entity.model?.mesh=cutMesh
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,style:.original)
        let restored=entity.model!.materials[0] as! PhysicallyBasedMaterial
        XCTAssertEqual(restored.baseColor.tint,original.baseColor.tint);XCTAssertEqual(restored.metallic.scale,1)
        XCTAssertEqual(restored.baseColor.texture?.resource,texture);XCTAssertTrue(entity.model!.mesh === cutMesh)
        XCTAssertEqual(original.roughness.scale,0.1,accuracy:0.0001)
    }
    @MainActor func testAsymmetricModelKeepsLocalPivotAndGroundHeightAfterYaw() throws {
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[2,4,2],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,2,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        let original=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]);original.name="Chair0";original.position=[0,2,0]
        let root=Entity();root.addChild(original)
        let template=Entity(),seat=ModelEntity(mesh:.generateBox(size:[2,0.2,2]),materials:[SimpleMaterial()]),back=ModelEntity(mesh:.generateBox(size:[0.2,2,2]),materials:[SimpleMaterial()])
        seat.position=[4,6,-2];back.position=[4.8,7,-2];template.addChild(seat);template.addChild(back)
        let renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(root)
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:3,y:0.25,z:-2,heading:31.2,scale:0.5,shapeCorrection:FurnitureShapeCorrection(tiltX:3.5,tiltZ:-2,width:1.2,height:0.85,depth:1.1))
        renderer.apply([FurnitureRenderItem(record:record,placement:pose,url:URL(fileURLWithPath:"/asymmetric.usdz"))],catalog:SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object]),to:root) { _,error in XCTAssertNil(error) }
        let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+record.id.uuidString))
        let local=wrapper.visualBounds(relativeTo:wrapper),world=wrapper.visualBounds(relativeTo:root)
        XCTAssertEqual(local.center.x,0,accuracy:0.0001);XCTAssertEqual(local.center.z,0,accuracy:0.0001);XCTAssertEqual(local.min.y,0,accuracy:0.0001)
        XCTAssertEqual(wrapper.position.x,3,accuracy:0.0001);XCTAssertEqual(wrapper.position.z,-2,accuracy:0.0001)
        XCTAssertEqual(world.min.y,0.25,accuracy:0.0001)
    }
}

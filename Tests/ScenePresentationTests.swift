import XCTest
import RealityKit

final class ScenePresentationTests:XCTestCase {
    private func rgb(_ value:SceneRenderColor)->[CGFloat] {
        let color=value.usingColorSpace(.deviceRGB)!
        return [color.redComponent,color.greenComponent,color.blueComponent,color.alphaComponent]
    }
    func testLegacyLightingCameraValidationAndPresetsAreBounded() throws {
        var document=WholeHomeDocument();document.renderStyle = .softCartoon
        let data=try JSONEncoder().encode(document),raw=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertNil(raw["presentationLighting"]);XCTAssertNil(try JSONDecoder().decode(WholeHomeDocument.self,from:data).presentationLighting)
        let camera=ViewerCameraPose(center:[1,2,-3],distance:4,yaw:-2.7,pitch:0.7)
        XCTAssertTrue(camera.isValid);XCTAssertEqual(camera.angled(yaw:0.65,pitch:1.48).center,camera.center)
        for bad in [ViewerCameraPose(center:[],distance:4,yaw:0,pitch:1),.init(center:[0,0,.nan],distance:4,yaw:0,pitch:1),.init(center:[0,0,0],distance:.infinity,yaw:0,pitch:1),.init(center:[0,0,0],distance:4,yaw:.nan,pitch:1),.init(center:[0,0,0],distance:4,yaw:0,pitch:2)] { XCTAssertFalse(bad.isValid) }
        for preset in ScenePresentationLighting.allCases {
            XCTAssertTrue(preset.background.allSatisfy { (0...1).contains($0) });XCTAssertTrue(preset.intensityExponent.isFinite)
            XCTAssertEqual(try JSONDecoder().decode(ScenePresentationLighting.self,from:JSONEncoder().encode(preset)),preset)
        }
        XCTAssertNotEqual(ScenePresentationLighting.day.background,ScenePresentationLighting.night.background)
    }
    @MainActor func testLightingCopiesEligibleMaterialsAndRetainsSpecialAppearance() throws {
        var base=PhysicallyBasedMaterial();base.baseColor.tint=SceneRenderColor(red:0.8,green:0.6,blue:0.4,alpha:1)
        base.roughness = .init(floatLiteral:0.31);base.metallic = .init(floatLiteral:0.2)
        let before=rgb(base.baseColor.tint)
        for style in [SceneRenderStyle.original,.softCartoon,.flatCartoon,.toonShaded] {
            let day=SceneStyleMaterials.apply(style,to:[base],lighting:.day)[0]
            let night=SceneStyleMaterials.apply(style,to:[base],lighting:.night)[0]
            func color(_ material:any Material)throws->[CGFloat] {
                if let m=material as? PhysicallyBasedMaterial { return rgb(m.baseColor.tint) }
                if let m=material as? UnlitMaterial { return rgb(m.color.tint) }
                if let m=material as? CustomMaterial { return rgb(m.baseColor.tint) }
                throw ScenePackage.Failure.invalid
            }
            XCTAssertNotEqual(try color(day),try color(night));XCTAssertEqual(rgb(base.baseColor.tint),before)
        }
        var glass=base;glass.blending = .transparent(opacity:.init(floatLiteral:0.4))
        var emissive=base;emissive.emissiveColor = .init(color:.red);emissive.emissiveIntensity=1
        let unlit=UnlitMaterial(color:.green)
        let output=ScenePresentationLighting.night.apply(to:[glass,emissive,unlit])
        XCTAssertEqual(rgb(try XCTUnwrap(output[0] as? PhysicallyBasedMaterial).baseColor.tint),before)
        XCTAssertEqual(rgb(try XCTUnwrap(output[1] as? PhysicallyBasedMaterial).baseColor.tint),before)
        XCTAssertEqual(rgb(try XCTUnwrap(output[2] as? UnlitMaterial).color.tint),rgb(.green))
    }
    @MainActor func testRoomProfileSwitchIsReversibleAndDoesNotChangeMeshOrAccumulateTint() throws {
        let root=Entity();var original=PhysicallyBasedMaterial();original.baseColor.tint = .orange
        let node=ModelEntity(mesh:.generateBox(size:1),materials:[original]);root.addChild(node)
        let mesh=node.model!.mesh,bounds=node.visualBounds(relativeTo:root),renderer=SceneMaterialRenderer();renderer.capture(root)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,lighting:.night)
        let first=rgb(try XCTUnwrap(node.model?.materials[0] as? PhysicallyBasedMaterial).baseColor.tint)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,lighting:.day)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,lighting:.night)
        XCTAssertEqual(rgb(try XCTUnwrap(node.model?.materials[0] as? PhysicallyBasedMaterial).baseColor.tint),first)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root)
        XCTAssertEqual(rgb(try XCTUnwrap(node.model?.materials[0] as? PhysicallyBasedMaterial).baseColor.tint),rgb(original.baseColor.tint))
        XCTAssertTrue(node.model!.mesh === mesh);XCTAssertEqual(node.visualBounds(relativeTo:root),bounds)
    }
    @MainActor func testFurnitureLightingRefreshKeepsPoseGeometryTemplateAndSingleWrapper() throws {
        let digest=String(repeating:"a",count:64),object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0.5,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅",issue:.color,digest:digest,sourceDimensions:[1,1,1],imageCount:0,createdAt:Date())
        let root=Entity(),original=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]);original.name="Chair0";original.position=[0,0.5,0];root.addChild(original)
        var mat=PhysicallyBasedMaterial();mat.baseColor.tint = .orange
        let template=ModelEntity(mesh:.generateBox(size:1),materials:[mat]),transform=template.transform
        let renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(root)
        let p=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:1,y:0.2,z:-1,heading:15,scale:0.7)
        let item=FurnitureRenderItem(record:record,placement:p,url:URL(fileURLWithPath:"/test.usdz")),catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object])
        var first:FurnitureVisibleGeometry?
        for lighting in [ScenePresentationLighting.day,.night,.original] {
            renderer.apply([item],catalog:catalog,to:root,lighting:lighting) { _,message in XCTAssertNil(message) }
            let geometry=try XCTUnwrap(renderer.visibleGeometry[record.id])
            if let first { XCTAssertEqual(geometry,first) } else { first=geometry }
            XCTAssertEqual(renderer.activeCount,1);XCTAssertEqual(root.children.filter { $0.name.hasPrefix("HomeSceneFurniture-") }.count,1)
        }
        XCTAssertEqual(template.transform,transform)
        XCTAssertEqual(rgb(try XCTUnwrap(template.model?.materials[0] as? PhysicallyBasedMaterial).baseColor.tint),rgb(mat.baseColor.tint))
        renderer.clear();XCTAssertTrue(original.isEnabled)
    }
}

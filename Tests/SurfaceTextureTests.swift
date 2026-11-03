import XCTest
import RealityKit
import CoreGraphics

final class SurfaceTextureTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func object(_ kind:SceneObjectKind,dimensions:[Double]=[4,3,0.1])->SceneObject {
        SceneObject(id:UUID(),kind:kind,category:kind == .furniture ? "chair":kind.rawValue,dimensions:dimensions,transform:identity)
    }
    private func catalog(_ objects:[SceneObject])->SceneObjectCatalog {
        .init(sceneID:UUID(),modelDigest:String(repeating:"a",count:64),scanDigest:String(repeating:"b",count:64),objects:objects)
    }
    private func layer(_ catalog:SceneObjectCatalog,_ values:[SceneObjectAppearance])->SceneAppearanceLayer {
        .init(sceneID:catalog.sceneID,scanDigest:catalog.scanDigest,overrides:values)
    }

    func testTextureValidationAndLegacyAppearanceDecoding()throws {
        for repeatMeters in [0.05,0.3,5] { XCTAssertTrue(SceneSurfaceTexture(pattern:.woodPlanks,repeatMeters:repeatMeters).isValid) }
        for value in [Double.nan,.infinity,0,0.049,5.001] { XCTAssertFalse(SceneSurfaceTexture(pattern:.tiles,repeatMeters:value).isValid) }
        for angle in [-180.0,0,180] { XCTAssertTrue(SceneSurfaceTexture(pattern:.tiles,rotationDegrees:angle).isValid) }
        for angle in [Double.nan,.infinity,-180.1,180.1] { XCTAssertFalse(SceneSurfaceTexture(pattern:.tiles,rotationDegrees:angle).isValid) }
        let appearance=SceneObjectAppearance(objectID:UUID(),texture:.init(pattern:.woodPlanks))
        XCTAssertTrue(appearance.isValid)
        XCTAssertEqual(try JSONDecoder().decode(SceneObjectAppearance.self,from:JSONEncoder().encode(appearance)),appearance)
        let legacy=try JSONDecoder().decode(SceneObjectAppearance.self,from:Data("{\"objectID\":\"\(UUID())\",\"tintHex\":\"#C6A477\"}".utf8))
        XCTAssertNil(legacy.texture)
    }

    func testProceduralImagesAreBoundedDeterministicNeutralAndSeamless()throws {
        var images:[Data]=[]
        for pattern in SceneSurfacePattern.allCases {
            let image=try SceneSurfacePatternImage.make(pattern)
            let data=try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertEqual(image.width,256);XCTAssertEqual(image.height,256);XCTAssertEqual(data.count,256*256*4)
            XCTAssertEqual(data,try XCTUnwrap(SceneSurfacePatternImage.make(pattern).dataProvider?.data) as Data)
            var minValue=255,maxValue=0
            for y in 0..<256 { for x in 0..<256 {
                let i=(y*256+x)*4
                XCTAssertEqual(data[i],data[i+1]);XCTAssertEqual(data[i+1],data[i+2]);XCTAssertEqual(data[i+3],255)
                minValue=min(minValue,Int(data[i]));maxValue=max(maxValue,Int(data[i]))
                if x == 0 { XCTAssertEqual(data[i],data[(y*256+255)*4]) }
                if y == 0 { XCTAssertEqual(data[i],data[(255*256+x)*4]) }
            } }
            XCTAssertGreaterThan(maxValue-minValue,50);images.append(data)
        }
        XCTAssertNotEqual(images[0],images[1])
    }

    func testPlaneSelectionHandlesScannedAndManualFloorsAndMeterTransform()throws {
        XCTAssertEqual(SceneSurfacePlane.resolve(kind:.wall,dimensions:[4,3,0.1]),.xy)
        XCTAssertEqual(SceneSurfacePlane.resolve(kind:.floor,dimensions:[4,3,0]),.xy)
        XCTAssertEqual(SceneSurfacePlane.resolve(kind:.floor,dimensions:[4,0.02,3]),.xz)
        XCTAssertEqual(SceneSurfacePlane.resolve(kind:.floor,dimensions:[0,4,3]),.yz)
        XCTAssertNil(SceneSurfacePlane.resolve(kind:.furniture,dimensions:[1,1,1]))
        XCTAssertNil(SceneSurfacePlane.resolve(kind:.floor,dimensions:[0,0,3]))
        let transform=try SceneSurfacePlane.xz.transform(dimensions:[4,0.02,3],texture:.init(pattern:.tiles,repeatMeters:0.5,rotationDegrees:90))
        XCTAssertEqual(transform.scale,[8,6]);XCTAssertEqual(transform.rotation,Float.pi/2,accuracy:0.00001)
        XCTAssertEqual(transform.offset,.zero)
    }

    @MainActor func testPlanarUVCopyPreservesRawGeometryMaterialSlotsAndIndependentClone()throws {
        var first=MeshDescriptor(name:"OffsetFloor")
        first.positions=MeshBuffer<SIMD3<Float>>([[2,7,4],[6,7,4],[6,7,7],[2,7,7]])
        first.normals=MeshBuffer<SIMD3<Float>>(Array(repeating:[0,1,0],count:4))
        first.textureCoordinates=MeshBuffer<SIMD2<Float>>(Array(repeating:[0.2,0.3],count:4))
        first.primitives = .triangles([0,2,1,0,3,2]);first.materials = .allFaces(1)
        let source=try MeshResource.generate(from:[first]),copy=try SceneSurfaceMeshes.planarCopy(source,plane:.xz)
        XCTAssertFalse(source === copy);XCTAssertEqual(source.bounds.min,copy.bounds.min);XCTAssertEqual(source.bounds.max,copy.bounds.max)
        let sourceModel=try XCTUnwrap(Array(source.contents.models).first),copyModel=try XCTUnwrap(Array(copy.contents.models).first)
        let a=try XCTUnwrap(Array(sourceModel.parts).first),b=try XCTUnwrap(Array(copyModel.parts).first)
        XCTAssertEqual(Array(a.positions),Array(b.positions));XCTAssertEqual(Array(a.normals!),Array(b.normals!))
        XCTAssertEqual(Array(a.triangleIndices!),Array(b.triangleIndices!));XCTAssertEqual(a.materialIndex,b.materialIndex)
        XCTAssertEqual(Array(a.textureCoordinates!),Array(repeating:[0.2,0.3],count:4))
        XCTAssertEqual(Array(b.textureCoordinates!),[[0,0],[1,0],[1,1],[0,1]])
        var content=source.contents
        for var instance in content.instances { instance.transform.columns.3.x=2;content.instances.update(instance) }
        let instanced=try MeshResource.generate(from:content)
        XCTAssertThrowsError(try SceneSurfaceMeshes.planarCopy(instanced,plane:.xz))
    }

    @MainActor func testTextureRendererUsesMeterScaleRetainsCollisionAndRestoresSource()throws {
        let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:[4,3,0.1]),materials:[SimpleMaterial(color:.white,isMetallic:false)])
        wall.name="Wall0";root.addChild(wall);wall.generateCollisionShapes(recursive:false)
        let source=wall.model!.mesh,untouched=wall.clone(recursive:true),collisionCount=wall.collision?.shapes.count
        let target=object(.wall),catalog=catalog([target]),renderer=SceneMaterialRenderer()
        renderer.capture(root)
        let appearance=SceneObjectAppearance(objectID:target.id,tintHex:"#C6A477",texture:.init(pattern:.woodPlanks,repeatMeters:0.5,rotationDegrees:30))
        XCTAssertEqual(renderer.apply(catalog:catalog,layer:layer(catalog,[appearance]),relativeTo:root),0)
        let material=try XCTUnwrap(wall.model?.materials.first as? PhysicallyBasedMaterial)
        XCTAssertNotNil(material.baseColor.texture);XCTAssertEqual(material.textureCoordinateTransform.scale,[8,6])
        XCTAssertEqual(material.textureCoordinateTransform.rotation,Float.pi/6,accuracy:0.00001)
        let sampler=try XCTUnwrap(material.baseColor.texture).sampler
        sampler.access { XCTAssertEqual($0.sAddressMode,.repeat);XCTAssertEqual($0.tAddressMode,.repeat) }
        XCTAssertNil(renderer.textureDiagnostic);XCTAssertEqual(wall.collision?.shapes.count,collisionCount)
        XCTAssertTrue(untouched.model!.mesh === source);XCTAssertFalse(wall.model!.mesh === source)
        XCTAssertEqual(wall.model!.mesh.bounds.min,source.bounds.min);XCTAssertEqual(wall.model!.mesh.bounds.max,source.bounds.max)
        renderer.apply(catalog:catalog,layer:layer(catalog,[]),relativeTo:root)
        XCTAssertTrue(wall.model!.mesh === source);XCTAssertTrue(wall.model?.materials.first is SimpleMaterial)
    }

    @MainActor func testDoorwayCutSurvivesTextureChangesAndClearing()throws {
        let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:[4,3,0.1]),materials:[SimpleMaterial(color:.white,isMetallic:false)]),door=ModelEntity(mesh:.generateBox(size:[1,2,0.1]),materials:[SimpleMaterial()])
        wall.name="Wall0";door.name="Door0";root.addChild(wall);root.addChild(door)
        let target=object(.wall),catalog=catalog([target,object(.door,dimensions:[1,2,0.1])]),materials=SceneMaterialRenderer(),doors=SceneDoorwayRenderer()
        materials.capture(root);doors.capture(root)
        let appearance=SceneObjectAppearance(objectID:target.id,texture:.init(pattern:.tiles,repeatMeters:0.5))
        materials.apply(catalog:catalog,layer:layer(catalog,[appearance]),relativeTo:root);doors.apply(catalog:catalog,to:root)
        let cut=wall.model!.mesh
        XCTAssertEqual(doors.cutWallCount,1);XCTAssertFalse(door.isEnabled)
        var changed=appearance;changed.texture?.repeatMeters=0.6
        materials.apply(catalog:catalog,layer:layer(catalog,[changed]),relativeTo:root);doors.apply(catalog:catalog,to:root)
        XCTAssertTrue(wall.model!.mesh === cut)
        XCTAssertEqual((wall.model!.materials[0] as? PhysicallyBasedMaterial)?.textureCoordinateTransform.scale.x,Float(4/0.6))
        materials.apply(catalog:catalog,layer:layer(catalog,[]),relativeTo:root);doors.apply(catalog:catalog,to:root)
        XCTAssertTrue(wall.model!.mesh === cut);XCTAssertFalse(door.isEnabled)
    }

    @MainActor func testUnsupportedAndTransparentMaterialsKeepTheirSemanticsAndReportSkip() {
        let root=Entity();var glass=PhysicallyBasedMaterial();glass.blending = .transparent(opacity:.init(floatLiteral:0.4))
        let wall=ModelEntity(mesh:.generateBox(size:[4,3,0.1]),materials:[glass]);wall.name="Wall0";root.addChild(wall)
        let source=wall.model!.mesh,target=object(.wall),catalog=catalog([target]),renderer=SceneMaterialRenderer();renderer.capture(root)
        let appearance=SceneObjectAppearance(objectID:target.id,texture:.init(pattern:.tiles))
        XCTAssertEqual(renderer.apply(catalog:catalog,layer:layer(catalog,[appearance]),relativeTo:root),1)
        XCTAssertNotNil(renderer.textureDiagnostic);XCTAssertTrue(wall.model!.mesh === source)
        if case .transparent=(wall.model!.materials[0] as! PhysicallyBasedMaterial).blending {} else { XCTFail("Transparency changed") }
    }

    @MainActor func testDoorwayToggleRefreshesMappingWithoutChangingItsTopology()throws {
        let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:[4,3,0.1]),materials:[SimpleMaterial(color:.white,isMetallic:false)]),door=ModelEntity(mesh:.generateBox(size:[1,2,0.1]),materials:[SimpleMaterial()])
        wall.name="Wall0";door.name="Door0";root.addChild(wall);root.addChild(door)
        let target=object(.wall),catalog=catalog([target,object(.door,dimensions:[1,2,0.1])]),materials=SceneMaterialRenderer(),doors=SceneDoorwayRenderer()
        materials.capture(root);doors.capture(root)
        let overrides=layer(catalog,[.init(objectID:target.id,texture:.init(pattern:.tiles))])
        materials.apply(catalog:catalog,layer:overrides,relativeTo:root);doors.apply(catalog:catalog,to:root)
        let cut=wall.model!.mesh,originalParts=Array(cut.contents.models).flatMap { Array($0.parts) }
        materials.refreshSurfaceMapping()
        let uvCut=wall.model!.mesh,uvParts=Array(uvCut.contents.models).flatMap { Array($0.parts) }
        XCTAssertFalse(cut === uvCut)
        XCTAssertEqual(originalParts.count,uvParts.count)
        for (a,b) in zip(originalParts,uvParts) { XCTAssertEqual(Array(a.positions),Array(b.positions));XCTAssertEqual(Array(a.triangleIndices!),Array(b.triangleIndices!)) }
        // Simulate a cached material pass while the independent opening toggle changes.
        materials.apply(catalog:catalog,layer:overrides,relativeTo:root)
        doors.apply(catalog:catalog,to:root,asOpenings:false);materials.refreshSurfaceMapping()
        XCTAssertTrue(door.isEnabled);XCTAssertNotNil(wall.model!.mesh.contents.models.flatMap { Array($0.parts) }.first?.textureCoordinates)
        doors.apply(catalog:catalog,to:root,asOpenings:true);materials.refreshSurfaceMapping()
        XCTAssertFalse(door.isEnabled);XCTAssertEqual(doors.cutWallCount,1)
        materials.apply(catalog:catalog,layer:layer(catalog,[]),relativeTo:root);doors.apply(catalog:catalog,to:root)
        XCTAssertFalse(door.isEnabled)
    }

    @available(macOS 15,*) @MainActor func testAllFiveStylesRetainPatternScaleAndRotation()throws {
        let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:[4,3,0.1]),materials:[SimpleMaterial(color:.white,isMetallic:false)])
        wall.name="Wall0";root.addChild(wall)
        let target=object(.wall),catalog=catalog([target]),renderer=SceneMaterialRenderer();renderer.capture(root)
        let overrides=layer(catalog,[.init(objectID:target.id,texture:.init(pattern:.tiles,repeatMeters:0.5,rotationDegrees:25))])
        for style in SceneRenderStyle.allCases {
            XCTAssertEqual(renderer.apply(catalog:catalog,layer:overrides,relativeTo:root,style:style),0)
            let material=wall.model!.materials[0]
            let transform:MaterialParameterTypes.TextureCoordinateTransform
            if let value=material as? PhysicallyBasedMaterial { transform=value.textureCoordinateTransform;XCTAssertNotNil(value.baseColor.texture) }
            else if let value=material as? UnlitMaterial { transform=value.textureCoordinateTransform;XCTAssertNotNil(value.color.texture) }
            else if let value=material as? CustomMaterial { transform=value.textureCoordinateTransform;XCTAssertNotNil(value.baseColor.texture) }
            else { XCTFail("Unexpected material for \(style)");continue }
            XCTAssertEqual(transform.scale.x,8,accuracy:0.00001,style.rawValue)
            XCTAssertEqual(transform.scale.y,6,accuracy:0.00001,style.rawValue)
            XCTAssertEqual(transform.rotation,Float(25*Double.pi/180),accuracy:0.00001,style.rawValue)
        }
    }
}

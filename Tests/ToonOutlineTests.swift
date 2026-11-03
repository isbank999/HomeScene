import XCTest
import RealityKit

final class ToonOutlineTests:XCTestCase {
    @MainActor func testHullKeepsBoundsVisibilityAndHasNoInputComponents() throws {
        var material=PhysicallyBasedMaterial();material.baseColor.tint = .blue
        let root=Entity(),node=ModelEntity(mesh:.generateSphere(radius:0.5),materials:[material]);root.addChild(node)
        node.scale=[1,2,0.75];node.position=[2,1,-1]
        let originalBounds=root.visualBounds(relativeTo:root)
        let renderer=SceneMaterialRenderer();renderer.capture(root)
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,style:.toonOutlined)
        renderer.refreshOutlines(style:.toonOutlined)
        XCTAssertNil(SceneToonMaterials.diagnosticMessage)
        let hull=try XCTUnwrap(node.children.first(where: { SceneToonOutlines.isOutline($0) }))
        XCTAssertTrue(hull.components[ModelComponent.self]!.mesh === node.model!.mesh)
        XCTAssertTrue(hull.components[ModelComponent.self]!.materials.allSatisfy(SceneToonMaterials.isOutline))
        XCTAssertNil(hull.components[CollisionComponent.self])
        if #available(macOS 15,*) { XCTAssertNil(hull.components[InputTargetComponent.self]) }
        XCTAssertEqual(root.visualBounds(relativeTo:root).min,originalBounds.min)
        XCTAssertEqual(root.visualBounds(relativeTo:root).max,originalBounds.max)
        renderer.refreshOutlines(style:.toonOutlined)
        XCTAssertEqual(node.children.count,1);XCTAssertTrue(node.children.first === hull)
        // Doorway display mesh can change without a style change: hull must use the new cut mesh.
        let cut=MeshResource.generateBox(size:[1,2,0.1]);node.model!.mesh=cut
        renderer.refreshOutlines(style:.toonOutlined)
        XCTAssertTrue(node.children.first!.components[ModelComponent.self]!.mesh === cut)
        node.isEnabled=false;XCTAssertFalse(node.children.first!.isEnabledInHierarchy);node.isEnabled=true
        _=renderer.apply(catalog:nil,layer:nil,relativeTo:root,style:.original);renderer.refreshOutlines(style:.original)
        XCTAssertTrue(node.children.isEmpty);XCTAssertTrue(node.model!.materials[0] is PhysicallyBasedMaterial)
        XCTAssertTrue(node.model!.mesh === cut)
    }
    @MainActor func testHullSkipsMixedMaterialsAndFurnitureStillMatchesAfterRoomOutline() throws {
        var material=PhysicallyBasedMaterial();material.baseColor.tint = .blue
        var glass=PhysicallyBasedMaterial();glass.blending = .transparent(opacity:.init(floatLiteral:0.4))
        let mixed=ModelEntity(mesh:.generateBox(size:1),materials:[material,glass])
        SceneStyleMaterials.apply(.toonOutlined,to:mixed);SceneToonOutlines.apply(.toonOutlined,to:mixed)
        XCTAssertTrue(mixed.children.isEmpty)
        let digest=String(repeating:"a",count:64)
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0.5,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        let root=Entity(),original=ModelEntity(mesh:.generateBox(size:1),materials:[material]);original.name="Chair0";original.position=[0,0.5,0];root.addChild(original)
        let template=ModelEntity(mesh:.generateSphere(radius:0.5),materials:[material])
        let furniture=FurnitureSceneRenderer { _,done in done(.success(template)) };furniture.capture(root)
        let materials=SceneMaterialRenderer();materials.capture(root)
        _=materials.apply(catalog:nil,layer:nil,relativeTo:root,style:.toonOutlined);materials.refreshOutlines(style:.toonOutlined)
        XCTAssertEqual(original.children.count,1)
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:1,y:0.1,z:-1,heading:13,scale:1)
        let item=FurnitureRenderItem(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz"))
        let catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object])
        furniture.apply([item],catalog:catalog,to:root,style:.toonOutlined) { _,error in XCTAssertNil(error) }
        XCTAssertEqual(furniture.activeCount,1);XCTAssertFalse(original.isEnabled)
        let outlinedGeometry=try XCTUnwrap(furniture.visibleGeometry[record.id])
        XCTAssertTrue(template.children.isEmpty);XCTAssertTrue(template.model!.materials[0] is PhysicallyBasedMaterial)
        furniture.apply([item],catalog:catalog,to:root,style:.toonShaded) { _,error in XCTAssertNil(error) }
        XCTAssertEqual(furniture.visibleGeometry[record.id],outlinedGeometry)
        furniture.clear();XCTAssertTrue(original.isEnabled)
    }
}

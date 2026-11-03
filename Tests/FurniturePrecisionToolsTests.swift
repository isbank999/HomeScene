import XCTest
import RealityKit
import simd

final class FurniturePrecisionToolsTests:XCTestCase {
    let bounds=FurnitureModelBounds(min:[-1,-2,-3],max:[1,2,3])
    func testBrushRingsUseExactCorrectedTransform() throws {
        let rotation=simd_quatd(angle:0.7,axis:simd_normalize(SIMD3<Double>(1,2,3)))
        var matrix=simd_double4x4(rotation);matrix.columns.0 *= 2;matrix.columns.1 *= 0.8;matrix.columns.2 *= 1.4;matrix.columns.3=[5,-2,7,1]
        let frame=FurnitureCropFrame(bounds:bounds,toWorld:matrix),brush=FurnitureLocalDeformation(center:[0.2,0.7,0.4],radiusRatio:0.25)
        let center=FurnitureBrushGeometry.center(brush,frame:frame),rings=FurnitureBrushGeometry.rings(brush,frame:frame)
        let local=matrix.inverse*SIMD4<Double>(center,1);XCTAssertEqual(local.x,-0.6,accuracy:1e-8);XCTAssertEqual(local.y,0.8,accuracy:1e-8)
        XCTAssertEqual(rings.count,3)
        for ring in rings {
            XCTAssertEqual(ring.count,49);XCTAssertLessThan(simd_distance(ring.first!,ring.last!),1e-8)
            for p in ring { let a=matrix.inverse*SIMD4<Double>(p,1);XCTAssertEqual(simd_distance(SIMD3(a.x,a.y,a.z),SIMD3(local.x,local.y,local.z)),1.5,accuracy:1e-8) }
        }
    }
    func testBrushDragPreservesGrabOffsetClampsAndRejectsUnsafeRays() throws {
        let frame=FurnitureCropFrame(bounds:bounds,toWorld:matrix_identity_double4x4),brush=FurnitureLocalDeformation()
        let stationary=try XCTUnwrap(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[0.1,0,5],startDirection:[0,0,-1],origin:[0.1,0,5],direction:[0,0,-1]))
        XCTAssertEqual(stationary,brush)
        let next=try XCTUnwrap(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[0.1,0,5],startDirection:[0,0,-1],origin:[0.5,0.8,5],direction:[0,0,-1]))
        XCTAssertEqual(next.center[0],0.7,accuracy:1e-9);XCTAssertEqual(next.center[1],0.7,accuracy:1e-9);XCTAssertEqual(next.center[2],0.5,accuracy:1e-9)
        let clamped=try XCTUnwrap(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[0,0,5],startDirection:[0,0,-1],origin:[100,100,5],direction:[0,0,-1]));XCTAssertEqual(clamped.center,[1,1,0.5])
        XCTAssertNil(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[0,0,5],startDirection:[0,0,-1],origin:[0,0,5],direction:[1,0,0]))
        XCTAssertNil(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[0,0,5],startDirection:[0,0,1],origin:[0,0,5],direction:[0,0,1]))
        XCTAssertNil(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:[.nan,0,5],startDirection:[0,0,-1],origin:[0,0,5],direction:[0,0,-1]))
    }
    func testBrushDragConvertsRotatedStretchedCoordinatesBackToFractions() throws {
        var matrix=simd_double4x4(simd_quatd(angle:0.6,axis:[0,1,0]));matrix.columns.0 *= 1.3;matrix.columns.1 *= 0.8;matrix.columns.3=[2,5,-1,1]
        let frame=FurnitureCropFrame(bounds:bounds,toWorld:matrix),brush=FurnitureLocalDeformation()
        func point(_ p:SIMD3<Double>)->SIMD3<Double> { let q=matrix*SIMD4<Double>(p,1);return SIMD3(q.x,q.y,q.z) }
        let direction=point([0,0,-1])-point(.zero)
        let next=try XCTUnwrap(FurnitureBrushGeometry.dragged(brush,frame:frame,startOrigin:point([0.1,0,5]),startDirection:direction,origin:point([0.5,0.8,5]),direction:direction))
        XCTAssertEqual(next.center[0],0.7,accuracy:1e-8);XCTAssertEqual(next.center[1],0.7,accuracy:1e-8);XCTAssertEqual(next.center[2],0.5,accuracy:1e-8)
    }
    func testIndividualEditsPreserveOtherOptionsAndUndoRedo() throws {
        let a=FurnitureLocalDeformation(axis:0,strength:0.1),b=FurnitureLocalDeformation(axis:2,strength:-0.1)
        var initial=FurnitureMeshCleanup(lower:[0.1,0,0],boundaryMode:.inspect,localDeformations:[a,b])
        let moved=try XCTUnwrap(FurnitureDeformationEdits.moving(1,by:-1,in:initial));XCTAssertEqual(moved.localDeformations,[b,a]);XCTAssertEqual(moved.lower,initial.lower);XCTAssertEqual(moved.boundaryMode,.inspect)
        let replaced=try XCTUnwrap(FurnitureDeformationEdits.replacing(0,with:b,in:initial));XCTAssertEqual(replaced.localDeformations,[b,b])
        let removed=try XCTUnwrap(FurnitureDeformationEdits.removing(0,from:initial));XCTAssertEqual(removed.localDeformations,[b]);XCTAssertNil(FurnitureDeformationEdits.removing(0,from:removed)?.localDeformations)
        XCTAssertNil(FurnitureDeformationEdits.moving(0,by:-1,in:initial));XCTAssertNil(FurnitureDeformationEdits.removing(-1,from:initial));XCTAssertNil(FurnitureDeformationEdits.replacing(8,with:a,in:initial))
        initial.localDeformations=Array(repeating:a,count:8);XCTAssertNil(FurnitureDeformationEdits.adding(b,to:initial))
        var pose=FurniturePlacement(objectID:UUID(),modelID:UUID(),sourceScanDigest:String(repeating:"a",count:64),x:0,y:0,z:0,heading:0,scale:1,meshCleanup:removed)
        var history=FurniturePlacementDraft(pose);pose.meshCleanup=moved;history.set(pose);history.undo();XCTAssertEqual(history.value.meshCleanup,removed);history.redo();XCTAssertEqual(history.value.meshCleanup,moved)
    }
    private func assertBlue(_ color:SceneRenderColor,file:StaticString=#filePath,line:UInt=#line) {
        let rgb=color.usingColorSpace(.sRGB)!
        XCTAssertEqual(rgb.redComponent,0,accuracy:0.0001,file:file,line:line);XCTAssertEqual(rgb.greenComponent,0,accuracy:0.0001,file:file,line:line);XCTAssertEqual(rgb.blueComponent,1,accuracy:0.0001,file:file,line:line)
    }
    @MainActor private func fixture()->Entity {
        let root=Entity()
        for name in ["软垫","木腿"] { var m=PhysicallyBasedMaterial();m.baseColor.tint = .blue;let node=ModelEntity(mesh:.generateBox(size:1),materials:[m]);node.name=name;root.addChild(node) }
        return root
    }
    @MainActor func testPartColorTargetsOnlyExactGroupKeepsTemplateAndGlobalFallback() throws {
        let template=fixture(),slots=FurnitureSurfaceMaterials.slots(in:template),target=slots[0]
        XCTAssertEqual(slots.count,2);XCTAssertEqual(slots,FurnitureSurfaceMaterials.slots(in:template.clone(recursive:true)))
        let color=FurniturePartColor(nodePath:target.nodePath,materialIndex:target.materialIndex,signature:target.signature,color:.init(hex:"#FF0000")),copy=template.clone(recursive:true)
        FurnitureSurfaceMaterials.apply(.init(hex:"#00FF00"),to:copy,partColors:[color])
        func tint(_ root:Entity,_ index:Int)->SceneRenderColor { (root.children[index].components[ModelComponent.self]!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint }
        XCTAssertEqual(tint(copy,0).redComponent,1,accuracy:0.0001);XCTAssertEqual(tint(copy,0).greenComponent,0,accuracy:0.0001);XCTAssertEqual(tint(copy,1).greenComponent,1,accuracy:0.0001);assertBlue(tint(template,0))
        let cleared=template.clone(recursive:true);FurnitureSurfaceMaterials.apply(nil,to:cleared);assertBlue(tint(cleared,0))
        XCTAssertFalse(FurniturePartColor.valid([color,color]));XCTAssertTrue(FurniturePartColor.valid([color]))
    }
    @MainActor func testPartFingerprintRejectsChangedGeometryWithSamePathNameAndCounts() throws {
        let root=fixture(),target=FurnitureSurfaceMaterials.slots(in:root)[0]
        let color=FurniturePartColor(nodePath:target.nodePath,materialIndex:target.materialIndex,signature:target.signature,color:.init(hex:"#FF0000"))
        var component=root.children[0].components[ModelComponent.self]!;component.mesh = .generateBox(size:2);root.children[0].components.set(component)
        XCTAssertNotEqual(FurnitureSurfaceMaterials.slots(in:root)[0].signature,target.signature)
        FurnitureSurfaceMaterials.apply(nil,to:root,partColors:[color])
        assertBlue((root.children[0].components[ModelComponent.self]!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint)
    }
    @MainActor func testPartColorsUseRawFingerprintAfterCleanup() async throws {
        let template=fixture(),slots=FurnitureSurfaceMaterials.slots(in:template),target=slots[0]
        let color=FurniturePartColor(nodePath:target.nodePath,materialIndex:target.materialIndex,signature:target.signature,color:.init(hex:"#FF0000"))
        let result=try await FurnitureMeshProcessor.process(template,options:FurnitureMeshCleanup(upper:[0.75,1,1]))
        FurnitureSurfaceMaterials.apply(nil,to:result.model,partColors:[color],sourceSlots:slots)
        XCTAssertEqual((result.model.children[0].components[ModelComponent.self]!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint.redComponent,1,accuracy:0.0001)
        assertBlue((result.model.children[1].components[ModelComponent.self]!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint)
    }
    func testPartMetadataBoundsAndLegacyPlacement() throws {
        let digest=String(repeating:"a",count:64),color=FurnitureSurfaceColor(hex:"#112233")
        XCTAssertFalse(FurniturePartColor(nodePath:[-1],materialIndex:0,signature:digest,color:color).isValid)
        XCTAssertFalse(FurniturePartColor(nodePath:[],materialIndex:256,signature:digest,color:color).isValid)
        XCTAssertFalse(FurniturePartColor(nodePath:[],materialIndex:0,signature:"unknown",color:color).isValid)
        let pose=FurniturePlacement(objectID:UUID(),modelID:UUID(),sourceScanDigest:digest,x:0,y:0,z:0,heading:0,scale:1)
        XCTAssertNil(try JSONDecoder().decode(FurniturePlacement.self,from:JSONEncoder().encode(pose)).partColors)
    }
}

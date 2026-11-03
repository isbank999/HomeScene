import XCTest
import RealityKit

final class FurnitureVisibleGeometryTests:XCTestCase {
    private let digest=String(repeating:"a",count:64)
    private func fixture()->(SceneObject,FurnitureModelRecord,FurniturePlacement) {
        let angle=37.6 * Double.pi/180
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1.4,2,1.1],transform:[cos(angle),0,sin(angle),0,0,1,0,0,-sin(angle),0,cos(angle),0,4,1.4,-2,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date(),imported:true)
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:1,y:0.1,z:0,heading:-31,scale:0.3,shapeCorrection:FurnitureShapeCorrection(tiltX:13,tiltZ:-7,width:1.2,height:0.8,depth:1.1),meshCleanup:FurnitureMeshCleanup(upper:[0.55,1,1],minimumIslandAreaRatio:0.0005))
        return (object,record,pose)
    }
    private func geometry(_ pose:FurniturePlacement,record:FurnitureModelRecord)->FurnitureVisibleGeometry {
        .init(modelID:record.id,digest:record.digest,placement:pose,localBounds:.init(min:[-0.9,0.2,-0.6],max:[0.1,1.4,0.2]),uncleanedBounds:.init(min:[-2,-1,-1],max:[2,2,1]))
    }
    func testExplicitFitUsesVisibleOffsetBottomAndPreservesCorrectionsAndUndo() throws {
        let (object,record,before)=fixture(),info=geometry(before,record:record)
        let next=try XCTUnwrap(before.fittingVisibleGeometry(info,record:record,to:object))
        XCTAssertEqual(next.scale,1.375,accuracy:1e-9);XCTAssertEqual(next.heading,37.6,accuracy:1e-9)
        let rotation=simd_quatd(angle:-next.heading * .pi/180,axis:[0,1,0])
        let bottom=SIMD3(next.x,next.y,next.z)+rotation.act(info.bottomCenter*next.scale)
        XCTAssertLessThan(simd_length(bottom-SIMD3(4,0.4,-2)),1e-9)
        for (dimension,target) in zip(info.localBounds.size,object.dimensions) { XCTAssertLessThanOrEqual(dimension*next.scale,target+1e-9) }
        XCTAssertEqual(next.shapeCorrection,before.shapeCorrection);XCTAssertEqual(next.meshCleanup,before.meshCleanup)
        XCTAssertEqual(next.objectID,before.objectID);XCTAssertEqual(next.modelID,before.modelID);XCTAssertEqual(next.sourceScanDigest,before.sourceScanDigest)
        var draft=FurniturePlacementDraft(before);draft.set(next);draft.undo();XCTAssertEqual(draft.value,before);draft.redo();XCTAssertEqual(draft.value,next)
        XCTAssertEqual(next.fittingVisibleGeometry(geometry(next,record:record),record:record,to:object),next)
        XCTAssertEqual(before.scale,0.3);XCTAssertEqual(object.transform[12],4)
    }
    func testStaleMeasurementWrongDigestAndDegenerateOrExcessiveSizeRejectFit() {
        let (object,record,pose)=fixture(),info=geometry(pose,record:record)
        var changed=pose;changed.scale=0.4
        XCTAssertNil(changed.fittingVisibleGeometry(info,record:record,to:object))
        changed=pose;changed.meshCleanup=nil;XCTAssertNil(changed.fittingVisibleGeometry(info,record:record,to:object))
        let bad=FurnitureVisibleGeometry(modelID:record.id,digest:String(repeating:"b",count:64),placement:pose,localBounds:info.localBounds,uncleanedBounds:info.uncleanedBounds)
        XCTAssertNil(pose.fittingVisibleGeometry(bad,record:record,to:object))
        let flat=FurnitureVisibleGeometry(modelID:record.id,digest:record.digest,placement:pose,localBounds:.init(min:[0,0,0],max:[1,0,1]),uncleanedBounds:info.uncleanedBounds)
        XCTAssertNil(pose.fittingVisibleGeometry(flat,record:record,to:object))
        let tiny=FurnitureVisibleGeometry(modelID:record.id,digest:record.digest,placement:pose,localBounds:.init(min:[0,0,0],max:[0.00002,0.00002,0.00002]),uncleanedBounds:info.uncleanedBounds)
        XCTAssertNil(pose.fittingVisibleGeometry(tiny,record:record,to:object))
        let wrong=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:object.dimensions,transform:object.transform)
        XCTAssertNil(pose.fittingVisibleGeometry(info,record:record,to:wrong))
    }
    func testDimensionsAndFocusIncludeScaleAndOffsetWithoutYawInflatingSizes() {
        let (_,record,pose)=fixture(),info=geometry(pose,record:record)
        XCTAssertEqual(info.dimensions[0],0.3,accuracy:1e-9);XCTAssertEqual(info.dimensions[1],0.36,accuracy:1e-9);XCTAssertEqual(info.dimensions[2],0.24,accuracy:1e-9)
        let center=SIMD3<Double>(-0.4,0.8,-0.2),rotation=simd_quatd(angle:-pose.heading * .pi/180,axis:[0,1,0])
        XCTAssertLessThan(simd_length(info.worldCenter-(SIMD3(pose.x,pose.y,pose.z)+rotation.act(center*pose.scale))),1e-9)
    }
    @MainActor private func renderFixture()->(Entity,ModelEntity,ModelEntity,SceneObjectCatalog,FurnitureRenderItem) {
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[2,2,2],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,1,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        let root=Entity(),original=ModelEntity(mesh:.generateBox(size:2),materials:[SimpleMaterial()]);original.name="Chair0";original.position=[0,1,0];root.addChild(original)
        let template=ModelEntity(mesh:.generateBox(size:2),materials:[SimpleMaterial()]);template.position=[2,4,-3]
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:3,y:0.25,z:-2,heading:31.2,scale:0.5,meshCleanup:.init(lower:[0,0.5,0]))
        let catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object])
        return (root,original,template,catalog,.init(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz")))
    }
    @MainActor private func apply(_ renderer:FurnitureSceneRenderer,_ item:FurnitureRenderItem,root:Entity,catalog:SceneObjectCatalog) async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
            renderer.apply([item],catalog:catalog,to:root) { busy,message in if !busy { if let message { continuation.resume(throwing:NSError(domain:"test",code:1,userInfo:[NSLocalizedDescriptionKey:message])) } else { continuation.resume() } } }
        }
    }
    @MainActor func testMeasuredCleanBoundsAndExplicitRefitLandWithoutEditingTemplate() async throws {
        let (root,original,template,catalog,item)=renderFixture(),renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) }
        renderer.capture(root);let sourceMesh=template.model!.mesh
        try await apply(renderer,item,root:root,catalog:catalog)
        let info=try XCTUnwrap(renderer.visibleGeometry[item.record.id])
        XCTAssertEqual(info.localBounds.min[1],1,accuracy:0.00001);XCTAssertEqual(info.dimensions[0],1,accuracy:0.00001);XCTAssertEqual(info.dimensions[1],0.5,accuracy:0.00001)
        XCTAssertEqual(info.dimensions[2],1,accuracy:0.00001);XCTAssertEqual(item.placement.y,0.25)
        let next=try XCTUnwrap(item.placement.fittingVisibleGeometry(info,record:item.record,to:catalog.objects[0]))
        try await apply(renderer,.init(record:item.record,placement:next,url:item.url),root:root,catalog:catalog)
        let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+item.record.id.uuidString)),box=wrapper.visualBounds(relativeTo:root)
        XCTAssertEqual(box.min.y,0,accuracy:0.00001);XCTAssertEqual(box.center.x,0,accuracy:0.00001);XCTAssertEqual(box.center.z,0,accuracy:0.00001)
        XCTAssertTrue(template.model!.mesh === sourceMesh);XCTAssertEqual(template.position,[2,4,-3]);XCTAssertFalse(original.isEnabled)
        XCTAssertTrue(renderer.visibleGeometry[item.record.id]!.matches(record:item.record,placement:next))
        renderer.clear();XCTAssertTrue(renderer.visibleGeometry.isEmpty);XCTAssertTrue(original.isEnabled)
    }
    @MainActor func testMeasurementSeparatesCorrectionFromOverallHeadingScaleAndRootTransform() async throws {
        let (root,_,template,catalog,item)=renderFixture(),renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(root)
        var pose=item.placement;pose.shapeCorrection = .init(tiltX:17,tiltZ:-11,width:1.3,height:0.7,depth:1.1)
        try await apply(renderer,.init(record:item.record,placement:pose,url:item.url),root:root,catalog:catalog)
        let first=try XCTUnwrap(renderer.visibleGeometry[item.record.id])
        pose.heading = -79;pose.scale=1.5;pose.x = -5;root.position=[7,1,-3];root.orientation=simd_quatf(angle:0.3,axis:[0,1,0])
        try await apply(renderer,.init(record:item.record,placement:pose,url:item.url),root:root,catalog:catalog)
        let second=try XCTUnwrap(renderer.visibleGeometry[item.record.id])
        for axis in 0..<3 { XCTAssertEqual(first.localBounds.min[axis],second.localBounds.min[axis],accuracy:0.00001);XCTAssertEqual(first.localBounds.max[axis],second.localBounds.max[axis],accuracy:0.00001);XCTAssertEqual(second.dimensions[axis],first.dimensions[axis]*3,accuracy:0.0001) }
    }
}

import XCTest
import RealityKit

final class FurnitureCleanupTests:XCTestCase {
    private let bounds=FurnitureModelBounds(min:[0,0,-0.1],max:[1,1,0.1])
    private func vertex(_ x:Double,_ y:Double)->FurnitureMeshVertex {
        FurnitureMeshVertex(position:[Float(x),Float(y),0],reference:[x,y,0],normal:[0,0,1],tangent:[1,0,0],bitangent:[0,1,0],uv:[Float(x),Float(y)])
    }
    private func part(_ points:[(Double,Double)],material:Int=0)->FurnitureMeshPartData {
        FurnitureMeshPartData(node:0,material:material,vertices:points.map { vertex($0.0,$0.1) },indices:[0,1,2])
    }
    func testBoxClipsTrianglesAndInterpolatesUVWithoutCapsOrChangingInput() throws {
        let input=part([(0,0),(1,0),(0,1)],material:3),before=input.vertices.map(\.position)
        var options=FurnitureMeshCleanup();options.upper[0]=0.75
        let result=try FurnitureCleanupEngine.process([input],bounds:bounds,options:options)
        XCTAssertEqual(result.report.sourceTriangles,1);XCTAssertEqual(result.report.clippedSourceTriangles,1);XCTAssertEqual(result.report.outputTriangles,2)
        let output=try XCTUnwrap(result.parts.first);XCTAssertEqual(output.material,3)
        for v in output.vertices {
            XCTAssertLessThanOrEqual(v.reference.x,0.7500001);XCTAssertEqual(v.reference.z,0)
            XCTAssertEqual(v.uv!.x,v.position.x,accuracy:0.00001);XCTAssertEqual(v.uv!.y,v.position.y,accuracy:0.00001)
            XCTAssertEqual(v.normal!.z,1,accuracy:0.000001);XCTAssertEqual(v.tangent!.x,1,accuracy:0.000001);XCTAssertEqual(v.bitangent!.y,1,accuracy:0.000001)
        }
        XCTAssertEqual(input.vertices.map(\.position),before)
    }
    func testSmallIslandsJoinAcrossMaterialSeamsAndKeepLargerIndependentParts() throws {
        let a=part([(0,0),(1,0),(0,1)]),b=part([(1,0),(1,1),(0,1)],material:1)
        let leg=part([(2,0),(2.2,0),(2,0.2)],material:2),noise=part([(3,0),(3.001,0),(3,0.001)],material:3)
        var options=FurnitureMeshCleanup();options.minimumIslandAreaRatio=0.0005
        let result=try FurnitureCleanupEngine.process([a,b,leg,noise],bounds:FurnitureModelBounds(min:[0,0,-0.1],max:[4,1,0.1]),options:options)
        XCTAssertEqual(result.report.removedIslands,1);XCTAssertEqual(result.report.outputTriangles,3)
        XCTAssertEqual(result.parts.map(\.material),[0,1,2])
        XCTAssertTrue(result.parts.allSatisfy { p in p.indices.allSatisfy { Int($0)<p.vertices.count } })
    }
    func testEmptyInvalidAndComplexInputsFailInsteadOfPublishingPartialResult() throws {
        let input=part([(0,0),(1,0),(0,1)])
        var empty=FurnitureMeshCleanup();empty.lower=[0.9,0.9,0];empty.upper=[1,1,1]
        XCTAssertThrowsError(try FurnitureCleanupEngine.process([input],bounds:bounds,options:empty)) { XCTAssertEqual(($0 as? FurnitureCleanupFailure)?.localizedDescription,FurnitureCleanupFailure.empty.localizedDescription) }
        var invalid=FurnitureMeshCleanup();invalid.lower=[.nan,0,0];XCTAssertFalse(invalid.isValid)
        XCTAssertTrue(FurnitureMeshCleanup(lower:[0.17,0,0],upper:[0.18,1,1]).isValid)
        XCTAssertThrowsError(try FurnitureCleanupEngine.process([input],bounds:bounds,options:invalid))
        var wrong=input;wrong.indices=[0,1,7]
        XCTAssertThrowsError(try FurnitureCleanupEngine.process([wrong],bounds:bounds,options:FurnitureMeshCleanup()))
        var huge=input;huge.indices=Array(repeating:[UInt32(0),1,2],count:FurnitureCleanupEngine.maximumTriangles+1).flatMap { $0 }
        XCTAssertThrowsError(try FurnitureCleanupEngine.process([huge],bounds:bounds,options:FurnitureMeshCleanup()))
        let pose=FurniturePlacement(objectID:UUID(),modelID:UUID(),sourceScanDigest:String(repeating:"a",count:64),x:0,y:0,z:0,heading:0,scale:1)
        XCTAssertNil(try JSONDecoder().decode(FurniturePlacement.self,from:JSONEncoder().encode(pose)).meshCleanup)
        var changed=pose;changed.meshCleanup=empty;var draft=FurniturePlacementDraft(pose);draft.set(changed);draft.undo();XCTAssertEqual(draft.value,pose);draft.redo();XCTAssertEqual(draft.value,changed)
        changed.meshCleanup=invalid;draft.set(changed);XCTAssertEqual(draft.value.meshCleanup,empty)
    }
    @MainActor func testCancelledCPUJobDoesNotReturnResult() async throws {
        let input=part([(0,0),(1,0),(0,1)])
        let job=Task { try FurnitureCleanupEngine.process([input],bounds:bounds,options:FurnitureMeshCleanup()) }
        job.cancel()
        do { _=try await job.value;XCTFail("Cancelled cleanup returned a result") } catch { XCTAssertTrue(error is CancellationError) }
    }
    @MainActor func testCleanupGateSerializesWorkAndCancelsWaitingWithoutLeakingPermit() async throws {
        let gate=FurnitureCleanupGate(),first=try await gate.acquire()
        let cancelled=Task { let ticket=try await gate.acquire();defer { gate.release(ticket) };try Task.checkCancellation();return ticket }
        let next=Task { let ticket=try await gate.acquire();defer { gate.release(ticket) };try Task.checkCancellation();return ticket }
        for _ in 0..<100 where gate.waitingCount<2 { await Task.yield() }
        XCTAssertEqual(gate.waitingCount,2);XCTAssertEqual(gate.owner,first)
        cancelled.cancel();gate.release(first)
        do { _=try await cancelled.value;XCTFail("Cancelled waiter proceeded") } catch { XCTAssertTrue(error is CancellationError) }
        _=try await next.value
        XCTAssertNil(gate.owner);XCTAssertEqual(gate.waitingCount,0)
        let final=try await gate.acquire();gate.release(UUID());XCTAssertEqual(gate.owner,final);gate.release(final);XCTAssertNil(gate.owner)
    }
    @MainActor func testProcessorPreservesTransformMaterialsUVAndSourceMesh() async throws {
        var pbr=PhysicallyBasedMaterial();pbr.baseColor.tint = .blue;pbr.roughness = .init(floatLiteral:0.2)
        let root=Entity();root.position=[4,2,-3]
        let source=ModelEntity(mesh:.generateBox(size:2),materials:[pbr]);source.position=[2,1,0];source.name="mesh";root.addChild(source)
        let before=source.model!.mesh,transform=source.transform
        var options=FurnitureMeshCleanup();options.upper[0]=0.5
        let result=try await FurnitureMeshProcessor.process(root,options:options),target=try XCTUnwrap(result.model.findEntity(named:"mesh") as? ModelEntity)
        XCTAssertEqual(root.position,result.model.position);XCTAssertEqual(target.transform,transform);XCTAssertTrue(source.model!.mesh === before)
        XCTAssertGreaterThan(result.report.clippedSourceTriangles,0)
        XCTAssertEqual((target.model!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint,pbr.baseColor.tint)
        XCTAssertEqual((target.model!.materials[0] as! PhysicallyBasedMaterial).roughness.scale,0.2,accuracy:0.0001)
        for model in target.model!.mesh.contents.models { for part in model.parts {
            XCTAssertNotNil(part.textureCoordinates);XCTAssertEqual(part.normals?.count,part.positions.count)
            XCTAssertTrue(part.positions.allSatisfy { $0.x<=0.000001 })
        } }
    }
    @MainActor func testInternalMeshInstanceTransformsAreRejectedWithoutChangingSource() async throws {
        let mesh=MeshResource.generateBox(size:1);var content=mesh.contents
        var matrix=matrix_identity_float4x4;matrix.columns.3.x=2
        content.instances=[MeshResource.Instance(id:"translated",model:content.models.first!.id,at:matrix)]
        let custom=try MeshResource.generate(from:content),source=ModelEntity(mesh:custom,materials:[SimpleMaterial()])
        var options=FurnitureMeshCleanup();options.upper[0]=0.5
        do { _=try await FurnitureMeshProcessor.process(source,options:options);XCTFail("Unsupported instance was processed") }
        catch { XCTAssertTrue(error is FurnitureCleanupFailure) }
        XCTAssertTrue(source.model!.mesh === custom)
    }
    @MainActor private func rendererFixture()->(Entity,ModelEntity,ModelEntity,SceneObjectCatalog,FurnitureRenderItem) {
        let digest=String(repeating:"a",count:64),object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[2,2,2],transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,1,0,1])
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"家具",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        let root=Entity(),original=ModelEntity(mesh:.generateBox(size:2),materials:[SimpleMaterial()]);original.name="Chair0";original.position=[0,1,0];root.addChild(original)
        let template=ModelEntity(mesh:.generateBox(size:2),materials:[SimpleMaterial()]);template.position=[2,4,-3]
        var options=FurnitureMeshCleanup();options.lower[1]=0.5
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:digest,x:3,y:0.25,z:-2,heading:31.2,scale:0.5,meshCleanup:options)
        return (root,original,template,SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object]),FurnitureRenderItem(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz")))
    }
    @MainActor private func apply(_ renderer:FurnitureSceneRenderer,_ item:FurnitureRenderItem,root:Entity,catalog:SceneObjectCatalog) async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
            renderer.apply([item],catalog:catalog,to:root) { busy,message in if !busy { if let message { continuation.resume(throwing:NSError(domain:"test",code:1,userInfo:[NSLocalizedDescriptionKey:message])) } else { continuation.resume() } } }
        }
    }
    @MainActor func testRendererKeepsOriginalAnchorInsteadOfRecenteringAfterCropAndRestores() async throws {
        let (root,original,template,catalog,item)=rendererFixture()
        let renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(root)
        try await apply(renderer,item,root:root,catalog:catalog)
        let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+item.record.id.uuidString)),world=wrapper.visualBounds(relativeTo:root)
        XCTAssertEqual(wrapper.position,[3,0.25,-2]);XCTAssertEqual(world.min.y,0.75,accuracy:0.0001)
        XCTAssertFalse(original.isEnabled);XCTAssertNotNil(renderer.cleanupReports[item.record.id]);XCTAssertEqual(renderer.activeCount,1)
        renderer.clear();XCTAssertTrue(original.isEnabled);XCTAssertEqual(renderer.activeCount,0);XCTAssertTrue(renderer.cleanupReports.isEmpty)
    }
    @MainActor func testEmptyCleanupAndLateCancelledResultNeverHideOriginal() async throws {
        let (root,original,template,catalog,item)=rendererFixture()
        let renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(root)
        var bad=item.placement;bad.meshCleanup=FurnitureMeshCleanup(lower:[0.4,0.4,0.4],upper:[0.6,0.6,0.6])
        do { try await apply(renderer,FurnitureRenderItem(record:item.record,placement:bad,url:item.url),root:root,catalog:catalog);XCTFail("Empty crop was installed") } catch {}
        XCTAssertTrue(original.isEnabled);XCTAssertEqual(renderer.activeCount,0)
        renderer.apply([item],catalog:catalog,to:root) { _,_ in };renderer.clear()
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertTrue(original.isEnabled);XCTAssertEqual(renderer.activeCount,0)
    }
    @MainActor func testCropFrameTracksExactInstalledParentAndFormChangesDoNotReloadMesh() async throws {
        let (root,_,template,catalog,item)=rendererFixture()
        root.position=[5,2,-4]
        var calls=0
        let renderer=FurnitureSceneRenderer { _,completion in calls += 1;completion(.success(template)) };renderer.capture(root)
        var pose=item.placement;pose.meshCleanup=nil;pose.shapeCorrection=FurnitureShapeCorrection(tiltX:13,tiltZ:-7,width:1.3,height:0.8,depth:1.1)
        let raw=FurnitureRenderItem(record:item.record,placement:pose,url:item.url)
        try await apply(renderer,raw,root:root,catalog:catalog)
        let frame=try XCTUnwrap(renderer.cropFrames[item.record.id])
        let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+item.record.id.uuidString))
        let installed=wrapper.children.first!.children.first!.children.first!.children.first!.children.first!
        let bounds=try XCTUnwrap(FurnitureSceneRenderer.bounds(of:template))
        let point=SIMD3<Float>(bounds.min.map(Float.init)),expected=installed.parent!.convert(position:point,to:nil)
        XCTAssertLessThan(simd_length(frame.world([0,0,0])-SIMD3<Double>(expected)),0.00001)
        let originalMesh=(template as! ModelEntity).model!.mesh
        for i in 1...20 {
            let options=FurnitureMeshCleanup(upper:[Double(i)/20,1,1])
            XCTAssertEqual(frame.corners(options).count,8)
            renderer.apply([raw],catalog:catalog,to:root) { _,_ in XCTFail("Form-only change reprocessed furniture") }
        }
        XCTAssertEqual(calls,1);XCTAssertEqual(renderer.activeCount,1);XCTAssertTrue((template as! ModelEntity).model!.mesh === originalMesh)
        pose.meshCleanup=item.placement.meshCleanup
        try await apply(renderer,FurnitureRenderItem(record:item.record,placement:pose,url:item.url),root:root,catalog:catalog)
        let after=try XCTUnwrap(renderer.cropFrames[item.record.id])
        XCTAssertLessThan(simd_length(after.world([1,1,1])-frame.world([1,1,1])),0.00001)
        renderer.clear();XCTAssertTrue(renderer.cropFrames.isEmpty)
    }
}

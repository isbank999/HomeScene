import XCTest
import RealityKit

final class FurnitureBoundaryRepairTests:XCTestCase {
    private let bounds=FurnitureModelBounds(min:[-1,-1,-0.1],max:[1,1,0.1])
    private func vertex(_ p:SIMD3<Double>,uvOffset:Float=0)->FurnitureMeshVertex {
        .init(position:SIMD3<Float>(p),reference:p,normal:[0,0,1],tangent:[1,0,0],bitangent:[0,1,0],uv:[Float(p.x)+uvOffset,Float(p.y)])
    }
    private func ring(inner:[SIMD3<Double>]?=nil)->[FurnitureMeshPartData] {
        let inner=inner ?? [[-0.01,-0.01,0],[0.01,-0.01,0],[0.01,0.01,0],[-0.01,0.01,0]]
        let outer=inner.map { $0*50 },count=inner.count
        var p=FurnitureMeshPartData(node:0,material:0,vertices:[],indices:[])
        for i in inner.indices {
            let j=(i+1)%count,b=UInt32(p.vertices.count)
            p.vertices += [vertex(outer[i]),vertex(outer[j]),vertex(inner[j]),vertex(inner[i])]
            p.indices += [b,b+1,b+2,b,b+2,b+3]
        }
        return [p]
    }
    private func process(_ parts:[FurnitureMeshPartData],fill:Bool=true)throws->FurnitureBoundaryRepair.Result {
        try FurnitureBoundaryRepair.process(parts,bounds:bounds,fill:fill,check:{ try Task.checkCancellation() })
    }
    func testInspectionDoesNotEditAndSmallPlanarHoleFillsWithOpposedEdgesAndOriginalAttributes() throws {
        let source=ring(),inspect=try process(source,fill:false),filled=try process(source)
        XCTAssertEqual(inspect.report.closedLoops,2);XCTAssertEqual(inspect.report.filledLoops,0)
        XCTAssertEqual(inspect.parts[0].indices,source[0].indices);XCTAssertEqual(inspect.parts[0].vertices.map(\.position),source[0].vertices.map(\.position))
        XCTAssertEqual(filled.report.filledLoops,1);XCTAssertEqual(filled.report.addedTriangles,2);XCTAssertEqual(filled.report.skipped[.size],1)
        XCTAssertEqual(filled.parts[0].indices.count,source[0].indices.count+6)
        let cap=Array(filled.parts[0].vertices.dropFirst(source[0].vertices.count))
        XCTAssertEqual(cap.count,4)
        for v in cap { XCTAssertEqual(v.normal,[0,0,1]);XCTAssertEqual(v.uv!.x,Float(v.reference.x));XCTAssertEqual(v.uv!.y,Float(v.reference.y));XCTAssertEqual(v.tangent,[1,0,0]) }
        let after=try process(filled.parts,fill:false);XCTAssertEqual(after.report.closedLoops,1);XCTAssertEqual(after.report.nonManifoldEdges,0)
        XCTAssertEqual(source[0].vertices.count,16);XCTAssertEqual(source[0].indices.count,24)
    }
    func testConcaveHoleTriangulatesWithoutCoveringItsNotch() throws {
        let inner:[SIMD3<Double>]=[[-0.02,-0.02,0],[0.02,-0.02,0],[0.02,0.02,0],[0,0.005,0],[-0.02,0.02,0]]
        let source=ring(inner:inner),result=try process(source)
        XCTAssertEqual(result.report.filledLoops,1);XCTAssertEqual(result.report.addedTriangles,3)
        let p=result.parts[0],offset=source[0].indices.count
        var area=0.0
        for i in stride(from:offset,to:p.indices.count,by:3) {
            let a=p.vertices[Int(p.indices[i])].reference,b=p.vertices[Int(p.indices[i+1])].reference,c=p.vertices[Int(p.indices[i+2])].reference
            let normal=simd_cross(b-a,c-a);XCTAssertGreaterThan(normal.z,0);area += normal.z/2
        }
        XCTAssertEqual(area,0.0013,accuracy:1e-10)
    }
    func testMaterialAndUVSeamsAreNotFalseBoundaryLoopsAndPreventUnsafeFill() throws {
        let source=ring()[0]
        let split=(0..<4).map { i ->FurnitureMeshPartData in
            var p=FurnitureMeshPartData(node:0,material:i%2,vertices:Array(source.vertices[(i*4)..<(i*4+4)]),indices:[0,1,2,0,2,3])
            if i==1 { for j in p.vertices.indices { p.vertices[j].uv!.x += 1 } }
            return p
        }
        let inspect=try process(split,fill:false),fill=try process(split)
        XCTAssertEqual(inspect.report.closedLoops,2);XCTAssertEqual(fill.report.filledLoops,0);XCTAssertGreaterThanOrEqual(fill.report.skipped[.material] ?? 0,1)
        var sameMaterial=split
        for i in sameMaterial.indices { sameMaterial[i] = .init(node:0,material:0,vertices:sameMaterial[i].vertices,indices:sameMaterial[i].indices) }
        XCTAssertEqual(try process(sameMaterial).report.filledLoops,0)
    }
    func testOrdinaryOpenSurfaceWarpedLoopAndNonManifoldMeshAreNotCapped() throws {
        let small=FurnitureMeshPartData(node:0,material:0,vertices:[vertex([0,0,0]),vertex([0.02,0,0]),vertex([0,0.02,0])],indices:[0,1,2])
        let ordinary=try process([small]);XCTAssertEqual(ordinary.report.filledLoops,0);XCTAssertEqual(ordinary.report.skipped[.opening],1)
        var warped=ring(inner:[[-0.01,-0.01,0],[0.01,-0.01,0],[0.01,0.01,0.003],[-0.01,0.01,0]])
        XCTAssertEqual(try process(warped).report.filledLoops,0)
        warped=ring();warped[0].indices += Array(warped[0].indices[0..<3])
        let invalid=try process(warped);XCTAssertGreaterThan(invalid.report.nonManifoldEdges,0);XCTAssertEqual(invalid.report.filledLoops,0)
    }
    func testCoplanarIslandInsideHoleIsNotCoveredAndDifferentNodesNeverBridge() throws {
        let island=FurnitureMeshPartData(node:0,material:0,vertices:[vertex([-0.001,-0.002,0]),vertex([0.002,-0.001,0]),vertex([0.001,0.002,0])],indices:[0,1,2])
        let result=try process(ring()+[island]);XCTAssertEqual(result.report.filledLoops,0);XCTAssertEqual(result.report.skipped[.overlap],1)
        let source=ring()[0]
        let separate=(0..<4).map { i in FurnitureMeshPartData(node:i,material:0,vertices:Array(source.vertices[(i*4)..<(i*4+4)]),indices:[0,1,2,0,2,3]) }
        XCTAssertEqual(try process(separate).report.filledLoops,0)
    }
    func testInspectionLimitCancellationAndLegacyOptions() throws {
        let source=ring()[0]
        var large=source;large.indices=Array(repeating:[UInt32(0),1,2],count:FurnitureBoundaryRepair.maximumTriangles+1).flatMap { $0 }
        let result=try process([large]);XCTAssertTrue(result.report.limited);XCTAssertEqual(result.parts[0].indices,large.indices)
        XCTAssertThrowsError(try FurnitureBoundaryRepair.process([source],bounds:bounds,fill:true,check:{ throw CancellationError() })) { XCTAssertTrue($0 is CancellationError) }
        let old=Data("{\"lower\":[0,0,0],\"upper\":[1,1,1],\"minimumIslandAreaRatio\":0}".utf8)
        XCTAssertNil(try JSONDecoder().decode(FurnitureMeshCleanup.self,from:old).boundaryMode)
        var options=FurnitureMeshCleanup();options.boundaryMode = .inspect;XCTAssertFalse(options.isIdentity)
    }
    func testLoopOnActiveCropPlaneIsNeverFilledEvenWhenSmallAndPlanar() throws {
        var options=FurnitureMeshCleanup(lower:[0,0,0.5]);options.boundaryMode = .smallPlanarHoles
        let result=try FurnitureCleanupEngine.process(ring(),bounds:bounds,options:options)
        XCTAssertEqual(result.report.boundary?.filledLoops,0)
        XCTAssertGreaterThanOrEqual(result.report.boundary?.skipped[.opening] ?? 0,1)
    }
    @MainActor func testProcessorCapRestoresTinyPlaneHoleAndKeepsTemplateMesh() async throws {
        let input=ring()[0]
        var descriptor=MeshDescriptor();descriptor.positions=MeshBuffer(input.vertices.map(\.position));descriptor.normals=MeshBuffer(input.vertices.map { $0.normal! });descriptor.textureCoordinates=MeshBuffer(input.vertices.map { $0.uv! });descriptor.primitives = .triangles(input.indices)
        let model=ModelEntity(mesh:try MeshResource.generate(from:[descriptor]),materials:[SimpleMaterial()]),root=Entity()
        // A second, separate box gives the planar source valid three-dimensional model bounds.
        root.addChild(model);let base=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(2,2,0.02)),materials:[SimpleMaterial()]);base.position.z = -0.1;root.addChild(base)
        var options=FurnitureMeshCleanup();options.boundaryMode = .smallPlanarHoles
        let before=model.model!.mesh,prepared=try await FurnitureMeshProcessor.process(root,options:options)
        XCTAssertEqual(prepared.report.boundary?.filledLoops,1);XCTAssertTrue(model.model!.mesh === before)
        XCTAssertEqual(root.children.count,prepared.model.children.count)
        let target=try XCTUnwrap(prepared.model.children.first?.components[ModelComponent.self])
        let count=target.mesh.contents.models.reduce(0) { sum,mesh in sum+mesh.parts.reduce(0) { $0+($1.triangleIndices?.count ?? 0)/3 } }
        XCTAssertEqual(count,input.indices.count/3+2)
        for mesh in target.mesh.contents.models { for part in mesh.parts {
            XCTAssertEqual(part.normals?.count,part.positions.count);XCTAssertEqual(part.textureCoordinates?.count,part.positions.count)
            for (p,uv) in zip(part.positions,part.textureCoordinates!) { XCTAssertEqual(p.x,uv.x,accuracy:0.00001);XCTAssertEqual(p.y,uv.y,accuracy:0.00001) }
        } }
    }
    @MainActor func testUnknownAppearanceAttributeIsStillRejected() async throws {
        var descriptor=MeshDescriptor()
        descriptor.positions=MeshBuffer<SIMD3<Float>>([[0,0,0],[1,0,0.1],[0,1,0]])
        descriptor.primitives = .triangles([0,1,2])
        let custom=MeshBuffers.custom("HomeSceneUnsupported",type:Float.self)
        descriptor[custom]=MeshBuffer<Float>([0,0,0])
        let mesh=try MeshResource.generate(from:[descriptor]),model=ModelEntity(mesh:mesh,materials:[SimpleMaterial()])
        XCTAssertTrue(mesh.contents.models.contains { $0.parts.contains { $0.buffers[custom.id] != nil } })
        var options=FurnitureMeshCleanup();options.boundaryMode = .inspect
        do { _=try await FurnitureMeshProcessor.process(model,options:options);XCTFail("Unknown appearance data was discarded") }
        catch { XCTAssertTrue(error is FurnitureCleanupFailure) }
        XCTAssertTrue(model.model!.mesh === mesh)
    }
}

import XCTest
import RealityKit
import Combine
import simd

final class SolidScanRefinementTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func grid(split:Bool=false)->(positions:[SIMD3<Float>],indices:[UInt32]) {
        let n=5
        let positions=(0..<(n*n)).map { i in SIMD3<Float>(Float(i%n)*0.2,i==12 ? 0.006:0,Float(i/n)*0.2) }
        var indices:[UInt32]=[]
        for z in 0..<(n-1) { for x in 0..<(n-1) {
            let a=UInt32(z*n+x),b=a+UInt32(n)
            indices += [a,b,a+1,a+1,b,b+1]
        } }
        if split { return (indices.map { positions[Int($0)] },indices.indices.map(UInt32.init)) }
        return (positions,indices)
    }
    func testSmallRipplesImproveWithoutShrinkingOpenBoundariesOrChangingTopology() throws {
        let input=grid(),before=input.positions
        let result=try SolidScanRefinement.process(positions:before,normals:Array(repeating:[0,1,0],count:before.count),indices:input.indices)
        XCTAssertGreaterThan(result.movedVertices,0)
        XCTAssertLessThan(result.positions[12].y,before[12].y)
        XCTAssertEqual(result.positions[12].y,0.003,accuracy:0.00001)
        for i in before.indices {
            XCTAssertLessThanOrEqual(simd_distance(before[i],result.positions[i]),0.003001)
            if i%5==0 || i%5==4 || i<5 || i>=20 { XCTAssertEqual(before[i],result.positions[i]) }
        }
        for f in stride(from:0,to:input.indices.count,by:3) {
            let v=(0..<3).map { Int(input.indices[f+$0]) },p=result.positions
            XCTAssertGreaterThan(simd_cross(p[v[1]]-p[v[0]],p[v[2]]-p[v[0]]).y,0)
        }
        XCTAssertEqual(input.positions,before)
    }
    func testFaceVaryingUVSplitsReceiveTheSameRepairAndRemainSeamFree() throws {
        let a=grid(),b=grid(split:true)
        let first=try SolidScanRefinement.process(positions:a.positions,normals:nil,indices:a.indices)
        let second=try SolidScanRefinement.process(positions:b.positions,normals:nil,indices:b.indices)
        for i in b.positions.indices { XCTAssertLessThan(simd_distance(second.positions[i],first.positions[Int(a.indices[i])]),1e-7) }
    }
    func testLargeRealFeaturesSharpCreasesAndNonManifoldEdgesAreNotFlattened() throws {
        var input=grid();input.positions[12].y=0.08
        let result=try SolidScanRefinement.process(positions:input.positions,normals:nil,indices:input.indices)
        XCTAssertEqual(result.positions[12],input.positions[12])
        let p:[SIMD3<Float>]=[[0,0,0],[1,0,0],[0,0,1],[0,1,0]]
        for indices:[UInt32] in [[0,2,1,0,1,3],[0,2,1,0,1,3,0,1,2]] {
            let unchanged=try SolidScanRefinement.process(positions:p,normals:nil,indices:indices)
            XCTAssertEqual(unchanged.positions,p);XCTAssertEqual(unchanged.movedVertices,0)
        }
    }
    func testFlatSurfacesStayFlatAndMalformedOrOversizedInputIsRejected() throws {
        let input=grid(),flat=input.positions.map { SIMD3<Float>($0.x,0,$0.z) }
        XCTAssertEqual(try SolidScanRefinement.process(positions:flat,normals:nil,indices:input.indices).positions,flat)
        XCTAssertThrowsError(try SolidScanRefinement.process(positions:flat,normals:nil,indices:[0,1,999]))
        XCTAssertThrowsError(try SolidScanRefinement.process(positions:flat,normals:nil,indices:[0,0,0]))
        XCTAssertThrowsError(try SolidScanRefinement.process(positions:flat,normals:nil,indices:[0,1]))
        XCTAssertThrowsError(try SolidScanRefinement.process(positions:[.init(.nan,0,0)],normals:nil,indices:[]))
        XCTAssertThrowsError(try SolidScanRefinement.process(positions:Array(repeating:.zero,count:SolidScanRefinement.maximumVertices+1),normals:nil,indices:[]))
    }
    func testCancellationDoesNotPublishPartialGeometry() async throws {
        let input=grid()
        let cancelled=await Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanRefinement.process(positions:input.positions,normals:nil,indices:input.indices);return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    @MainActor func testActualTexturedScanGetsASeparateRepairWithoutChangingUVsMaterialsOrSourceFile() async throws {
        guard #available(macOS 15,*) else { throw XCTSkip("Mesh collection inspection requires macOS 15") }
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let input=grid(),file=directory.appendingPathComponent("scan.usdz")
        let chunk=SolidMeshChunk(id:UUID(),transform:identity,positions:input.positions.map { [$0.x,$0.y,$0.z] },indices:input.indices,faceColors:Array(repeating:0xDFCAB0,count:input.indices.count/3),faceClassifications:Array(repeating:2,count:input.indices.count/3))
        try SolidScanSnapshot(chunks:[chunk]).exportUSDZ(to:file)
        let bytes=try Data(contentsOf:file)
        var source:Entity?
        for try await entity in Entity.loadAsync(contentsOf:file).values { source=entity;break }
        let raw=try XCTUnwrap(source)
        func model(_ root:Entity)->ModelComponent? {
            if let m=root.components[ModelComponent.self] { return m }
            for child in root.children { if let m=model(child) { return m } };return nil
        }
        let original=try XCTUnwrap(model(raw)),uv=Array(original.mesh.contents.models.first!.parts.first!.textureCoordinates!)
        let display=try await SolidScanRefinementRenderer.prepare(raw)
        let report=try XCTUnwrap(display.components[SolidScanRefinementReport.self])
        let bufferNames=original.mesh.contents.models.flatMap { $0.parts.flatMap { $0.buffers.map { $0.key.name } } }
        XCTAssertGreaterThan(report.movedVertices,0,"Buffers: \(bufferNames)");XCTAssertEqual(report.skippedParts,0)
        let cleaned=try XCTUnwrap(model(display))
        XCTAssertFalse(cleaned.mesh === original.mesh)
        XCTAssertEqual(Array(cleaned.mesh.contents.models.first!.parts.first!.textureCoordinates!),uv)
        XCTAssertNotNil((cleaned.materials.first as? PhysicallyBasedMaterial)?.baseColor.texture)
        XCTAssertTrue(model(raw)?.mesh === original.mesh)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        XCTAssertNil(raw.components[SolidScanRefinementReport.self])
    }
    @MainActor func testUnclassifiedImportsKeepTheirExactMesh() async throws {
        let raw=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()])
        let display=try await SolidScanRefinementRenderer.prepare(raw)
        XCTAssertTrue(display.components[ModelComponent.self]?.mesh === raw.model?.mesh)
        XCTAssertEqual(display.components[SolidScanRefinementReport.self]?.processedParts,0)
    }
    @MainActor func testScanSurfacesStayTwoSidedThroughCartoonConversionAndRestoreOnClear() throws {
        if #available(macOS 15,*) {
            var material=PhysicallyBasedMaterial();material.faceCulling = .back
            let node=ModelEntity(mesh:.generatePlane(width:1,depth:1),materials:[material])
            node.name="HomeScene_Solid_Floor_"+UUID().uuidString.replacingOccurrences(of:"-",with:"_")
            let display=SolidScanDisplayRenderer();display.capture(node)
            let twoSided=try XCTUnwrap(node.model!.materials.first as? PhysicallyBasedMaterial)
            XCTAssertEqual(twoSided.faceCulling,.none)
            let converted=SceneToonMaterials.convert(node.model!.materials[0],softLighting:true).material
            if let toon=converted as? CustomMaterial { XCTAssertEqual(toon.faceCulling,.none) }
            display.clear()
            XCTAssertEqual((node.model!.materials.first as? PhysicallyBasedMaterial)?.faceCulling,.back)
        }
    }
    @MainActor func testScaledRotatedNodesUseMetresAndKeepTheirTransform() async throws {
        guard #available(macOS 15,*) else { throw XCTSkip("Mesh collection inspection requires macOS 15") }
        let input=grid(),root=Entity()
        var descriptor=MeshDescriptor(name:"scaled")
        descriptor.positions=MeshBuffer(input.positions.map { $0*100 });descriptor.primitives = .triangles(input.indices)
        let node=ModelEntity(mesh:try MeshResource.generate(from:[descriptor]),materials:[SimpleMaterial()])
        node.name="HomeScene_Solid_Floor_"+UUID().uuidString.replacingOccurrences(of:"-",with:"_")
        node.scale=[0.01,0.01,0.01];node.position=[10,2,-7];node.orientation=simd_quatf(angle:0.7,axis:[0,1,0]);root.addChild(node)
        let display=try await SolidScanRefinementRenderer.prepare(root),changed=try XCTUnwrap(display.children.first)
        XCTAssertEqual(changed.transform,node.transform)
        XCTAssertGreaterThan(display.components[SolidScanRefinementReport.self]?.movedVertices ?? 0,0)
        let before=Array(node.model!.mesh.contents.models.first!.parts.first!.positions)
        let after=Array(changed.components[ModelComponent.self]!.mesh.contents.models.first!.parts.first!.positions)
        let matrix=node.transform.matrix
        for i in before.indices { XCTAssertLessThanOrEqual(simd_distance(matrix*SIMD4(before[i],1),matrix*SIMD4(after[i],1)),0.00301) }
    }
    @MainActor func testRawAndRefinedCacheEntriesDoNotContaminateEachOther() async throws {
        var completions:[RoomModelCache.Completion]=[]
        let cache=RoomModelCache(loader:{ _,done in completions.append(done);return AnyCancellable {} })
        let file=URL(fileURLWithPath:"/tmp/"+UUID().uuidString+".usdz")
        let raw=Entity();raw.name="raw"
        var source:Entity?,refined:Entity?
        cache.load(file) { source=try? $0.get() }
        cache.load(file,refineSolid:true) { refined=try? $0.get() }
        XCTAssertEqual(completions.count,2)
        completions[0](.success(raw));completions[1](.success(raw))
        for _ in 0..<100 { if refined != nil { break };try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertNil(source?.components[SolidScanRefinementReport.self]);XCTAssertNotNil(refined?.components[SolidScanRefinementReport.self])
        source?.name="edited"
        var again:Entity?;cache.load(file) { again=try? $0.get() }
        XCTAssertEqual(again?.name,"raw");XCTAssertNil(again?.components[SolidScanRefinementReport.self])
        XCTAssertEqual(completions.count,2)
    }
}

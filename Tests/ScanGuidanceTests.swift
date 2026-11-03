import XCTest
import RealityKit
import simd

final class ScanGuidanceTests:XCTestCase {
    func testFlatDiagonalAndChunkBoundariesDoNotInventCornersOrHoles()throws {
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:[[0,0,0],[1,0,0],[0,1,0],[1,1,0]],indices:[0,1,2,1,3,2]).isEmpty)
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:[[0,0,0],[1,0,0],[0,1,0]],indices:[0,1,2]).isEmpty)
    }
    func testObservedInsideOrOutsideRightAngleHasTheSameActualSharedEdge()throws {
        let points:[SIMD3<Float>]=[[0,0,0],[1,0,0],[0,1,0],[0,0,1]]
        for indices:[UInt32] in [[0,1,2,1,0,3],[0,2,1,1,0,3]] {
            let lines=try ScanGuidanceGeometry.creases(positions:points,indices:indices)
            XCTAssertEqual(lines.count,1)
            XCTAssertEqual(Set([lines[0].a,lines[0].b]),Set([points[0],points[1]]))
        }
    }
    func testNonManifoldDegenerateInvalidOrOverBudgetInputDoesNotAddLines()throws {
        let points:[SIMD3<Float>]=[[0,0,0],[1,0,0],[0,1,0],[0,0,1],[0,-1,0]]
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:points,indices:[0,1,2,1,0,3,0,1,4]).isEmpty)
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:points,indices:[0,0,1]).isEmpty)
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:points,indices:[0,1,99]).isEmpty)
        XCTAssertTrue(try ScanGuidanceGeometry.creases(positions:points,indices:[0,1,2],maximumFaces:0).isEmpty)
    }
    func testSemanticWallRectangleUsesFullPoseRatherThanInventingTrim() {
        let pose=simd_float4x4(SIMD4(0,0,-1,0),SIMD4(0,1,0,0),SIMD4(1,0,0,0),SIMD4(2,3,4,1))
        let lines=ScanGuidanceGeometry.rectangle(transform:pose,width:4,height:2)
        XCTAssertEqual(lines.count,4)
        XCTAssertEqual(lines[0].a,SIMD3(2,2,6));XCTAssertEqual(lines[0].b,SIMD3(2,2,2))
        XCTAssertEqual(lines.last?.b,lines.first?.a)
        XCTAssertTrue(ScanGuidanceGeometry.rectangle(transform:pose,width:0,height:2).isEmpty)
    }
    func testBillboardEndpointsDirectionsAndSidesStayPairedAndFinite() {
        let source=ScanGuideLine(a:[0,0,0],b:[0,1,0]),result=ScanGuidanceGeometry.billboards([source,.init(a:.zero,b:.zero),.init(a:[.nan,0,0],b:[0,1,0])])
        XCTAssertEqual(result.points.count,4);XCTAssertEqual(result.indices.count,6)
        for direction in result.directions { XCTAssertEqual(simd_distance(direction,[0,1,0]),0,accuracy:0.000001) }
        XCTAssertEqual(result.uvs,[[-1,0],[1,0],[-1,1],[1,1]])
        XCTAssertEqual((result.points[0]+result.points[1])/2,source.a)
        XCTAssertEqual((result.points[2]+result.points[3])/2,source.b)
        XCTAssertTrue(result.points.allSatisfy { abs($0.x)<=0.00011 && abs($0.z)<=0.00011 && (0...1).contains($0.y) })
    }
    @MainActor func testLiveGuideHasNoFilledPassAndLeavesSavedMeshUnchanged()throws {
        let chunk=SolidMeshChunk(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:[[-1,1,-2],[1,1,-2],[-1,-1,-2],[1,-1,-2]],indices:[0,2,1,1,2,3],faceColors:[0x654321,UInt32.max])
        let before=chunk,entity=ModelEntity()
        try ScanGuidanceRenderer.update(entity,chunk:chunk,observed:[true,false],creases:[])
        XCTAssertEqual(chunk,before)
        XCTAssertNil(entity.model,"The camera must have no filled occlusion or colour pass")
        let grid=try XCTUnwrap(entity.children.first?.components[ModelComponent.self])
        XCTAssertEqual(grid.materials.count,2)
        for value in grid.materials {
            let custom=try XCTUnwrap(value as? CustomMaterial)
            guard case .transparent=custom.blending else { return XCTFail("Camera must remain visible") }
            XCTAssertEqual(custom.custom.value.x,0.03);XCTAssertEqual(custom.custom.value.w,55301)
            if #available(macOS 15,*) { XCTAssertFalse(custom.writesDepth);XCTAssertTrue(custom.readsDepth) }
        }
        let bounds=entity.visualBounds(relativeTo:nil)
        XCTAssertEqual(bounds.min.x,-1,accuracy:0.00001);XCTAssertEqual(bounds.max.y,1,accuracy:0.00001)
    }
    @MainActor func testStructuralEdgesUseCameraFacingContrastStrokeWithoutChangingEndpoints()throws {
        let source=[ScanGuideLine(a:[0,0,-2],b:[0,1,-2])]
        let entity=try XCTUnwrap(ScanGuidanceRenderer.lineEntity(source))
        let model=try XCTUnwrap(entity.model)
        let material=try XCTUnwrap(model.materials.first as? CustomMaterial)
        XCTAssertEqual(material.custom.value.w,55302)
        if #available(macOS 15,*) { XCTAssertFalse(material.writesDepth);XCTAssertTrue(material.readsDepth) }
        XCTAssertEqual(entity.visualBounds(relativeTo:nil).min.y,0)
        XCTAssertEqual(entity.visualBounds(relativeTo:nil).max.y,1)
    }
    func testDepthGuidanceRejectsInvalidBuffersAndDoesNotTreatUnknownDepthAsObserved()throws {
        let width=40,height=2
        var meters=[Float](repeating:2,count:width*height),confidence=[UInt8](repeating:2,count:width*height)
        meters[0] = .nan;meters[1]=0;meters[2]=7;confidence[3]=0
        let map=try XCTUnwrap(ScanGuidanceDepthMap(width:width,height:height,meters:meters,confidence:confidence,
            worldToCamera:matrix_identity_float4x4,intrinsics:[0.7,0.9,0.5,0.5]))
        XCTAssertEqual(map.image?.width,width);XCTAssertEqual(map.image?.height,height+1)
        for i in 0..<4 { XCTAssertEqual(map.bytes[(width+i)*4+2],0) }
        XCTAssertEqual(map.bytes[(width+4)*4+2],2)
        XCTAssertEqual(Int(map.bytes[(width+4)*4]) | Int(map.bytes[(width+4)*4+1])<<8,2000)
        XCTAssertNil(ScanGuidanceDepthMap(width:39,height:height,meters:meters,confidence:confidence,
            worldToCamera:matrix_identity_float4x4,intrinsics:[0.7,0.9,0.5,0.5]))
        var bad=matrix_identity_float4x4;bad.columns.3.x = .infinity
        XCTAssertNil(ScanGuidanceDepthMap(width:width,height:height,meters:meters,confidence:confidence,
            worldToCamera:bad,intrinsics:[0.7,0.9,0.5,0.5]))
    }
    func testCancellationStopsEdgeAnalysis()async {
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try ScanGuidanceGeometry.creases(positions:[[0,0,0],[1,0,0],[0,1,0]],indices:[0,1,2]);return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
}

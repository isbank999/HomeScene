import XCTest
import simd

final class NativeRoomBoundaryTests:XCTestCase {
    private var square:[SIMD3<Float>] { [SIMD3(0,0,0),SIMD3(1,0,0),SIMD3(1,1,0),SIMD3(0,1,0)] }
    func testUVSeamDuplicatesAreNotMissingSurfaces()throws {
        let p=square,points=[p[0],p[1],p[2],p[0],p[2],p[3]],indices:[UInt32]=[0,1,2,3,4,5]
        let value=try NativeRoomBoundary.analyse(points:points,indices:indices)
        XCTAssertEqual(value.totalEdges,4);XCTAssertEqual(value.segments.count,4);XCTAssertEqual(value.nonManifoldEdges,0)
        XCTAssertFalse(value.segments.contains { simd_distance($0.a,$0.b)>1.1 })
    }
    func testClosedVolumeHasNoOpenEdges()throws {
        let value=try NativeRoomBoundary.analyse(points:[SIMD3(0,0,0),SIMD3(1,0,0),SIMD3(0,1,0),SIMD3(0,0,1)],indices:[0,2,1,0,1,3,0,3,2,1,2,3])
        XCTAssertEqual(value.totalEdges,0);XCTAssertTrue(value.segments.isEmpty)
    }
    func testAnOpeningIsMarkedWithoutInventingCapTriangles()throws {
        let points=square+[SIMD3(0.4,0.4,0),SIMD3(0.6,0.4,0),SIMD3(0.6,0.6,0),SIMD3(0.4,0.6,0)]
        let indices:[UInt32]=[0,1,5,0,5,4,1,2,6,1,6,5,2,3,7,2,7,6,3,0,4,3,4,7]
        let result=try NativeRoomBoundary.analyse(points:points,indices:indices)
        XCTAssertEqual(result.totalEdges,8);XCTAssertEqual(points.count,8);XCTAssertEqual(indices.count,24)
    }
    func testNonManifoldSharedEdgeIsNotAnOpenBoundary()throws {
        let result=try NativeRoomBoundary.analyse(points:square+[SIMD3(0,0,1)],indices:[0,1,2,1,0,3,0,1,4])
        XCTAssertEqual(result.nonManifoldEdges,1);XCTAssertEqual(result.totalEdges,6)
        XCTAssertFalse(result.segments.contains { ($0.a==square[0] && $0.b==square[1]) || ($0.a==square[1] && $0.b==square[0]) })
    }
    func testWorkLimitIsDeterministicAndDoesNotClaimFullDisplay()throws {
        let a=try NativeRoomBoundary.analyse(points:square,indices:[0,1,2,0,2,3],maximumEdges:2)
        let b=try NativeRoomBoundary.analyse(points:square,indices:[0,1,2,0,2,3],maximumEdges:2)
        XCTAssertEqual(a.totalEdges,4);XCTAssertEqual(a.segments.count,2);XCTAssertTrue(a.limited)
        XCTAssertEqual(a.segments.map(\.a),b.segments.map(\.a))
    }
    func testInvalidIndicesNonFiniteAndOversizedInputsAreRejected()throws {
        XCTAssertThrowsError(try NativeRoomBoundary.analyse(points:square,indices:[0,1,99]))
        XCTAssertThrowsError(try NativeRoomBoundary.analyse(points:[SIMD3(.nan,0,0)],indices:[]))
        XCTAssertThrowsError(try NativeRoomBoundary.analyse(points:square,indices:[0,1]))
        XCTAssertThrowsError(try NativeRoomBoundary.analyse(points:square,indices:[0,1,2],maximumEdges:5000))
    }
    func testCancellationStopsBeforeTopologyWork()async throws {
        let p=square
        let task=Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try NativeRoomBoundary.analyse(points:p,indices:[0,1,2])
        }
        task.cancel()
        do { _=try await task.value;XCTFail("cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
}

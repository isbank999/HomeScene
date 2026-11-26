import XCTest
import simd

final class FurnitureCropGeometryTests:XCTestCase {
    private let bounds=FurnitureModelBounds(min:[-2,1,4],max:[2,3,5])
    private var frame:FurnitureCropFrame { .init(bounds:bounds,toWorld:matrix_identity_double4x4) }
    func testSixFacesClampWithoutCrossingAndKeepNoiseSetting() throws {
        var options=FurnitureMeshCleanup(lower:[0.17,0.2,0.1],upper:[0.8,0.9,0.7],minimumIslandAreaRatio:0.002)
        for face in FurnitureCropFace.allCases {
            let next=try XCTUnwrap(face.setting(face.upper ? -10 : 10,in:options))
            XCTAssertTrue(next.isValid);XCTAssertEqual(next.minimumIslandAreaRatio,0.002)
            XCTAssertEqual(next.upper[face.axis]-next.lower[face.axis],0.01,accuracy:1e-9)
            for axis in 0..<3 where axis != face.axis { XCTAssertEqual(next.lower[axis],options.lower[axis]);XCTAssertEqual(next.upper[axis],options.upper[axis]) }
            XCTAssertNil(face.setting(.nan,in:options))
        }
        options.lower[0] = -0.1;XCTAssertNil(FurnitureCropFace.xEnd.setting(0.5,in:options))
    }
    func testCornersAndTwelveEdgesUseExactModelParentTransform() {
        var matrix=simd_double4x4(simd_quatd(angle:0.7,axis:[0,1,0]));matrix.columns.0 *= 2;matrix.columns.1 *= 0.5;matrix.columns.3=[7,2,-4,1]
        let frame=FurnitureCropFrame(bounds:bounds,toWorld:matrix),options=FurnitureMeshCleanup(lower:[0.1,0.2,0.3],upper:[0.6,0.7,0.8])
        let corners=frame.corners(options);XCTAssertEqual(corners.count,8);XCTAssertEqual(FurnitureCropFrame.edges.count,12)
        for i in 0..<8 {
            let fraction=SIMD3<Double>((0..<3).map { i & (1 << $0) == 0 ? options.lower[$0] : options.upper[$0] })
            let local=SIMD3<Double>((0..<3).map { bounds.min[$0]+bounds.size[$0]*fraction[$0] }),p=matrix*SIMD4(local,1)
            XCTAssertLessThan(simd_length(corners[i]-SIMD3(p.x,p.y,p.z)),1e-10)
        }
        for (a,b) in FurnitureCropFrame.edges { XCTAssertEqual((a ^ b).nonzeroBitCount,1) }
    }
    func testPerspectiveRayDragPreservesGrabOffsetUnderTiltStretchAndHeading() throws {
        var matrix=simd_double4x4(simd_quatd(angle:0.8,axis:simd_normalize(SIMD3(1.0,2,3))))
        matrix.columns.0 *= 1.7;matrix.columns.1 *= 0.6;matrix.columns.2 *= 1.2;matrix.columns.3=[3,1,-2,1]
        let frame=FurnitureCropFrame(bounds:bounds,toWorld:matrix),options=FurnitureMeshCleanup(upper:[0.8,1,1])
        let (a,b)=frame.axisLine(.xEnd,options:options),camera=frame.world([0.5,0.5,0.5])+SIMD3(3,5,9)
        func ray(_ fraction:Double)->SIMD3<Double> { simd_normalize(a+(b-a)*fraction-camera) }
        let moved=try XCTUnwrap(frame.dragged(.xEnd,options:options,startOrigin:camera,startDirection:ray(0.75),origin:camera,direction:ray(0.55)))
        XCTAssertEqual(moved.upper[0],0.6,accuracy:1e-8);XCTAssertEqual(moved.upper[1],1)
        let unchanged=try XCTUnwrap(frame.dragged(.xEnd,options:options,startOrigin:camera,startDirection:ray(0.75),origin:camera,direction:ray(0.75)))
        XCTAssertEqual(unchanged.upper[0],options.upper[0],accuracy:1e-9)
    }
    func testParallelBackwardAndInvalidRaysDoNotMoveRange() {
        let options=FurnitureMeshCleanup(),(a,b)=frame.axisLine(.xEnd,options:options)
        XCTAssertNil(frame.fraction(on:.xEnd,options:options,origin:a-[4,0,0],direction:b-a))
        XCTAssertNil(frame.fraction(on:.xEnd,options:options,origin:frame.world([0.5,0.5,0.5])+[0,0,4],direction:[0,0,1]))
        XCTAssertNil(frame.fraction(on:.xEnd,options:options,origin:[.nan,0,0],direction:[0,0,-1]))
        XCTAssertNil(frame.fraction(on:.xEnd,options:options,origin:[0,0,10],direction:.zero))
    }
    func testSmallModelHandleLabelsAreSeparatedInsideViewportAndKeepFaceAnchors() {
        let corners:[CGPoint]=(0..<8).map { i in
            let x=Double(180+(i%2)*20)
            let y=Double(140+(i/2)*10)
            return CGPoint(x:x,y:y)
        }
        let handles=FurnitureCropFace.allCases.map { face in FurnitureCropProjection.Handle(face:face,point:CGPoint(x:190,y:155),anchor:CGPoint(x:190,y:155),draggable:true) }
        let projection=FurnitureCropProjection(corners:corners,handles:handles).spaced(in:CGRect(x:0,y:0,width:390,height:320))
        for (i,a) in projection.handles.enumerated() {
            XCTAssertEqual(a.anchor,handles[i].anchor);XCTAssertTrue(CGRect(x:22,y:22,width:346,height:276).contains(a.point))
            for b in projection.handles.dropFirst(i+1) { XCTAssertTrue(abs(a.point.x-b.point.x)>=44 || abs(a.point.y-b.point.y)>=44) }
        }
    }
}

import XCTest
import simd

final class ViewerFramingTests:XCTestCase {
    private let bounds=ViewerFrameBounds(min:[-3,-1.5,-2],max:[3,1.5,2])
    private func assertFits(_ bounds:ViewerFrameBounds,width:Double,height:Double,yaw:Double,pitch:Double,line:UInt=#line)throws {
        let pose=try ViewerFraming.pose(bounds:bounds,width:width,height:height,yaw:yaw,pitch:pitch)
        XCTAssertTrue(pose.isValid,line:line)
        let eye=SIMD3(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch)),right=SIMD3(cos(yaw),0,-sin(yaw)),up=simd_cross(eye,right)
        for point in bounds.corners {
            let delta=point-bounds.center,depth=pose.distance-simd_dot(delta,eye)
            XCTAssertGreaterThan(depth,0.01,line:line)
            XCTAssertLessThanOrEqual(abs(simd_dot(delta,right))/(depth*tan(.pi/6)*width/height),0.881,line:line)
            XCTAssertLessThanOrEqual(abs(simd_dot(delta,up))/(depth*tan(.pi/6)),0.881,line:line)
        }
    }
    func testAllPresetsFitWideSquareAndPortraitViewports()throws {
        for direction in ViewerFrameDirection.allCases { for (w,h) in [(1200.0,360.0),(500,500),(320,900)] {
            try assertFits(bounds,width:w,height:h,yaw:direction.angles.yaw,pitch:direction.angles.pitch)
        } }
    }
    func testArbitraryAnglesAndWorldOffsetFit()throws {
        let moved=ViewerFrameBounds(min:bounds.min+[40,-2,-21],max:bounds.max+[40,-2,-21])
        for yaw in [-3.0,-1,0,0.67,2.5] { for pitch in [0.05,0.35,1.1,1.5] { try assertFits(moved,width:800,height:600,yaw:yaw,pitch:pitch) } }
        let p=try ViewerFraming.pose(bounds:moved,width:800,height:600,yaw:1,pitch:0.8);XCTAssertEqual(p.center,[40,-2,-21])
    }
    func testPortraitRequiresMoreDistanceThanWideAtFrontView()throws {
        let wide=try ViewerFraming.pose(bounds:bounds,width:1200,height:360,yaw:0,pitch:0.05),narrow=try ViewerFraming.pose(bounds:bounds,width:320,height:900,yaw:0,pitch:0.05)
        XCTAssertGreaterThan(narrow.distance,wide.distance)
    }
    func testTinyAndFlatMeshesRemainInFrontOfNearPlane()throws {
        for b in [ViewerFrameBounds(min:[0,0,0],max:[0.1,0,0.1]),.init(min:[0,0,0],max:[0,2,0.1])] { try assertFits(b,width:500,height:500,yaw:0.4,pitch:0.7) }
    }
    func testInvalidDimensionsAnglesAndBoundsRefused() {
        for (w,h,yaw,pitch) in [(0.0,600.0,0.0,0.5),(600,0,0,0.5),(.nan,600,0,0.5),(600,400,.infinity,0.5),(600,400,0,0),(600,400,0,1.6)] {
            XCTAssertThrowsError(try ViewerFraming.pose(bounds:bounds,width:w,height:h,yaw:yaw,pitch:pitch))
        }
        for b in [ViewerFrameBounds(min:[0,0,0],max:[0,0,0]),.init(min:[1,0,0],max:[0,1,1]),.init(min:[.nan,0,0],max:[1,1,1])] {
            XCTAssertThrowsError(try ViewerFraming.pose(bounds:b,width:500,height:500,yaw:0,pitch:0.5))
        }
    }
    func testTooDistantDoesNotSilentlyClipToOneHundredMeters() {
        XCTAssertThrowsError(try ViewerFraming.pose(bounds:.init(min:[-1000,0,-1000],max:[1000,3,1000]),width:800,height:600,yaw:0.65,pitch:0.6)) {
            XCTAssertEqual($0 as? ViewerFraming.Failure,.distant)
        }
    }
    func testTransientSelectionNeverRewritesLayoutAndRejectsUnknownRoom() {
        let a=UUID(),b=UUID(),unknown=UUID(),ids=[a,b];var s=HomeOverviewSelection()
        XCTAssertEqual(s.visibleIDs(ids),ids);s.select(unknown,among:ids);XCTAssertNil(s.selected)
        s.select(b,among:ids);XCTAssertEqual(s.visibleIDs(ids),ids);s.isolated=true;XCTAssertEqual(s.visibleIDs(ids),[b])
        XCTAssertEqual(s.visibleIDs([a]),[a]);s.showAll();XCTAssertNil(s.selected);XCTAssertFalse(s.isolated)
    }
}

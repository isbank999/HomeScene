import XCTest
import simd

final class FurniturePlacementSafetyTests:XCTestCase {
    private let room:[SIMD2<Double>]=[[-5,-5],[5,-5],[5,5],[-5,5]]
    private func box(_ x:Double=0,_ z:Double=0,width:Double=1,depth:Double=1,y:Double=0,height:Double=1,angle:Double=0,kind:FurnitureSafetyVolume.Kind = .furniture,id:UUID=UUID())->FurnitureSafetyVolume {
        let radians=angle*Double.pi/180,c=cos(radians),s=sin(radians)
        let local:[SIMD2<Double>]=[[-width/2,-depth/2],[width/2,-depth/2],[width/2,depth/2],[-width/2,depth/2]]
        let polygon=local.map { point -> SIMD2<Double> in
            SIMD2(x+c*point.x-s*point.y,z+s*point.x+c*point.y)
        }
        return .init(id:id,title:kind == .furniture ? "家具":"障碍",kind:kind,polygon:polygon,minY:y,maxY:y+height)
    }
    private func context(_ obstacles:[FurnitureSafetyVolume]=[],boundary:[SIMD2<Double>]?=nil,complete:Bool=true)->FurnitureSafetyContext {
        .init(boundary:boundary ?? room,obstacles:obstacles,notes:[],canSuggest:complete)
    }
    private func translated(_ value:FurnitureSafetyVolume,_ offset:SIMD2<Double>)->FurnitureSafetyVolume {
        .init(id:value.id,title:value.title,kind:value.kind,polygon:value.polygon.map { $0+offset },minY:value.minY,maxY:value.maxY)
    }
    func testTouchingAllowedAtZeroClearanceAndExactGapAllowed()throws {
        let a=box(),touching=box(1)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[a],context:context([touching]),clearance:0).isEmpty)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[a],context:context([touching]),clearance:0.05).map(\.kind),[.overlap])
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[a],context:context([box(1.05)]),clearance:0.05).isEmpty)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[a],context:context([box(1.049)]),clearance:0.05).count,1)
    }
    func testRotatedThinBoxesUseSeparatingAxesRatherThanOnlyAABB()throws {
        let a=box(width:3,depth:0.2,angle:45),b=box(-0.3,0.3,width:3,depth:0.2,angle:45)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[a],context:context([b]),clearance:0).isEmpty)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[a],context:context([box(0.05,0.05,width:3,depth:0.2,angle:-45)]),clearance:0).map(\.kind),[.overlap])
    }
    func testEitherWindingNegativeCoordinatesAndOffsetPivotAreAccepted()throws {
        let a=box(-2,-3,width:1.3,depth:0.4,angle:37),reversed=FurnitureSafetyVolume(id:a.id,title:a.title,kind:a.kind,polygon:a.polygon.reversed(),minY:a.minY,maxY:a.maxY)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[reversed],context:context()).isEmpty)
        XCTAssertEqual(try FurniturePlacementSafety.suggest(moving:[reversed],context:context()),.zero)
    }
    func testYSeparatedLampsAndTouchingVerticalIntervalsDoNotCollide()throws {
        let floor=box(height:1.8),lamp=box(y:2,height:0.5)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[lamp],context:context([floor]),clearance:1).isEmpty)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[box(y:1.8)],context:context([floor]),clearance:0.1).isEmpty)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[box(y:1.79)],context:context([floor]),clearance:0).map(\.kind),[.overlap])
    }
    func testWallDoorwayClassificationAndSplitWallDeduplication()throws {
        let wallID=UUID(),wall=box(width:0.1,depth:2,kind:.wall,id:wallID),split=box(0,0.2,width:0.1,depth:1,kind:.wall,id:wallID),door=box(0.2,0,kind:.doorway)
        let issues=FurniturePlacementSafety.inspect(moving:[box()],context:context([wall,split,door]),clearance:0)
        XCTAssertEqual(issues.count,2);XCTAssertEqual(Set(issues.map(\.kind)),Set([.wall,.doorway]));XCTAssertEqual(Set(issues.map(\.id)).count,2)
    }
    func testConcaveNotchCrossingFailsEvenThoughAllCornersAreInside()throws {
        let notch:[SIMD2<Double>]=[[0,0],[4,0],[4,4],[3,4],[3,1],[1,1],[1,4],[0,4]]
        let bridge=box(2,2,width:3.6,depth:0.4)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[bridge],context:context(boundary:notch),clearance:0).map(\.kind),[.outside])
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[bridge],context:context(boundary:notch),clearance:0,maxDistance:0.5))
    }
    func testBoundaryClearanceAndBoundaryTouching()throws {
        let edge=box(4.5)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[edge],context:context(),clearance:0).isEmpty)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[edge],context:context(),clearance:0.05).map(\.kind),[.outside])
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[box(4.45)],context:context(),clearance:0.05).isEmpty)
    }
    func testMissingBoundaryStillReportsKnownObstaclesButSuggestionRejects()throws {
        let a=box(),missing=FurnitureSafetyContext(boundary:nil,obstacles:[box(kind:.wall)],notes:[])
        let issues=FurniturePlacementSafety.inspect(moving:[a],context:missing)
        XCTAssertEqual(Set(issues.map(\.kind)),Set([.invalid,.wall]))
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:missing)) { XCTAssertTrue($0 is FurniturePlacementSafety.Failure) }
    }
    func testInvalidBoundaryAndIncompleteModelFailClosed()throws {
        let bow:[SIMD2<Double>]=[[0,0],[2,2],[0,2],[2,0]]
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[box()],context:context(boundary:bow)))
        let incomplete=context([box(0.2,kind:.doorway)],complete:false)
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[box()],context:incomplete))
        XCTAssertEqual(Set(FurniturePlacementSafety.inspect(moving:[box()],context:incomplete).map(\.kind)),Set([.invalid,.doorway]))
    }
    func testMalformedConvexVolumesCoordinatesDuplicatesAndRangesReject()throws {
        let a=box(),concave=FurnitureSafetyVolume(id:UUID(),title:"凹外框",kind:.furniture,polygon:[[0,0],[2,0],[1,0.5],[2,2],[0,2]],minY:0,maxY:1)
        let repeated=FurnitureSafetyVolume(id:UUID(),title:"重复",kind:.furniture,polygon:a.polygon+a.polygon,minY:0,maxY:1)
        for value in [concave,repeated,box(.nan),box(y:1,height:-1),box(10_001)] {
            XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[value],context:context()).map(\.kind),[.invalid])
            XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[value],context:context()))
        }
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a,a],context:context()))
        for clearance in [-0.1,1.01,Double.nan,.infinity] { XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:context(),clearance:clearance)) }
        for radius in [-1.0,10.01,Double.nan,.infinity] { XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:context(),maxDistance:radius)) }
        for step in [0.0,0.01,1.1,Double.nan,.infinity] { XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:context(),step:step)) }
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[],context:context()))
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:(0..<101).map { box(Double($0)) },context:context()))
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:context((0..<1_025).map { _ in box() })))
    }
    func testZeroOffsetReturnsExactZeroAndSelfObstaclesAreIgnored()throws {
        let a=box(-1,1,angle:23)
        XCTAssertEqual(try FurniturePlacementSafety.suggest(moving:[a],context:context([a])),.zero)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[a],context:context([a])).isEmpty)
    }
    func testNearestSampledOffsetIsDeterministicAndActuallyClear()throws {
        let a=box(width:0.4,depth:0.4),blocker=box(width:0.4,depth:0.4),room=context([blocker])
        let delta=try FurniturePlacementSafety.suggest(moving:[a],context:room,clearance:0,maxDistance:1,step:0.1)
        XCTAssertEqual(delta.x,-0.4,accuracy:1e-10);XCTAssertEqual(delta.y,0,accuracy:1e-10)
        XCTAssertEqual(try FurniturePlacementSafety.suggest(moving:[a],context:room,clearance:0,maxDistance:1,step:0.1),delta)
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:[translated(a,delta)],context:room,clearance:0).isEmpty)
        for x in -3...3 { for z in -3...3 where Double(x*x+z*z)<16 { XCTAssertFalse(FurniturePlacementSafety.inspect(moving:[translated(a,[Double(x)/10,Double(z)/10])],context:room,clearance:0).isEmpty) } }
    }
    func testGroupTranslationKeepsAllRelativeGeometryAndVerticalIntervals()throws {
        let a=box(-0.8,0,width:0.4,depth:0.4,angle:17),b=box(0.8,0,width:0.4,depth:0.4,y:0.2,angle:-31)
        let context=context([box(-0.8,0,width:0.4,depth:0.4)])
        let delta=try FurniturePlacementSafety.suggest(moving:[a,b],context:context,clearance:0,maxDistance:1),moved=[a,b].map { translated($0,delta) }
        XCTAssertTrue(FurniturePlacementSafety.inspect(moving:moved,context:context,clearance:0).isEmpty)
        for (before,after) in zip([a,b],moved) {
            XCTAssertEqual(before.minY,after.minY);XCTAssertEqual(before.maxY,after.maxY);XCTAssertEqual(before.id,after.id)
            for i in before.polygon.indices { XCTAssertEqual(after.polygon[i].x-before.polygon[i].x,delta.x,accuracy:1e-10);XCTAssertEqual(after.polygon[i].y-before.polygon[i].y,delta.y,accuracy:1e-10) }
        }
    }
    func testInternalGroupConflictRejectsInsteadOfSearching()throws {
        let a=box(),b=box(0.5)
        XCTAssertEqual(FurniturePlacementSafety.inspect(moving:[a,b],context:context(),clearance:0).map(\.kind),[.overlap])
        XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a,b],context:context(),clearance:0)) { error in
            guard case FurniturePlacementSafety.Failure.internalConflict=error else { return XCTFail("Expected internal conflict, got \(error)") }
        }
    }
    func testNoFitAndZeroSearchRadiusFailWithoutChangingInputs()throws {
        let a=box(),before=a.polygon,wall=box(width:9,depth:9,kind:.wall)
        for radius in [0.0,0.5] {
            XCTAssertThrowsError(try FurniturePlacementSafety.suggest(moving:[a],context:context([wall]),clearance:0,maxDistance:radius)) { error in
                guard case FurniturePlacementSafety.Failure.noSpace=error else { return XCTFail("Expected no space, got \(error)") }
            }
        }
        XCTAssertEqual(a.polygon,before)
    }
    func testCancelledSuggestionStopsBeforeSearch()async throws {
        let volume=box(),ctx=context()
        let task=Task { () throws -> SIMD2<Double> in
            while !Task.isCancelled { await Task.yield() }
            return try FurniturePlacementSafety.suggest(moving:[volume],context:ctx)
        }
        task.cancel()
        do { _=try await task.value;XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
    }
}

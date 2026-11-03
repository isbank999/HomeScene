import XCTest
import RealityKit
import simd

final class NativeRoomTileTests:XCTestCase {
    private func plan()throws->NativeRoomTilePlan {
        .init(cells:[.init(index:0,x:0,z:0,low:[-1,0,-1],high:[0,1,1]),.init(index:1,x:1,z:0,low:[0,0,-1],high:[1,1,1])])
    }
    private func floor(_ low:Double,_ high:Double,y:Double=0)->NativeRoomTileSurface {
        .init(vertices:[.init(low,y,-1),.init(high,y,-1),.init(high,y,1),.init(low,y,1)],indices:[0,1,2,0,2,3])
    }
    func testSmallAndInvalidBoundsStayOnSingleModelPath() {
        XCTAssertNil(NativeRoomTilePlan.make(low:[0,0,0],high:[1.8,2,1]))
        XCTAssertNil(NativeRoomTilePlan.make(low:[0,0,0],high:[.nan,2,2]))
        XCTAssertNil(NativeRoomTilePlan.make(low:[0,0,0],high:[20,2,2]))
        XCTAssertNil(NativeRoomTilePlan.make(low:[0,0,0],high:[2,0,2]))
    }
    func testSlowBaselineAndInsufficientViewsDoNotStartMoreExpensiveWork() {
        XCTAssertTrue(NativeRoomTilePolicy.canAttempt(baselineSeconds:59,views:16))
        XCTAssertFalse(NativeRoomTilePolicy.canAttempt(baselineSeconds:61,views:16))
        XCTAssertFalse(NativeRoomTilePolicy.canAttempt(baselineSeconds:.nan,views:16))
        XCTAssertFalse(NativeRoomTilePolicy.canAttempt(baselineSeconds:10,views:6))
    }
    func testUnacceptedNativeCropsAreDisabledForOrdinaryLaunches() {
        XCTAssertFalse(CommandLine.arguments.contains("--native-tiles-experiment"))
        XCTAssertFalse(NativeRoomTilePolicy.experimentallyEnabled)
    }
    func testAutomaticFourCellsExactlyCoverBoundsWithoutOverlap()throws {
        let p=try XCTUnwrap(NativeRoomTilePlan.make(low:[-3,-1,-2],high:[3,2,2]))
        XCTAssertEqual(p.cells.count,4)
        let area=p.cells.reduce(0) { $0+($1.high[0]-$1.low[0])*($1.high[2]-$1.low[2]) };XCTAssertEqual(area,24,accuracy:1e-9)
        for (i,a) in p.cells.enumerated() { for b in p.cells.dropFirst(i+1) {
            XCTAssertLessThanOrEqual(max(0,min(a.high[0],b.high[0])-max(a.low[0],b.low[0]))*max(0,min(a.high[2],b.high[2])-max(a.low[2],b.low[2])),1e-9)
        } }
        XCTAssertEqual(p.cells.first?.low,[-3,-1,-2]);XCTAssertEqual(p.cells.last?.high,[3,2,2])
    }
    func testAdaptivePartitionAvoidsCuttingDenseCentralFurniture()throws {
        var vertices=[SIMD3<Double>](),indices=[UInt32]()
        for z in 0...20 { for x in 0...20 { vertices.append(.init(Double(x)/5-2,0,Double(z)/5-2)) } }
        for z in 0..<20 { for x in 0..<20 {
            let a=UInt32(z*21+x);indices += [a,a+1,a+22,a,a+22,a+21]
        } }
        for i in 0..<40 {
            let a=UInt32(vertices.count),y=Double(i)/100+0.5
            vertices += [.init(-0.1,y,-0.1),.init(0.1,y,0.1),.init(0,y+0.2,0.05)];indices += [a,a+1,a+2]
        }
        let cut=try XCTUnwrap(NativeRoomPartition.bestCut(vertices:vertices,indices:indices))
        XCTAssertGreaterThan(abs(cut.position),0.2)
        XCTAssertNil(try NativeRoomPartition.bestCut(vertices:[.init(.nan,0,0)],indices:Array(repeating:0,count:24)))
    }
    func testExactSharedFloorEdgesPass()throws {
        let check=try NativeRoomTileSurface.validate([floor(-1,0),floor(0,1)],plan:plan())
        XCTAssertEqual(check.sharedPlanes,1);XCTAssertEqual(check.sampledPlanes,1);XCTAssertEqual(check.maximumGapMeters,0,accuracy:1e-9)
    }
    func testFourCellFloorChecksEverySharedPlane()throws {
        let p=try XCTUnwrap(NativeRoomTilePlan.make(low:[-2,0,-2],high:[2,1,2]))
        let surfaces=p.cells.map { c in NativeRoomTileSurface(vertices:[.init(c.low[0],0,c.low[2]),.init(c.high[0],0,c.low[2]),.init(c.high[0],0,c.high[2]),.init(c.low[0],0,c.high[2])],indices:[0,1,2,0,2,3]) }
        let check=try NativeRoomTileSurface.validate(surfaces,plan:p)
        XCTAssertEqual(check.sharedPlanes,4);XCTAssertEqual(check.sampledPlanes,4)
    }
    func testDifferentlyTessellatedEdgesAreComparedAsSegments()throws {
        let right=NativeRoomTileSurface(vertices:[.init(0,0,-1),.init(1,0,-1),.init(1,0,1),.init(0,0,1),.init(0,0,0)],indices:[0,1,4,1,2,4,2,3,4])
        XCTAssertNoThrow(try NativeRoomTileSurface.validate([floor(-1,0),right],plan:plan()))
    }
    func testThinRealSurfaceNearCutIsNotMistakenForDuplicateCap()throws {
        let right=NativeRoomTileSurface(vertices:[.init(0,0,-1),.init(0.0005,0,-1),.init(0.0005,0,1),.init(0,0,1),.init(1,0,-1),.init(1,0,1)],indices:[0,1,2,0,2,3,1,4,5,1,5,2])
        XCTAssertNoThrow(try NativeRoomTileSurface.validate([floor(-1,0),right],plan:plan()))
    }
    func testGapOneSidedBoundaryAndDuplicatePlaneRejectCombination()throws {
        let p=try plan()
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([floor(-1,0),floor(0,1,y:0.01)],plan:p))
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([floor(-1,0),floor(0.1,1)],plan:p))
        let wall=NativeRoomTileSurface(vertices:[.init(0,0,-1),.init(0,1,-1),.init(0,1,1)],indices:[0,1,2])
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([floor(-1,0),wall],plan:p))
    }
    func testOutOfBoundsNonfiniteAndInvalidIndicesAreRejected()throws {
        let p=try plan(),right=floor(0,1)
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([floor(-1,0.02),right],plan:p))
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([.init(vertices:[.init(.nan,0,0)],indices:[0,0,0]),right],plan:p))
        XCTAssertThrowsError(try NativeRoomTileSurface.validate([.init(vertices:[.zero],indices:[2,0,0]),right],plan:p))
    }
    func testCancellationStopsBoundaryWork()async throws {
        let p=try plan(),surfaces=[floor(-1,0),floor(0,1)]
        let job=Task.detached { try await Task.sleep(nanoseconds:10_000_000);return try NativeRoomTileSurface.validate(surfaces,plan:p) };job.cancel()
        do { _=try await job.value;XCTFail("must cancel") } catch is CancellationError {} catch { XCTFail("\(error)") }
    }
    func testArchivePreservesMaterialsAndCommonCoordinatesAndLoadsInRealityKit()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("RoomTiles-"+UUID().uuidString);try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        var models=[URL]()
        for (i,surface) in [floor(-1,0),floor(0,1)].enumerated() {
            let file=root.appendingPathComponent("\(i).usdz")
            let snapshot=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],positions:surface.vertices.map { [Float($0.x),Float($0.y),Float($0.z)] },indices:surface.indices,faceColors:[0xab9988,0xab9988])])
            try snapshot.exportUSDZ(to:file);models.append(file)
        }
        let (file,report)=try NativeRoomTileArchive.assemble(models:models,plan:plan(),directory:root)
        XCTAssertEqual(report.status,.combined)
        let entity=try Entity.load(contentsOf:file),bounds=entity.visualBounds(relativeTo:nil)
        XCTAssertEqual(bounds.min.x,-1,accuracy:1e-5);XCTAssertEqual(bounds.max.x,1,accuracy:1e-5)
        XCTAssertEqual(try NativeRoomReconstruction.meshStatistics(file).triangleCount,4)
        let output=root.appendingPathComponent("checked"),entries=try NativeRoomArchive.extract(file,to:output)
        XCTAssertTrue(entries.contains { $0.name.hasPrefix("Tiles/0/") && $0.name.hasSuffix(".png") })
        for (i,model) in models.enumerated() {
            let extracted=root.appendingPathComponent("original-\(i)"),original=try NativeRoomArchive.extract(model,to:extracted)
            for item in original { XCTAssertEqual(entries.first { $0.name=="Tiles/\(i)/"+item.name }?.digest,item.digest) }
        }
    }
}

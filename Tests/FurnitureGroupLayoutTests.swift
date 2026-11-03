import XCTest
import simd

final class FurnitureGroupLayoutTests:XCTestCase {
    private func pose(_ x:Double,_ z:Double=0,heading:Double=0,scale:Double=1)->FurniturePlacement {
        .init(objectID:UUID(),modelID:UUID(),sourceScanDigest:String(repeating:"a",count:64),x:x,y:0.3,z:z,heading:heading,scale:scale)
    }
    private func shape(_ width:Double=1,_ depth:Double=0.6,offset:Double=0)->FurniturePlanFootprint { .init(bounds:.init(min:[offset-width/2,0,-depth/2],max:[offset+width/2,1,depth/2])) }
    private func group(_ values:[FurniturePlacement],shapes:[FurniturePlanFootprint]?=nil)throws->FurnitureGroupLayout {
        let shapes=shapes ?? values.map { _ in shape() }
        return try .init(placements:values,selected:Set(values.map(\.objectID)),footprints:Dictionary(uniqueKeysWithValues:zip(values,shapes).map { ($0.0.objectID,$0.1) }))
    }
    func testBatchIsAtomicOneUndoAndRejectsUnknownDuplicateAndNonPoseChanges()throws {
        var a=pose(0),b=pose(1);a.scale=0.01;a.shapeCorrection = .init(tiltX:-90);a.surfaceColor = .init(hex:"#ABCDEF");b.meshCleanup = .init(lower:[0.1,0,0],upper:[1,1,1])
        let c=pose(2);var draft=FurnitureQuickLayoutDraft([a,b,c]),aa=a,bb=b;aa.x += 0.2;bb.z -= 0.4
        XCTAssertTrue(draft.setBatch([aa,bb]));XCTAssertEqual(draft.changedCount,2);XCTAssertEqual(draft.placements[2],c)
        draft.undo();XCTAssertEqual(draft.placements,[a,b,c]);draft.redo();XCTAssertEqual(draft.placements,[aa,bb,c])
        var invalid=bb;invalid.scale *= 2
        for values in [[aa,invalid],[aa,aa],[aa,pose(4)],[]] { XCTAssertFalse(draft.setBatch(values));XCTAssertEqual(draft.placements,[aa,bb,c]) }
        draft.undo();XCTAssertFalse(draft.setBatch([a,b]));XCTAssertTrue(draft.canRedo)
    }
    func testBatchHistoryLimitCountsOperationsRatherThanObjects()throws {
        let initial=[pose(0),pose(1),pose(2)];var draft=FurnitureQuickLayoutDraft(initial)
        for i in 1...120 { XCTAssertTrue(draft.setBatch(initial.map { var p=$0;p.z=Double(i)/100;return p })) }
        for _ in 0..<105 { draft.undo() };XCTAssertFalse(draft.canUndo);XCTAssertEqual(draft.placements[0].z,0.2,accuracy:1e-10)
    }
    func testTranslationPreservesRelativeCentersYAndAllAppearanceAndShapeFields()throws {
        var a=pose(-1,2,heading:37,scale:0.01),b=pose(2,-3,heading:-21)
        a.shapeCorrection = .init(tiltX:-90);a.surfaceColor = .init(hex:"#ABCDEF");b.meshCleanup = .init(lower:[0.15,0,0],upper:[1,1,1])
        let g=try group([a,b],shapes:[shape(80,50,offset:12),shape(1.3,0.8,offset:0.2)]),values=try g.translated(dx:0.25,dz:-0.1)
        for (next,item) in zip(values,g.members) { XCTAssertTrue(FurnitureQuickLayoutDraft.isPoseOnly(next,from:item.pose));XCTAssertEqual(next.y,item.pose.y);XCTAssertEqual(next.heading,item.pose.heading);XCTAssertEqual(next.x-item.pose.x,0.25,accuracy:1e-10);XCTAssertEqual(next.z-item.pose.z,-0.1,accuracy:1e-10) }
    }
    func testGroupRotationOrbitsAsymmetricCentimeterModelsAndPreservesPairDistance()throws {
        let p=[pose(-1,1,heading:173,scale:0.01),pose(2,-1,heading:-22)]
        let g=try group(p,shapes:[shape(80,50,offset:30),shape(1.3,0.8,offset:-0.3)]),pivot=g.bounds.center,angle=37.2*Double.pi/180,c=cos(angle),s=sin(angle),values=try g.rotated(degrees:37.2)
        var centers:[SIMD2<Double>]=[]
        for (next,item) in zip(values,g.members) {
            let delta=item.center-pivot,expected=pivot+SIMD2(c*delta.x-s*delta.y,s*delta.x+c*delta.y),actual=item.footprint.center(next);centers.append(actual)
            XCTAssertEqual(actual.x,expected.x,accuracy:1e-10);XCTAssertEqual(actual.y,expected.y,accuracy:1e-10)
            XCTAssertEqual(next.heading,HomeRoomPose.normalizedHeading(item.pose.heading+37.2),accuracy:1e-10);XCTAssertEqual(next.y,item.pose.y);XCTAssertTrue(FurnitureQuickLayoutDraft.isPoseOnly(next,from:item.pose))
        }
        XCTAssertEqual(simd_distance(centers[0],centers[1]),simd_distance(g.members[0].center,g.members[1].center),accuracy:1e-10)
    }
    func testFullTurnsAreExactNoOpsAndInvalidAnglesReject()throws {
        let p=[pose(1,2,heading:17),pose(-2,-1,heading:179)],g=try group(p)
        for angle in [0.0,360,-360,3600] { XCTAssertEqual(try g.rotated(degrees:angle),p) }
        for angle in [Double.nan,.infinity,3600.1] { XCTAssertThrowsError(try g.rotated(degrees:angle)) }
    }
    func testAllSixAlignmentsUseRotatedVisibleEdgesAndKeepAnchorFixed()throws {
        let p=[pose(0.3,1.2,heading:37),pose(-2,-1,heading:-23,scale:0.01),pose(1,-2,heading:90)],shapes=[shape(1.3,0.7,offset:0.2),shape(80,50,offset:25),shape(0.5,1.8)]
        let g=try group(p,shapes:shapes)
        for alignment in FurnitureGroupAlignment.allCases {
            let result=try g.aligned(alignment,anchor:p[0].objectID),next=try group(result,shapes:shapes)
            XCTAssertEqual(result[0],p[0])
            for (item,old) in zip(next.members,g.members) {
                XCTAssertEqual(alignment.value(item.bounds),alignment.value(g.members[0].bounds),accuracy:1e-10)
                XCTAssertEqual(item.pose.y,old.pose.y);XCTAssertEqual(item.pose.heading,old.pose.heading)
                if alignment.axis == .x { XCTAssertEqual(item.pose.z,old.pose.z) } else { XCTAssertEqual(item.pose.x,old.pose.x) }
            }
        }
    }
    func testEqualGapsHoldEndpointsAndUseDifferentWorldWidths()throws {
        let p=[pose(-3),pose(-0.5,1,heading:90),pose(0.3,-1),pose(4)],shapes=[shape(1),shape(1,2),shape(0.4),shape(1.5)]
        let g=try group(p,shapes:shapes),result=try g.equalGaps(axis:.x),next=try group(result,shapes:shapes)
        XCTAssertEqual(result[0],p[0]);XCTAssertEqual(result[3],p[3])
        let gaps=(1..<next.members.count).map { next.members[$0].bounds.minX-next.members[$0-1].bounds.maxX }
        XCTAssertGreaterThan(gaps[0],0);for gap in gaps { XCTAssertEqual(gap,gaps[0],accuracy:1e-10) }
        XCTAssertEqual(result[1].z,p[1].z);XCTAssertEqual(result[2].z,p[2].z)
    }
    func testZEqualGapsAreStableRegardlessInputOrder()throws {
        let sorted=[pose(2,-3),pose(-1,-0.3),pose(1,4)],p=[sorted[2],sorted[0],sorted[1]]
        let next=try group(try group(p).equalGaps(axis:.z)),byID=Dictionary(uniqueKeysWithValues:next.members.map { ($0.pose.objectID,$0) })
        let a=byID[sorted[0].objectID]!,b=byID[sorted[1].objectID]!,c=byID[sorted[2].objectID]!
        XCTAssertEqual(a.pose,sorted[0]);XCTAssertEqual(c.pose,sorted[2]);XCTAssertEqual(b.bounds.minZ-a.bounds.maxZ,c.bounds.minZ-b.bounds.maxZ,accuracy:1e-10)
    }
    func testEqualGapsRejectInsufficientSpaceWithoutPartialEdits()throws {
        let p=[pose(0),pose(0.2),pose(0.5)],g=try group(p)
        XCTAssertThrowsError(try g.equalGaps(axis:.x));XCTAssertEqual(g.members.map(\.pose),p)
        XCTAssertThrowsError(try group(Array(p.prefix(2))).equalGaps(axis:.x))
    }
    func testSpecifiedGapsKeepAnchorEvenWhenItStartsInMiddleAndPreserveOtherAxis()throws {
        let p=[pose(-2,1,heading:12),pose(0,2),pose(3,3,heading:90)]
        for axis in FurnitureGroupAxis.allCases {
            let g=try group(p),result=try g.arranged(axis:axis,gap:0.17,anchor:p[1].objectID),next=try group(result)
            XCTAssertEqual(result[1],p[1]);let anchor=next.members[1],a=next.members[0],b=next.members[2]
            XCTAssertEqual(a.bounds.minimum(axis)-anchor.bounds.maximum(axis),0.17,accuracy:1e-10)
            XCTAssertEqual(b.bounds.minimum(axis)-a.bounds.maximum(axis),0.17,accuracy:1e-10)
            for (value,old) in zip(result,p) { XCTAssertEqual(value.y,old.y);XCTAssertEqual(value.heading,old.heading);XCTAssertEqual(axis == .x ? value.z:value.x,axis == .x ? old.z:old.x) }
        }
    }
    func testInvalidGapMissingAnchorAndSelectionReject()throws {
        let p=[pose(0),pose(1)],g=try group(p)
        for gap in [-0.01,5.1,Double.nan,.infinity] { XCTAssertThrowsError(try g.arranged(axis:.x,gap:gap,anchor:p[0].objectID)) }
        XCTAssertThrowsError(try g.aligned(.minX,anchor:UUID()));XCTAssertThrowsError(try g.arranged(axis:.x,gap:0.1,anchor:UUID()))
        XCTAssertThrowsError(try FurnitureGroupLayout(placements:p,selected:[],footprints:[:]))
        XCTAssertThrowsError(try FurnitureGroupLayout(placements:p,selected:[UUID()],footprints:[:]))
        XCTAssertThrowsError(try FurnitureGroupLayout(placements:p,selected:[p[0].objectID],footprints:[:]))
        XCTAssertThrowsError(try FurnitureGroupLayout(placements:[p[0],p[0]],selected:[p[0].objectID],footprints:[p[0].objectID:shape()]))
    }
    func testOneOutOfRangeObjectRejectsEntireMoveOrArrangement()throws {
        let p=[pose(999.8),pose(0)],g=try group(p)
        XCTAssertThrowsError(try g.translated(dx:0.3,dz:0));XCTAssertThrowsError(try g.arranged(axis:.x,gap:1,anchor:p[0].objectID));XCTAssertThrowsError(try g.translated(dx:.infinity,dz:0))
        XCTAssertEqual(g.members.map(\.pose),p)
    }
    func testEmptyInvalidAndUnselectedGeometryIsNotSilentlyApproximated()throws {
        let p=[pose(0),pose(1)];var invalid=p[0];invalid.scale=0
        XCTAssertThrowsError(try group([invalid,p[1]]))
        XCTAssertThrowsError(try group(p,shapes:[.init(bounds:.init(min:[0,0,0],max:[0,0,0])),shape()]))
        let subset=try FurnitureGroupLayout(placements:p,selected:[p[0].objectID],footprints:[p[0].objectID:shape()]);XCTAssertEqual(subset.members.count,1)
        XCTAssertThrowsError(try subset.aligned(.minX,anchor:p[0].objectID))
    }
}

import XCTest
import simd

final class BedHeadboardStyleTests: XCTestCase {
    private let head = SIMD3<Double>(0.18, 0.12, 0.09)
    private let wall = SIMD3<Double>(0.81, 0.76, 0.69)
    private func frame(_ translation: Double = 0, id: UUID = UUID()) -> ScanReferenceFrame {
        .init(id: id, timestamp: 0, capturedAt: Date(timeIntervalSince1970: 0),
              cameraTransform: [1,0,0,0,0,1,0,0,0,0,1,0,translation,1,0,1],
              intrinsics: [300,0,0,0,300,0,256,256,1], width: 512, height: 512,
              nativeWidth: 512, nativeHeight: 512, displayRotation: 0,
              ambientColorTemperature: nil, jpeg: Data(), digest: String(repeating: "a", count: 64))
    }
    private func observation(_ sign: Double, translation: Double = 0, limited: Bool = false,
                             color: SIMD3<Double>? = nil) -> BedHeadboardStyleObservation? {
        let foreground = color ?? head
        return BedHeadboardStyle.inspect(frame: frame(translation), extent: SIMD3(0.9,0.3,1.1), sample: { point in
            let x = point.x / 0.9, height = point.y - 0.3
            if limited && x > -0.25 { return nil }
            let boundary = 0.43 + sign * 0.05 * x * x + 0.025 * x
            let uv = SIMD2(0.5 + 0.38 * x, 0.65 - height * 0.5 + 0.03 * x)
            return (uv, height < boundary ? foreground : self.wall)
        }, end: -1, color: foreground)
    }
    func testCoarseFineSamplingDistinguishesDippedAndArchedWithoutFullWidthMeasurement() throws {
        let dipped = try XCTUnwrap(observation(1))
        let arched = try XCTUnwrap(observation(-1))
        XCTAssertGreaterThan(dipped.diagnostic.heightQuadratic,0)
        XCTAssertLessThan(arched.diagnostic.heightQuadratic,0)
        XCTAssertGreaterThan(dipped.diagnostic.improvement,0.55)
        XCTAssertGreaterThan(arched.diagnostic.sagPixels,2.5)
        XCTAssertEqual(BedHeadboardStyle.consensus([dipped,try XCTUnwrap(observation(1,translation:0.15))])?.style,.dipped)
        XCTAssertEqual(BedHeadboardStyle.consensus([arched,try XCTUnwrap(observation(-1,translation:0.15))])?.style,.arched)
    }
    func testStraightEdgeAndTooSmallVisiblePortionProduceNoStyle() {
        XCTAssertNil(observation(0),"A proxy-plane slope must not become curvature.")
        XCTAssertNil(observation(1,limited:true),"A short fragment cannot establish a furniture style.")
    }
    func testColorIsEvidenceOnlyAndSamplingCostIsBounded() throws {
        XCTAssertNotNil(observation(1,color:SIMD3(0.15,0.45,0.75)),"No preferred dark wooden hue is required.")
        var samples = 0
        let result = BedHeadboardStyle.inspect(frame:frame(),extent:SIMD3(0.9,0.3,1.1),sample: { point in
            samples += 1
            let x=point.x/0.9,height=point.y-0.3
            return (SIMD2(0.5+0.38*x,0.65-height*0.5),height < 0.43+0.05*x*x ? self.head:self.wall)
        },end:-1,color:head)
        XCTAssertNotNil(result);XCTAssertLessThanOrEqual(samples,33*47)
    }
    func testTwoFrameEvidenceRequiresDistinctViewsAndConsistentCurvature() throws {
        let a=try XCTUnwrap(observation(1)),samePose=try XCTUnwrap(observation(1))
        XCTAssertNil(BedHeadboardStyle.consensus([a,samePose]))
        XCTAssertNil(BedHeadboardStyle.consensus([a,try XCTUnwrap(observation(-1,translation:0.15))]))
        XCTAssertNil(BedHeadboardStyle.consensus([a,a,try XCTUnwrap(observation(1,translation:0.15))]),"A duplicate frame cannot vote twice.")
        let evidence=try XCTUnwrap(BedHeadboardStyle.consensus([a,try XCTUnwrap(observation(1,translation:0.15))]))
        XCTAssertEqual(evidence.frameIDs.count,2);XCTAssertEqual(evidence.style,.dipped)
        let restored=try JSONDecoder().decode(BedHeadboardStyleEvidence.self,from:JSONEncoder().encode(evidence))
        XCTAssertEqual(restored.frameIDs,evidence.frameIDs);XCTAssertEqual(restored.observations.count,2)
    }
    func testRobustCurveFitRejectsSingleOccluderWithoutInventingMissingTips() throws {
        let points=(0..<33).map { index -> BedHeadboardStyle.BoundaryPoint in
            let x = -0.92+Double(index)*1.84/32
            let height=0.43+0.05*x*x+0.025*x
            let occluder=index == 24 ? 0.12:0
            return .init(normalizedX:x,height:height+occluder,uv:SIMD2(0.5+0.38*x,0.65-height*0.5-occluder))
        }
        let value=try XCTUnwrap(BedHeadboardStyle.observation(frame:frame(),end:-1,points:points))
        XCTAssertEqual(value.diagnostic.columnCount,32)
        XCTAssertGreaterThan(value.diagnostic.heightQuadratic,0)
        XCTAssertLessThan(value.diagnostic.curveRMSE,0.05,"The PCA image rotation leaves a small quadratic approximation residual.")
    }
    func testRepeatedColumnsAndNonfiniteInputsAreRejected() {
        let point=BedHeadboardStyle.BoundaryPoint(normalizedX:0,height:0.4,uv:SIMD2(0.5,0.5))
        XCTAssertNil(BedHeadboardStyle.observation(frame:frame(),end:-1,points:Array(repeating:point,count:33)))
        XCTAssertNil(BedHeadboardStyle.inspect(frame:frame(),extent:SIMD3(.nan,0.3,1.1),sample:{ _ in nil },end:-1,color:head))
    }
    func testMalformedDecodedDiagnosticsCannotEstablishAStyle() throws {
        let a=try XCTUnwrap(observation(1)),b=try XCTUnwrap(observation(1,translation:0.15))
        let encoded=try JSONEncoder().encode(b)
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        for change in ["spanPixels","curveRMSE","improvement","normalizedSag","heightBow"] {
            var changed=object,diagnostic=try XCTUnwrap(object["diagnostic"] as? [String:Any])
            diagnostic[change] = change == "curveRMSE" ? 5 : 0
            changed["diagnostic"]=diagnostic
            let bad=try JSONDecoder().decode(BedHeadboardStyleObservation.self,from:JSONSerialization.data(withJSONObject:changed))
            XCTAssertNil(BedHeadboardStyle.consensus([a,b,bad]),change)
        }
        var changed=object;changed["cameraTransform"]=Array(repeating:0,count:16)
        let invalidCamera=try JSONDecoder().decode(BedHeadboardStyleObservation.self,from:JSONSerialization.data(withJSONObject:changed))
        XCTAssertNil(BedHeadboardStyle.consensus([a,b,invalidCamera]))
    }
}

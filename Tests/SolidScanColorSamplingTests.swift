import XCTest

final class SolidScanColorSamplingTests:XCTestCase {
    private func sample(_ rgb:[UInt32],depths:[Float]=Array(repeating:1,count:9),confidence:[UInt8]?=nil,expected:Float=1)->UInt32? {
        SolidScanColorSampling.sample(u:0.5,v:0.5,expectedDepth:expected,width:3,height:3,rgb:rgb,depthWidth:3,depthHeight:3,depths:depths,confidences:confidence)
    }
    func testCreamWoodAndTrueBlackRemainObservedColors() {
        for color:UInt32 in [0xEFE4CD,0x765742,0] { XCTAssertEqual(sample(Array(repeating:color,count:9)),color) }
        XCTAssertNil(sample(Array(repeating:UInt32.max,count:9)))
    }
    func testColorBoundaryDoesNotMixWoodIntoCreamEvenAtSameDepth() {
        var colors=Array(repeating:UInt32(0x765742),count:9);colors[4]=0xEFE4CD
        XCTAssertEqual(sample(colors),0xEFE4CD)
    }
    func testForegroundDepthRejectsSimilarColorAcrossFurnitureSilhouette() {
        var colors=Array(repeating:UInt32(0xBBAA99),count:9);colors[4]=0xB0A090
        var depths=Array(repeating:Float(0.94),count:9);depths[4]=1
        // Both pass the original 8 cm visibility test, but are separate surfaces.
        XCTAssertEqual(sample(colors,depths:depths),0xB0A090)
    }
    func testSmallNoiseReturnsOneActualSampleInsteadOfInventingAverageColor() {
        let colors:[UInt32]=[0xB8A990,0xB7AA91,0xB9A98F,0xB7A990,0xB8AA90,0xB8AA91,0xB8AB90,0xB8AA90,0xB9AA90]
        let selected=sample(colors)
        XCTAssertNotNil(selected);XCTAssertTrue(colors.contains(selected!))
        XCTAssertEqual(sample(colors),selected)
    }
    func testOcclusionAndLowConfidenceCannotClaimColorCoverage() {
        let colors=Array(repeating:UInt32(0x765742),count:9)
        XCTAssertNil(sample(colors,depths:Array(repeating:0.5,count:9)))
        XCTAssertNil(sample(colors,depths:Array(repeating:.nan,count:9)))
        XCTAssertNil(sample(colors,confidence:Array(repeating:0,count:9)))
        XCTAssertNotNil(sample(colors,confidence:Array(repeating:1,count:9)))
    }
    func testMalformedFramesAndProjectionAreSafelyRejected() {
        let colors=Array(repeating:UInt32(0x765742),count:9)
        XCTAssertNil(sample([]));XCTAssertNil(sample(colors,depths:[1]))
        XCTAssertNil(sample(colors,confidence:[1]));XCTAssertNil(sample(colors,expected:.infinity))
        XCTAssertNil(SolidScanColorSampling.sample(u:.nan,v:0.5,expectedDepth:1,width:3,height:3,rgb:colors,depthWidth:3,depthHeight:3,depths:Array(repeating:1,count:9),confidences:nil))
        XCTAssertNil(SolidScanColorSampling.sample(u:1,v:0.5,expectedDepth:1,width:3,height:3,rgb:colors,depthWidth:3,depthHeight:3,depths:Array(repeating:1,count:9),confidences:nil))
    }
    func testNearImageEdgeDoesNotShiftTheProjectedCenterOntoAnotherObject() {
        var colors=Array(repeating:UInt32(0xEFE4CD),count:9);colors[5]=0x765742
        XCTAssertEqual(SolidScanColorSampling.sample(u:0.9,v:0.5,expectedDepth:1,width:3,height:3,rgb:colors,depthWidth:3,depthHeight:3,depths:Array(repeating:1,count:9),confidences:nil),0x765742)
    }
}

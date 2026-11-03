import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import simd

final class ScanPhotoColorTests: XCTestCase {
    private let identity: [Double] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]
    private let scanDigest = String(repeating:"a",count:64)
    private let modelDigest = String(repeating:"b",count:64)
    private func pose(_ x: Double=0, _ y: Double=0, _ z: Double=0) -> [Double] {
        var m = identity; m[12]=x; m[13]=y; m[14]=z; return m
    }
    private func photo(_ pixel: (Int,Int)->[UInt8]) throws -> Data {
        var rgba: [UInt8] = []
        for y in 0..<128 { for x in 0..<128 { rgba += pixel(x,y) } }
        let provider = try XCTUnwrap(CGDataProvider(data:Data(rgba) as CFData))
        let image = try XCTUnwrap(CGImage(width:128,height:128,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:512,
                                         space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                                         provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination)); return bytes as Data
    }
    private func frame(_ jpeg: Data, time: Double, x: Double=0, rotation: Int=90, matrix: [Double]?=nil) -> ScanReferenceFrame {
        .init(id:UUID(),timestamp:time,capturedAt:Date(timeIntervalSince1970:time),cameraTransform:matrix ?? pose(x),
              intrinsics:[80,0,0,0,80,0,64,64,1],width:128,height:128,nativeWidth:128,nativeHeight:128,
              displayRotation:rotation,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
    }
    private func object(_ kind: SceneObjectKind = .furniture, x:Double=0, y:Double=0, z:Double = -3,
                        dimensions:[Double] = [0.9,1.2,0.6]) -> SceneObject {
        .init(id:UUID(),kind:kind,category:kind == .furniture ? "chair" : kind.rawValue,
              dimensions:dimensions,transform:pose(x,y,z))
    }
    private func scene(_ objects:[SceneObject],frames:[ScanReferenceFrame]) -> SceneDocument {
        var scene = SceneDocument()
        scene.assets = try! JSONDecoder().decode(SceneAssetDigests.self, from: Data("{\"model\":\"\(modelDigest)\",\"scan\":\"\(scanDigest)\"}".utf8))
        let wall = object(.wall,z:4,dimensions:[4,3,0]) // Valid catalog; behind the camera.
        scene.catalog = SceneObjectCatalog(sceneID:scene.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:objects+[wall])
        scene.scanCapture = ScanAppearanceCapture(sessionID:UUID(),roomSceneID:scene.id,scanDigest:scanDigest,
                                                  referenceOriginTransform:identity,frames:frames)
        return scene
    }
    private func rgb(_ hex:String) -> [Int] {
        let value=Int(hex.dropFirst(),radix:16) ?? 0; return [(value>>16)&255,(value>>8)&255,value&255]
    }
    private func assertColor(_ value:ScanObjectColorEstimate?,_ expected:[Int],file:StaticString=#filePath,line:UInt=#line) throws {
        let value=try XCTUnwrap(value,file:file,line:line)
        for (actual,expected) in zip(rgb(value.hex),expected) { XCTAssertEqual(actual,expected,accuracy:7,file:file,line:line) }
        XCTAssertGreaterThanOrEqual(value.confidence,0.55,file:file,line:line)
        XCTAssertGreaterThanOrEqual(value.frameCount,2,file:file,line:line)
        XCTAssertGreaterThanOrEqual(value.sampleCount,16,file:file,line:line)
    }
    func testDistinctObjectsGetTheirOwnRawPhotographColors() throws {
        let photo=try photo { x,_ in x<64 ? [190,65,50,255] : [45,95,195,255] }
        let left=object(x:-0.85),right=object(x:0.85)
        let scene=scene([left,right],frames:[frame(photo,time:0),frame(photo,time:2,x:0.12)])
        let estimates=try ScanPhotoColors.estimate(scene:scene)
        try assertColor(estimates.first { $0.objectID==left.id },[190,65,50])
        try assertColor(estimates.first { $0.objectID==right.id },[45,95,195])
    }
    func testSensorTopBottomAndDisplayRotationNeverApplyTwice() throws {
        let photo=try photo { _,y in y<64 ? [185,70,55,255] : [45,100,180,255] }
        let top=object(y:0.8,dimensions:[0.9,0.8,0.6]),bottom=object(y:-0.8,dimensions:[0.9,0.8,0.6])
        for rotation in [0,90,180,270] {
            let scene=scene([top,bottom],frames:[frame(photo,time:0,rotation:rotation),frame(photo,time:2,x:0.12,rotation:rotation)])
            let values=try ScanPhotoColors.estimate(scene:scene)
            try assertColor(values.first { $0.objectID==top.id },[185,70,55])
            try assertColor(values.first { $0.objectID==bottom.id },[45,100,180])
        }
    }
    func testOpaqueArchiveReferenceOriginDoesNotRebaseOriginalARTransforms() throws {
        let image=try photo { _,_ in [145,100,65,255] },chair=object()
        var original=scene([chair],frames:[frame(image,time:0),frame(image,time:2,x:0.12)])
        let first=try XCTUnwrap(ScanPhotoColors.estimate(scene:original).first)
        // The catalog retains public CapturedRoom transforms, not USDZ-export coordinates.
        original.scanCapture?.referenceOriginTransform=[0,0,1,0,0,1,0,0,-1,0,0,0,3,0,2,1]
        let second=try XCTUnwrap(ScanPhotoColors.estimate(scene:original).first)
        XCTAssertEqual(first.hex,second.hex);XCTAssertEqual(first.sampleCount,second.sampleCount)
    }
    func testCameraWorldTranslationAndRotationProjectExactly() throws {
        let data=try photo { _,_ in [140,100,60,255] }
        let cameraPose:[Double]=[0,0,-1,0,0,1,0,0,1,0,0,0,2,1,3,1]
        let f=frame(data,time:0,matrix:cameraPose)
        let inverse=try XCTUnwrap(ScanPhotoProjection.matrix(cameraPose)).inverse
        let center=try XCTUnwrap(ScanPhotoProjection.project(SIMD3(-1,1,3),inverseCamera:inverse,frame:f))
        XCTAssertEqual(center.x,0.5,accuracy:0.00001);XCTAssertEqual(center.y,0.5,accuracy:0.00001)
        let upper=try XCTUnwrap(ScanPhotoProjection.project(SIMD3(-1,2,3),inverseCamera:inverse,frame:f))
        XCTAssertLessThan(upper.y,0.5)
        XCTAssertNil(ScanPhotoProjection.project(SIMD3(3,1,3),inverseCamera:inverse,frame:f))
    }
    func testOccludingFurnitureAndPlanarWallBlockBackgroundSamples() throws {
        let image=try photo { _,_ in [70,130,90,255] }
        let rear=object(z:-4,dimensions:[1,1,0.4]),front=object(z:-2,dimensions:[2,2,0.8])
        let f=[frame(image,time:0),frame(image,time:2,x:0.12)]
        let values=try ScanPhotoColors.estimate(scene:scene([rear,front],frames:f))
        XCTAssertFalse(values.contains { $0.objectID==rear.id });XCTAssertTrue(values.contains { $0.objectID==front.id })
        let wall=object(.wall,z:-2,dimensions:[2.5,2.5,0])
        let wallValues=try ScanPhotoColors.estimate(scene:scene([rear,wall],frames:f))
        XCTAssertFalse(wallValues.contains { $0.objectID==rear.id });XCTAssertTrue(wallValues.contains { $0.objectID==wall.id })
    }
    func testOpeningLetsRayThroughButNeverPaintsItsOwnWallPixels() throws {
        let wall=object(.wall,z:-2,dimensions:[4,4,0]),opening=object(.opening,z:-2,dimensions:[2,2,0])
        let rear=object(z:-4,dimensions:[0.7,0.7,0.4])
        let boxes=[wall,opening,rear].compactMap(ScanPhotoProjection.Box.init)
        let cutouts=boxes.filter { $0.object.kind == .opening }
        XCTAssertFalse(ScanPhotoProjection.occluded(from:.zero,to:SIMD3(0,0,-3.8),target:rear.id,boxes:boxes,openings:cutouts))
        XCTAssertTrue(ScanPhotoProjection.occluded(from:.zero,to:SIMD3(0,0,-3.8),target:rear.id,boxes:boxes,openings:[]))
        XCTAssertTrue(try XCTUnwrap(cutouts.first).containsSurface(SIMD3(0,0,-2)))
    }
    func testConflictingViewsClippingTinyCoverageAndRepeatedPoseAreSkipped() throws {
        let red=try photo { _,_ in [190,60,45,255] },blue=try photo { _,_ in [45,80,190,255] }
        let chair=object()
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:scene([chair],frames:[frame(red,time:0),frame(blue,time:2,x:0.12)])).isEmpty)
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:scene([chair],frames:[frame(red,time:0),frame(red,time:2)])).isEmpty)
        let white=try photo { _,_ in [255,255,255,255] }
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:scene([chair],frames:[frame(white,time:0),frame(white,time:2,x:0.12)])).isEmpty)
        let tiny=object(z:-11,dimensions:[0.08,0.08,0.08])
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:scene([tiny],frames:[frame(red,time:0),frame(red,time:2,x:0.12)])).isEmpty)
    }
    func testNoFramesStaleIdentityDigestAndInvalidRigidPoseCannotBorrowColors() throws {
        let image=try photo { _,_ in [130,95,60,255] },chair=object()
        let valid=scene([chair],frames:[frame(image,time:0),frame(image,time:2,x:0.12)])
        XCTAssertFalse(try ScanPhotoColors.estimate(scene:valid).isEmpty)
        var noCapture=valid;noCapture.scanCapture=nil;XCTAssertTrue(try ScanPhotoColors.estimate(scene:noCapture).isEmpty)
        var wrong=valid;wrong.scanCapture?.roomSceneID=UUID();XCTAssertTrue(try ScanPhotoColors.estimate(scene:wrong).isEmpty)
        wrong=valid;wrong.scanCapture?.scanDigest=String(repeating:"c",count:64);XCTAssertTrue(try ScanPhotoColors.estimate(scene:wrong).isEmpty)
        wrong=valid;wrong.scanCapture?.referenceOriginTransform?[0]=2;XCTAssertTrue(try ScanPhotoColors.estimate(scene:wrong).isEmpty)
        var bad=pose();bad[0]=2
        wrong=scene([chair],frames:[frame(image,time:0,matrix:bad),frame(image,time:2,x:0.12)])
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:wrong).isEmpty)
    }
    func testGrazingBehindCameraAndOutOfFrameSurfacesAreSkipped() throws {
        let image=try photo { _,_ in [150,100,60,255] }
        let side=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],
                             transform:[0,0,-1,0,0,1,0,0,1,0,0,0,0,0,-3,1])
        let objects=[side,object(x:20),object(z:3)]
        let values=try ScanPhotoColors.estimate(scene:scene(objects,frames:[frame(image,time:0),frame(image,time:2,x:0.05)]))
        XCTAssertTrue(values.isEmpty)
    }
    func testHighlightOutliersDoNotReplaceSurfaceDominantColor() throws {
        let image=try photo { x,y in (x+y)%11==0 ? [250,250,250,255] : [150,105,65,255] }
        let chair=object()
        try assertColor(ScanPhotoColors.estimate(scene:scene([chair],frames:[frame(image,time:0),frame(image,time:2,x:0.12)])).first,[150,105,65])
    }
    func testBedAndSofaUseOnlyCentralTopSurfaceNotHeadboardOrArms() throws {
        for category in ["bed","sofa"] {
            let target=SceneObject(id:UUID(),kind:.furniture,category:category,dimensions:[2,0.6,2.5],transform:pose(0,-1,-3))
            let box=try XCTUnwrap(ScanPhotoProjection.Box(target))
            let samples=box.samples(toward:SIMD3(0,1,-1))
            XCTAssertEqual(samples.count,49)
            for point in samples {
                let p=box.local(point)
                XCTAssertEqual(p.y,0.3,accuracy:0.00001)
                XCTAssertLessThanOrEqual(abs(p.x),0.60001)
                XCTAssertLessThanOrEqual(abs(p.z),0.75001)
            }
            XCTAssertTrue(box.samples(toward:SIMD3(0,-0.6,0)).isEmpty)
        }
    }
    func testBedHeadboardOnlyCloseUpCannotTintWholeBed() throws {
        let dark=try photo { _,_ in [30,25,20,255] }
        let bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[2,0.6,2.5],transform:pose(0,-1,-3))
        let closeUp=scene([bed],frames:[frame(dark,time:0),frame(dark,time:2,x:0.12)])
        XCTAssertTrue(try ScanPhotoColors.estimate(scene:closeUp).isEmpty)
    }
    func testClearlyVisibleBedTopAcceptsBothLightAndDarkRealTextiles() throws {
        let bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[1.6,0.6,2],transform:pose(0,-1,-3))
        let c=sqrt(0.5)
        let above:[Double]=[1,0,0,0,0,c,-c,0,0,c,c,0,0,1,0,1]
        var moved=above;moved[12]=0.12
        for color in [[125,145,100,255],[30,25,20,255]] {
            let image=try photo { _,_ in color.map(UInt8.init) }
            let source=scene([bed],frames:[frame(image,time:0,matrix:above),frame(image,time:2,matrix:moved)])
            try assertColor(ScanPhotoColors.estimate(scene:source).first { $0.objectID==bed.id },Array(color.prefix(3)))
        }
    }

    func testDenseWallCoverageUsesNarrowVisibleStripAndRetainsRawWarmLightColor() throws {
        let wall=object(.wall,z:-3,dimensions:[4,3,0])
        let opening=object(.opening,x:-0.25,z:-3,dimensions:[3.4,3,0])
        let image=try photo { _,_ in [225,193,155,255] }
        let values=try ScanPhotoColors.estimate(scene:scene([wall,opening],frames:[frame(image,time:0),frame(image,time:2,x:0.12)]))
        let value=try XCTUnwrap(values.first { $0.objectID==wall.id })
        try assertColor(value,[225,193,155])
        XCTAssertEqual(value.source,.direct)
        let cream=rgb(try XCTUnwrap(value.cartoonHex))
        XCTAssertGreaterThan(cream[2],220)
        XCTAssertGreaterThanOrEqual(cream[0],cream[1]);XCTAssertGreaterThanOrEqual(cream[1],cream[2])
    }
    func testFloorSamplesItsActualPlaneAndFlatBrownDoesNotImplyWoodGrain() throws {
        let floor=object(.floor,y:-1,z:-3,dimensions:[4,0,4])
        let box=try XCTUnwrap(ScanPhotoProjection.Box(floor))
        let samples=box.samples(toward:.zero)
        XCTAssertEqual(samples.count,31*31)
        XCTAssertTrue(samples.allSatisfy { abs($0.y+1)<0.000001 })
        let image=try photo { _,_ in [105,68,44,255] }
        let values=try ScanPhotoColors.estimate(scene:scene([floor],frames:[frame(image,time:0),frame(image,time:2,x:0.12)]))
        let value=try XCTUnwrap(values.first { $0.objectID==floor.id })
        try assertColor(value,[105,68,44])
        XCTAssertNil(value.textureHint)
        XCTAssertNil(value.cartoonHex)
    }
    func testRoomWallPaletteFillsSmallOccludedReturnWithoutClaimingDirectMeasurement() throws {
        let walls=[-1.3,0,1.3].map { object(.wall,x:$0,z:-3,dimensions:[1.2,2,0]) }
        let small=object(.wall,x:2.1,z:-3,dimensions:[0.2,2,0])
        let image=try photo { x,_ in x>=118 ? [35,24,20,255]:[225,193,155,255] }
        var source=scene(walls+[small],frames:[frame(image,time:0),frame(image,time:2,x:0.06)])
        source.catalog=SceneObjectCatalog(sceneID:source.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:walls+[small])
        let values=try ScanPhotoColors.estimate(scene:source)
        let smallEstimate=try XCTUnwrap(values.first { $0.objectID==small.id })
        XCTAssertEqual(smallEstimate.source,.roomPalette)
        XCTAssertNotNil(smallEstimate.cartoonHex)
        for wall in walls { XCTAssertEqual(values.first { $0.objectID==wall.id }?.source,.direct) }
    }
    func testRoomPalettePreservesFullSizeContrastingWallAndNeedsMultipleSupporters() throws {
        let walls=[-1.8,-0.6,0.6].map { object(.wall,x:$0,z:-3,dimensions:[1,2,0]) }
        let accent=object(.wall,x:1.8,z:-3,dimensions:[1,2,0])
        let image=try photo { x,_ in x>=98 ? [40,29,25,255]:[225,193,155,255] }
        var source=scene(walls+[accent],frames:[frame(image,time:0),frame(image,time:2,x:0.06)])
        source.catalog=SceneObjectCatalog(sceneID:source.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:walls+[accent])
        let values=try ScanPhotoColors.estimate(scene:source)
        let value=try XCTUnwrap(values.first { $0.objectID==accent.id })
        XCTAssertEqual(value.source,.direct);XCTAssertNil(value.cartoonHex)
        XCTAssertLessThan(rgb(value.hex)[0],70)
        let single=walls[1]
        source.catalog=SceneObjectCatalog(sceneID:source.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:[single,accent])
        XCTAssertFalse(try ScanPhotoColors.estimate(scene:source).contains { $0.source == .roomPalette })
    }

    func testProjectedDirectionalBrownFloorTextureSuggestsWoodAcrossMultipleViews() throws {
        let floor=object(.floor,y:-1,z:0,dimensions:[4,0,4])
        let image=try photo { x,_ in let stripe=(x/6)%2*30;return [UInt8(100+stripe),UInt8(62+stripe/2),32,255] }
        let downward:[Double]=[1,0,0,0,0,0,-1,0,0,1,0,0,0,1,0,1]
        var moved=downward;moved[12]=0.12
        let source=scene([floor],frames:[frame(image,time:0,matrix:downward),frame(image,time:2,matrix:moved)])
        let value=try XCTUnwrap(ScanPhotoColors.estimate(scene:source).first { $0.objectID==floor.id })
        XCTAssertEqual(value.textureHint,.woodPlanks)
        XCTAssertGreaterThanOrEqual(value.frameCount,2)
    }

}

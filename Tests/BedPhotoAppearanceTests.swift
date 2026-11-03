import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class BedPhotoAppearanceTests: XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private let scanDigest=String(repeating:"a",count:64)
    private let modelDigest=String(repeating:"b",count:64)
    private func pose(_ x:Double=0,_ y:Double=0,_ z:Double=0) -> [Double] {
        var value=identity;value[12]=x;value[13]=y;value[14]=z;return value
    }
    private func image(cameraX:Double,head:[UInt8],bedding:[UInt8],hasHead:Bool=true,arched:Bool=false) throws -> Data {
        let side=256,focal=140.0
        var bytes=[UInt8]();bytes.reserveCapacity(side*side*4)
        // Analytically render two differently coloured physical planes. This fixture
        // checks the real projection/occlusion path rather than painting expected UVs.
        for y in 0..<side { for x in 0..<side {
            let dx=(Double(x)+0.5-128)/focal,dy = -(Double(y)+0.5-128)/focal,dz = -1.0
            var color:[UInt8]=[215,195,170]
            var near=Double.infinity
            let topT=(-0.5-1)/dy
            if topT > 0 {
                let px=cameraX+topT*dx,pz=topT*dz
                if abs(px) <= 0.9,(-4.1 ... -1.9).contains(pz) { color=bedding;near=topT }
            }
            let headT = -4.1/dz, hx=cameraX+headT*dx,hy=1+headT*dy
            let top=arched ? 0.4-0.2*pow(hx/0.9,2) : 0.4
            if hasHead,headT > 0,headT < near,abs(hx) <= 0.9,(-0.5...top).contains(hy) { color=head }
            bytes += color+[255]
        } }
        let provider=try XCTUnwrap(CGDataProvider(data:Data(bytes) as CFData))
        let cg=try XCTUnwrap(CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,
                                    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                                    provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let data=NSMutableData()
        let destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,cg,[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
    }
    private func source(head:[UInt8]=[45,35,30],bedding:[UInt8]=[95,145,100],hasHead:Bool=true,
                        arched:Bool=false,repeatedPose:Bool=false) throws -> SceneDocument {
        var scene=SceneDocument()
        scene.assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(modelDigest)\",\"scan\":\"\(scanDigest)\"}".utf8))
        let bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[1.8,0.6,2.2],transform:pose(0,-0.8,-3))
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[5,4,0],transform:pose(0,0,-4.5))
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:[bed,wall])
        var frames:[ScanReferenceFrame]=[]
        for index in 0..<2 {
            let cameraX=repeatedPose ? 0 : Double(index)*0.15
            let jpeg=try image(cameraX:cameraX,head:head,bedding:bedding,hasHead:hasHead,arched:arched)
            frames.append(.init(id:UUID(),timestamp:Double(index)*2,capturedAt:Date(timeIntervalSince1970:Double(index)*2),
                                cameraTransform:pose(cameraX,1,0),intrinsics:[140,0,0,0,140,0,128,128,1],width:256,height:256,
                                nativeWidth:256,nativeHeight:256,displayRotation:90,ambientColorTemperature:nil,
                                jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)))
        }
        scene.scanCapture=ScanAppearanceCapture(sessionID:UUID(),roomSceneID:scene.id,scanDigest:scanDigest,
                                                referenceOriginTransform:identity,frames:frames)
        return scene
    }
    private func color(_ hex:String) -> [Int] { let n=Int(hex.dropFirst(),radix:16)!;return [(n>>16)&255,(n>>8)&255,n&255] }
    private func assertColor(_ hex:String?,_ expected:[Int],file:StaticString=#filePath,line:UInt=#line) throws {
        let hex=try XCTUnwrap(hex,file:file,line:line)
        for (actual,wanted) in zip(color(hex),expected) { XCTAssertEqual(actual,wanted,accuracy:6,file:file,line:line) }
    }
    func testIndependentMeasuredHeadboardAndBeddingKeepActualRawColors() throws {
        let scene=try source()
        let result=try XCTUnwrap(BedPhotoAppearance.estimate(scene:scene).first)
        try assertColor(result.headboardHex,[45,35,30]);try assertColor(result.beddingHex,[95,145,100])
        XCTAssertNil(result.frameHex,"A mattress hides the frame; its colour must not be guessed from the headboard.")
        XCTAssertEqual(result.headboardEnd,-1);XCTAssertEqual(result.headboardFrameIDs.count,2);XCTAssertEqual(result.beddingFrameIDs.count,2)
        XCTAssertEqual(result.sourceScanDigest,scanDigest);XCTAssertGreaterThanOrEqual(result.confidence,0.6)
        XCTAssertTrue(result.samples.contains { $0.role == "headboard" });XCTAssertTrue(result.samples.contains { $0.role == "bedding" })
        XCTAssertTrue(result.samples.allSatisfy { $0.uv.count == 2 && $0.uv.allSatisfy { (0.025...0.975).contains($0) } })
    }
    func testNoPreferredDarkHeadboardOrGreenBeddingIsInvented() throws {
        let result=try XCTUnwrap(BedPhotoAppearance.estimate(scene:source(head:[160,50,80],bedding:[40,65,155])).first)
        try assertColor(result.headboardHex,[160,50,80]);try assertColor(result.beddingHex,[40,65,155])
    }
    func testUniformBackgroundAboveBedIsNotMistakenForHeadboard() throws {
        let result=try XCTUnwrap(BedPhotoAppearance.estimate(scene:source(hasHead:false)).first)
        XCTAssertNil(result.headboardHex);XCTAssertNil(result.topProfile);XCTAssertTrue(result.visibleBoundary.isEmpty)
        try assertColor(result.beddingHex,[95,145,100])
    }
    func testFullWidthVisibleContourCanBeReturnedSeparatelyFromColor() throws {
        let result=try XCTUnwrap(BedPhotoAppearance.estimate(scene:source(arched:true)).first)
        let profile=try XCTUnwrap(result.topProfile)
        XCTAssertEqual(profile.count,9);XCTAssertEqual(profile.max(),1)
        XCTAssertGreaterThan(profile[4],profile[0]);XCTAssertGreaterThan(profile[4],profile[8])
        XCTAssertEqual(result.visibleBoundary.count,9)
    }
    func testOneViewRepeatedOrStaleDataCannotEstablishAppearance() throws {
        XCTAssertTrue(try BedPhotoAppearance.estimate(scene:source(repeatedPose:true)).isEmpty)
        var scene=try source();scene.scanCapture?.roomSceneID=UUID()
        XCTAssertTrue(try BedPhotoAppearance.estimate(scene:scene).isEmpty)
        scene=try source();scene.scanCapture?.scanDigest=String(repeating:"c",count:64)
        XCTAssertTrue(try BedPhotoAppearance.estimate(scene:scene).isEmpty)
        scene=try source();scene.scanCapture?.frames.removeLast()
        XCTAssertTrue(try BedPhotoAppearance.estimate(scene:scene).isEmpty)
    }
    func testInterveningWallBlocksBothMaterialClaims() throws {
        var scene=try source()
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[5,5,0],transform:pose(0,0,-1))
        let catalog=try XCTUnwrap(scene.catalog)
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:modelDigest,scanDigest:scanDigest,objects:catalog.objects+[wall])
        XCTAssertTrue(try BedPhotoAppearance.estimate(scene:scene).isEmpty)
    }
}

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class SeatingPhotoAppearanceTests: XCTestCase {
    private let identity: [Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private let scan=String(repeating:"a",count:64),model=String(repeating:"b",count:64)
    private func pose(_ x: Double=0,_ y: Double=0,_ z: Double=0) -> [Double] {
        var result=identity;result[12]=x;result[13]=y;result[14]=z;return result
    }
    private func image(chair: Bool,cameraX: Double,back: [UInt8],seat: [UInt8],clutter: Bool) throws -> Data {
        let side=256,focal=150.0
        var bytes: [UInt8]=[]
        for y in 0..<side { for x in 0..<side {
            let dx=(Double(x)+0.5-128)/focal,dy = -(Double(y)+0.5-128)/focal
            var color: [UInt8]=[225,215,205],nearest=Double.infinity
            func horizontal(y: Double,x: ClosedRange<Double>,z: ClosedRange<Double>,rgb: [UInt8]) {
                let t=(y-1)/dy
                if t > 0,t < nearest,x.contains(cameraX+t*dx),z.contains(-t) { color=rgb;nearest=t }
            }
            func vertical(z: Double,x: ClosedRange<Double>,y: ClosedRange<Double>,rgb: [UInt8]) {
                let t = -z
                if t > 0,t < nearest,x.contains(cameraX+t*dx),y.contains(1+t*dy) { color=rgb;nearest=t }
            }
            if chair {
                horizontal(y:-0.65,x:-0.3...0.3,z:-3.1 ... -2.7,rgb:seat)
                vertical(z:-3.246,x:-0.3...0.3,y:-0.55 ... -0.1,rgb:back)
            } else {
                horizontal(y:-0.4,x:-0.6...0.6,z:-3.3 ... -2.7,rgb:seat)
                vertical(z:-2.712,x:-0.6...0.6,y:-0.56 ... -0.4,rgb:back)
                // A blue laptop dominates the center but is not the desktop.
                if clutter { horizontal(y:-0.35,x:-0.35...0.35,z:-3.2 ... -2.85,rgb:[30,65,185]) }
                vertical(z:-2.712,x:0.18...0.59,y:-1.2 ... -0.56,rgb:back)
            }
            bytes += color+[255]
        } }
        let provider=try XCTUnwrap(CGDataProvider(data:Data(bytes) as CFData))
        let image=try XCTUnwrap(CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let data=NSMutableData()
        let output=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(output,image,[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output));return data as Data
    }
    private func source(chair: Bool=true,back: [UInt8]=[160,85,40],seat: [UInt8]=[170,105,50],repeatPose: Bool=false) throws -> SceneDocument {
        var scene=SceneDocument()
        scene.assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(model)\",\"scan\":\"\(scan)\"}".utf8))
        let object=SceneObject(id:UUID(),kind:.furniture,category:chair ? "chair":"table",
            dimensions:chair ? [0.6,1,0.6]:[1.2,0.8,0.6],transform:pose(0,chair ? -0.6:-0.8,-3))
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[5,5,0],transform:pose(0,0,-5))
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:model,scanDigest:scan,objects:[object,wall])
        var frames: [ScanReferenceFrame]=[]
        for index in 0..<2 {
            let cameraX=repeatPose ? 0:Double(index)*0.15
            let jpeg=try image(chair:chair,cameraX:cameraX,back:back,seat:seat,clutter:true)
            frames.append(.init(id:UUID(),timestamp:Double(index)*2,capturedAt:Date(timeIntervalSince1970:Double(index)*2),
                cameraTransform:pose(cameraX,1,0),intrinsics:[150,0,0,0,150,0,128,128,1],width:256,height:256,
                nativeWidth:256,nativeHeight:256,displayRotation:90,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg)))
        }
        scene.scanCapture=ScanAppearanceCapture(sessionID:UUID(),roomSceneID:scene.id,scanDigest:scan,
            referenceOriginTransform:identity,frames:frames)
        XCTAssertTrue(scene.catalog!.isValid);XCTAssertTrue(scene.scanCapture!.isValid)
        return scene
    }
    private func assertColor(_ hex: String?,_ expected: [Int],file: StaticString=#filePath,line: UInt=#line) throws {
        let value=try XCTUnwrap(hex,file:file,line:line),n=try XCTUnwrap(Int(value.dropFirst(),radix:16),file:file,line:line)
        for (a,b) in zip([(n>>16)&255,(n>>8)&255,n&255],expected) { XCTAssertEqual(a,b,accuracy:7,file:file,line:line) }
    }
    func testChairSeatAndBackAreIndependentlyObservedWithoutPaintingItsHiddenFrame() throws {
        let value=try XCTUnwrap(SeatingPhotoAppearance.estimate(scene:source()).first)
        try assertColor(value.recipe.seatHex,[170,105,50]);try assertColor(value.recipe.backHex,[160,85,40])
        XCTAssertNil(value.recipe.frameHex);XCTAssertEqual(value.recipe.chairStyle,.paddedBack)
        XCTAssertEqual(value.partFrameIDs["back"]?.count,2);XCTAssertEqual(value.frameIDs.count,2)
        XCTAssertTrue(value.samples.allSatisfy { $0.uv.count == 2 && $0.uv.allSatisfy { (0.025...0.975).contains($0) } })
    }
    func testDifferentRealUpholsteryColorsAreNotCollapsedToBrown() throws {
        let value=try XCTUnwrap(SeatingPhotoAppearance.estimate(scene:source(back:[40,70,160],seat:[150,45,75])).first)
        try assertColor(value.recipe.backHex,[40,70,160]);try assertColor(value.recipe.seatHex,[150,45,75])
        XCTAssertNil(value.recipe.chairStyle,"Different portions do not justify assuming one continuous upholstery style.")
    }
    func testDesktopEdgeRejectsCentralLaptopAndKeepsItsSeparateApronColor() throws {
        let value=try XCTUnwrap(SeatingPhotoAppearance.estimate(scene:source(chair:false,back:[70,95,65],seat:[125,80,45])).first)
        try assertColor(value.recipe.topHex,[125,80,45]);try assertColor(value.recipe.frameHex,[70,95,65])
        XCTAssertNil(value.recipe.seatHex);XCTAssertNil(value.recipe.backHex)
        XCTAssertEqual(value.recipe.tableStyle,.rightPedestal)
    }
    func testStaleSourceRepeatedViewAndInterveningWallDoNotEstablishAppearance() throws {
        XCTAssertTrue(try SeatingPhotoAppearance.estimate(scene:source(repeatPose:true)).isEmpty)
        var scene=try source();scene.scanCapture?.roomSceneID=UUID()
        XCTAssertTrue(try SeatingPhotoAppearance.estimate(scene:scene).isEmpty)
        scene=try source();let catalog=try XCTUnwrap(scene.catalog)
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[5,5,0],transform:pose(0,0,-1))
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:model,scanDigest:scan,objects:catalog.objects+[wall])
        XCTAssertTrue(try SeatingPhotoAppearance.estimate(scene:scene).isEmpty)
    }
    func testRecipeKeepsRoleColorsAndChangesOnlySupportedStyles() throws {
        let chair=SeatingAppearanceRecipe(kind:.chair,seatHex:"#AA6932",backHex:"#A05528",chairStyle:.paddedBack)
        XCTAssertTrue(chair.isValid)
        let recipe=FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:[0.6,1,0.6],silhouette:.soft,seatingAppearance:chair)
        XCTAssertEqual(recipe.parts.first { $0.name == "Seat" }?.material,"seatingSeat")
        XCTAssertEqual(recipe.parts.first { $0.name == "Back" }?.material,"seatingBack")
        XCTAssertEqual(recipe.parts.first { $0.name == "LegFrontLeft" }?.material,"wood")
        XCTAssertFalse(SeatingAppearanceRecipe(kind:.bed,backHex:"#A05528").isValid)
        XCTAssertFalse(SeatingAppearanceRecipe(kind:.chair,topHex:"#A05528").isValid)
        XCTAssertFalse(SeatingAppearanceRecipe(kind:.table,topHex:"cream").isValid)
        let table=SeatingAppearanceRecipe(kind:.table,topHex:"#7D502D",frameHex:"#465F41",tableStyle:.rightPedestal)
        let shaped=FurnitureCatalogRecipe(kind:.table,palette:.warmNeutral,dimensions:[1.2,0.8,0.6],silhouette:.soft,seatingAppearance:table)
        XCTAssertNotNil(shaped.parts.first { $0.name == "Pedestal" && $0.center[0] > 0 })
        XCTAssertNil(shaped.parts.first { $0.name == "LegFrontRight" })
        let decoded=try JSONDecoder().decode(SeatingAppearanceRecipe.self,from:JSONEncoder().encode(table))
        XCTAssertEqual(decoded,table)
    }
    func testNarrowSofaProxyBecomesSingleSeatArmchairWithoutReclassifyingWideSofas() throws {
        var scene=try source();let c=scene.catalog!,chair=c.objects[0]
        let armchair=SceneObject(id:chair.id,kind:.furniture,category:"sofa",dimensions:chair.dimensions,transform:chair.transform)
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:model,scanDigest:scan,objects:[armchair,c.objects[1]])
        let value=try XCTUnwrap(SeatingPhotoAppearance.estimate(scene:scene).first)
        XCTAssertEqual(value.recipe.kind,.sofa);XCTAssertEqual(value.recipe.chairStyle,.paddedBack)
        try assertColor(value.recipe.backHex,[160,85,40])
        let recipe=FurnitureCatalogRecipe(kind:.sofa,palette:.warmNeutral,dimensions:chair.dimensions,silhouette:.soft,seatingAppearance:value.recipe)
        XCTAssertEqual(recipe.parts.filter { $0.name == "Seat" }.count,1)
        XCTAssertFalse(recipe.parts.contains { $0.name.hasPrefix("SeatCushion") })
        XCTAssertEqual(recipe.parts.first { $0.name == "ArmLeft" }?.material,"seatingSeat")
        let wide=SceneObject(id:chair.id,kind:.furniture,category:"sofa",dimensions:[2,1,0.9],transform:chair.transform)
        scene.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:model,scanDigest:scan,objects:[wide,c.objects[1]])
        XCTAssertTrue(try SeatingPhotoAppearance.estimate(scene:scene).isEmpty)
    }

}

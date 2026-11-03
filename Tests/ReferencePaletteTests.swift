import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class ReferencePaletteTests:XCTestCase {
    private func image(width:Int=32,height:Int=16,pixel:(Int,Int)->[UInt8])throws->Data {
        var rgba:[UInt8]=[]
        for y in 0..<height { for x in 0..<width { rgba += pixel(x,y) } }
        let provider=try XCTUnwrap(CGDataProvider(data:Data(rgba) as CFData))
        let cg=try XCTUnwrap(CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let bytes=NSMutableData(),target=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil))
        CGImageDestinationAddImage(target,cg,nil);XCTAssertTrue(CGImageDestinationFinalize(target));return bytes as Data
    }
    func testDominantColorsHaveDeterministicSharesAndNoDuplicates()throws {
        let raster=try ReferenceColorRaster(data:image { x,_ in x<24 ? [255,0,0,255]:[0,0,255,255] })
        let colors=try ReferencePalette.extract(raster)
        XCTAssertEqual(colors.count,2);XCTAssertEqual(colors.map(\.hex),["#FF0000","#0000FF"])
        XCTAssertEqual(colors[0].share,0.75,accuracy:0.001);XCTAssertEqual(colors[1].share,0.25,accuracy:0.001)
        XCTAssertEqual(colors,try ReferencePalette.extract(raster));XCTAssertEqual(Set(colors.map(\.hex)).count,colors.count)
    }
    func testSelectedRegionExcludesBackgroundAndTinyBoundaryRegionIsSafe()throws {
        let raster=try ReferenceColorRaster(data:image { x,_ in x<16 ? [255,0,0,255]:[0,0,255,255] })
        let left=try ReferencePalette.extract(raster,region:.init(x:0,y:0,width:0.5,height:1))
        let right=try ReferencePalette.extract(raster,region:.init(x:0.5,y:0,width:0.5,height:1))
        XCTAssertEqual(left.map(\.hex),["#FF0000"]);XCTAssertEqual(right.map(\.hex),["#0000FF"])
        XCTAssertEqual(try ReferencePalette.extract(raster,region:.init(x:0.999,y:0.999,width:0.001,height:0.001)).first?.hex,"#0000FF")
    }
    func testRotationUsesTheSameRasterAsDisplayAndPointSampling()throws {
        let data=try image { x,y in x<16 ? (y<8 ? [255,0,0,255]:[0,255,0,255]):[0,0,255,255] }
        for rotation in [0,90,180,270] {
            let raster=try ReferenceColorRaster(data:data,rotation:rotation)
            let crop=ReferenceColorRegion(x:0.1,y:0.1,width:0.15,height:0.15)
            XCTAssertEqual(try ReferencePalette.extract(raster,region:crop).first?.hex,raster.sample(x:0.175,y:0.175))
        }
    }
    func testTransparentPixelsAreIgnoredAndBlackWhiteAreNotInventedOrDropped()throws {
        let clear=try ReferenceColorRaster(data:image { _,_ in [0,255,0,0] })
        XCTAssertTrue(try ReferencePalette.extract(clear).isEmpty)
        let data=try image { x,_ in x<8 ? [255,0,0,0]:(x<24 ? [0,0,0,255]:[255,255,255,255]) }
        let colors=try ReferencePalette.extract(ReferenceColorRaster(data:data))
        XCTAssertEqual(Set(colors.map(\.hex)),["#000000","#FFFFFF"])
        XCTAssertEqual(colors.map(\.pixelCount).reduce(0,+),colors.first?.totalPixels)
    }
    func testBoundedGradientPaletteConservesSamplesAndRemainsStable()throws {
        let data=try image(width:512,height:512) { x,y in [UInt8(x%256),UInt8(y%256),UInt8((x+y)%256),255] }
        let raster=try ReferenceColorRaster(data:data),colors=try ReferencePalette.extract(raster)
        XCTAssertTrue((1...5).contains(colors.count));XCTAssertLessThanOrEqual(colors[0].totalPixels,65_536)
        XCTAssertEqual(colors.map(\.pixelCount).reduce(0,+),colors[0].totalPixels)
        XCTAssertEqual(colors,try ReferencePalette.extract(raster))
        XCTAssertTrue(colors.allSatisfy { FurnitureSurfaceColor(hex:$0.hex).isValid && $0.share>0 })
    }
    func testInvalidSelectionAndColorLimitsAreRejected()throws {
        let raster=try ReferenceColorRaster(data:image { _,_ in [80,120,160,255] })
        for crop in [ReferenceColorRegion(x:-0.1,y:0,width:0.5,height:0.5),.init(x:0,y:0,width:0,height:1),.init(x:1,y:0,width:0.000000001,height:1),.init(x:0,y:.nan,width:1,height:1),.init(x:0.8,y:0,width:0.4,height:1)] {
            XCTAssertFalse(crop.isValid);XCTAssertThrowsError(try ReferencePalette.extract(raster,region:crop))
        }
        for count in [0,6] { XCTAssertThrowsError(try ReferencePalette.extract(raster,maximumColors:count)) }
        XCTAssertEqual(try ReferencePalette.extract(raster,maximumColors:1).count,1)
    }
}

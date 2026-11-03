import Foundation
import ImageIO
import CoreGraphics

/// Bounded sRGB raster shared by display and sampling, including the exact display rotation.
struct ReferenceColorRaster:Sendable {
    let width:Int
    let height:Int
    let rgba:[UInt8]
    init(data:Data,rotation:Int=0)throws {
        guard data.count<=8_000_000,[0,90,180,270].contains(rotation),
              let source=CGImageSourceCreateWithData(data as CFData,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:512] as CFDictionary),
              let space=CGColorSpace(name:CGColorSpace.sRGB) else { throw SceneTransferError.invalidManifest }
        let w=image.width,h=image.height
        var pixels=[UInt8](repeating:0,count:w*h*4)
        let drew=pixels.withUnsafeMutableBytes { bytes->Bool in
            guard let context=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard drew else { throw SceneTransferError.invalidManifest }
        width=rotation==90 || rotation==270 ? h : w;height=rotation==90 || rotation==270 ? w : h
        var rotated=[UInt8](repeating:0,count:pixels.count)
        for y in 0..<h { for x in 0..<w {
            let dx:Int,dy:Int
            switch rotation { case 90:dx=h-1-y;dy=x;case 180:dx=w-1-x;dy=h-1-y;case 270:dx=y;dy=w-1-x;default:dx=x;dy=y }
            let from=(y*w+x)*4,to=(dy*width+dx)*4
            for c in 0..<4 { rotated[to+c]=pixels[from+c] }
        } };rgba=rotated
    }
    var cgImage:CGImage? {
        guard let space=CGColorSpace(name:CGColorSpace.sRGB),let provider=CGDataProvider(data:Data(rgba) as CFData) else { return nil }
        return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
    func sample(x:Double,y:Double)->String? {
        guard x.isFinite,y.isFinite,(0...1).contains(x),(0...1).contains(y) else { return nil }
        let px=min(width-1,Int(x*Double(width))),py=min(height-1,Int(y*Double(height)))
        var channels=[[UInt8]](repeating:[],count:3)
        for j in max(0,py-3)...min(height-1,py+3) { for i in max(0,px-3)...min(width-1,px+3) {
            let offset=(j*width+i)*4,alpha=rgba[offset+3]
            guard alpha>=230 else { continue }
            for c in 0..<3 { channels[c].append(UInt8(min(255,Int(rgba[offset+c])*255/Int(alpha)))) }
        } }
        guard !channels[0].isEmpty else { return nil }
        let rgb=channels.map { channel in channel.sorted()[channel.count/2] }
        return String(format:"#%02X%02X%02X",Int(rgb[0]),Int(rgb[1]),Int(rgb[2]))
    }
}

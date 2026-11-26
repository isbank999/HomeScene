import Foundation
import CoreVideo
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct ScanFrameInput:@unchecked Sendable {
    let buffer:CVPixelBuffer
    let timestamp:Double
    let transform:[Double]
    let intrinsics:[Double]
    let rotation:Int
    let temperature:Double?
    var depth:CVPixelBuffer? = nil
    var confidence:CVPixelBuffer? = nil
}
struct ScanKeyframePayload:Sendable {
    let referenceFrame:ScanReferenceFrame
    let rawDepthMillimeters:Data
    let rawConfidence:Data
    let depthWidth:Int
    let depthHeight:Int
}
enum ScanFrameEncoder {
    private static let context=CIContext(options:[.cacheIntermediates:false])
    static func encode(_ input:ScanFrameInput,textureDetail:Bool=false)->ScanReferenceFrame? {
        autoreleasepool {
            let nativeWidth=CVPixelBufferGetWidth(input.buffer),nativeHeight=CVPixelBufferGetHeight(input.buffer)
            let factor=min(1,(textureDetail ? 1920:1280)/Double(max(nativeWidth,nativeHeight)))
            let width=max(1,Int(Double(nativeWidth)*factor)),height=max(1,Int(Double(nativeHeight)*factor))
            let image=CIImage(cvPixelBuffer:input.buffer).transformed(by:CGAffineTransform(scaleX:factor,y:factor))
            guard let cg=context.createCGImage(image,from:CGRect(x:0,y:0,width:width,height:height)) else { return nil }
            var jpeg:Data?
            for quality in textureDetail ? [0.88,0.78,0.66]:[0.65,0.4,0.25] {
                let data=NSMutableData()
                guard let destination=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else { return nil }
                CGImageDestinationAddImage(destination,cg,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
                if CGImageDestinationFinalize(destination),data.length <= (textureDetail ? 350_000:100_000) { jpeg=data as Data;break }
            }
            guard let jpeg else { return nil }
            var intrinsics=input.intrinsics
            for column in 0..<3 { intrinsics[column*3] *= factor;intrinsics[column*3+1] *= factor }
            var frame=ScanReferenceFrame(id:UUID(),timestamp:input.timestamp,capturedAt:Date(),cameraTransform:input.transform,intrinsics:intrinsics,width:width,height:height,nativeWidth:nativeWidth,nativeHeight:nativeHeight,displayRotation:input.rotation,ambientColorTemperature:input.temperature.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
            frame.depth=referenceDepth(depth:input.depth,confidence:input.confidence,maximumDimension:textureDetail ? 256:96)
            if textureDetail { frame.textureKeyframe=true }
            return frame
        }
    }
    /// Single-pass RGB + paired full-resolution LiDAR depth (UInt16 mm) + confidence (UInt8 0/1/2).
    static func encodeKeyframe(_ input:ScanFrameInput)->ScanKeyframePayload? {
        autoreleasepool {
            guard let depth=input.depth,let confidence=input.confidence,
                  let packed=pairedDepthAndConfidence(depth:depth,confidence:confidence),
                  var frame=encode(input,textureDetail:true) else { return nil }
            frame.depth=packed.highConfidence
            guard frame.isValid else { return nil }
            return ScanKeyframePayload(referenceFrame:frame,rawDepthMillimeters:packed.rawMillimeters,rawConfidence:packed.rawConfidence,depthWidth:packed.width,depthHeight:packed.height)
        }
    }
    private static func pairedDepthAndConfidence(depth:CVPixelBuffer,confidence:CVPixelBuffer)->(width:Int,height:Int,rawMillimeters:Data,rawConfidence:Data,highConfidence:ScanReferenceDepth)? {
        guard CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8 else { return nil }
        let w=CVPixelBufferGetWidth(depth),h=CVPixelBufferGetHeight(depth)
        guard w>0,h>0,w<=4096,h<=4096,CVPixelBufferGetWidth(confidence)==w,CVPixelBufferGetHeight(confidence)==h,
              CVPixelBufferLockBaseAddress(depth,.readOnly)==kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly)==kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let d=CVPixelBufferGetBaseAddress(depth),let c=CVPixelBufferGetBaseAddress(confidence) else { return nil }
        let scale=min(1,256.0/Double(max(w,h))),width=max(1,Int(Double(w)*scale)),height=max(1,Int(Double(h)*scale))
        let depthStride=CVPixelBufferGetBytesPerRow(depth),confStride=CVPixelBufferGetBytesPerRow(confidence)
        var rawMM=Data(count:width*height*2),rawConf=Data(count:width*height),highMM=Data(count:width*height*2)
        var observedHigh=0,observedAny=0
        for y in 0..<height { for x in 0..<width {
            let sx=min(w-1,Int((Double(x)+0.5)*Double(w)/Double(width)))
            let sy=min(h-1,Int((Double(y)+0.5)*Double(h)/Double(height)))
            let value=d.advanced(by:sy*depthStride+sx*4).load(as:Float.self)
            let quality=c.advanced(by:sy*confStride+sx).load(as:UInt8.self)
            let idx=y*width+x
            rawConf[idx]=min(quality,2)
            guard value.isFinite,(0.18...6).contains(value) else { continue }
            let mm=UInt16((value*1000).rounded()),offset=idx*2
            rawMM[offset]=UInt8(mm&255);rawMM[offset+1]=UInt8(mm>>8);observedAny += 1
            if quality==2 {
                highMM[offset]=UInt8(mm&255);highMM[offset+1]=UInt8(mm>>8);observedHigh += 1
            }
        } }
        guard observedAny>0,observedHigh>0 else { return nil }
        return (width,height,rawMM,rawConf,ScanReferenceDepth(width:width,height:height,millimeters:highMM))
    }
    static func referenceDepth(depth:CVPixelBuffer?,confidence:CVPixelBuffer?,maximumDimension:Int=96)->ScanReferenceDepth? {
        guard let depth,let confidence,CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8 else { return nil }
        let w=CVPixelBufferGetWidth(depth),h=CVPixelBufferGetHeight(depth)
        guard w>0,h>0,w<=4096,h<=4096,CVPixelBufferGetWidth(confidence)==w,CVPixelBufferGetHeight(confidence)==h,
              CVPixelBufferLockBaseAddress(depth,.readOnly)==kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly)==kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let d=CVPixelBufferGetBaseAddress(depth),let c=CVPixelBufferGetBaseAddress(confidence) else { return nil }
        guard [96,256].contains(maximumDimension) else { return nil }
        let scale=min(1,Double(maximumDimension)/Double(max(w,h))),width=max(1,Int(Double(w)*scale)),height=max(1,Int(Double(h)*scale))
        var bytes=Data(count:width*height*2),observed=0
        for y in 0..<height { for x in 0..<width {
            let sx=min(w-1,Int((Double(x)+0.5)*Double(w)/Double(width)))
            let sy=min(h-1,Int((Double(y)+0.5)*Double(h)/Double(height)))
            let value=d.advanced(by:sy*CVPixelBufferGetBytesPerRow(depth)+sx*4).load(as:Float.self)
            let quality=c.advanced(by:sy*CVPixelBufferGetBytesPerRow(confidence)+sx).load(as:UInt8.self)
            guard quality==2,value.isFinite,(0.18...6).contains(value) else { continue }
            let mm=UInt16((value*1000).rounded()),offset=(y*width+x)*2
            bytes[offset]=UInt8(mm&255);bytes[offset+1]=UInt8(mm>>8);observed+=1
        } }
        return observed>0 ? ScanReferenceDepth(width:width,height:height,millimeters:bytes):nil
    }
}

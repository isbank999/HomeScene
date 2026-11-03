import Foundation
import ImageIO

enum SceneShowcaseSize:String,CaseIterable {
    case landscape,square,largeLandscape
    var pixels:(width:Int,height:Int) {
        switch self { case .landscape:return (1600,1200);case .square:return (1600,1600);case .largeLandscape:return (2048,1536) }
    }
    var title:String { "\(pixels.width) × \(pixels.height)"+(self == .square ? " · 方图":" · 横图") }
}
enum SceneShowcaseFailure:LocalizedError {
    case notReady,capture,dimensions,timeout
    var errorDescription:String? {
        switch self {
        case .notReady:return "模型尚未完成加载，请稍后重试导出"
        case .capture:return "展示图生成失败，请重试；房间数据保留"
        case .dimensions:return "生成图片的像素尺寸不正确，未导出放大后的预览；请重试"
        case .timeout:return "展示图生成超时，请重试或选择较小尺寸"
        }
    }
}
enum SceneShowcaseImage {
    static let maximumBytes=32_000_000
    /// Reject a low-resolution snapshot rather than silently upscaling a preview.
    static func validate(_ data:Data,size:SceneShowcaseSize?=nil)throws {
        guard (8...maximumBytes).contains(data.count),
              let source=CGImageSourceCreateWithData(data as CFData,nil),CGImageSourceGetType(source) as String?=="public.png",
              CGImageSourceGetCount(source)==1,
              let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=props[kCGImagePropertyPixelWidth] as? Int,let height=props[kCGImagePropertyPixelHeight] as? Int,
              let match=SceneShowcaseSize.allCases.first(where:{ $0.pixels.width==width && $0.pixels.height==height }),
              size==nil || size==match,
              CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) != nil,
              CGImageSourceGetStatus(source) == .statusComplete else { throw SceneShowcaseFailure.dimensions }
    }
}

struct SceneShowcaseRoom {
    let document:SceneDocument
    let modelURL:URL
    let furniture:[FurnitureRenderItem]
    var displayAppearance:SceneAppearanceLayer?=nil
    func validate()throws {
        let source=try document.validated(),directory=modelURL.deletingLastPathComponent()
        let manifest=directory.appendingPathComponent("scene.json"),scan=directory.appendingPathComponent(source.modelFile+".json")
        guard modelURL.lastPathComponent==source.modelFile,let assets=source.assets else { throw ScenePackage.Failure.changed }
        for file in [manifest,modelURL,scan] {
            let attributes=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard attributes.isRegularFile==true,attributes.isSymbolicLink != true else { throw ScenePackage.Failure.changed }
        }
        let disk=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let actual=try SceneAssetDigests(modelURL:modelURL,scanURL:scan)
        guard try encoder.encode(disk)==encoder.encode(source),actual.model==assets.model,actual.scan==assets.scan else { throw ScenePackage.Failure.changed }
        for item in furniture { try FurnitureModelFiles.validate(item.url,digest:item.record.digest) }
    }
}

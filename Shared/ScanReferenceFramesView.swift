import SwiftUI
import UIKit
import ImageIO

struct ScanReferenceFramesView:View {
    let capture:ScanAppearanceCapture
    var body:some View {
        List {
            Section {
                Text("扫描自动保留 \(capture.frames.count) 张稀疏外观参考")
                Text("仅供布局、配色和后续家具修正参考，尚不是纹理重建模型。相机位姿使用原 AR 会话坐标，尚未验证到房间模型的投影关系。")
                    .font(.caption).foregroundStyle(.secondary)
                if capture.frames.isEmpty { Text("此次未取得可用参考：可能扫描过短或跟踪尚未稳定。可继续使用模型，必要时补拍。") }
            }
            ForEach(Array(capture.frames.enumerated()),id:\.element.id) { index,frame in
                NavigationLink {
                    ScrollView {
                        ScanFrameDetail(frame:frame)
                        Text("参考 \(index+1) · \(frame.width) × \(frame.height) 像素（相机原生方向）")
                        DisclosureGroup("相机记录") {
                            Text(String(format:"AR 时间戳 %.2f s · 位置 %.2f / %.2f / %.2f m",frame.timestamp,frame.cameraTransform[12],frame.cameraTransform[13],frame.cameraTransform[14]))
                            Text("内参已随图像缩放；不代表已完成纹理配准。").font(.caption)
                        }.padding()
                    }.navigationTitle("扫描外观参考")
                } label: {
                    HStack {
                        ScanFrameThumbnail(frame:frame).frame(width:80,height:70)
                        VStack(alignment:.leading) { Text("参考 \(index+1)");Text("原图缩略图 · 点开可校正").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }.navigationTitle("自动采集参考")
    }

}
private struct ScanFrameThumbnail:View {
    let frame:ScanReferenceFrame
    @State private var image:UIImage?
    var body:some View {
        Group { if let image { Image(uiImage:image).resizable().scaledToFit() } else { Image(systemName:"photo") } }
            .task(id:frame.id) {
                if let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:256] as CFDictionary) {
                    image=UIImage(cgImage:cg,scale:1,orientation:frame.displayRotation == 90 ? .right : frame.displayRotation == 180 ? .down : frame.displayRotation == 270 ? .left : .up)
                }
            }
    }
}

private struct ScanFrameDetail:View {
    let frame:ScanReferenceFrame
    @State private var leveled=true
    @State private var adjustment:Double=0
    @State private var image:UIImage?
    private var angle:Double { leveled ? (frame.levelingDegrees ?? 0)+adjustment : 0 }
    var body:some View {
        VStack {
            if let image { Image(uiImage:image).resizable().scaledToFit().padding() }
            Toggle("水平校正预览",isOn:$leveled).padding(.horizontal)
            Text(frame.levelingDegrees == nil ? "镜头接近朝上或朝下，无法可靠自动校正，可手动微调。" : "按相机位姿校正画面倾斜；透视斜线仍可能保留。")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            if leveled {
                HStack {
                    Button("向左 5°") { adjustment -= 5 }
                    Text(String(format:"%.0f°",angle)).monospacedDigit()
                    Button("向右 5°") { adjustment += 5 }
                    Button("重置") { adjustment=0 }
                }.buttonStyle(.bordered).padding(.vertical)
            }
            Text("仅调整此处的查看效果，原始图片、位姿和内参保持不变。关闭校正可对比原图。")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
        }.task(id:angle) { image=ScanFrameDisplay.image(frame,rotation:angle) }
    }
}
private enum ScanFrameDisplay {
    static func image(_ frame:ScanReferenceFrame,rotation:Double)->UIImage? {
        guard let raw=UIImage(data:frame.jpeg),let cg=raw.cgImage else { return nil }
        let oriented=UIImage(cgImage:cg,scale:1,orientation:frame.displayRotation == 90 ? .right : frame.displayRotation == 180 ? .down : frame.displayRotation == 270 ? .left : .up)
        let radians=rotation*Double.pi/180
        let size=oriented.size
        let bounds=CGRect(origin:.zero,size:size).applying(CGAffineTransform(rotationAngle:radians))
        let format=UIGraphicsImageRendererFormat();format.scale=1
        return UIGraphicsImageRenderer(size:CGSize(width:ceil(bounds.width),height:ceil(bounds.height)),format:format).image { context in
            context.cgContext.translateBy(x:ceil(bounds.width)/2,y:ceil(bounds.height)/2)
            context.cgContext.rotate(by:radians)
            oriented.draw(in:CGRect(x:-size.width/2,y:-size.height/2,width:size.width,height:size.height))
        }
    }
}

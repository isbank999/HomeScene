import SwiftUI
import UIKit

struct ReferenceSourceThumbnail:View {
    let source:ReferenceColorSource
    @State private var image:UIImage?
    @State private var failed=false
    var body:some View {
        Group {
            if let image { Image(uiImage:image).resizable().scaledToFit() }
            else { Image(systemName:failed ? "photo.badge.exclamationmark":"photo").foregroundStyle(.secondary) }
        }.task(id:source.id) {
            image=nil;failed=false
            do {
                let raster=try await Task.detached(priority:.userInitiated) { try source.raster() }.value
                guard !Task.isCancelled else { return }
                image=raster.cgImage.map { UIImage(cgImage:$0) }
            } catch { if !Task.isCancelled { failed=true } }
        }
    }
}

struct ReferenceColorPicker:View {
    let sources:[ReferenceColorSource]
    let onChoose:(String)->Void
    @State private var selected=""
    @State private var associatedOnly=false
    @State private var raster:ReferenceColorRaster?
    @State private var sampled:String?
    @State private var point:CGPoint?
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    private var visible:[ReferenceColorSource] { associatedOnly ? sources.filter(\.isAssociated):sources }
    private var linkedCount:Int { sources.filter(\.isAssociated).count }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("点照片上颜色均匀的位置，查看色块后点右上角采用。避开阴影和反光；照片光线会影响颜色，不是实物校色。")
                        .font(.caption).foregroundStyle(.secondary)
                    if linkedCount>0 { Toggle("只看此对象已关联的参考（\(linkedCount)）",isOn:$associatedOnly) }
                    if sources.isEmpty { Text("此房间暂无参考。可在房间页添加补充照片，或使用已有扫描自动参考，无需重扫。") }
                    else {
                        ScrollView(.horizontal) {
                            LazyHStack(spacing:10) {
                                ForEach(visible) { source in
                                    Button { selected=source.id } label: {
                                        VStack(spacing:4) {
                                            ReferenceSourceThumbnail(source:source).frame(width:92,height:72)
                                            Text(source.title).font(.caption).lineLimit(1).frame(width:92)
                                            if source.isAssociated { Text("已关联").font(.caption2).foregroundStyle(.blue) }
                                        }.padding(5).background(selected==source.id ? Color.accentColor.opacity(0.15):Color.clear)
                                            .clipShape(RoundedRectangle(cornerRadius:8))
                                    }.buttonStyle(.plain).accessibilityLabel(source.title+(source.isAssociated ? "，已关联":""))
                                }
                            }
                        }
                        Picker("参考图片",selection:$selected) { ForEach(visible) { Text($0.title).tag($0.id) } }
                        if let raster,let cg=raster.cgImage {
                            GeometryReader { geometry in
                                Image(uiImage:UIImage(cgImage:cg)).resizable().scaledToFit()
                                    .overlay(alignment:.topLeading) {
                                        if let point { Circle().stroke(.white,lineWidth:3).background(Circle().stroke(.black,lineWidth:5)).frame(width:16,height:16).position(x:point.x*geometry.size.width,y:point.y*geometry.size.height) }
                                    }.contentShape(Rectangle())
                                    .gesture(SpatialTapGesture().onEnded { event in
                                        let x=event.location.x/geometry.size.width,y=event.location.y/geometry.size.height
                                        guard let hex=raster.sample(x:x,y:y) else { return }
                                        point=CGPoint(x:x,y:y);sampled=hex
                                    })
                            }.aspectRatio(CGFloat(raster.width)/CGFloat(raster.height),contentMode:.fit)
                        } else if error == nil { ProgressView("读取参考…") }
                    }
                    if let sampled { HStack { RoundedRectangle(cornerRadius:4).fill(Color(UIColor.referenceHex(sampled))).frame(width:36,height:28);Text(sampled).monospaced();Text("采用后先回到三维预览，尚未保存对象颜色。").font(.caption).foregroundStyle(.secondary) } }
                    if let error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("从参考图片取色")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("采用颜色") { if let sampled { onChoose(sampled);dismiss() } }.disabled(sampled==nil) }
            }
            .onAppear {
                if selected.isEmpty { associatedOnly=linkedCount>0;selected=(linkedCount>0 ? sources.first(where: \.isAssociated):sources.first)?.id ?? "" }
                #if DEBUG
                DebugPreviewTrace.write("Reference picker appeared sources=\(sources.count), linked=\(linkedCount)")
                #endif
            }
            .onChange(of:associatedOnly) { _,_ in if !visible.contains(where: { $0.id==selected }) { selected=visible.first?.id ?? "" } }
            .task(id:selected) {
                raster=nil;sampled=nil;point=nil;error=nil
                guard let source=sources.first(where:{ $0.id==selected }) else { return }
                do {
                    let value=try await Task.detached(priority:.userInitiated) { try source.raster() }.value
                    guard !Task.isCancelled else { return };raster=value
                    #if DEBUG
                    if CommandLine.arguments.contains("--reference-color-probe") {
                        point=CGPoint(x:0.5,y:0.5);sampled=value.sample(x:0.5,y:0.5)
                        DebugPreviewTrace.write("Reference raster loaded \(value.width)x\(value.height) sample=\(sampled ?? "nil")")
                    }
                    #endif
                } catch { if !Task.isCancelled { self.error="参考图片无法读取，请换一张" } }
            }
        }
    }
}
extension UIColor {
    static func referenceHex(_ hex:String)->UIColor {
        let value=UInt32(hex.dropFirst(),radix:16) ?? 0xFFFFFF
        return UIColor(red:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,blue:CGFloat(value&255)/255,alpha:1)
    }
}

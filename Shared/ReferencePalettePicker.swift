import SwiftUI
import UIKit

struct ReferencePalettePicker:View {
    let sources:[ReferenceColorSource]
    let onChoose:(String)->Void
    private struct Request:Hashable { let source:String;let region:ReferenceColorRegion }
    @State private var selected=""
    @State private var loaded=""
    @State private var raster:ReferenceColorRaster?
    @State private var region=ReferenceColorRegion.full
    @State private var dragging:ReferenceColorRegion?
    @State private var colors:[ReferencePaletteColor]=[]
    @State private var chosen:String?
    @State private var working=false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("选择参考，拖出能看清家具颜色的范围，再选候选色。默认分析整张图片；框选可以减少墙面、背景和阴影的影响。")
                        .font(.caption).foregroundStyle(.secondary)
                    if sources.isEmpty { Text("此房间还没有参考图。可从房间页添加照片，已有自动参考也能使用，无需重扫。") }
                    else {
                        Picker("参考图",selection:$selected) { ForEach(sources) { Text($0.title).tag($0.id) } }
                        ScrollView(.horizontal) {
                            LazyHStack {
                                ForEach(sources) { source in
                                    Button { selected=source.id } label: {
                                        VStack {
                                            ReferenceSourceThumbnail(source:source).frame(width:84,height:64)
                                            Text(source.title).font(.caption).lineLimit(1).frame(width:84)
                                        }.padding(5).background(selected==source.id ? Color.accentColor.opacity(0.15):Color.clear)
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                        if let raster,let cg=raster.cgImage {
                            GeometryReader { proxy in
                                let crop=dragging ?? region
                                Image(uiImage:UIImage(cgImage:cg)).resizable().scaledToFit()
                                    .overlay(alignment:.topLeading) {
                                        Rectangle().fill(Color.accentColor.opacity(0.08))
                                            .overlay(Rectangle().stroke(.white,lineWidth:2))
                                            .frame(width:crop.width*proxy.size.width,height:crop.height*proxy.size.height)
                                            .offset(x:crop.x*proxy.size.width,y:crop.y*proxy.size.height)
                                    }
                                    .contentShape(Rectangle())
                                    .highPriorityGesture(DragGesture(minimumDistance:3).onChanged { event in
                                        dragging=selection(event,proxy:proxy.size)
                                    }.onEnded { event in
                                        let next=selection(event,proxy:proxy.size);dragging=nil
                                        if next.isValid { region=next }
                                    })
                            }.aspectRatio(CGFloat(raster.width)/CGFloat(raster.height),contentMode:.fit)
                        }
                        HStack {
                            Button("使用整张图片") { region = .full }
                            Text(region == .full ? "整张图片" : "已框选局部").font(.caption).foregroundStyle(.secondary)
                        }.buttonStyle(.bordered)
                        if working { ProgressView("正在分析候选颜色…") }
                        ForEach(colors) { color in
                            Button { chosen=color.hex } label: {
                                HStack {
                                    RoundedRectangle(cornerRadius:5).fill(Color(UIColor.referenceHex(color.hex))).frame(width:48,height:34)
                                    Text(color.hex).monospaced()
                                    Text(String(format:"约 %.0f%% 采样像素",color.share*100)).font(.caption).foregroundStyle(.secondary)
                                    Spacer();if chosen==color.hex { Image(systemName:"checkmark.circle.fill") }
                                }.padding(5).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if !working,colors.isEmpty,loaded==selected,error==nil { Text("此范围没有可用的颜色，请扩大选区或换张图片。") }
                    }
                    Text("候选色来自图像像素统计，不识别家具，也不校正实物颜色。暗处和反光可能偏色；这里的百分比表示采样像素占比，不是识别置信度。采用后仍需在三维提案中检查并确认。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("参考图配色候选")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("采用候选颜色") { if let chosen { onChoose(chosen);dismiss() } }.disabled(chosen==nil || working) }
            }
        }
        .onAppear { if selected.isEmpty { selected=sources.first?.id ?? "" } }
        .onChange(of:selected) { _,_ in region = .full;dragging=nil }
        .task(id:Request(source:selected,region:region)) {
            guard let source=sources.first(where:{ $0.id==selected }) else { return }
            working=true;colors=[];chosen=nil;error=nil
            if loaded != selected { raster=nil }
            let crop=region
            do {
                let result=try await Task.detached(priority:.userInitiated) {
                    let raster=try source.raster();return (raster,try ReferencePalette.extract(raster,region:crop))
                }.value
                guard !Task.isCancelled else { return }
                raster=result.0;colors=result.1;loaded=selected;working=false
            } catch { if !Task.isCancelled { self.error="参考无法读取或分析，请换张图片";working=false } }
        }
    }
    private func selection(_ event:DragGesture.Value,proxy:CGSize)->ReferenceColorRegion {
        func clamp(_ n:Double)->Double { max(0,min(1,n)) }
        let x0=clamp(event.startLocation.x/max(1,proxy.width)),x1=clamp(event.location.x/max(1,proxy.width))
        let y0=clamp(event.startLocation.y/max(1,proxy.height)),y1=clamp(event.location.y/max(1,proxy.height))
        return .init(x:min(x0,x1),y:min(y0,y1),width:abs(x1-x0),height:abs(y1-y0))
    }
}

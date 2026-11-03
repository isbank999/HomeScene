import SwiftUI
import UIKit

struct FurnitureColorControls:View {
    let value:FurnitureSurfaceColor?
    let partColors:[FurniturePartColor]
    let slots:[FurnitureMaterialSlot]
    let sources:[ReferenceColorSource]
    let change:(FurnitureSurfaceColor?)->Void
    let changePart:(FurnitureMaterialSlot,FurnitureSurfaceColor?)->Void
    let clearAll:()->Void
    var startPicking=false
    @State private var selected=""
    @State private var picking=false
    @State private var expanded=false
    @State private var didStart=false
    private var slot:FurnitureMaterialSlot? { slots.first { $0.id==selected } }
    private var targetColor:FurnitureSurfaceColor? { slot.flatMap { target in partColors.first { $0.id==target.id && $0.signature==target.signature }?.color } ?? value }
    private var missing:Int { partColors.filter { color in !slots.contains { $0.id==color.id && $0.signature==color.signature } }.count }
    var body:some View {
        DisclosureGroup("参考取色与家具配色（可选）",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("配色范围");Spacer()
                    Picker("配色范围",selection:$selected) {
                        Text("整件家具").tag("")
                        ForEach(slots) { Text($0.title).tag($0.id) }
                    }.labelsHidden()
                }
                if let slot { Text(slot.title).font(.caption) }
                if !partColors.isEmpty { Text("已有 \(partColors.count) 个分组单独配色，优先于整件颜色；清除分组覆盖后才使用整件颜色。").font(.caption).foregroundStyle(.secondary) }
                ColorPicker(slot==nil ? "家具综合色" : "此分组颜色",selection:Binding(get:{ Color(UIColor.referenceHex(targetColor?.hex ?? "#FFFFFF")) },set:{ color in
                    var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
                    guard UIColor(color).getRed(&r,green:&g,blue:&b,alpha:&a) else { return }
                    set(FurnitureSurfaceColor(hex:String(format:"#%02X%02X%02X",Int((r*255).rounded()),Int((g*255).rounded()),Int((b*255).rounded()))))
                }),supportsOpacity:false)
                HStack {
                    Button("从房间参考取色") { picking=true }
                    if let slot {
                        Button("恢复此分组颜色") { changePart(slot,nil) }.disabled(!partColors.contains { $0.id==slot.id })
                    } else {
                        Button("清除全部配色") { clearAll() }.disabled(value==nil && partColors.isEmpty)
                    }
                }.buttonStyle(.bordered)
                if let targetColor { Text("当前覆盖颜色："+targetColor.hex).font(.caption) }
                else { Text("保留原模型颜色；上方色块仅为未设置时的选色起点").font(.caption).foregroundStyle(.secondary) }
                if slots.count<=1 { Text("此模型只有一个或没有可用材质分组，无法分别选择椅腿、软垫等部位。").font(.caption).foregroundStyle(.secondary) }
                if missing>0 { Text("\(missing) 条配色未匹配当前原模型，已跳过，不会套用到其他分组。可选整件家具清除全部配色。").font(.caption).foregroundStyle(.orange) }
                Text("分组来自模型节点与材质，最多列出 128 组，不自动识别部件。分组颜色优先于整件综合色；恢复分组后使用整件颜色或原色。裁掉的分组可能暂不可见。颜色与原纹理相乘，深色纹理可能偏暗。可撤销，保存摆放后保留，独立 USDZ 仍为原模型。").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,8)
        }.onAppear {
            if startPicking,!didStart { didStart=true;expanded=true;picking=true }
            #if DEBUG
            if CommandLine.arguments.contains("--furniture-batch-probe") || CommandLine.arguments.contains("--precision-tools-probe") { expanded=true }
            #endif
        }.sheet(isPresented:$picking) { ReferenceColorPicker(sources:sources) { set(FurnitureSurfaceColor(hex:$0)) } }
    }
    private func set(_ color:FurnitureSurfaceColor) { if let slot { changePart(slot,color) } else if selected.isEmpty { change(color) } }
}

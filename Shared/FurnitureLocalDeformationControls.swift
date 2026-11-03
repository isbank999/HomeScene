import SwiftUI

struct FurnitureLocalDeformationControls:View {
    @Binding var options:FurnitureMeshCleanup
    @Binding var brush:FurnitureLocalDeformation
    @Binding var showRange:Bool
    let report:FurnitureDeformationReport?
    let preview:()->Void
    @State private var expanded=false
    @State private var editingIndex:Int?
    private var strokes:[FurnitureLocalDeformation] { options.localDeformations ?? [] }
    var body:some View {
        DisclosureGroup("局部修形 · 柔和推拉（可选）",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:10) {
                Text("先选范围，再少量推拉并查看三维。可编辑已保存的单次记录；原模型继续保留。").font(.caption).foregroundStyle(.secondary)
                Toggle("显示修形范围 / 拖动中心点",isOn:$showRange)
                HStack {
                    Button("选上部") { brush.center=[0.5,0.8,0.5] }
                    Button("选中部") { brush.center=[0.5,0.5,0.5] }
                    Button("选下部") { brush.center=[0.5,0.2,0.5] }
                }.buttonStyle(.bordered)
                ForEach(0..<3,id:\.self) { axis in
                    HStack { Text(["中心 X · 左右","中心 Y · 上下","中心 Z · 前后"][axis]);Slider(value:Binding(get:{ brush.center[axis] },set:{ brush.center[axis]=$0 }),in:0...1);Text(String(format:"%.0f%%",brush.center[axis]*100)).monospacedDigit().frame(width:64).lineLimit(1).minimumScaleFactor(0.8) }
                }
                HStack { Text("影响半径");Slider(value:$brush.radiusRatio,in:0.02...0.5);Text(String(format:"%.0f%%",brush.radiusRatio*100)).monospacedDigit().frame(width:64).lineLimit(1).minimumScaleFactor(0.8) }
                HStack {
                    Text("推拉方向");Spacer()
                    Picker("推拉方向",selection:$brush.axis) { Text("左右 X").tag(0);Text("上下 Y").tag(1);Text("前后 Z").tag(2) }.labelsHidden()
                }
                HStack { Text("推拉量");Slider(value:$brush.strength,in:-0.2...0.2);Text(String(format:"%+.0f%%",brush.strength*100)).monospacedDigit().frame(width:64).lineLimit(1).minimumScaleFactor(0.8) }
                Text("半径按原模型最长边计算，推拉量按半径计算，最多 ±20%。紫圈可透过模型显示，不表示命中实际表面；拖中心点只沿当前视平面移动，深度可用滑块调整。范围变化不会自动修改模型。").font(.caption).foregroundStyle(.secondary)
                if let editingIndex {
                    Text("正在修改第 \(editingIndex+1) 次；点击更新后才应用").font(.caption).foregroundStyle(.purple)
                    HStack {
                        Button("更新这次推拉并预览") { apply(FurnitureDeformationEdits.replacing(editingIndex,with:brush,in:options)) }
                            .disabled(!brush.isValid || !options.isValid)
                        Button("改为新增") { self.editingIndex=nil }
                    }.buttonStyle(.borderedProminent)
                } else {
                    Button("添加本次推拉并预览") { apply(FurnitureDeformationEdits.adding(brush,to:options)) }
                        .buttonStyle(.borderedProminent).disabled(!brush.isValid || abs(brush.strength)<0.00001 || strokes.count>=8 || !options.isValid)
                }
                Text("已记录 \(strokes.count) / 8 次 · 按顺序处理 · 可用上方撤销／重做").font(.caption)
                ForEach(Array(strokes.enumerated()),id:\.offset) { index,stroke in
                    VStack(alignment:.leading,spacing:6) {
                        Text(String(format:"第 %d 次 · %@ · %+.0f%% · 半径 %.0f%%",index+1,["左右 X","上下 Y","前后 Z"][stroke.axis],stroke.strength*100,stroke.radiusRatio*100)).font(.caption)
                        HStack {
                            Button("编辑") { brush=stroke;editingIndex=index;showRange=true }
                            Button("上移") { apply(FurnitureDeformationEdits.moving(index,by:-1,in:options)) }.disabled(index==0)
                            Button("下移") { apply(FurnitureDeformationEdits.moving(index,by:1,in:options)) }.disabled(index==strokes.count-1)
                            Button("删除",role:.destructive) { apply(FurnitureDeformationEdits.removing(index,from:options)) }
                        }.buttonStyle(.bordered)
                    }
                }
                if let report { Text(report.summary).font(.caption).foregroundStyle(.secondary) }
                Button("清除全部局部修形并预览") { var next=options;next.localDeformations=nil;apply(next) }.buttonStyle(.bordered).disabled(strokes.isEmpty)
                Text("删除或调序会从原模型重算，后续范围可能随效果变化；调整可撤销，保存摆放后保留。低面数模型可能缺少顶点，不会自动补细节。独立 USDZ 始终为原模型。").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,8)
        }.onChange(of:options.localDeformations) { _,_ in editingIndex=nil }
        .onAppear {
            #if DEBUG
            if CommandLine.arguments.contains("--furniture-batch-probe") || CommandLine.arguments.contains("--precision-tools-probe") { expanded=true }
            #endif
        }
    }
    private func apply(_ next:FurnitureMeshCleanup?) { guard let next,next.isValid else { return };editingIndex=nil;options=next;preview() }
}

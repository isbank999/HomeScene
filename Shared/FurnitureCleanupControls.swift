import SwiftUI

struct FurnitureCleanupControls:View {
    @Binding var options:FurnitureMeshCleanup
    let applied:FurnitureMeshCleanup?
    let report:FurnitureCleanupReport?
    @Binding var comparing:Bool
    let preview:()->Void
    let reset:()->Void
    private let levels:[Double]=[0,0.0005,0.002,0.005]
    @State private var expanded=false
    var body:some View {
        DisclosureGroup("背景与碎片清理（可选）",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:12) {
                Text("先限定保留范围，再预览。0%～100% 表示保留整个方向；每次少裁一点，检查桌腿、把手等细节是否保留。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("可在上方开启“显示裁切范围框 / 拖动调整”，直接拖动三维预览中的六个面手柄；百分比会同步更新，点“预览清理”后才处理模型。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(0..<3,id:\.self) { axis in
                    HStack {
                        Text(["左右 X","上下 Y","前后 Z"][axis]).frame(minWidth:56,alignment:.leading)
                        TextField("起点",value:percent(axis,upper:false),format:.number).textFieldStyle(.roundedBorder)
                        Text("% ～")
                        TextField("终点",value:percent(axis,upper:true),format:.number).textFieldStyle(.roundedBorder)
                        Text("%")
                    }
                }
                Text("范围按原家具模型的外框计算，先裁切，再应用扶正和摆放；不会自动重新居中或贴地。").font(.caption).foregroundStyle(.secondary)
                Text("清理预览成功后，上方显示净尺寸，平面橙框与家具取景使用清理后的外框。原等比宽度输入仍按清理前尺寸；需要重新摆放时，可主动点“按净尺寸适配原占位”。").font(.caption).foregroundStyle(.secondary)
                Picker("去除零散碎片",selection:$options.minimumIslandAreaRatio) {
                    Text("关闭").tag(0.0)
                    Text("仅极小碎片").tag(0.0005)
                    Text("小碎片").tag(0.002)
                    Text("更多小碎片").tag(0.005)
                    if !levels.contains(options.minimumIslandAreaRatio) { Text("导入的自定义强度").tag(options.minimumIslandAreaRatio) }
                }
                Text("按连通片表面积筛选，无法识别哪些是家具部件。先从“仅极小碎片”试起；较强档可能去掉细小部件。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("边界检查与补面")
                    Spacer()
                    Picker("边界检查与补面",selection:$options.boundaryMode) {
                        Text("关闭").tag(FurnitureBoundaryMode?.none)
                        ForEach(FurnitureBoundaryMode.allCases,id:\.self) { mode in Text(mode.title).tag(Optional(mode)) }
                    }.labelsHidden()
                }
                Text("默认关闭。“仅检查”不补面；小平面洞模式只补近乎共面的微小闭环，不封普通开口或整个裁切口。边界也可能是家具原有开口，请预览对比再保存。补面沿用边缘材质与纹理，不能还原缺失的实物细节。")
                    .font(.caption).foregroundStyle(.secondary)
                if !options.isValid { Text("请填 0～100%，每个方向至少保留 1% 的范围。").font(.caption).foregroundStyle(.red) }
                HStack {
                    Button("预览清理") { preview() }.disabled(!options.isValid)
                    Button("清除全部网格处理（含局部修形）") { reset() }
                }.buttonStyle(.bordered)
                if options != (applied ?? FurnitureMeshCleanup()) { Text("清理／修形参数尚未预览。点“预览清理”后检查三维结果，满意后再保存摆放。").font(.caption).foregroundStyle(.orange) }
                Toggle("对比清理前模型",isOn:$comparing).disabled(applied == nil)
                if let report,!comparing { Text(report.summary).font(.caption).foregroundStyle(.secondary) }
                if let boundary=report?.boundary,!comparing { Text(boundary.summary).font(.caption).foregroundStyle(.secondary) }
                Text("点“保存摆放”才保留房间中的清理／补面／局部修形效果；放弃会丢弃本次修改。独立草稿查看和 USDZ 分享始终显示原模型，清理设置随全屋项目传输。边界与局部修形使用新版全屋包，接收端需更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,8)
        }.onAppear {
            #if DEBUG
            if CommandLine.arguments.contains("--boundary-repair-probe") { expanded=true }
            #endif
        }
    }
    private func percent(_ axis:Int,upper:Bool)->Binding<Double> {
        Binding(get:{ (upper ? options.upper[axis] : options.lower[axis])*100 },set:{ number in
            guard number.isFinite else { return }
            if upper { options.upper[axis]=number/100 } else { options.lower[axis]=number/100 }
        })
    }
}

import SwiftUI

struct FurnitureNetSizeControls:View {
    let geometry:FurnitureVisibleGeometry?
    let pending:Bool
    let comparing:Bool
    let ready:Bool
    let canFit:Bool
    let fit:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("清理后净尺寸").font(.headline)
            if let geometry,!comparing {
                Text(String(format:"显示外框 · 宽 × 高 × 深：%.3f × %.3f × %.3f m",geometry.dimensions[0],geometry.dimensions[1],geometry.dimensions[2]))
                    .font(.callout).monospacedDigit()
            } else {
                Text(comparing ? "请退出对比以查看清理后的尺寸。" : (ready ? "当前结果没有可用的三维外框，保留现有摆放。" : "正在读取清理后的显示外框…"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if pending { Text("新范围尚未预览；尺寸对应上次已预览的结果。").font(.caption).foregroundStyle(.orange) }
            Button("按净尺寸适配原占位") { fit() }
                .buttonStyle(.bordered).disabled(!ready || pending || comparing || !canFit)
            Text("等比缩放清理后的外框，水平居中并落到原占位底面，朝向回到原占位。只有点击才调整，可撤销／取消。原占位来自扫描估算，净尺寸是模型显示外框，均非实物测量。")
                .font(.caption).foregroundStyle(.secondary)
            if ready,!pending,!comparing,geometry != nil,!canFit {
                Text("当前尺寸或比例超出可适配范围，保留现有摆放。").font(.caption).foregroundStyle(.orange)
            }
        }.padding(12).background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
    }
}

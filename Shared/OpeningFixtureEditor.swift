import SwiftUI

/// These controls edit the enclosing opening draft. Applying the draft remains a
/// single operation so dimensions and appearance share the existing undo step.
struct OpeningFixtureFields:View {
    let opening:ManualPlanOpening
    @Binding var fixture:OpeningFixture?

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Picker("款式",selection:styleSelection) {
                Text(opening.kind == .window ? "默认窗框与玻璃":"仅保留洞口").tag(Optional<OpeningFixtureStyle>.none)
                ForEach(OpeningFixtureStyle.styles(for:opening.kind),id:\.self) { style in
                    Text(style.title).tag(Optional(style))
                }
            }
            if let current=fixture {
                Picker("框／门扇颜色",selection:paletteSelection) {
                    ForEach([OpeningFixturePalette.white,.dark,.wood],id:\.self) { palette in
                        Text(palette.title).tag(palette)
                    }
                }
                if current.style == .doorPanel {
                    HStack {
                        Text("开门角度")
                        Slider(value:angleSelection,in: -110...110,step:1)
                            .accessibilityLabel("开门角度")
                        Text(String(format:"%.0f°",current.doorAngle)).monospacedDigit().frame(minWidth:48,alignment:.trailing)
                        Stepper("开门角度",value:angleSelection,in: -110...110,step:1).labelsHidden()
                    }
                    Text("角度改变预览中的门扇位置；也可选择仅保留洞口。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if current.style == .windowSill {
                    HStack {
                        Text("窗台板向室内伸出")
                        Slider(value:projectionSelection,in:0.05...1.2,step:0.01)
                            .accessibilityLabel("窗台板伸出距离，米")
                        Text(String(format:"%.2f m",current.projection)).monospacedDigit().frame(minWidth:62,alignment:.trailing)
                        Stepper("窗台板伸出距离",value:projectionSelection,in:0.05...1.2,step:0.01).labelsHidden()
                    }
                    Text("窗台离地至少 0.15 m。板面向室内伸出；飘窗的凹凸外形请在房间轮廓中调整。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !current.isValid(for:opening) {
                    Text(current.style == .windowSill && opening.sill<0.15 ? "请将窗台离地调整为至少 0.15 m，再应用。":"当前洞口尺寸不适合此款式，请调整尺寸或选择默认样式。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Text("选好后点“应用门窗参数”，款式与尺寸一起应用，可撤销。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var styleSelection:Binding<OpeningFixtureStyle?> {
        Binding(get:{ fixture?.style },set:{ style in
            guard let style else { fixture=nil;return }
            var next=fixture ?? OpeningFixture(style:style)
            next.style=style
            fixture=next
        })
    }
    private var paletteSelection:Binding<OpeningFixturePalette> {
        Binding(get:{ fixture?.palette ?? .white },set:{ palette in
            guard var next=fixture else { return };next.palette=palette;fixture=next
        })
    }
    private var angleSelection:Binding<Double> {
        Binding(get:{ min(110,max(-110,fixture?.doorAngle ?? 45)) },set:{ angle in
            guard var next=fixture else { return };next.doorAngle=angle;fixture=next
        })
    }
    private var projectionSelection:Binding<Double> {
        Binding(get:{ min(1.2,max(0.05,fixture?.projection ?? 0.3)) },set:{ projection in
            guard var next=fixture else { return };next.projection=projection;fixture=next
        })
    }
}

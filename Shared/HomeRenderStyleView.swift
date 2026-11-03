import SwiftUI

struct HomeRenderStyleScreen:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    @State private var style:SceneRenderStyle
    @State private var lighting:ScenePresentationLighting
    @State private var exporting=false
    @State private var ready=false
    @State private var discard=false
    @State private var cutaway=false
    private let initialLighting:ScenePresentationLighting
    private let initial:SceneRenderStyle
    private let revision:Int
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,scene:SceneStore) {
        self.project=project;self.scene=scene;initial=project.document.renderStyle ?? .original;revision=project.document.revision
        _style=State(initialValue:initial)
        initialLighting=project.document.presentationLighting ?? .original;_lighting=State(initialValue:initialLighting)
    }
    private var changed:Bool { style != initial || lighting != initialLighting }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Picker("显示风格",selection:$style) {
                        ForEach(SceneRenderStyle.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.menu)
                    Picker("展示光线",selection:$lighting) { ForEach(ScenePresentationLighting.allCases,id:\.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                    if !exporting { SceneModelPreview(scene:scene,points:scene.document.points.filter { $0.positionNeedsReview != true },appearance:project.displayAppearance(for:scene.document),onReady:{ ready=$0 },furniture:project.furnitureItems(for:scene.document),renderStyle:style,cutawayWalls:cutaway,presentationLighting:lighting) }
                    Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutaway)
                    Text("仅影响当前预览。旋转时墙面随视角隐藏；复杂凹形房间可关闭查看完整模型。").font(.caption).foregroundStyle(.secondary)
                    Text(style.explanation)
                    Text("选择预设并转动查看；取消保留原设置，保存后用于主场景与全屋展示。颜色／家具编辑页采用中性展示。")
                    Button("导出当前预览的展示图") { exporting=true }.buttonStyle(.bordered).disabled(!ready)
                    Text("日夜是艺术色调与环境光预设，不按时钟自动切换，也不切换实体灯。真实灯仍按设备状态显示；平涂和分段明暗保留各自造型光。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("分段明暗使用固定方向的造型光，不模拟实体灯。透明与特殊材质保持原样；含这些材质的网格不描边。描边可能在硬边或破损网格处出现接缝，可切回无描边预设。没有纹理的占位仍需配色或实物模型。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("展示设置随全屋项目导出／扫码传输，日夜设置需要接收端也使用新版；单房间包保留原扫描和场景外观。此预览不控制实体设备。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error=project.error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("风格与日夜展示")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { if changed { discard=true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("保存展示设置") { if project.savePresentation(style:style,lighting:lighting,expectedRevision:revision) { dismiss() } }.disabled(!ready || project.document.revision != revision) }
            }
            .confirmationDialog("放弃这次风格调整？",isPresented:$discard,titleVisibility:.visible) {
                Button("放弃调整",role:.destructive) { dismiss() };Button("继续预览",role:.cancel) {}
            }
        }.interactiveDismissDisabled(changed)
        .sheet(isPresented:$exporting) { SceneShowcaseScreen(scene:scene,project:project,style:style,lighting:lighting) }
        .onAppear {
            #if DEBUG
            if CommandLine.arguments.contains("--wall-cutaway-probe") { cutaway=true }
            if let i=CommandLine.arguments.firstIndex(of:"--showcase-lighting"),CommandLine.arguments.indices.contains(i+1),let value=ScenePresentationLighting(rawValue:CommandLine.arguments[i+1]) { lighting=value }
            #endif
        }
        .onChange(of:style) { _,_ in ready=false }
        .onChange(of:lighting) { _,_ in ready=false }
    }
}

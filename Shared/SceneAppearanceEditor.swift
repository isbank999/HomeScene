import SwiftUI
import UIKit

struct SceneAppearanceEditor: View {
    @ObservedObject var scene: SceneStore
    let objectID: UUID
    var project:WholeHomeStore?=nil
    var roomID:UUID?=nil
    var startWithReferenceColor=false
    @Environment(\.dismiss) private var dismiss
    @State private var hex = "#E5E1D8"
    @State private var preset = SceneMaterialPreset.original
    @State private var roughness = 0.65
    @State private var metallic = 0.0
    @State private var pattern:SceneSurfacePattern?
    @State private var repeatMeters=0.3
    @State private var rotationDegrees=0.0
    @State private var initialized = false
    @State private var expectedRevision:String?
    @State private var pickingReference = false
    @State private var previewReady=false
    @State private var cutawayWalls=true
    private var object:SceneObject? { scene.document.catalog?.objects.first { $0.id==objectID } }
    private var supportsTexture:Bool { object?.kind == .wall || object?.kind == .floor }
    private var override:SceneObjectAppearance {
        SceneObjectAppearance(objectID:objectID,tintHex:hex,material:preset,roughness:roughness,metallic:metallic,
            texture:supportsTexture ? pattern.map { SceneSurfaceTexture(pattern:$0,repeatMeters:repeatMeters,rotationDegrees:rotationDegrees) }:nil)
    }
    private var previewLayer: SceneAppearanceLayer? {
        guard override.isValid,let catalog=scene.document.catalog else { return scene.document.appearance }
        var layer=scene.document.appearance ?? SceneAppearanceLayer(sceneID:scene.document.id,scanDigest:catalog.scanDigest)
        layer.overrides.removeAll { $0.objectID==objectID };layer.overrides.append(override)
        return layer
    }
    private var colorBinding:Binding<Color> {
        Binding(get:{ Color(UIColor.referenceHex(hex)) },set:{ color in
            var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
            guard UIColor(color).getRed(&r,green:&g,blue:&b,alpha:&a) else { return }
            hex=String(format:"#%02X%02X%02X",Int((r*255).rounded()),Int((g*255).rounded()),Int((b*255).rounded()))
        })
    }
    var body:some View {
        VStack(spacing:0) {
            if !pickingReference,initialized {
                SceneModelPreview(scene:scene,points:scene.document.points,appearance:previewLayer,onReady:{ previewReady=$0 },
                    doorsAsOpenings:object?.kind != .door,furniture:project?.furnitureItems(for:scene.document) ?? [],
                    renderStyle:project?.document.renderStyle ?? .original,cutawayWalls:cutawayWalls)
            }
            Form {
                Section("颜色与质感") {
                    Text("先预览，点保存后生效；返回即放弃本次调整。照片取色只采用颜色，不会改变纹理、形状和设备位置。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("从对象参考取色") { pickingReference=true }
                    ColorPicker("颜色",selection:colorBinding,supportsOpacity:false)
                    TextField("颜色 #RRGGBB",text:$hex).textFieldStyle(.roundedBorder)
                    Picker("基础质感",selection:$preset) {
                        ForEach(SceneMaterialPreset.all,id:\.self) { Text($0.title).tag($0) }
                    }
                    Button("采用此质感的默认颜色与参数") {
                        hex=preset.tint;roughness=preset.roughness;metallic=preset == .metal ? 1:0
                    }
                    Text("粗糙度 \(roughness,specifier:"%.2f")");Slider(value:$roughness,in:0...1)
                    Text("金属度 \(metallic,specifier:"%.2f")");Slider(value:$metallic,in:0...1)
                }
                if supportsTexture {
                    Section("表面图案（可选）") {
                        Picker("图案",selection:$pattern) {
                            Text("无图案").tag(SceneSurfacePattern?.none)
                            ForEach(SceneSurfacePattern.allCases,id:\.self) { Text($0.title).tag(Optional($0)) }
                        }
                        if pattern != nil {
                            Text("重复尺寸 \(repeatMeters,specifier:"%.2f") 米")
                            Slider(value:$repeatMeters,in:0.05...2,step:0.01)
                            HStack {
                                Text("重复尺寸（米）")
                                TextField("0.30",value:$repeatMeters,format:.number.precision(.fractionLength(2))).textFieldStyle(.roundedBorder)
                            }
                            Text("方向 \(rotationDegrees,specifier:"%.0f")°")
                            Slider(value:$rotationDegrees,in:-180...180,step:1)
                            HStack { Button("方向 0°") { rotationDegrees=0 };Button("方向 90°") { rotationDegrees=90 } }.buttonStyle(.bordered)
                        }
                        Text("本机生成的重复图案，叠加所选颜色。尺寸控制一格图案的宽度，木纹一格含两条木板；它不代表实物识别或照片贴图。复杂或无法对应的表面会提示并保留原样。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("看清内部 · 自动隐藏近侧墙",isOn:$cutawayWalls)
                    if !override.isValid { Text("请检查颜色与图案参数：颜色为 #RRGGBB，重复尺寸 0.05–5 米，方向 −180–180°。").foregroundStyle(.red) }
                    Button("保存此外观") { if scene.saveAppearanceDraft(override,objectID:objectID,expectedRevision:expectedRevision) { dismiss() } }
                        .disabled(!initialized || !previewReady || !override.isValid)
                    Button("恢复原始扫描外观") { if scene.saveAppearanceDraft(nil,objectID:objectID,expectedRevision:expectedRevision) { dismiss() } }.disabled(!initialized)
                    Text("保存只更新此外观记录，原始 USDZ 保留。全屋房间页编辑的是项目快照；首页编辑当前房间后，可在全屋项目中更新该快照再导出全屋包。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error=scene.error { Text(error).foregroundStyle(.red) }
            }
        }.navigationTitle("颜色、材质与纹理")
        .sheet(isPresented:$pickingReference) {
            ReferenceColorPicker(sources:ReferenceColorSource.sources(scene:scene,project:project,roomID:roomID,objectID:objectID)) { hex=$0 }
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard !initialized else { return }
            expectedRevision=scene.rescanRevision
            if let saved=scene.document.appearanceForObject(objectID) {
                preset=saved.material ?? .original;hex=saved.tintHex ?? preset.tint
                roughness=saved.roughness ?? preset.roughness;metallic=saved.metallic ?? (preset == .metal ? 1:0)
                pattern=saved.texture?.pattern;repeatMeters=saved.texture?.repeatMeters ?? 0.3;rotationDegrees=saved.texture?.rotationDegrees ?? 0
            }
            initialized=true
            if startWithReferenceColor { pickingReference=true }
        }
    }
}

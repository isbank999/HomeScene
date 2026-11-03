import Foundation
import RealityKit
#if canImport(UIKit)
import UIKit
typealias SceneRenderColor=UIColor
#else
import AppKit
typealias SceneRenderColor=NSColor
#endif

enum SceneRenderStyle:String,Codable,CaseIterable {
    case original,softCartoon,flatCartoon,toonShaded,toonOutlined
    var title:String { switch self { case .original:return "原有材质";case .softCartoon:return "实景 · 轻美化";case .flatCartoon:return "轻卡通 · 平涂";case .toonShaded:return "卡通 · 立体柔光";case .toonOutlined:return "卡通 · 柔光描边" } }
    var usesToonShader:Bool { self == .toonShaded || self == .toonOutlined }
    var explanation:String {
        switch self {
        case .original:return "使用模型原有材质和光照。"
        case .softCartoon:return "保留实物颜色、照片纹理与金属材质，只轻调表面质感；不描边、不使用分段明暗。"
        case .flatCartoon:return "使用平涂颜色，弱化立体光照，保留基础颜色纹理。"
        case .toonShaded:return "柔和明暗突出形体，保留实景参考配色和基础纹理。"
        case .toonOutlined:return "立体明暗配合深色轮廓线，保留基础配色。"
        }
    }
}

/// The default view is a scan-preserving miniature, not a procedural cartoon.
/// Existing replacement drafts remain in the project and in the advanced tools.
enum SceneRealityPresentation {
    static let style:SceneRenderStyle = .softCartoon
    static let lighting:ScenePresentationLighting = .original
    static let artisticIntensity:Float=0.45
    static let materialEnhancement:Float=0.60
    static func furniture(_ items:[FurnitureRenderItem],preserveSolidScan:Bool)->[FurnitureRenderItem] {
        // Only explicitly added objects supplement this raw-scan view. An old
        // replacement must not hide the captured furniture in the default view.
        // Older RoomPlan exports may contain walls only. Keep their saved,
        // approximate furniture rather than silently presenting an empty room.
        preserveSolidScan ? items.filter { $0.addedObject != nil }:items
    }
}

/// Value-copy materials: keep base-color textures/alpha and never change cached resources.
@MainActor enum SceneStyleMaterials {
    static func softened(_ color:SceneRenderColor)->SceneRenderColor {
        var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=1
        #if canImport(UIKit)
        guard color.getRed(&r,green:&g,blue:&b,alpha:&a) else { return color }
        #else
        guard let rgb=color.usingColorSpace(.deviceRGB) else { return color }
        rgb.getRed(&r,green:&g,blue:&b,alpha:&a)
        #endif
        let l=r*0.2126+g*0.7152+b*0.0722
        func channel(_ c:CGFloat)->CGFloat { min(1,max(0,(c*0.85+l*0.15)*0.92+0.08)) }
        return SceneRenderColor(red:channel(r),green:channel(g),blue:channel(b),alpha:a)
    }
    static func apply(_ style:SceneRenderStyle,to originals:[any Material],lighting:ScenePresentationLighting = .original)->[any Material] {
        let materials=lighting.apply(to:originals)
        guard style != .original else { return materials }
        return materials.map { material in
            if style == .toonShaded || style == .toonOutlined { return SceneToonMaterials.convert(material,softLighting:lighting == .day).material }
            if style == .flatCartoon {
                // Convert standard opaque materials only. Keep textures and leave transparency semantics intact.
                if let pbr=material as? PhysicallyBasedMaterial,case .opaque=pbr.blending {
                    var flat=UnlitMaterial();flat.color = .init(tint:softened(pbr.baseColor.tint),texture:pbr.baseColor.texture)
                    if #available(iOS 18,macOS 15,macCatalyst 18,*) {
                        flat.textureCoordinateTransform=pbr.textureCoordinateTransform;flat.faceCulling=pbr.faceCulling
                    } else if pbr.baseColor.texture != nil { return material }
                    return flat
                }
                if let simple=material as? SimpleMaterial,simple.color.tint.cgColor.alpha>=0.999,simple.color.texture==nil {
                    var flat=UnlitMaterial();flat.color = .init(tint:softened(simple.color.tint),texture:simple.color.texture)
                    return flat
                }
                return material
            }
            if var pbr=material as? PhysicallyBasedMaterial {
                // The photo may contain a painting or patterned upholstery.
                // Keep every source colour/texture and the authored metalness.
                if pbr.roughness.texture == nil {
                    let amount=SceneRealityPresentation.artisticIntensity*SceneRealityPresentation.materialEnhancement
                    let source=pbr.roughness.scale
                    pbr.roughness.scale=source+(0.65-source)*amount
                }
                return pbr
            }
            if var simple=material as? SimpleMaterial {
                if case .float(let source)=simple.roughness {
                    let amount=SceneRealityPresentation.artisticIntensity*SceneRealityPresentation.materialEnhancement
                    simple.roughness = .float(source+(0.65-source)*amount)
                }
                return simple
            }
            // Custom shaders, unlit and special-purpose materials keep their semantics.
            return material
        }
    }
    static func apply(_ style:SceneRenderStyle,to root:Entity,lighting:ScenePresentationLighting = .original) {
        guard (style != .original || lighting != .original),!SceneToonOutlines.isOutline(root) else { return }
        if var model=root.components[ModelComponent.self] { model.materials=apply(style,to:model.materials,lighting:lighting);root.components.set(model) }
        for child in root.children { apply(style,to:child,lighting:lighting) }
    }
}

extension WholeHomeStore {
    @discardableResult func saveRenderStyle(_ style:SceneRenderStyle,expectedRevision:Int)->Bool {
        guard document.revision == expectedRevision else { error="项目已变化，请重新打开风格预览；原风格保留";return false }
        var next=document;next.renderStyle = style == .original ? nil : style
        return commit(next)
    }
}

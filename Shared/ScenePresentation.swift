import Foundation
import RealityKit

/// Artistic display presets. They do not issue device commands or infer the time of day.
enum ScenePresentationLighting:String,Codable,CaseIterable {
    case original,day,night
    var title:String {
        switch self { case .original:return "中性展示";case .day:return "明亮日景";case .night:return "静谧夜景" }
    }
    var background:[Double] {
        switch self { case .original:return [0.333,0.333,0.333];case .day:return [0.952,0.937,0.909];case .night:return [0.035,0.055,0.105] }
    }
    var intensityExponent:Float { switch self { case .original:return 0;case .day:return 0.15;case .night:return -0.25 } }
    var multipliers:[Double] {
        switch self { case .original:return [1,1,1];case .day:return [1.03,1.015,0.99];case .night:return [0.48,0.57,0.76] }
    }
    var color:SceneRenderColor {
        SceneRenderColor(red:background[0],green:background[1],blue:background[2],alpha:1)
    }
    func tint(_ color:SceneRenderColor)->SceneRenderColor {
        guard self != .original else { return color }
        var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=1
        #if canImport(UIKit)
        guard color.getRed(&r,green:&g,blue:&b,alpha:&a) else { return color }
        #else
        guard let rgb=color.usingColorSpace(.deviceRGB) else { return color }
        rgb.getRed(&r,green:&g,blue:&b,alpha:&a)
        #endif
        return SceneRenderColor(red:min(1,r*multipliers[0]),green:min(1,g*multipliers[1]),blue:min(1,b*multipliers[2]),alpha:a)
    }
    @MainActor func apply(to materials:[any Material])->[any Material] {
        guard self != .original else { return materials }
        return materials.map { material in
            // Keep glass, emissive surfaces, authored unlit and special shaders intact.
            guard SceneToonMaterials.isEligible(material) else { return material }
            if var value=material as? PhysicallyBasedMaterial { value.baseColor.tint=tint(value.baseColor.tint);return value }
            if var value=material as? SimpleMaterial { value.color.tint=tint(value.color.tint);return value }
            return material
        }
    }
}

/// A transient camera value used for export. It is never a furniture or room pose.
struct ViewerCameraPose:Equatable {
    let center:[Double]
    let distance:Double
    let yaw:Double
    let pitch:Double
    var isValid:Bool {
        center.count==3 && center.allSatisfy { $0.isFinite && abs($0)<=10000 }
        && distance.isFinite && (0.5...100).contains(distance)
        && yaw.isFinite && abs(yaw)<=1_000_000 && pitch.isFinite && (0.05...1.5).contains(pitch)
    }
    func angled(yaw:Double,pitch:Double)->Self { .init(center:center,distance:distance,yaw:yaw,pitch:pitch) }
}

extension WholeHomeStore {
    @discardableResult func savePresentation(style:SceneRenderStyle,lighting:ScenePresentationLighting,expectedRevision:Int)->Bool {
        guard document.revision==expectedRevision else { error="项目已变化，请重新打开展示设置；原设置保留";return false }
        var next=document;next.renderStyle=style == .original ? nil:style
        next.presentationLighting=lighting == .original ? nil:lighting
        return commit(next)
    }
}

import Foundation
import RealityKit

/// Viewer-owned studio lights. They are not HomeKit accessories or simulated room lamps.
@MainActor enum HomeMiniatureStudio {
    static let ambientExponent:Float = -0.6
    static let fixtureLightBudget=6
    /// The USDZ may contain Blender's render lights. Remove only their light
    /// components on the loaded display copy, before adding managed fixtures.
    /// Otherwise hidden authored lights can occupy the dynamic-light budget.
    @discardableResult static func removeAuthoredLights(from root:Entity)->Int {
        var count=0
        if root.components[DirectionalLightComponent.self] != nil { root.components.remove(DirectionalLightComponent.self);count+=1 }
        if root.components[PointLightComponent.self] != nil { root.components.remove(PointLightComponent.self);count+=1 }
        if root.components[SpotLightComponent.self] != nil { root.components.remove(SpotLightComponent.self);count+=1 }
        root.components.remove(DirectionalLightComponent.Shadow.self)
        root.components.remove(SpotLightComponent.Shadow.self)
        for child in root.children { count+=removeAuthoredLights(from:child) }
        return count
    }
    static func install(to parent:Entity) {
        // Fixed neutral fill keeps the home readable; only actual lamp states
        // change the local illumination. Two lights leave six for the fixtures.
        guard !parent.children.contains(where:{$0.name=="HomeScene-MiniatureStudio"}) else { return }
        let group=Entity();group.name="HomeScene-MiniatureStudio"
        let key=DirectionalLight();key.name="HomeScene-Studio-Key"
        key.light.intensity=450;key.light.color=SceneRenderColor(red:1,green:0.97,blue:0.91,alpha:1)
        key.shadow = .init(maximumDistance:25,depthBias:1)
        key.look(at:.zero,from:[-3,7,4],relativeTo:nil);group.addChild(key)
        // Keep detail visible around the miniature while retaining the key's
        // direction and contact shadows on fabric, wood and tiled surfaces.
        let directions:[SIMD3<Float>]=[[-5,3,-5]]
        for (index,direction) in directions.enumerated() {
            let fill=DirectionalLight();fill.name="HomeScene-Studio-Fill\(index)"
            fill.light.intensity=110;fill.light.color=SceneRenderColor(white:1,alpha:1)
            fill.shadow=nil
            fill.components.remove(DirectionalLightComponent.Shadow.self)
            fill.look(at:.zero,from:direction,relativeTo:nil);group.addChild(fill)
        }
        parent.addChild(group)
    }
}

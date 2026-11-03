import Foundation
import RealityKit

/// Viewer-owned studio lights. They are not HomeKit accessories or simulated room lamps.
@MainActor enum HomeMiniatureStudio {
    static func install(to parent:Entity) {
        let group=Entity();group.name="HomeScene-MiniatureStudio"
        let key=DirectionalLight();key.name="HomeScene-Studio-Key"
        key.light.intensity=1400;key.light.color=SceneRenderColor(red:1,green:0.96,blue:0.90,alpha:1)
        key.shadow = .init(maximumDistance:25,depthBias:1)
        key.look(at:.zero,from:[-3,7,4],relativeTo:nil);group.addChild(key)
        let fill=DirectionalLight();fill.name="HomeScene-Studio-Fill"
        fill.light.intensity=350;fill.light.color=SceneRenderColor(red:0.87,green:0.92,blue:1,alpha:1)
        fill.look(at:.zero,from:[4,4,-3],relativeTo:nil);group.addChild(fill)
        parent.addChild(group)
    }
}

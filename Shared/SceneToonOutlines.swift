import RealityKit

/// Viewer-owned hulls share the source mesh. GPU-only expansion preserves CPU size and placement.
@MainActor enum SceneToonOutlines {
    static let name="HomeScene-ToonOutline"
    static func isOutline(_ entity:Entity)->Bool { entity.name == name }
    static func update(_ node:Entity,style:SceneRenderStyle) {
        let existing=node.children.filter { isOutline($0) }
        guard style == .toonOutlined,let model=node.components[ModelComponent.self],!model.materials.isEmpty,
              model.materials.allSatisfy(SceneToonMaterials.isConverted) else {
            existing.forEach { $0.removeFromParent() };return
        }
        if existing.count == 1,let hull=existing.first?.components[ModelComponent.self],hull.mesh === model.mesh { return }
        existing.forEach { $0.removeFromParent() }
        // A plain hull cannot inherit per-mesh skeletal or blend-shape state.
        var ancestor:Entity?=node
        while let entity=ancestor {
            guard entity.availableAnimations.isEmpty else { return }
            ancestor=entity.parent
        }
        if #available(iOS 18,macOS 15,macCatalyst 18,*) {
            let content=model.mesh.contents
            guard content.skeletons.isEmpty else { return }
            for mesh in content.models { for part in mesh.parts {
                guard part.skeletonID == nil,part.blendShapeNames.isEmpty else { return }
            } }
        }
        guard let materials=SceneToonMaterials.outlineMaterials(for:model.materials) else { return }
        let hull=ModelEntity(mesh:model.mesh,materials:materials)
        hull.name=name
        // No CollisionComponent, InputTargetComponent, light or animation: lamp hit testing stays independent.
        node.addChild(hull)
    }
    static func apply(_ style:SceneRenderStyle,to root:Entity) {
        guard !isOutline(root) else { return }
        let children=root.children.filter { !isOutline($0) }
        update(root,style:style)
        for child in children { apply(style,to:child) }
    }
}

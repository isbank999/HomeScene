import Foundation
import RealityKit

@MainActor final class SceneMaterialRenderer {
    private var nodes: [String: Entity] = [:]
    private var originals: [String: ModelComponent] = [:]
    private var lastKey: String?
    private var lastOverrides: [SceneObjectAppearance]?
    private var lastStyle:SceneRenderStyle?
    private var lastLighting:ScenePresentationLighting?
    private var lastMissing = 0
    private var matches: [UUID: String] = [:]
    private var matchKey: String?
    private struct TexturedMesh { let source:MeshResource;let copy:MeshResource;let plane:SceneSurfacePlane }
    private var textureMeshes:[String:TexturedMesh]=[:]
    private var activeSurfacePlanes:[String:SceneSurfacePlane]=[:]
    private(set) var textureDiagnostic:String?
    func capture(_ root: Entity) {
        nodes.removeAll(); originals.removeAll();textureMeshes.removeAll();activeSurfacePlanes.removeAll();textureDiagnostic=nil
        lastKey = nil; lastOverrides = nil; lastStyle=nil;lastLighting=nil; matchKey = nil; matches.removeAll()
        func visit(_ entity: Entity) {
            guard !SceneToonOutlines.isOutline(entity) else { return }
            if let model = entity.components[ModelComponent.self] {
                let key = UUID().uuidString
                nodes[key] = entity; originals[key] = model
            }
            for child in entity.children { visit(child) }
        }
        visit(root)
    }
    func refreshOutlines(style:SceneRenderStyle) {
        for node in nodes.values { SceneToonOutlines.update(node,style:style) }
    }
    /// Doorway geometry can change after materials are applied. Re-establish UVs on
    /// that display mesh without rebuilding its material or filling in the opening.
    func refreshSurfaceMapping() {
        for (key,plane) in activeSurfacePlanes {
            guard let entity=nodes[key],var model=entity.components[ModelComponent.self] else { continue }
            if let cached=textureMeshes[key],model.mesh === cached.copy { continue }
            do { model.mesh=try mappedMesh(key:key,source:model.mesh,plane:plane);entity.components.set(model) }
            catch { textureDiagnostic="部分纹理未显示：该模型不支持平面映射；原几何已保留。" }
        }
    }
    private func mappedMesh(key:String,source:MeshResource,plane:SceneSurfacePlane)throws->MeshResource {
        if let cached=textureMeshes[key],cached.source === source,cached.plane == plane { return cached.copy }
        let copy=try SceneSurfaceMeshes.planarCopy(source,plane:plane)
        textureMeshes[key]=TexturedMesh(source:source,copy:copy,plane:plane)
        return copy
    }
    func apply(catalog: SceneObjectCatalog?, layer: SceneAppearanceLayer?, relativeTo root: Entity,style:SceneRenderStyle = .original,lighting:ScenePresentationLighting = .original) -> Int {
        let key = catalog.map { "\($0.sceneID):\($0.scanDigest):\($0.modelDigest)" } ?? "none"
        let layerKey = key + ":\(layer?.sceneID.uuidString ?? "none"):\(layer?.scanDigest ?? "none")"
        if lastKey == layerKey && lastOverrides == layer?.overrides && lastStyle == style && lastLighting==lighting { return lastMissing }
        lastKey = layerKey; lastOverrides = layer?.overrides; lastStyle=style;lastLighting=lighting; lastMissing = 0;textureDiagnostic=nil;activeSurfacePlanes.removeAll()
        // Restore materials only: doorway display geometry may have changed the mesh.
        for (key, original) in originals {
            if var model=nodes[key]?.components[ModelComponent.self] {
                model.materials=original.materials
                // A later doorway cut owns its own mesh; never replace it with a full wall.
                if let textured=textureMeshes[key],model.mesh === textured.copy { model.mesh=textured.source }
                nodes[key]?.components.set(model)
            }
        }
        defer {
            for node in nodes.values where node.components[ModelComponent.self] != nil {
                var model=node.components[ModelComponent.self]!
                model.materials=SceneStyleMaterials.apply(style,to:model.materials,lighting:lighting);node.components.set(model)
            }
        }
        guard let catalog, let layer, catalog.sceneID == layer.sceneID, catalog.scanDigest == layer.scanDigest else { return 0 }
        if matchKey != key {
            let candidates = nodes.map { key, entity in
                let matrix = entity.transformMatrix(relativeTo: root)
                return SceneRenderNode(key:key,name:entity.name,transform:(0..<4).flatMap { column in (0..<4).map { Double(matrix[column][$0]) } })
            }
            matches = SceneMaterialMatching.match(objects:catalog.objects,nodes:candidates)
            matchKey = key
        }
        var missing = 0
        for appearance in layer.overrides {
            guard let key = matches[appearance.objectID], let entity = nodes[key], var model = entity.components[ModelComponent.self] else { missing += 1; continue }
            let preset = appearance.material ?? .original
            let hex = appearance.tintHex ?? preset.tint
            let value = UInt32(hex.dropFirst(),radix:16) ?? 0xFFFFFF
            let color = SceneRenderColor(red:CGFloat((value >> 16)&255)/255,green:CGFloat((value >> 8)&255)/255,blue:CGFloat(value&255)/255,alpha:1)
            var material = PhysicallyBasedMaterial()
            material.baseColor = .init(tint:color)
            material.roughness = .init(floatLiteral:Float(appearance.roughness ?? preset.roughness))
            material.metallic = .init(floatLiteral:Float(appearance.metallic ?? (preset == .metal ? 1 : 0)))
            if let texture=appearance.texture {
                guard texture.isValid,let object=catalog.objects.first(where: { $0.id == appearance.objectID }),
                      let plane=SceneSurfacePlane.resolve(kind:object.kind,dimensions:object.dimensions),
                      entity.availableAnimations.isEmpty,!model.materials.isEmpty,model.materials.allSatisfy(SceneToonMaterials.isEligible) else {
                    missing += 1;textureDiagnostic="部分纹理未显示：仅支持普通不透明墙面与地板；原材质已保留。";continue
                }
                do {
                    model.mesh=try mappedMesh(key:key,source:model.mesh,plane:plane)
                    material.baseColor.texture=try SceneSurfaceTextures.materialTexture(texture.pattern)
                    material.textureCoordinateTransform=try plane.transform(dimensions:object.dimensions,texture:texture)
                    activeSurfacePlanes[key]=plane
                } catch {
                    // No partial material or topology update is committed on failure.
                    missing += 1;textureDiagnostic="部分纹理未显示：该模型不支持平面映射；原材质已保留。";continue
                }
            }
            model.materials = model.materials.map { _ in material }
            entity.components.set(model)
        }
        lastMissing = missing
        return missing
    }
}

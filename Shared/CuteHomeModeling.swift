import Foundation

/// A local, automatic starting point for a clean cartoon room. The scan supplies
/// approximate sizes and positions; saved furniture and the scan remain intact.
struct CuteHomePlan {
    let selections:[FurnitureQuickModelSelection]
    let skippedCount:Int
    let existingCount:Int

    /// V1.3 primary entry: no category-to-template substitution, including for
    /// legacy structural scans. Explicit standard-model tools stay separate.
    static func preservingScan(scene:SceneDocument,room:HomeRoomRecord)->Self {
        .init(selections:[],skippedCount:0,existingCount:room.furniturePlacements?.count ?? 0)
    }

    static func prepare(scene:SceneDocument,room:HomeRoomRecord)->Self {
        let scanned=scene.catalog?.objects.filter { $0.kind == .furniture } ?? []
        guard scene.captureRepresentation != .solidMesh else { return .init(selections:[],skippedCount:0,existingCount:room.furniturePlacements?.count ?? 0) }
        guard let source=try? scene.validated(),let catalog=source.catalog,let assets=source.assets,
              catalog.isValid,catalog.sceneID==source.id,catalog.modelDigest==assets.model,
              catalog.scanDigest==assets.scan,room.sceneID==source.id,room.validAddedObjects(in:source) else {
            return .init(selections:[],skippedCount:scanned.count,existingCount:0)
        }
        // A saved but hidden/unplaced model expresses an existing user choice.
        // It must not be silently replaced or put back by automatic generation.
        let saved=Set((room.furnitureModels ?? []).filter { $0.sourceScanDigest==assets.scan }.map(\.objectID))
        let placed=Set((room.furniturePlacements ?? []).filter { $0.sourceScanDigest==assets.scan }.map(\.objectID))
        let protected=saved.union(placed)
        var selections:[FurnitureQuickModelSelection]=[],skipped=0,existing=0
        for object in catalog.objects where object.kind == .furniture {
            if protected.contains(object.id) { existing += 1;continue }
            guard object.isValid,
                  let kind=FurnitureCatalogKind.suggested(for:object.category) ?? FurnitureCatalogKind(rawValue:object.category) else { skipped += 1;continue }
            let recipe=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:object.dimensions,silhouette:.soft)
            guard recipe.isValid,selections.count<100 else { skipped += 1;continue }
            selections.append(.init(objectID:object.id,recipe:recipe))
        }
        return .init(selections:selections,skippedCount:skipped,existingCount:existing)
    }
}

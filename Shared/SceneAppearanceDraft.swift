import Foundation

extension SceneStore {
    /// Protect edits from stale windows without rewriting control points or an updated room.
    @discardableResult func saveAppearanceDraft(_ appearance:SceneObjectAppearance?,objectID:UUID,expectedRevision:String?)->Bool {
        do {
            guard let expectedRevision,rescanRevision==expectedRevision,
                  document.catalog?.objects.contains(where: { $0.id==objectID }) == true,
                  appearance.map({ $0.objectID==objectID && $0.isValid }) ?? true else { throw ScenePackage.Failure.changed }
            let disk=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:directory.appendingPathComponent("scene.json"))).validated()
            let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
            guard ScanReferenceFrame.hash(try encoder.encode(disk))==expectedRevision else { throw ScenePackage.Failure.changed }
            let assets=try SceneAssetDigests(modelURL:directory.appendingPathComponent(document.modelFile),scanURL:directory.appendingPathComponent(document.modelFile+".json"))
            guard assets.model == document.assets?.model,assets.scan == document.assets?.scan else { throw ScenePackage.Failure.changed }
            var next=document
            var layer=next.appearance ?? SceneAppearanceLayer(sceneID:next.id,scanDigest:next.catalog!.scanDigest)
            layer.overrides.removeAll { $0.objectID==objectID }
            if let appearance { layer.overrides.append(appearance) }
            next.appearance=layer
            return commit(next)
        } catch { self.error="外观未保存：房间或记录已变化，请返回后重开；原场景保留";return false }
    }
}

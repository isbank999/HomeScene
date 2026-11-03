import Foundation

/// Recognizes only byte-for-byte output of this app's deterministic furniture recipes.
/// Titles, filenames, mesh names, and an `imported` flag are never provenance.
enum CatalogModelRecognition {
    /// Procedural beds are small single-entry archives. Bound hashing and candidate
    /// generation independently of the much larger user-imported model allowance.
    static let maximumRecognizedSize = 2_000_000

    /// A mismatch is deliberately ordinary: imported and precision-scanned models
    /// remain untouched. Cancellation is propagated to the caller's preview task.
    static func recognizedRecipe(record:FurnitureModelRecord,url:URL,kind:FurnitureCatalogKind?=nil)throws->FurnitureCatalogRecipe? {
        try Task.checkCancellation()
        guard record.isValid,record.imported == true,record.importOrientation == nil,
              (record.photoAppearance == nil && record.seatingAppearance == nil ? record.imageCount == 0:(0...20).contains(record.imageCount)),
              record.sourceDimensions.count == 3,
              record.sourceDimensions.allSatisfy({ $0.isFinite && (0.05...20).contains($0) }),
              url.isFileURL else { return nil }
        do {
            let values=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true,values.isSymbolicLink != true,
                  let size=values.fileSize,(4...maximumRecognizedSize).contains(size) else { return nil }
            try FurnitureModelFiles.validate(url,digest:record.digest)
            try Task.checkCancellation()
            let temporary=FileManager.default.temporaryDirectory.appendingPathComponent("CatalogRecognition-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:false)
            defer { try? FileManager.default.removeItem(at:temporary) }
            guard kind == nil || [.bed,.chair,.sofa,.table,.desk].contains(kind!) else { return nil }
            let candidates:[FurnitureCatalogRecipe]
            if let appearance=record.seatingAppearance {
                guard appearance.isValid,kind == nil || kind == appearance.kind else { return nil }
                candidates=[FurnitureCatalogRecipe(kind:appearance.kind,palette:.warmNeutral,dimensions:record.sourceDimensions,
                                                     silhouette:.soft,seatingAppearance:appearance)]
            } else if let appearance=record.photoAppearance {
                guard kind == nil || kind == .bed,appearance.isValid else { return nil }
                candidates=[FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:record.sourceDimensions,
                                                     silhouette:.soft,bedAppearance:appearance)]
            } else {
                // The shipped original/slender/soft recipes have stable archive
                // bytes. Sampled-color recipes and arbitrary imports are excluded.
                candidates=FurnitureCatalogPalette.allCases.flatMap { palette in
                    FurnitureCatalogSilhouette.allCases.map { silhouette in
                        FurnitureCatalogRecipe(kind:kind ?? .bed,palette:palette,dimensions:record.sourceDimensions,silhouette:silhouette)
                    }
                }
            }
            let target=temporary.appendingPathComponent("candidate.usdz")
            for recipe in candidates {
                try Task.checkCancellation()
                guard recipe.isValid else { continue }
                try recipe.writeUSDZ(to:target)
                if try SceneAssetDigests.hash(target) == record.digest {
                    try Task.checkCancellation()
                    // Do not return a positive result if the input changed while
                    // candidates were generated in our separate temporary folder.
                    try FurnitureModelFiles.validate(url,digest:record.digest)
                    return recipe
                }
            }
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}

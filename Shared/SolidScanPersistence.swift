import Foundation
import CryptoKit

/// A truthful sidecar when the physical scan succeeded without RoomPlan labels.
/// It contains no invented walls, furniture classes or completed measurements.
struct SolidScanSidecar: Codable, Equatable, Sendable {
    let format: String
    let version: Int
    let statistics: SolidScanStatistics
    init(statistics: SolidScanStatistics) {
        format="com.homescene.solid-scan"; version=1; self.statistics=statistics
    }
    var isValid: Bool {
        let s=statistics
        return format=="com.homescene.solid-scan" && version==1
            && (1...SolidScanSnapshot.maxChunks).contains(s.chunkCount)
            && (3...SolidScanSnapshot.maxVertices).contains(s.vertexCount)
            && (1...SolidScanSnapshot.maxTriangles).contains(s.triangleCount)
            && (0...s.triangleCount).contains(s.colouredFaceCount)
    }
    static func read(_ data: Data) throws -> Self {
        let value=try JSONDecoder().decode(Self.self,from:data)
        guard value.isValid else { throw SceneTransferError.invalidScan }
        return value
    }
}

/// Local staging only. The caller publishes the manifest through SceneStore
/// after this completes, and discards these unique assets if it is cancelled.
struct SolidScanExport: Sendable {
    let directory: URL
    let modelFile: String
    let hasSemanticRoom: Bool
    var modelURL: URL { directory.appendingPathComponent(modelFile) }
    var scanURL: URL { directory.appendingPathComponent(modelFile+".json") }

    static func prepare(snapshot: SolidScanSnapshot, semanticJSON: Data?, directory: URL,referenceFrames:[ScanReferenceFrame]=[],textureFrames:[ScanReferenceFrame]=[]) throws -> Self {
        try prepare(snapshot:snapshot,semanticJSON:semanticJSON,directory:directory,referenceFrames:referenceFrames,textureFrames:textureFrames,
                    recovery:SolidScanRecovery.prepare(snapshot:snapshot,references:referenceFrames,textures:textureFrames))
    }
    /// A new independent draft from the exact retained input. Never publishes a
    /// manifest, changes the source model, remaps lights or starts a scan.
    static func reprocess(modelURL:URL,directory:URL)throws->Self {
        guard let recovery=try SolidScanRecovery.read(modelURL:modelURL) else { throw SceneTransferError.invalidModel }
        let sidecar=modelURL.appendingPathExtension("json")
        let values=try sidecar.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true,(1...50_000_000).contains(values.fileSize ?? 0) else { throw SceneTransferError.invalidScan }
        let bytes=try Data(contentsOf:sidecar)
        if let raw=try? SolidScanSidecar.read(bytes) {
            let filter=try SolidScanDepthFilterReport.read(modelURL)
            let surfaces=try SolidScanDepthSurfaceReport.read(modelURL)
            let filtered=filter?.output ?? recovery.snapshot.statistics
            guard filter == nil || filter?.original==recovery.snapshot.statistics,
                  surfaces == nil || surfaces?.original==filtered,
                  raw.statistics==(surfaces?.output ?? filtered) else { throw SceneTransferError.invalidScan }
        } else {
            let assets=SceneAssetDigests(model:String(repeating:"0",count:64),scan:ScanReferenceFrame.hash(bytes))
            _=try SceneObjectCatalog.read(bytes,sceneID:UUID(),assets:assets)
        }
        return try prepare(snapshot:recovery.snapshot,semanticJSON:bytes,directory:directory,
            referenceFrames:recovery.references,textureFrames:recovery.textures,recovery:recovery)
    }
    private static func prepare(snapshot:SolidScanSnapshot,semanticJSON:Data?,directory:URL,referenceFrames:[ScanReferenceFrame],textureFrames:[ScanReferenceFrame],recovery:SolidScanRecovery?)throws->Self {
        let snapshot=try snapshot.validated()
        guard snapshot.statistics.triangleCount>0 else { throw SceneTransferError.invalidModel }
        try Task.checkCancellation()
        let digest=String(repeating:"0",count:64)
        var catalog:SceneObjectCatalog?
        let semantic=semanticJSON.flatMap { bytes -> Data? in
            // The same validator used by import establishes usable semantics.
            guard bytes.count<=50_000_000,
                  let raw=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any],
                  raw["doors"] is [Any],raw["windows"] is [Any],raw["openings"] is [Any] else { return nil }
            let scanDigest=SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
            let assets=SceneAssetDigests(model:digest,scan:scanDigest)
            catalog=try? SceneObjectCatalog.read(bytes,sceneID:UUID(),assets:assets)
            return catalog == nil ? nil:bytes
        }
        let result=Self(directory:directory,modelFile:"room-solid-\(UUID()).usdz",hasSemanticRoom:semantic != nil)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let photoFrames=textureFrames.isEmpty ? referenceFrames:textureFrames
            let filter=try SolidScanDepthFiltering.prepare(snapshot:snapshot,frames:photoFrames)
            let filtered=filter?.filtered ?? snapshot
            let surfaces=try SolidScanDepthReconstruction.prepare(snapshot:filtered,frames:photoFrames)
            let rendered=surfaces?.combined ?? filtered
            let partition=try catalog.flatMap { catalog -> SolidScanObjectPartition? in
                guard let base=try SolidScanObjectPartition.prepare(snapshot:rendered,catalog:catalog) else { return nil }
                let shapes=try SolidScanFurnitureMatcher.enrich(snapshot:rendered,partition:base,catalog:catalog)
                return try SolidScanPhotoMatcher.enrich(snapshot:rendered,partition:shapes,catalog:catalog,frames:referenceFrames)
            }
            var photos=try SolidScanPhotoTextures.prepare(snapshot:rendered,frames:photoFrames)
            if photos==nil,!textureFrames.isEmpty {
                photos=try SolidScanPhotoTextures.prepare(snapshot:rendered,frames:referenceFrames)
            }
            var excluded:[UUID:Set<Int>]=[:]
            if let photos { excluded=photos.faces.mapValues { values in Set(values.indices.filter { values[$0].source>=0 }) } }
            let detail=try SolidScanPhotoDetail.prepare(snapshot:rendered,frames:photoFrames,excluding:excluded)
            func reducedPhotoExport()throws {
                let reduced:SolidScanPhotoTexturePlan?
                if let photos,photos.sources.count>8 {
                    reduced=try SolidScanPhotoTextures.prepare(snapshot:rendered,frames:photoFrames,includeAdditionalViews:false)
                } else { reduced=nil }
                do { try snapshot.exportUSDZ(to:result.modelURL,partition:partition,photoTextures:reduced,recovery:recovery,depthSurfaces:surfaces,depthFilter:filter) }
                catch SolidScanMeshError.limit where reduced != nil { try snapshot.exportUSDZ(to:result.modelURL,partition:partition,recovery:recovery,depthSurfaces:surfaces,depthFilter:filter) }
                catch SolidScanMeshError.encoding where reduced != nil { try snapshot.exportUSDZ(to:result.modelURL,partition:partition,recovery:recovery,depthSurfaces:surfaces,depthFilter:filter) }
            }
            func withoutDetail()throws {
                do { try snapshot.exportUSDZ(to:result.modelURL,partition:partition,photoTextures:photos,recovery:recovery,depthSurfaces:surfaces,depthFilter:filter) }
                catch SolidScanMeshError.limit where photos != nil { try reducedPhotoExport() }
                catch SolidScanMeshError.encoding where photos != nil { try reducedPhotoExport() }
            }
            do { try snapshot.exportUSDZ(to:result.modelURL,partition:partition,photoTextures:photos,photoDetail:detail,recovery:recovery,depthSurfaces:surfaces,depthFilter:filter) }
            catch SolidScanMeshError.limit where detail != nil || photos != nil { try withoutDetail() }
            catch SolidScanMeshError.encoding where detail != nil || photos != nil { try withoutDetail() }
            try Task.checkCancellation()
            let bytes:Data
            if let semantic { bytes=semantic }
            else { bytes=try JSONEncoder().encode(SolidScanSidecar(statistics:rendered.statistics)) }
            try bytes.write(to:result.scanURL,options:.atomic)
            try Task.checkCancellation()
            return result
        } catch { result.discard();throw error }
    }
    func discard() {
        try? FileManager.default.removeItem(at:modelURL)
        try? FileManager.default.removeItem(at:scanURL)
    }
}

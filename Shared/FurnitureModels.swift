import Foundation

enum FurnitureScanIssue:String,Codable,CaseIterable {
    case shape,detail,color
    var title:String {
        switch self { case .shape:return "形状变形";case .detail:return "缺少细节";case .color:return "颜色／款式不符" }
    }
}
/// A separate, textured object model. No room-space transform is implied.
struct FurnitureModelRecord:Codable,Identifiable,Equatable {
    let id:UUID
    let objectID:UUID
    let sourceScanDigest:String
    let title:String
    let issue:FurnitureScanIssue
    let digest:String
    let sourceDimensions:[Double]
    let imageCount:Int
    let createdAt:Date
    var imported:Bool?=nil
    var importOrientation:FurnitureImportOrientation?=nil
    /// Source recipe for the app's generated, photo-referenced bed. Nil keeps
    /// legacy record encoding intact; a claim is never enough to replace a model.
    var photoAppearance:BedAppearanceRecipe?=nil
    var seatingAppearance:SeatingAppearanceRecipe?=nil
    var filename:String { id.uuidString+".usdz" }
    var isValid:Bool {
        SceneObjectCatalog.isDigest(sourceScanDigest) && SceneObjectCatalog.isDigest(digest)
        && !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && title.count <= 80
        && sourceDimensions.count == 3 && sourceDimensions.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1000 }
        && (0...10000).contains(imageCount) && createdAt.timeIntervalSince1970.isFinite
        && (photoAppearance?.isValid ?? true) && (seatingAppearance?.isValid ?? true)
        && (photoAppearance == nil || seatingAppearance == nil)
    }
    func matches(_ document:SceneDocument)->Bool {
        document.assets?.scan == sourceScanDigest && document.catalog?.objects.contains { $0.id == objectID && $0.kind == .furniture } == true
    }
}
enum FurnitureModelFiles {
    static let maximumSize=100_000_000
    static func validate(_ url:URL,digest:String?=nil)throws {
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,let size=values.fileSize,(4...maximumSize).contains(size) else { throw ScenePackage.Failure.invalid }
        let file=try FileHandle(forReadingFrom:url);defer { try? file.close() }
        guard try file.read(upToCount:4) == Data([0x50,0x4b,0x03,0x04]) else { throw SceneTransferError.invalidModel }
        if let digest { guard try SceneAssetDigests.hash(url) == digest else { throw ScenePackage.Failure.invalid } }
    }
}
extension HomeRoomRecord {
    func matches(model:FurnitureModelRecord,in scene:SceneDocument)->Bool {
        guard model.isValid,scene.assets?.scan == model.sourceScanDigest,
              let object=object(id:model.objectID,in:scene),object.kind == .furniture else { return false }
        if addedObjects?.contains(where: { $0.id == model.objectID }) == true { return model.sourceDimensions == object.dimensions }
        return true
    }
}
extension WholeHomeStore {
    func furnitureURL(_ record:FurnitureModelRecord)->URL { directory.appendingPathComponent("furniture").appendingPathComponent(record.filename) }
    func verifiedFurnitureURL(_ record:FurnitureModelRecord)->URL? {
        let url=furnitureURL(record)
        guard (try? FurnitureModelFiles.validate(url,digest:record.digest)) != nil else { return nil };return url
    }
    /// Publish an immutable model only if it still belongs to the selected scan/object.
    @discardableResult func saveFurnitureModel(_ record:FurnitureModelRecord,from source:URL,roomID:UUID)->Bool {
        let target=furnitureURL(record)
        var copied=false
        do {
            guard record.isValid,!document.furnitureModels.contains(where: { $0.id == record.id }),document.furnitureModels.count < 100,
                  let index=document.rooms.firstIndex(where: { $0.id == roomID }),!FileManager.default.fileExists(atPath:target.path) else { throw ScenePackage.Failure.changed }
            let room=SceneStore(directory:roomDirectory(document.rooms[index]))
            guard room.error == nil,document.rooms[index].matches(model:record,in:room.document) else { throw NSError(domain:"HomeScene.Furniture",code:1,userInfo:[NSLocalizedDescriptionKey:"房间或家具已变化，请回到房间重新选择家具；原模型保留"]) }
            try FurnitureModelFiles.validate(source,digest:record.digest)
            if record.photoAppearance != nil || record.seatingAppearance != nil {
                guard try CatalogModelRecognition.recognizedRecipe(record:record,url:source) != nil else { throw ScenePackage.Failure.invalid }
            }
            try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try FileManager.default.copyItem(at:source,to:target)
            copied=true
            try FurnitureModelFiles.validate(target,digest:record.digest)
            var next=document
            if next.rooms[index].furnitureModels == nil { next.rooms[index].furnitureModels=[] }
            next.rooms[index].furnitureModels?.append(record)
            guard commit(next) else { throw NSError(domain:"HomeScene.Furniture",code:2,userInfo:[NSLocalizedDescriptionKey:error ?? "项目保存失败"]) }
            return true
        } catch {
            // Remove only this attempt's newly copied file.
            if copied { try? FileManager.default.removeItem(at:target) }
            self.error="家具草稿未保存：\(error.localizedDescription)";return false
        }
    }
}

import Foundation
import Combine
import ImageIO

struct RoomReferencePhoto: Codable, Identifiable {
    let id: UUID
    let digest: String
    var objectID: UUID?
    let note: String
    let createdAt: Date
    var filename:String { id.uuidString+".jpg" }
}
struct HomeRoomRecord: Codable, Identifiable {
    let id: UUID
    let sceneID: UUID
    var folder: UUID
    var name: String
    var photos: [RoomReferencePhoto] = []
    var furnitureModels:[FurnitureModelRecord]?
    var furniturePlacements:[FurniturePlacement]?
    var scanReferences:[ObjectScanReference]?
    var addedObjects:[AddedRoomObject]?=nil
    var lampBindings:[FurnitureLampBinding]?=nil
    /// Photo-derived display colors are separate from the original scan and manual finishes.
    var cartoonAppearance:SceneAppearanceLayer?=nil
}
struct WholeHomeDocument: Codable {
    var schemaVersion=1
    var id=UUID()
    var revision=0
    var rooms:[HomeRoomRecord]=[]
    var layout:WholeHomeLayout?
    var renderStyle:SceneRenderStyle?
    var presentationLighting:ScenePresentationLighting?=nil
    var furnitureModels:[FurnitureModelRecord] { rooms.flatMap { $0.furnitureModels ?? [] } }
    var isValid:Bool {
        schemaVersion == 1 && revision >= 0 && (layout?.isValid(roomIDs:Set(rooms.map(\.id))) ?? true) && Set(rooms.map(\.id)).count == rooms.count && Set(rooms.map(\.sceneID)).count == rooms.count
        && Set(rooms.map(\.folder)).count == rooms.count && Set(rooms.flatMap { $0.photos.map(\.id) }).count == rooms.flatMap(\.photos).count
        && furnitureModels.count <= 100 && Set(furnitureModels.map(\.id)).count == furnitureModels.count && furnitureModels.allSatisfy(\.isValid)
        && rooms.allSatisfy { room in
            !room.name.isEmpty && room.name.count <= 80 && room.photos.allSatisfy { SceneObjectCatalog.isDigest($0.digest) && $0.note.count <= 200 }
            && ObjectScanReference.valid(room.scanReferences ?? [])
            && AddedRoomObject.valid(room.addedObjects ?? [])
            && FurnitureLampBinding.valid(room.lampBindings ?? [],models:room.furnitureModels ?? [])
            && FurniturePlacement.valid(room.furniturePlacements ?? [],models:room.furnitureModels ?? [])
            && (room.cartoonAppearance.map { $0.isValid && $0.sceneID == room.sceneID } ?? true)
        }
    }
}
@MainActor final class WholeHomeStore:ObservableObject {
    @Published private(set) var document=WholeHomeDocument()
    @Published var error:String?
    @Published var pendingProjectImport:PreparedHomeProjectImport?
    @Published var transferBusy=false
    var projectImportTicket:UUID?
    let directory:URL
    let featureAccess:any FeatureAccessProviding
    init(directory:URL? = nil,featureAccess:any FeatureAccessProviding = AllowAllFeatureAccess()) {
        self.featureAccess=featureAccess
        self.directory=directory ?? FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("WholeHome")
        do {
            try FileManager.default.createDirectory(at:self.directory,withIntermediateDirectories:true)
            let manifest=self.directory.appendingPathComponent("project.json")
            if FileManager.default.fileExists(atPath:manifest.path) {
                let loaded=try JSONDecoder().decode(WholeHomeDocument.self,from:Data(contentsOf:manifest))
                guard loaded.isValid else { throw SceneTransferError.invalidManifest }
                document=loaded
            }
        } catch { self.error="全屋项目无法读取：\(error.localizedDescription)；未覆盖原文件" }
    }
    func roomDirectory(_ room:HomeRoomRecord)->URL { directory.appendingPathComponent("rooms").appendingPathComponent(room.folder.uuidString) }
    func photoURL(_ photo:RoomReferencePhoto)->URL { directory.appendingPathComponent("photos").appendingPathComponent(photo.filename) }
    /// Refresh after another local editor closes. Reading never creates or commits a project.
    func reloadSavedDocument() {
        let file=directory.appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        do {
            try RoomStructureResources.checkDirectory(directory)
            try RoomStructureResources.checkFile(file,limit:10_000_000)
            let next=try JSONDecoder().decode(WholeHomeDocument.self,from:Data(contentsOf:file))
            guard next.isValid else { throw SceneTransferError.invalidManifest }
            document=next;error=nil
        } catch { self.error="全屋项目无法刷新：\(error.localizedDescription)；原文件未覆盖。" }
    }
    func room(_ id:UUID)->HomeRoomRecord? { document.rooms.first { $0.id == id } }
    @discardableResult func collect(_ scene:SceneStore,name:String)->Bool {
        let folder=UUID(), target=directory.appendingPathComponent("rooms").appendingPathComponent(folder.uuidString)
        do {
            let name=name.trimmingCharacters(in:.whitespacesAndNewlines)
            if !document.rooms.isEmpty,!document.rooms.contains(where:{ $0.sceneID==scene.document.id }) {
                try featureAccess.require(.multiRoomModeling)
            }
            guard !name.isEmpty,name.count <= 80,scene.exportFiles.count == 3,let model=scene.modelURL else { throw SceneTransferError.missingFiles }
            var source=try scene.document.validated()
            let actual=try SceneAssetDigests(modelURL:model,scanURL:scene.directory.appendingPathComponent(source.modelFile+".json"))
            guard source.assets.map({ $0.model == actual.model && $0.scan == actual.scan }) ?? true else { throw SceneTransferError.invalidManifest }
            source.assets=actual
            source=try source.validated()
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
            try JSONEncoder().encode(source).write(to:target.appendingPathComponent("scene.json"),options:.atomic)
            for file in scene.exportFiles where file.lastPathComponent != "scene.json" { try FileManager.default.copyItem(at:file,to:target.appendingPathComponent(file.lastPathComponent)) }
            let copied=try SceneAssetDigests(modelURL:target.appendingPathComponent(source.modelFile),scanURL:target.appendingPathComponent(source.modelFile+".json"))
            guard copied.model == actual.model,copied.scan == actual.scan else { throw SceneTransferError.invalidModel }
            var next=document
            if let index=next.rooms.firstIndex(where: { $0.sceneID == source.id }) {
                next.rooms[index].folder=folder;next.rooms[index].name=name
            } else { next.rooms.append(HomeRoomRecord(id:UUID(),sceneID:source.id,folder:folder,name:name)) }
            guard commit(next) else { try? FileManager.default.removeItem(at:target);return false }
            // Previous snapshots remain recoverable; cleanup is a later maintenance task.
            return true
        } catch { try? FileManager.default.removeItem(at:target);self.error="收录房间失败：\(error.localizedDescription)；当前房间和项目已保留";return false }
    }
    @discardableResult func addPhoto(_ data:Data,roomID:UUID,objectID:UUID?,note:String)->Bool {
        let id=UUID(), target=directory.appendingPathComponent("photos").appendingPathComponent(id.uuidString+".jpg")
        do {
            guard data.count <= 8_000_000,data.starts(with:[0xff,0xd8]),note.count <= 200,
                  let source=CGImageSourceCreateWithData(data as CFData,nil),
                  let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                  let width=properties[kCGImagePropertyPixelWidth] as? Int,let height=properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...3072).contains(width),(1...3072).contains(height),let index=document.rooms.firstIndex(where: { $0.id == roomID }) else { throw SceneTransferError.invalidManifest }
            if let objectID {
                let scene=SceneStore(directory:roomDirectory(document.rooms[index]))
                guard document.rooms[index].object(id:objectID,in:scene.document) != nil else { throw SceneTransferError.invalidManifest }
            }
            try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:target,options:.atomic)
            let photo=RoomReferencePhoto(id:id,digest:try SceneAssetDigests.hash(target),objectID:objectID,note:note,createdAt:Date())
            var next=document;next.rooms[index].photos.append(photo)
            guard commit(next) else { try? FileManager.default.removeItem(at:target);return false }
            return true
        } catch { try? FileManager.default.removeItem(at:target);self.error="照片保存失败：\(error.localizedDescription)；原资料已保留";return false }
    }
    @discardableResult func removePhoto(_ id:UUID,roomID:UUID)->Bool {
        guard let index=document.rooms.firstIndex(where: { $0.id == roomID }),let photo=document.rooms[index].photos.first(where: { $0.id == id }) else { return false }
        var next=document;next.rooms[index].photos.removeAll { $0.id == id }
        guard commit(next) else { return false }
        let history=directory.appendingPathComponent(".saved-projects")
        let backups=(try? FileManager.default.contentsOfDirectory(at:history,includingPropertiesForKeys:nil)) ?? []
        let retained=backups.filter { $0.pathExtension == "json" }.contains { file in
            guard let bytes=try? Data(contentsOf:file),let old=try? JSONDecoder().decode(WholeHomeDocument.self,from:bytes) else { return true }
            return old.rooms.flatMap(\.photos).contains { $0.id == photo.id }
        }
        if !retained { try? FileManager.default.removeItem(at:photoURL(photo)) }
        return true
    }
    func verifiedPhotoURL(_ photo:RoomReferencePhoto)->URL? {
        let url=photoURL(photo)
        guard (try? SceneAssetDigests.hash(url)) == photo.digest else { return nil }
        return url
    }
    func commit(_ candidate:WholeHomeDocument)->Bool {
        do {
            let manifest=directory.appendingPathComponent("project.json")
            if FileManager.default.fileExists(atPath:manifest.path) {
                let disk=try JSONDecoder().decode(WholeHomeDocument.self,from:Data(contentsOf:manifest))
                guard disk.id == document.id,disk.revision == document.revision else { throw NSError(domain:"HomeScene.Project",code:1,userInfo:[NSLocalizedDescriptionKey:"项目已被其他窗口更新，请关闭并重新打开应用后再编辑"]) }
            } else if document.revision != 0 { throw SceneTransferError.invalidManifest }
            var next=candidate;next.revision=document.revision+1
            guard next.isValid else { throw SceneTransferError.invalidManifest }
            try JSONEncoder().encode(next).write(to:manifest,options:.atomic)
            document=next;error=nil;return true
        } catch { self.error=error.localizedDescription;return false }
    }
}

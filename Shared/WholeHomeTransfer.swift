import Foundation
extension WholeHomeStore {
    func discardProjectImport() {
        projectImportTicket=nil;transferBusy=false
        if let pendingProjectImport { try? FileManager.default.removeItem(at:pendingProjectImport.directory) }
        pendingProjectImport=nil
    }
    func prepareProjectPackage(_ url:URL,contextID:String?=nil) async {
        discardProjectImport()
        let ticket=UUID();projectImportTicket=ticket;transferBusy=true
        let expectedID=document.id,expectedRevision=document.revision
        let access=url.startAccessingSecurityScopedResource(),stage=directory.appendingPathComponent(".project-import-"+ticket.uuidString)
        var retained=false
        defer {
            if access { url.stopAccessingSecurityScopedResource() }
            if !retained { try? FileManager.default.removeItem(at:stage) }
            if projectImportTicket == ticket { transferBusy=false;projectImportTicket=nil }
        }
        do {
            let header=try await Task.detached(priority:.userInitiated) { try WholeHomePackage.extract(url,to:stage) }.value
            guard projectImportTicket == ticket,!Task.isCancelled else { return }
            var next=header.project
            for index in next.rooms.indices {
                guard projectImportTicket == ticket,!Task.isCancelled else { return }
                let room=next.rooms[index],inner=stage.appendingPathComponent(".inner-"+room.id.uuidString)
                let input=stage.appendingPathComponent("room-"+room.id.uuidString)
                let files=try await Task.detached(priority:.userInitiated) { try ScenePackage.extract(input,to:inner) }.value
                let folder=UUID(),target=SceneStore(directory:stage.appendingPathComponent("rooms").appendingPathComponent(folder.uuidString))
                target.prepareImport(files)
                guard let prepared=target.pendingImport,prepared.document.id == room.sceneID,target.finishImport(prepared) else { throw ScenePackage.Failure.invalid }
                if let old=document.rooms.first(where: { $0.sceneID == room.sceneID }),let contextID {
                    let previous=SceneStore(directory:roomDirectory(old))
                    let mapped=try target.document.preservingLocalMapping(from:previous.document,contextID:contextID)
                    guard target.commit(mapped) else { throw ScenePackage.Failure.invalid }
                }
                if let old=document.rooms.first(where:{ $0.sceneID==room.sceneID }),let contextID { next.rooms[index]=try next.rooms[index].preservingLampMappings(from:old,contextID:contextID) }
                next.rooms[index].folder=folder
                try FileManager.default.removeItem(at:inner);try FileManager.default.removeItem(at:input)
            }
            try FileManager.default.createDirectory(at:stage.appendingPathComponent("photos"),withIntermediateDirectories:true)
            for photo in next.rooms.flatMap(\.photos) {
                try FileManager.default.moveItem(at:stage.appendingPathComponent("photo-"+photo.id.uuidString),to:stage.appendingPathComponent("photos").appendingPathComponent(photo.filename))
            }
            try FileManager.default.createDirectory(at:stage.appendingPathComponent("furniture"),withIntermediateDirectories:true)
            for model in next.furnitureModels {
                try FileManager.default.moveItem(at:stage.appendingPathComponent("furniture-"+model.id.uuidString),to:stage.appendingPathComponent("furniture").appendingPathComponent(model.filename))
            }
            guard projectImportTicket == ticket,!Task.isCancelled,document.id == expectedID,document.revision == expectedRevision else { throw ScenePackage.Failure.changed }
            pendingProjectImport=PreparedHomeProjectImport(directory:stage,document:next,expectedID:expectedID,expectedRevision:expectedRevision)
            retained=true;error=nil
        } catch { if projectImportTicket == ticket { self.error="全屋包导入失败：\(error.localizedDescription)；当前项目已保留" } }
    }
    @discardableResult func finishProjectImport(_ prepared:PreparedHomeProjectImport)->Bool {
        guard pendingProjectImport?.id == prepared.id,document.id == prepared.expectedID,document.revision == prepared.expectedRevision else { error="项目已变化，请重新导入";return false }
        var created:[URL]=[]
        do {
            try FileManager.default.createDirectory(at:directory.appendingPathComponent("rooms"),withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:directory.appendingPathComponent("photos"),withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:directory.appendingPathComponent("furniture"),withIntermediateDirectories:true)
            for room in prepared.document.rooms {
                let source=prepared.directory.appendingPathComponent("rooms").appendingPathComponent(room.folder.uuidString)
                let target=roomDirectory(room)
                let manifest=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:source.appendingPathComponent("scene.json"))).validated()
                let assets=try SceneAssetDigests(modelURL:source.appendingPathComponent(manifest.modelFile),scanURL:source.appendingPathComponent(manifest.modelFile+".json"))
                guard manifest.id == room.sceneID,manifest.assets?.model == assets.model,manifest.assets?.scan == assets.scan,
                      room.validAddedObjects(in:manifest),room.validLampBindings(in:manifest) else { throw ScenePackage.Failure.invalid }
                try FileManager.default.copyItem(at:source,to:target);created.append(target)
            }
            for photo in prepared.document.rooms.flatMap(\.photos) {
                let target=photoURL(photo)
                if FileManager.default.fileExists(atPath:target.path) { try WholeHomePackage.validPhoto(target,digest:photo.digest) }
                else {
                    let source=prepared.directory.appendingPathComponent("photos").appendingPathComponent(photo.filename)
                    try WholeHomePackage.validPhoto(source,digest:photo.digest)
                    try FileManager.default.copyItem(at:source,to:target);created.append(target)
                }
            }
            for model in prepared.document.furnitureModels {
                let target=furnitureURL(model)
                if FileManager.default.fileExists(atPath:target.path) { try FurnitureModelFiles.validate(target,digest:model.digest) }
                else {
                    let source=prepared.directory.appendingPathComponent("furniture").appendingPathComponent(model.filename)
                    try FurnitureModelFiles.validate(source,digest:model.digest)
                    try FileManager.default.copyItem(at:source,to:target);created.append(target)
                }
            }
            try archiveProject()
            guard commit(prepared.document) else { throw NSError(domain:"HomeScene.Project",code:1,userInfo:[NSLocalizedDescriptionKey:error ?? "项目保存失败"]) }
            discardProjectImport();return true
        } catch {
            created.forEach { try? FileManager.default.removeItem(at:$0) }
            self.error="全屋项目更新失败：\(error.localizedDescription)；原项目已保留";return false
        }
    }
    private func archiveProject() throws {
        let history=directory.appendingPathComponent(".saved-projects")
        try FileManager.default.createDirectory(at:history,withIntermediateDirectories:true)
        let id=UUID().uuidString
        try JSONEncoder().encode(document).write(to:history.appendingPathComponent(id+".json"),options:.atomic)
        try Data(id.utf8).write(to:history.appendingPathComponent("latest.txt"),options:.atomic)
        // Referenced immutable room folders and photo files remain in place for recovery.
    }
    var hasPreviousProject:Bool { FileManager.default.fileExists(atPath:directory.appendingPathComponent(".saved-projects/latest.txt").path) }
    func preparePreviousProject(contextID:String?) async {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".homescene")
        defer { try? FileManager.default.removeItem(at:file) }
        do {
            let history=directory.appendingPathComponent(".saved-projects"),id=try String(contentsOf:history.appendingPathComponent("latest.txt"),encoding:.utf8)
            guard UUID(uuidString:id) != nil else { throw ScenePackage.Failure.invalid }
            let previous=try JSONDecoder().decode(WholeHomeDocument.self,from:Data(contentsOf:history.appendingPathComponent(id+".json")))
            // An empty previous project is restored explicitly, without inventing a room package.
            if previous.rooms.isEmpty {
                guard previous.isValid else { throw ScenePackage.Failure.invalid }
                discardProjectImport()
                let stage=directory.appendingPathComponent(".project-import-"+UUID().uuidString)
                try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false)
                pendingProjectImport=PreparedHomeProjectImport(directory:stage,document:previous,expectedID:document.id,expectedRevision:document.revision)
                return
            }
            let directory=self.directory
            try await Task.detached(priority:.userInitiated) { try WholeHomePackage.create(document:previous,directory:directory,output:file) }.value
            await prepareProjectPackage(file,contextID:contextID)
        } catch { self.error="读取全屋备份失败：\(error.localizedDescription)" }
    }
}

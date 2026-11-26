import Foundation
import CryptoKit
import Darwin

/// New capture files live outside Scene/WholeHome and never adopt themselves.
struct HomeStructureDraft:Codable,Equatable,Identifiable {
    struct Room:Codable,Equatable,Identifiable {
        let id:UUID
        let name:String
        let digest:String
        var filename:String { id.uuidString+".json" }
    }
    var version=1
    let id:UUID
    let coordinateSessionID:UUID
    let createdAt:Date
    var rooms:[Room]=[]
    var modelDigest:String?
    var isValid:Bool {
        version==1 && !rooms.isEmpty && rooms.count<=30 && Set(rooms.map(\.id)).count==rooms.count
        && rooms.allSatisfy { !$0.name.isEmpty && $0.name.count<=80 && Self.isDigest($0.digest) }
        && (modelDigest.map(Self.isDigest) ?? true)
    }
    static func isDigest(_ value:String)->Bool { value.count==64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
    static func digest(_ data:Data)->String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
}
struct HomeStructureDraftFiles {
    let root:URL
    func directory(_ id:UUID)->URL { root.appendingPathComponent(id.uuidString,isDirectory:true) }
    func withDraftLock<T>(_ id:UUID,_ operation:()throws->T)throws->T {
        let folder=directory(id);try checkDirectory(folder)
        let file=folder.appendingPathComponent(".write-lock")
        let handle=open(file.path,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard handle>=0 else { throw Failure.changed };defer { close(handle) }
        guard flock(handle,LOCK_EX|LOCK_NB)==0 else { throw Failure.changed }
        defer { _=flock(handle,LOCK_UN) }
        return try operation()
    }
    func load(_ id:UUID)throws->HomeStructureDraft {
        let folder=directory(id);try checkDirectory(folder)
        let bytes=try read(folder.appendingPathComponent("draft.json"),limit:200_000)
        let draft=try JSONDecoder().decode(HomeStructureDraft.self,from:bytes)
        guard draft.id==id,draft.isValid else { throw Failure.invalid }
        for room in draft.rooms {
            guard HomeStructureDraft.digest(try read(folder.appendingPathComponent(room.filename),limit:20_000_000))==room.digest else { throw Failure.changed }
        }
        if let digest=draft.modelDigest {
            guard HomeStructureDraft.digest(try read(folder.appendingPathComponent("structure.usdz"),limit:100_000_000))==digest else { throw Failure.changed }
        }
        return draft
    }
    func recent()throws->[HomeStructureDraft] {
        guard FileManager.default.fileExists(atPath:root.path) else { return [] }
        try checkDirectory(root)
        return try FileManager.default.contentsOfDirectory(atPath:root.path).compactMap { name in
            guard let id=UUID(uuidString:name) else { return nil };return try load(id)
        }.sorted { $0.createdAt>$1.createdAt }
    }
    /// The caller must establish a continuous or successfully relocalized coordinate system.
    func append(data:Data,to existing:HomeStructureDraft?,id:UUID,sessionID:UUID,name:String)throws->HomeStructureDraft {
        guard !data.isEmpty,data.count<=20_000_000,!name.isEmpty,name.count<=80 else { throw Failure.invalid }
        if existing==nil {
            guard root.standardizedFileURL.resolvingSymlinksInPath()==root.standardizedFileURL else { throw Failure.invalid }
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);try checkDirectory(root)
            guard mkdir(directory(id).path,S_IRWXU)==0 else { throw Failure.changed }
        }
        return try withDraftLock(id) { try appendLocked(data:data,to:existing,id:id,sessionID:sessionID,name:name) }
    }
    private func appendLocked(data:Data,to existing:HomeStructureDraft?,id:UUID,sessionID:UUID,name:String)throws->HomeStructureDraft {
        var next:HomeStructureDraft
        if let existing {
            guard existing.id==id,existing.coordinateSessionID==sessionID,try load(id)==existing else { throw Failure.changed }
            next=existing
        } else {
            next = .init(id:id,coordinateSessionID:sessionID,createdAt:Date())
        }
        guard next.rooms.count<30 else { throw Failure.invalid }
        let room=HomeStructureDraft.Room(id:UUID(),name:name,digest:HomeStructureDraft.digest(data))
        next.rooms.append(room);next.modelDigest=nil
        let folder=directory(id)
        guard root.standardizedFileURL.resolvingSymlinksInPath()==root.standardizedFileURL else { throw Failure.invalid }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try checkDirectory(folder)
        let file=folder.appendingPathComponent(room.filename)
        try data.write(to:file,options:.atomic)
        do { try JSONEncoder().encode(next).write(to:folder.appendingPathComponent("draft.json"),options:.atomic) }
        catch { try? FileManager.default.removeItem(at:file);throw error }
        return next
    }
    func saveModel(_ data:Data,draft:HomeStructureDraft,mergedStructure:Data?=nil)throws->HomeStructureDraft {
        try withDraftLock(draft.id) { try saveModelLocked(data,draft:draft,mergedStructure:mergedStructure) }
    }
    private func saveModelLocked(_ data:Data,draft:HomeStructureDraft,mergedStructure:Data?)throws->HomeStructureDraft {
        guard !data.isEmpty,data.count<=100_000_000,try load(draft.id)==draft else { throw Failure.changed }
        var next=draft;next.modelDigest=HomeStructureDraft.digest(data)
        let folder=directory(draft.id),file=folder.appendingPathComponent("structure.usdz")
        if FileManager.default.fileExists(atPath:file.path) {
            let info=try file.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey])
            guard info.isSymbolicLink != true,info.isRegularFile==true else { throw Failure.invalid }
        }
        // Preserve a previously confirmed draft if the manifest write fails.
        let previous=FileManager.default.fileExists(atPath:file.path) ? try Data(contentsOf:file):nil
        let floorFiles=HomeFloorPlanFiles(capture:self)
        let geometry=try mergedStructure.map { try floorFiles.geometrySnapshot($0,draft:next) }
        let geometryFile=folder.appendingPathComponent("floor-geometry.json")
        let previousGeometry=geometry != nil && FileManager.default.fileExists(atPath:geometryFile.path) ? try read(geometryFile,limit:35_000_000):nil
        try data.write(to:file,options:.atomic)
        do {
            if let geometry { try floorFiles.writeGeometrySnapshot(geometry,draft:next) }
            try JSONEncoder().encode(next).write(to:folder.appendingPathComponent("draft.json"),options:.atomic)
        } catch {
            if let previous { try? previous.write(to:file,options:.atomic) } else { try? FileManager.default.removeItem(at:file) }
            if geometry != nil {
                if let previousGeometry { try? previousGeometry.write(to:geometryFile,options:.atomic) }
                else { try? FileManager.default.removeItem(at:geometryFile) }
            }
            throw error
        }
        return next
    }
    func checkDirectory(_ folder:URL)throws {
        let info=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true,
              folder.standardizedFileURL.resolvingSymlinksInPath()==folder.standardizedFileURL else { throw Failure.invalid }
    }
    func read(_ file:URL,limit:Int)throws->Data {
        let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,(1...limit).contains(info.fileSize ?? 0) else { throw Failure.invalid }
        return try Data(contentsOf:file)
    }
    enum Failure:LocalizedError {
        case invalid,changed
        var errorDescription:String? { self == .invalid ? "户型草稿无法验证，原小屋未更改。":"户型草稿已变化，已停止更新；原小屋未更改。" }
    }
}

/// Home-screen continuation reads local versions only. It never scans, uploads,
/// starts a generation task or treats an old layout's photos as current.
struct HomeCreationResume:Equatable,Identifiable {
    let draft:HomeStructureDraft
    let layout:HomeFloorPlan?
    let photoCount:Int
    let readyForDesign:Bool
    let jobStatus:String?
    var id:UUID { draft.id }
    var title:String {
        if layout==nil { return "继续核对户型" }
        if ["working","queued","uploading"].contains(jobStatus ?? "") { return "查看小屋生成进度" }
        return "继续创建小屋"
    }
    var summary:String {
        let rooms="\(draft.rooms.count) 个房间"
        return layout==nil ? rooms+" · 扫描已保存":rooms+" · \(photoCount) 张照片"
    }
    var detail:String {
        if layout==nil { return "从已保存的扫描继续，核对布局后准备方案。" }
        if jobStatus=="archived" { return "旧方案资料已保留，可以继续准备小屋方案。" }
        if jobStatus=="failed" || jobStatus=="needs_review" { return "上次生成未完成，户型和照片已保留。" }
        if jobStatus=="working" || jobStatus=="queued" || jobStatus=="uploading" { return "查看当前生成进度，不会重复提交。" }
        return readyForDesign ? "照片已准备好，继续查看小屋方案。":"继续补充房间照片。"
    }
    static func latest(files:HomeStructureDraftFiles)throws->Self? {
        for draft in try files.recent() {
            let plans=HomeFloorPlanFiles(capture:files)
            guard try plans.hasConfirmedCurrentLayout(draft:draft) else {
                return .init(draft:draft,layout:nil,photoCount:0,readyForDesign:false,jobStatus:nil)
            }
            let layout=try plans.load(draft:draft).plan,photos=try HomeRoomPhotoFiles(capture:files).load(draft:draft)
            let current=photos.photos.filter { $0.layoutID==layout.id },ready=layout.rooms.allSatisfy { room in current.contains { $0.roomID==room.id } }
            var status:String?
            if ready,let run=try HomeDesignRunFiles(capture:files,draft:draft).load()?.0 {
                let snapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:layout)
                if run.workflow.inputs==snapshot.inputs {
                    let current=HomeRoomAppearanceContract.supports(run.estimate) || (run.estimate.generationMode==HomeMiniaturePreviewContract.mode && run.estimate.sceneReferenceVersion==HomeMiniaturePreviewContract.referenceVersion)
                    status=current ? run.status:"archived"
                }
            }
            return .init(draft:draft,layout:layout,photoCount:current.count,readyForDesign:ready,jobStatus:status)
        }
        return nil
    }
}

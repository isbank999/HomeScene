import Foundation

/// An inventory of saved records, not a claim that model bytes or scan accuracy were verified.
enum WorkspaceModelState:String,CaseIterable {
    case placed,unplaced,historical
    var title:String { switch self { case .placed:return "已放入房间";case .unplaced:return "未放置 / 已隐藏";case .historical:return "旧扫描 · 待核对" } }
    static func state(_ model:FurnitureModelRecord,room:HomeRoomRecord,scene:SceneDocument)->Self {
        guard room.matches(model:model,in:scene) else { return .historical }
        return (room.furniturePlacements ?? []).contains { $0.modelID==model.id && $0.objectID==model.objectID && $0.sourceScanDigest==model.sourceScanDigest && $0.isValid } ? .placed:.unplaced
    }
}
struct WorkspaceRoomSummary:Identifiable {
    let room:HomeRoomRecord
    let scene:SceneDocument?
    let problem:String?
    var id:UUID { room.id }
    var states:[WorkspaceModelState:Int] {
        guard let scene else { return [:] }
        return Dictionary(grouping:room.furnitureModels ?? [],by:{ WorkspaceModelState.state($0,room:room,scene:scene) }).mapValues(\.count)
    }
    var needsAttention:Bool { problem != nil || scene?.allowsDevicePlacement != true || (states[.historical] ?? 0)>0 || pendingPositions>0 }
    var pendingPositions:Int { scene?.points.filter { $0.positionNeedsReview == true }.count ?? 0 }
    var modelCount:Int { room.furnitureModels?.count ?? 0 }
    var referenceCount:Int { (scene?.scanCapture?.frames.count ?? 0)+room.photos.count }
    var detail:String {
        guard problem == nil else { return "快照不可用 · 原记录保留" }
        return "已放置 \(states[.placed] ?? 0) · 未放置 \(states[.unplaced] ?? 0) · 旧扫描 \(states[.historical] ?? 0) · 参考 \(referenceCount)"
    }
    func matchesCurrent(_ current:SceneDocument)->Bool {
        guard let scene,scene.id==current.id else { return false }
        let e=JSONEncoder();e.outputFormatting = .sortedKeys
        guard let a=try? e.encode(scene),let b=try? e.encode(current) else { return false }
        return a==b
    }
}
enum WorkspaceInventory {
    /// Navigation must not initialize stores, create missing folders, or recover source files.
    static func load(room:HomeRoomRecord,directory:URL)->WorkspaceRoomSummary {
        do {
            for folder in [directory,directory.appendingPathComponent("rooms"),directory.appendingPathComponent("rooms/"+room.folder.uuidString)] {
                let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard values.isDirectory==true,values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            }
            let folder=directory.appendingPathComponent("rooms/"+room.folder.uuidString)
            let manifest=folder.appendingPathComponent("scene.json")
            try checkFile(manifest,maximum:10_000_000)
            let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
            guard scene.id==room.sceneID else { throw CocoaError(.fileReadCorruptFile) }
            try checkFile(folder.appendingPathComponent(scene.modelFile),maximum:450_000_000)
            try checkFile(folder.appendingPathComponent(scene.modelFile+".json"),maximum:50_000_000)
            return .init(room:room,scene:scene,problem:nil)
        } catch { return .init(room:room,scene:nil,problem:"无法读取房间快照，请重新导入完整项目或从恢复入口预览备份。原房间记录保留。") }
    }
    private static func checkFile(_ url:URL,maximum:Int)throws {
        let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard v.isRegularFile==true,v.isSymbolicLink != true,let size=v.fileSize,(1...maximum).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
    }
    static func filtered(_ rooms:[WorkspaceRoomSummary],search:String,attentionOnly:Bool)->[WorkspaceRoomSummary] {
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        return rooms.filter { value in
            (!attentionOnly || value.needsAttention) && (query.isEmpty || ([value.room.name]+(value.room.furnitureModels ?? []).map(\.title)).contains { $0.localizedStandardContains(query) })
        }
    }
}
enum WorkspaceAction {
    case review,objects,manual,plan,importScene,receive,scan,rescan,recoverScene,recoverProject,style,showcase,project,overview
}

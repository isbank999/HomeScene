import Foundation

/// Selection only changes presentation. It never rewrites a layout or commits a draft.
struct HomeOverviewSelection:Equatable {
    var selected:UUID?
    var isolated=false
    func visibleIDs(_ ids:[UUID])->[UUID] {
        if isolated,let selected,ids.contains(selected) { return [selected] }
        return ids
    }
    mutating func select(_ id:UUID,among ids:[UUID]) { if ids.contains(id) { selected=id } }
    mutating func showAll() { isolated=false;selected=nil }
}
struct HomeOverviewSnapshot {
    let projectID:UUID
    let revision:Int
    let rooms:[HomeLayoutRoom]
    let layout:WholeHomeLayout
    let hasSavedLayout:Bool
    let temporaryRoomIDs:Set<UUID>
    var staleRoomIDs:Set<UUID> {
        Set(rooms.filter { room in layout.poses.first(where:{ $0.roomID==room.record.id })?.sourceScanDigest != room.document.assets?.scan }.map { $0.record.id })
    }
    static func load(project:WholeHomeDocument,directory:URL)throws->Self {
        guard project.isValid,!project.rooms.isEmpty else { throw SceneTransferError.invalidManifest }
        try RoomStructureResources.checkDirectory(directory)
        let file=directory.appendingPathComponent("project.json");try RoomStructureResources.checkFile(file,limit:10_000_000)
        let before=try Data(contentsOf:file),disk=try JSONDecoder().decode(WholeHomeDocument.self,from:before)
        guard try RoomStructureResources.fingerprint(disk)==RoomStructureResources.fingerprint(project) else { throw ScenePackage.Failure.changed }
        try RoomStructureResources.checkDirectory(directory.appendingPathComponent("rooms"))
        for room in project.rooms {
            try Task.checkCancellation()
            let folder=directory.appendingPathComponent("rooms/"+room.folder.uuidString)
            try RoomStructureResources.checkDirectory(folder)
            let summary=WorkspaceInventory.load(room:room,directory:directory)
            guard let scene=summary.scene,summary.problem==nil else { throw SceneTransferError.invalidManifest }
            try RoomStructureResources.checkFile(folder.appendingPathComponent("scene.json"),limit:5_000_000)
            try RoomStructureResources.checkFile(folder.appendingPathComponent(scene.modelFile),limit:450_000_000)
            try RoomStructureResources.checkFile(folder.appendingPathComponent(scene.modelFile+".json"),limit:50_000_000)
        }
        let rooms=try HomeLayoutRoom.load(project:project,directory:directory)
        guard try Data(contentsOf:file)==before else { throw ScenePackage.Failure.changed }
        let layout=WholeHomeLayoutDraft(project:project,rooms:rooms).layout
        return .init(projectID:project.id,revision:project.revision,rooms:rooms,layout:layout,hasSavedLayout:project.layout != nil,temporaryRoomIDs:Set(project.rooms.map(\.id)).subtracting(Set((project.layout?.poses ?? []).map(\.roomID))))
    }
}

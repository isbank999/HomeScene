import Foundation

enum HomeShellScope:Hashable { case current,room(UUID),wholeHome }

/// Read-only inventory. Opening a room never imports it over the active Scene folder.
struct HomeShellInventory {
    let projectID:UUID
    let revision:Int
    let rooms:[HomeLayoutRoom]
    let layout:WholeHomeLayout?
    let unavailable:Set<UUID>
    var canShowWholeHome:Bool {
        guard rooms.count>1,unavailable.isEmpty,let layout else { return false }
        return rooms.allSatisfy { room in
            layout.poses.contains { $0.roomID==room.record.id && $0.sourceScanDigest==room.document.assets?.scan }
        }
    }
    static func load(project:WholeHomeDocument,directory:URL,current:SceneDocument,currentDirectory:URL)throws->Self {
        guard project.isValid else { throw SceneTransferError.invalidManifest }
        var rooms=[HomeLayoutRoom](),unavailable=Set<UUID>()
        for record in project.rooms {
            try Task.checkCancellation()
            do {
                let folder=record.sceneID==current.id ? currentDirectory:directory.appendingPathComponent("rooms/"+record.folder.uuidString)
                try RoomStructureResources.checkDirectory(folder)
                let manifest=folder.appendingPathComponent("scene.json")
                try RoomStructureResources.checkFile(manifest,limit:5_000_000)
                var scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
                guard scene.id==record.sceneID else { throw SceneTransferError.invalidManifest }
                // The current in-memory document must still be the one saved on disk.
                if record.sceneID==current.id {
                    guard scene.modelFile==current.modelFile,scene.assets?.model==current.assets?.model,
                          scene.assets?.scan==current.assets?.scan else { throw ScenePackage.Failure.changed }
                }
                let model=folder.appendingPathComponent(scene.modelFile),scan=folder.appendingPathComponent(scene.modelFile+".json")
                try RoomStructureResources.checkFile(model,limit:450_000_000)
                try RoomStructureResources.checkFile(scan,limit:50_000_000)
                let actual=try SceneAssetDigests(modelURL:model,scanURL:scan)
                if let assets=scene.assets {
                    guard assets.model==actual.model,assets.scan==actual.scan else { throw ScenePackage.Failure.changed }
                }
                scene.assets=actual
                rooms.append(.init(record:record,document:scene,modelURL:model))
            } catch is CancellationError { throw CancellationError() }
            catch { unavailable.insert(record.id) }
        }
        return .init(projectID:project.id,revision:project.revision,rooms:rooms,layout:project.layout,unavailable:unavailable)
    }
    func points(scope:HomeShellScope,current:SceneDocument,contextID:String)->[BindingPoint] {
        switch scope {
        case .current:return current.resolvedPoints(contextID:contextID)
        case .room(let id):return rooms.first { $0.record.id==id }?.document.resolvedPoints(contextID:contextID) ?? []
        case .wholeHome:
            guard canShowWholeHome,let layout else { return [] }
            var seen=Set<UUID>()
            return rooms.flatMap { room -> [BindingPoint] in
                guard let pose=layout.poses.first(where:{ $0.roomID==room.record.id }) else { return [] }
                return room.document.resolvedPoints(contextID:contextID).compactMap { point in
                    guard seen.insert(point.id).inserted else { return nil }
                    let world=pose.world(x:Double(point.x),z:Double(point.z))
                    var next=point;next.x=Float(world.0);next.y += Float(pose.y);next.z=Float(world.1)
                    return next
                }
            }
        }
    }
}

enum HomeShellDevices {
    /// HomeKit can expose both Active and PowerState. One service gets one power tile.
    static func controls(_ values:[DeviceControl],bound:[ControlID]?,policy:HomeControlPolicy)->[DeviceControl] {
        var services=Set<String>()
        return values.filter { policy.supports($0) }.sorted { a,b in
            if a.type != b.type { return a.type==policy.powerType }
            return a.id.id<b.id.id
        }.filter { control in
            guard bound.map({ ids in ids.contains { $0.sameService(as:control.id) } }) ?? true else { return false }
            let key="\(control.id.home)/\(control.id.accessory)/\(control.id.service)"
            return services.insert(key).inserted
        }.sorted {
            let left=$0.homeName+"/"+$0.room+"/"+$0.name,right=$1.homeName+"/"+$1.room+"/"+$1.name
            return left==right ? $0.id.id<$1.id.id:left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}

import Foundation

/// A spatial recovery map is independent of raw rooms, approved layouts and photos.
struct HomeCaptureCheckpoint:Codable,Equatable,Identifiable {
    var version=1
    let id:UUID
    let draftID:UUID
    let coordinateSessionID:UUID
    let rooms:[HomeStructureDraft.Room]
    let createdAt:Date
    let anchorID:UUID
    let worldMapDigest:String
    let referenceDigest:String?
    let displayRotation:Int
    var anchorName:String { "HomeSceneRecovery/"+draftID.uuidString+"/"+coordinateSessionID.uuidString }
    func matches(_ draft:HomeStructureDraft)->Bool {
        version==1 && draftID==draft.id && coordinateSessionID==draft.coordinateSessionID
        && !rooms.isEmpty && rooms.count<=draft.rooms.count && Array(draft.rooms.prefix(rooms.count))==rooms
        && HomeStructureDraft.isDigest(worldMapDigest) && (referenceDigest.map(HomeStructureDraft.isDigest) ?? true)
        && createdAt.timeIntervalSinceReferenceDate.isFinite && [0,90,180,270].contains(displayRotation)
    }
}

struct HomeCaptureCheckpointFiles {
    let capture:HomeStructureDraftFiles
    func directory(_ point:HomeCaptureCheckpoint)->URL { capture.directory(point.draftID).appendingPathComponent("relocalization/"+point.id.uuidString) }
    func worldMapURL(_ point:HomeCaptureCheckpoint)->URL { directory(point).appendingPathComponent("worldmap.archive") }
    func referenceURL(_ point:HomeCaptureCheckpoint)->URL? { point.referenceDigest==nil ? nil:directory(point).appendingPathComponent("reference.jpg") }
    func load(draft:HomeStructureDraft)throws->HomeCaptureCheckpoint? {
        let current=try capture.load(draft.id)
        guard current==draft else { throw HomeStructureDraftFiles.Failure.changed }
        return try loadPoint(draft:current)
    }
    private func loadPoint(draft:HomeStructureDraft)throws->HomeCaptureCheckpoint? {
        let file=capture.directory(draft.id).appendingPathComponent("relocalization.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let point=try JSONDecoder().decode(HomeCaptureCheckpoint.self,from:capture.read(file,limit:100_000))
        guard point.matches(draft) else { throw HomeStructureDraftFiles.Failure.changed }
        try capture.checkDirectory(capture.directory(draft.id).appendingPathComponent("relocalization"))
        try capture.checkDirectory(directory(point))
        guard try JSONDecoder().decode(HomeCaptureCheckpoint.self,from:capture.read(directory(point).appendingPathComponent("checkpoint.json"),limit:100_000))==point else { throw HomeStructureDraftFiles.Failure.changed }
        guard HomeStructureDraft.digest(try capture.read(worldMapURL(point),limit:25_000_000))==point.worldMapDigest else { throw HomeStructureDraftFiles.Failure.changed }
        if let file=referenceURL(point),let digest=point.referenceDigest {
            let data=try capture.read(file,limit:500_000)
            guard HomeStructureDraft.digest(data)==digest,HomeRoomPhotoFiles.pixelSize(data) != nil else { throw HomeStructureDraftFiles.Failure.changed }
        }
        return point
    }
    /// A late callback for an older map can never replace a newer checkpoint.
    func save(map:Data,reference:Data?,draft:HomeStructureDraft,anchorID:UUID,rotation:Int,createdAt:Date)throws->HomeCaptureCheckpoint {
        try capture.withDraftLock(draft.id) {
            let current=try capture.load(draft.id)
            let point=HomeCaptureCheckpoint(id:UUID(),draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,rooms:draft.rooms,createdAt:createdAt,anchorID:anchorID,worldMapDigest:HomeStructureDraft.digest(map),referenceDigest:reference.map(HomeStructureDraft.digest),displayRotation:rotation)
            guard point.matches(current),!map.isEmpty,map.count<=25_000_000,
                  reference.map({ !$0.isEmpty && $0.count<=500_000 && HomeRoomPhotoFiles.pixelSize($0) != nil }) ?? true else { throw HomeStructureDraftFiles.Failure.invalid }
            let previous=try loadPoint(draft:current)
            guard previous.map({ $0.createdAt<createdAt && $0.rooms.count<=point.rooms.count }) ?? true else { throw HomeStructureDraftFiles.Failure.changed }
            let root=capture.directory(draft.id).appendingPathComponent("relocalization")
            if FileManager.default.fileExists(atPath:root.path) { try capture.checkDirectory(root) }
            else { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false) }
            let folder=directory(point)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);try capture.checkDirectory(folder)
            let bytes=try JSONEncoder().encode(point)
            do {
                try map.write(to:worldMapURL(point),options:.atomic)
                if let reference,let file=referenceURL(point) { try reference.write(to:file,options:.atomic) }
                try bytes.write(to:folder.appendingPathComponent("checkpoint.json"),options:.atomic)
                try bytes.write(to:capture.directory(draft.id).appendingPathComponent("relocalization.json"),options:.atomic)
            } catch { try? FileManager.default.removeItem(at:folder);throw error }
            // Only generated, verified map folders are pruned. Raw scans/photos never live here.
            let keep=Set([point.id,previous?.id].compactMap { $0 })
            for url in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? [] {
                guard let id=UUID(uuidString:url.lastPathComponent),!keep.contains(id),
                      (try? capture.checkDirectory(url)) != nil,
                      let record=try? JSONDecoder().decode(HomeCaptureCheckpoint.self,from:capture.read(url.appendingPathComponent("checkpoint.json"),limit:100_000)),
                      record.id==id,record.matches(current),
                      let names=try? FileManager.default.contentsOfDirectory(atPath:url.path),
                      Set(names).isSubset(of:["checkpoint.json","worldmap.archive","reference.jpg"]) else { continue }
                try? FileManager.default.removeItem(at:url)
            }
            return point
        }
    }
}

/// Tracking must actually relocalize and then remain normal on advancing frames.
/// A paused old .normal frame or a restored anchor alone cannot authorize merging.
struct HomeRelocalizationGate {
    enum Tracking { case relocalizing,normal,limited }
    private(set) var ready=false
    private(set) var sawRelocalizing=false
    private var clock=HomePhotoFrameClock()
    private var stableSince:Double?
    mutating func observe(timestamp:Double,now:Double,tracking:Tracking,markerFound:Bool)->Bool {
        let fresh=clock.sample(timestamp:timestamp,now:now)
        if tracking == .relocalizing { sawRelocalizing=true }
        guard fresh,sawRelocalizing,tracking == .normal,markerFound else { stableSince=nil;ready=false;return false }
        if stableSince==nil { stableSince=now }
        ready=now-(stableSince ?? now)>=1
        return ready
    }
}

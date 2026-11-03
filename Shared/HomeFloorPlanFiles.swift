import Foundation

struct HomeFloorPlanFiles {
    let capture:HomeStructureDraftFiles
    struct Loaded { let plan:HomeFloorPlan;let savedDigest:String?;var reviewingNewMerge=false;var reviewingInteriorRepair=false }
    func hasConfirmedCurrentLayout(draft:HomeStructureDraft)throws->Bool {
        let file=capture.directory(draft.id).appendingPathComponent("layout.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return false }
        let value=try JSONDecoder().decode(HomeFloorPlan.self,from:capture.read(file,limit:20_000_000))
        let source=try HomeFloorPlan.sourceDigest(draft)
        guard value.draftID==draft.id,value.coordinateSessionID==draft.coordinateSessionID,value.acceptedAt != nil,value.sourceDigest==source else { return false }
        return try interiorRepair(value,draft:draft)==nil
    }
    /// Recover previously filtered interior walls/openings from the retained
    /// merged capture. Never rewrite or silently approve a saved layout.
    private func interiorRepair(_ saved:HomeFloorPlan,draft:HomeStructureDraft)throws->HomeFloorPlan? {
        guard let merged=try geometry(draft:draft) else { return nil }
        let complete=try HomeFloorPlanReader.make(draft:draft,data:roomData(draft),structureData:merged)
        var next=saved,changed=false
        for index in next.rooms.indices {
            let old=next.rooms[index]
            guard let observed=complete.rooms.first(where:{ $0.id==old.id }) else { throw HomeFloorPlan.Failure.source }
            let ids=Set(old.sourceObjects.map(\.id)),passageIDs=Set(old.internalPassages.map(\.id)+old.plan.openings.map(\.id))
            let missing=observed.sourceObjects.filter { [.wall,.door,.window,.opening].contains($0.kind) && !ids.contains($0.id) }
            let passages=observed.internalPassages.filter { !passageIDs.contains($0.id) }
            guard !missing.isEmpty || !passages.isEmpty else { continue }
            let retainedPassages=old.internalPassages+passages,allowed=Set(retainedPassages.map(\.id))
            var links=old.internalOpeningWalls ?? []
            for link in observed.internalOpeningWalls ?? [] where allowed.contains(link.openingID) && !links.contains(where:{ $0.openingID==link.openingID }) { links.append(link) }
            next.rooms[index] = .init(id:old.id,name:old.name,plan:old.plan,height:old.height,sourceObjects:old.sourceObjects+missing,
                unplacedOpenings:old.unplacedOpenings,internalPassages:retainedPassages,internalOpeningWalls:links.isEmpty ? nil:links)
            changed=true
        }
        guard changed else { return nil };next.acceptedAt=nil
        return next
    }
    private struct GeometrySnapshot:Codable {
        var version=1
        let draftID:UUID
        let coordinateSessionID:UUID
        let sourceDigest:String
        let modelDigest:String?
        let structure:Data
    }
    func geometry(draft:HomeStructureDraft)throws->Data? {
        guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
        let file=capture.directory(draft.id).appendingPathComponent("floor-geometry.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let value=try JSONDecoder().decode(GeometrySnapshot.self,from:capture.read(file,limit:35_000_000))
        guard value.version==1,value.draftID==draft.id,value.coordinateSessionID==draft.coordinateSessionID else { throw HomeFloorPlan.Failure.source }
        guard value.sourceDigest == (try HomeFloorPlan.sourceDigest(draft)),value.modelDigest==draft.modelDigest else { return nil }
        guard (1...25_000_000).contains(value.structure.count) else { throw HomeFloorPlan.Failure.source }
        return value.structure
    }
    /// Cache only public post-merged RoomPlan output. Captures and user edits stay intact.
    func saveGeometry(_ structure:Data,draft:HomeStructureDraft)throws {
        try capture.withDraftLock(draft.id) {
            guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
            try writeGeometrySnapshot(geometrySnapshot(structure,draft:draft),draft:draft)
        }
    }
    // Used under the draft writer lock when saving the model and its exact
    // merged source together. A second StructureBuilder run is unnecessary.
    func geometrySnapshot(_ structure:Data,draft:HomeStructureDraft)throws->Data {
        guard (1...25_000_000).contains(structure.count) else { throw HomeFloorPlan.Failure.source }
        // A parseable scan must reach the editor even when an opening needs
        // correction. Full layout validation belongs to user confirmation.
        _=try HomeFloorPlanReader.make(draft:draft,data:roomData(draft),structureData:structure)
        let snapshot=GeometrySnapshot(draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,sourceDigest:try HomeFloorPlan.sourceDigest(draft),modelDigest:draft.modelDigest,structure:structure)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return try encoder.encode(snapshot)
    }
    func writeGeometrySnapshot(_ bytes:Data,draft:HomeStructureDraft)throws {
        let folder=capture.directory(draft.id),history=folder.appendingPathComponent("floor-geometries")
        if FileManager.default.fileExists(atPath:history.path) { try capture.checkDirectory(history) }
        else { try FileManager.default.createDirectory(at:history,withIntermediateDirectories:false) }
        let version=history.appendingPathComponent(HomeStructureDraft.digest(bytes)+".json")
        if !FileManager.default.fileExists(atPath:version.path) { try bytes.write(to:version,options:.withoutOverwriting) }
        try bytes.write(to:folder.appendingPathComponent("floor-geometry.json"),options:.atomic)
    }
    private func roomData(_ draft:HomeStructureDraft)throws->[UUID:Data] {
        try Dictionary(uniqueKeysWithValues:draft.rooms.map { ($0.id,try capture.read(capture.directory(draft.id).appendingPathComponent($0.filename),limit:20_000_000)) })
    }
    func load(draft:HomeStructureDraft)throws->Loaded {
        guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
        let sourceDigest=try HomeFloorPlan.sourceDigest(draft)
        let folder=capture.directory(draft.id),file=folder.appendingPathComponent("layout.json")
        if FileManager.default.fileExists(atPath:file.path) {
            let bytes=try capture.read(file,limit:20_000_000)
            let value=try JSONDecoder().decode(HomeFloorPlan.self,from:bytes).validated()
            guard value.draftID==draft.id,value.coordinateSessionID==draft.coordinateSessionID,value.acceptedAt != nil else { throw HomeFloorPlan.Failure.source }
            if value.sourceDigest==sourceDigest {
                guard Set(value.rooms.map(\.id))==Set(draft.rooms.map(\.id)) else { throw HomeFloorPlan.Failure.source }
                if let repaired=try interiorRepair(value,draft:draft) {
                    return .init(plan:repaired,savedDigest:HomeStructureDraft.digest(bytes),reviewingInteriorRepair:true)
                }
                return .init(plan:value,savedDigest:HomeStructureDraft.digest(bytes))
            }
            // Adding rooms preserves prior corrections but always requires a new confirmation.
            var prefix=draft;prefix.rooms=Array(draft.rooms.prefix(value.rooms.count));prefix.modelDigest=nil
            guard value.rooms.count<draft.rooms.count,try HomeFloorPlan.sourceDigest(prefix)==value.sourceDigest,
                  Set(value.rooms.map(\.id))==Set(prefix.rooms.map(\.id)) else { throw HomeFloorPlan.Failure.source }
            let data=try roomData(draft),merged=try geometry(draft:draft)
            var expanded=try HomeFloorPlanReader.make(draft:draft,data:data,structureData:merged)
            expanded.id=value.id;expanded.revision=value.revision;expanded.manuallyAdjusted=value.manuallyAdjusted
            // Without merged geometry legacy captures share one unchanged frame.
            // A new system merge may rebase previous rooms; never transplant old
            // coordinates into that new frame. Keep the saved version for review.
            if merged==nil { expanded.rooms=expanded.rooms.map { room in value.rooms.first(where:{ $0.id==room.id }) ?? room } }
            expanded=HomeFloorPlanReader.connectingFullBoundaries(expanded)
            guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
            if merged != nil { expanded.manuallyAdjusted=false }
            return .init(plan:expanded,savedDigest:HomeStructureDraft.digest(bytes),reviewingNewMerge:merged != nil && value.manuallyAdjusted)
        }
        let data=try roomData(draft)
        let plan=try HomeFloorPlanReader.make(draft:draft,data:data,structureData:geometry(draft:draft))
        guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
        return .init(plan:plan,savedDigest:nil)
    }
    func confirm(_ plan:HomeFloorPlan,draft:HomeStructureDraft,expectedDigest:String?)throws->Loaded {
        try capture.withDraftLock(draft.id) { try confirmLocked(plan,draft:draft,expectedDigest:expectedDigest) }
    }
    private func confirmLocked(_ plan:HomeFloorPlan,draft:HomeStructureDraft,expectedDigest:String?)throws->Loaded {
        let sourceDigest=try HomeFloorPlan.sourceDigest(draft)
        guard try capture.load(draft.id)==draft,plan.draftID==draft.id,plan.coordinateSessionID==draft.coordinateSessionID,
              Set(plan.rooms.map(\.id))==Set(draft.rooms.map(\.id)),
              plan.sourceDigest==sourceDigest else { throw HomeFloorPlan.Failure.source }
        var next=try plan.validated()
        let folder=capture.directory(draft.id),file=folder.appendingPathComponent("layout.json")
        if FileManager.default.fileExists(atPath:file.path) {
            let bytes=try capture.read(file,limit:20_000_000)
            guard expectedDigest==HomeStructureDraft.digest(bytes) else { throw HomeFloorPlan.Failure.source }
            let previous=try JSONDecoder().decode(HomeFloorPlan.self,from:bytes).validated()
            guard previous.id==plan.id,previous.revision==plan.revision else { throw HomeFloorPlan.Failure.source }
        } else { guard expectedDigest==nil else { throw HomeFloorPlan.Failure.source } }
        next.id=UUID();next.revision += 1;next.acceptedAt=Date()
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let bytes=try encoder.encode(next),history=folder.appendingPathComponent("layouts")
        if FileManager.default.fileExists(atPath:history.path) { try capture.checkDirectory(history) }
        else { try FileManager.default.createDirectory(at:history,withIntermediateDirectories:false) }
        let version=history.appendingPathComponent(next.id.uuidString+".json")
        try bytes.write(to:version,options:.withoutOverwriting)
        try bytes.write(to:file,options:.atomic)
        return .init(plan:next,savedDigest:HomeStructureDraft.digest(bytes))
    }
}

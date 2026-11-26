import Foundation
import Darwin

/// Local presentation candidates are independent of service approvals and the
/// original Scene document. Selecting one never transplants old binding points.
struct HomeRefinedModel:Codable,Identifiable {
    var version=1
    let id:UUID
    let title:String
    let draftID:UUID
    let layoutDigest:String
    let sourceSceneID:UUID?
    let modelDigest:String
    let catalog:SceneObjectCatalog
    let installedAt:Date
    var wallNameOverrides:[UUID:String]?=nil
    /// This exporter preserves wall names while baking their transforms into
    /// vertices. Only candidates audited against those wall bounds use this map.
    var wallNames:[UUID:String] { wallNameOverrides ?? Self.wallNames(catalog) }
    static func wallNames(_ catalog:SceneObjectCatalog)->[UUID:String] {
        Dictionary(uniqueKeysWithValues:catalog.objects.filter{$0.kind == .wall}.enumerated().map { ($0.element.id,"Wall\($0.offset)") })
    }
    static func validWallNames(_ names:[UUID:String]?,catalog:SceneObjectCatalog)->Bool {
        guard let names else { return true }
        let walls=Set(catalog.objects.filter{$0.kind == .wall}.map(\.id))
        return !names.isEmpty && names.count<=512 && Set(names.keys).isSubset(of:walls) && Set(names.values).count==names.count && names.allSatisfy { id,name in
            name.hasPrefix("HSWall_") && name.hasSuffix(id.uuidString.replacingOccurrences(of:"-",with:"")) && name.count<=128 && name.utf8.allSatisfy{($0>=48 && $0<=57) || ($0>=65 && $0<=90) || ($0>=97 && $0<=122) || $0==95}
        }
    }
}

struct HomeRefinedModelFiles {
    let root:URL
    let capture:HomeStructureDraftFiles
    struct State:Codable {
        var version=1
        var candidate:HomeRefinedModel
        var active=false
        var lamps:[HomeRefinedLamp]=[]
        init(candidate:HomeRefinedModel) { self.candidate=candidate }
        enum CodingKeys:String,CodingKey { case version,candidate,active,lamps }
        init(from decoder:Decoder)throws {
            let c=try decoder.container(keyedBy:CodingKeys.self)
            version=try c.decode(Int.self,forKey:.version);candidate=try c.decode(HomeRefinedModel.self,forKey:.candidate)
            active=try c.decode(Bool.self,forKey:.active);lamps=try c.decodeIfPresent([HomeRefinedLamp].self,forKey:.lamps) ?? []
        }
    }
    struct Loaded { let state:State;let url:URL;let digest:String;let layout:HomeFloorPlan }
    static var application:Self {
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene")
        return .init(root:support.appendingPathComponent("RefinedModels"),capture:.init(root:support.appendingPathComponent("CreationDrafts")))
    }
    func modelURL(_ id:UUID)->URL { root.appendingPathComponent(id.uuidString+".usdz") }
    private var stateURL:URL { root.appendingPathComponent("selection.json") }
    private var safe:HomeStructureDraftFiles { .init(root:root) }
    private func withSelectionLock<T>(_ operation:()throws->T)throws->T {
        if !FileManager.default.fileExists(atPath:root.path) { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true) }
        try safe.checkDirectory(root)
        let handle=open(root.appendingPathComponent(".selection-write-lock").path,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard handle>=0 else{throw Failure.changed};defer{close(handle)}
        guard flock(handle,LOCK_EX|LOCK_NB)==0 else{throw Failure.changed};defer{_=flock(handle,LOCK_UN)}
        return try operation()
    }
    func load(sourceSceneID:UUID?)throws->Loaded? {
        guard FileManager.default.fileExists(atPath:stateURL.path) else { return nil }
        try safe.checkDirectory(root)
        let bytes=try safe.read(stateURL,limit:2_000_000),value=try JSONDecoder().decode(State.self,from:bytes),record=value.candidate
        guard value.version==1,record.version==1,!record.title.isEmpty,record.title.count<=80,
              HomeStructureDraft.isDigest(record.modelDigest),HomeStructureDraft.isDigest(record.layoutDigest),record.catalog.isValid,
              record.catalog.modelDigest==record.modelDigest,record.catalog.scanDigest==record.layoutDigest else { throw Failure.invalid }
        guard HomeRefinedModel.validWallNames(record.wallNameOverrides,catalog:record.catalog) else { throw Failure.invalid }
        let file=modelURL(record.id)
        guard HomeStructureDraft.digest(try safe.read(file,limit:100_000_000))==record.modelDigest else { throw Failure.invalid }
        // Stale geometry is retained on disk but must not become the current home.
        guard sourceSceneID==record.sourceSceneID else { return nil }
        let layout=try currentLayout(record.draftID)
        guard layout.digest==record.layoutDigest else { return nil }
        guard HomeRefinedLamp.valid(value.lamps,layout:layout) else { throw Failure.invalid }
        return .init(state:value,url:file,digest:HomeStructureDraft.digest(bytes),layout:layout)
    }
    private func currentLayout(_ draftID:UUID)throws->HomeFloorPlan {
        let draft=try capture.load(draftID),files=HomeFloorPlanFiles(capture:capture)
        guard try files.hasConfirmedCurrentLayout(draft:draft) else { throw Failure.changed }
        let plan=try files.load(draft:draft).plan
        guard plan.acceptedAt != nil else { throw Failure.changed };return plan
    }
    /// Caller has already verified the actual RealityKit asset and its wall map.
    /// This only stages a candidate; adoption is a separate user action.
    @discardableResult func install(source:URL,expectedModelDigest:String,title:String,draftID:UUID,expectedLayoutDigest:String,sourceSceneID:UUID?,catalog:SceneObjectCatalog,wallNames:[UUID:String]?=nil,activate:Bool=false)throws->Loaded {
        try capture.withDraftLock(draftID) {
          try withSelectionLock {
            let layout=try currentLayout(draftID)
            guard layout.digest==expectedLayoutDigest,catalog.scanDigest==layout.digest,
                  catalog.sceneID==layout.id,catalog.modelDigest==expectedModelDigest,catalog.isValid,
                  !title.isEmpty,title.count<=80,HomeRefinedModel.validWallNames(wallNames,catalog:catalog) else { throw Failure.changed }
            let data=try capture.read(source,limit:100_000_000)
            guard !data.isEmpty,HomeStructureDraft.digest(data)==expectedModelDigest else { throw Failure.invalid }
            if FileManager.default.fileExists(atPath:root.path) { try safe.checkDirectory(root) }
            else { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);try safe.checkDirectory(root) }
            // Re-delivery of the same file is idempotent and preserves the selection.
            let previous=try load(sourceSceneID:sourceSceneID)
            if let old=previous,old.state.candidate.modelDigest==expectedModelDigest,
               old.state.candidate.draftID==draftID,old.state.candidate.layoutDigest==layout.digest,
               old.state.candidate.wallNameOverrides==wallNames {
                if activate && !old.state.active { var next=old.state;next.active=true;try write(next);guard let loaded=try load(sourceSceneID:sourceSceneID) else{throw Failure.changed};return loaded }
                return old
            }
            if FileManager.default.fileExists(atPath:stateURL.path) {
                let old=try safe.read(stateURL,limit:2_000_000),state=try JSONDecoder().decode(State.self,from:old)
                let directory=root.appendingPathComponent("History",isDirectory:true)
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);try safe.checkDirectory(directory)
                let file=directory.appendingPathComponent(state.candidate.id.uuidString+"-"+HomeStructureDraft.digest(old)+".json")
                if !FileManager.default.fileExists(atPath:file.path) { try old.write(to:file,options:.withoutOverwriting) }
            }
            let record=HomeRefinedModel(id:UUID(),title:title,draftID:draftID,layoutDigest:layout.digest,sourceSceneID:sourceSceneID,modelDigest:expectedModelDigest,catalog:catalog,installedAt:Date(),wallNameOverrides:wallNames)
            try data.write(to:modelURL(record.id),options:.withoutOverwriting)
            var next=State(candidate:record);next.active=activate
            // Only an exactly unchanged source frame can retain known lamp points.
            if let previous,previous.state.candidate.draftID==draftID,previous.state.candidate.layoutDigest==layout.digest { next.lamps=previous.state.lamps }
            try write(next)
            guard let value=try load(sourceSceneID:sourceSceneID) else { throw Failure.changed };return value
          }
        }
    }
    @discardableResult func select(active:Bool,expected:Loaded,sourceSceneID:UUID?)throws->Loaded {
        try capture.withDraftLock(expected.state.candidate.draftID) {
          try withSelectionLock {
            guard let current=try load(sourceSceneID:sourceSceneID),current.digest==expected.digest else { throw Failure.changed }
            var next=current.state;next.active=active;try write(next)
            guard let result=try load(sourceSceneID:sourceSceneID) else { throw Failure.changed };return result
          }
        }
    }
    private func write(_ state:State)throws {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        try encoder.encode(state).write(to:stateURL,options:.atomic)
    }
    @discardableResult func save(lamps:[HomeRefinedLamp],contextID:String,expected:Loaded,sourceSceneID:UUID?)throws->Loaded {
        try capture.withDraftLock(expected.state.candidate.draftID) {
          try withSelectionLock {
            guard UUID(uuidString:contextID) != nil,lamps.allSatisfy({$0.contextID==contextID}),
                  let current=try load(sourceSceneID:sourceSceneID),current.digest==expected.digest else { throw Failure.changed }
            var next=current.state
            next.lamps=next.lamps.filter{$0.contextID != contextID}+lamps
            guard HomeRefinedLamp.valid(next.lamps,layout:current.layout) else { throw Failure.invalid }
            try write(next)
            guard let result=try load(sourceSceneID:sourceSceneID) else { throw Failure.changed };return result
          }
        }
    }
    enum Failure:LocalizedError {
        case invalid,changed
        var errorDescription:String? { self == .invalid ? "精修模型未通过文件校验，请重新导入。":"户型或小屋资料已更新，请使用对应版本的精修模型。" }
    }
}

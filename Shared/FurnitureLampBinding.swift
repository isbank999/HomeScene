import Foundation

struct FurnitureLampPolicy:Equatable {
    let powerType:String
    let lightServiceType:String
    var switchServiceType:String?=nil
    var outletServiceType:String?=nil
    var brightnessType:String?=nil
    var temperatureType:String?=nil
    func isCircuit(_ control:DeviceControl)->Bool {
        control.serviceType != lightServiceType && (control.serviceType==switchServiceType || control.serviceType==outletServiceType)
    }
    func isCandidate(_ control:DeviceControl)->Bool {
        control.type==powerType && (control.serviceType==lightServiceType || isCircuit(control)) && control.readable && control.writable
    }
    func supports(_ control:DeviceControl,circuitConfirmed:Bool=false)->Bool {
        isCandidate(control) && (control.serviceType==lightServiceType || circuitConfirmed)
    }
}
/// Targets belong to the object/scan, so replacing its display model preserves an explicit binding.
struct FurnitureLampBinding:Codable,Equatable,Identifiable {
    let objectID:UUID
    let sourceScanDigest:String
    let control:ControlID
    var localControls:[String:ControlID]?=nil
    /// Explicit lighting-use approval belongs to an exact target in a local context.
    var circuitApprovals:[String:ControlID]?=nil
    var id:UUID { objectID }
    var isValid:Bool {
        SceneObjectCatalog.isDigest(sourceScanDigest) && (localControls?.count ?? 0)<=100
        && (localControls?.keys.allSatisfy { UUID(uuidString:$0) != nil } ?? true)
        && (circuitApprovals?.count ?? 0)<=100
        && (circuitApprovals?.allSatisfy { UUID(uuidString:$0.key) != nil && resolved(contextID:$0.key)==$0.value } ?? true)
    }
    func resolved(contextID:String)->ControlID { localControls?[contextID] ?? control }
    func approvesCircuit(contextID:String)->Bool { circuitApprovals?[contextID]==resolved(contextID:contextID) }
    func mapped(to control:ControlID,contextID:String,circuitConfirmed:Bool=false)throws->Self {
        guard UUID(uuidString:contextID) != nil else { throw ScenePackage.Failure.invalid }
        var next=self;if next.localControls==nil { next.localControls=[:] };next.localControls?[contextID]=control
        next.circuitApprovals?.removeValue(forKey:contextID)
        if circuitConfirmed { if next.circuitApprovals==nil { next.circuitApprovals=[:] };next.circuitApprovals?[contextID]=control }
        if next.circuitApprovals?.isEmpty==true { next.circuitApprovals=nil }
        guard next.isValid else { throw ScenePackage.Failure.invalid };return next
    }
    static func valid(_ values:[Self],models:[FurnitureModelRecord])->Bool {
        values.count<=100 && Set(values.map(\.objectID)).count==values.count && values.allSatisfy { value in
            value.isValid && models.contains { $0.objectID==value.objectID && $0.sourceScanDigest==value.sourceScanDigest }
        }
    }
}
struct FurnitureLampTarget:Equatable {
    let objectID:UUID
    let modelID:UUID
    let control:ControlID
    var circuitConfirmed:Bool=false
}
enum FurnitureLampStatus:String {
    case on,off,busy,offline,unknown,unmatched,denied,unsupported,failed
    var title:String {
        switch self { case .on:return "开";case .off:return "关";case .busy:return "处理中";case .offline:return "离线";case .unknown:return "状态未知";case .unmatched:return "当前设备未匹配";case .denied:return "未授权家庭访问";case .unsupported:return "不是可读写的灯光开关";case .failed:return "控制／读取失败" }
    }
}
struct FurnitureLampState:Equatable {
    let status:FurnitureLampStatus
    let canToggle:Bool
    static func evaluate(control:DeviceControl?,authorized:Bool,busy:Bool,error:String?,policy:FurnitureLampPolicy,circuitConfirmed:Bool=false)->Self {
        guard authorized else { return .init(status:.denied,canToggle:false) }
        guard let control else { return .init(status:.unmatched,canToggle:false) }
        guard policy.supports(control,circuitConfirmed:circuitConfirmed) else { return .init(status:.unsupported,canToggle:false) }
        guard control.reachable else { return .init(status:.offline,canToggle:false) }
        guard !busy else { return .init(status:.busy,canToggle:false) }
        if error != nil { return .init(status:.failed,canToggle:true) }
        guard let value=control.value,value.doubleValue==0 || value.doubleValue==1 else { return .init(status:.unknown,canToggle:true) }
        return .init(status:value.boolValue ? .on:.off,canToggle:true)
    }
}
extension HomeRoomRecord {
    func validLampBindings(in scene:SceneDocument)->Bool {
        guard FurnitureLampBinding.valid(lampBindings ?? [],models:furnitureModels ?? []) else { return false }
        return (lampBindings ?? []).allSatisfy { binding in
            if binding.sourceScanDigest != scene.assets?.scan { return true } // Historical scan: retained, never active.
            return object(id:binding.objectID,in:scene) != nil
        }
    }
    func lampTargets(in scene:SceneDocument,contextID:String)->[FurnitureLampTarget] {
        guard sceneID==scene.id,validLampBindings(in:scene),scene.allowsDevicePlacement else { return [] }
        return (lampBindings ?? []).compactMap { binding in
            guard binding.sourceScanDigest==scene.assets?.scan,
                  let pose=furniturePlacements?.first(where:{ $0.objectID==binding.objectID && $0.sourceScanDigest==binding.sourceScanDigest }),
                  let model=furnitureModels?.first(where:{ $0.id==pose.modelID }),matches(model:model,in:scene) else { return nil }
            return FurnitureLampTarget(objectID:binding.objectID,modelID:model.id,control:binding.resolved(contextID:contextID),circuitConfirmed:binding.approvesCircuit(contextID:contextID))
        }
    }
    func preservingLampMappings(from current:HomeRoomRecord,contextID:String)throws->Self {
        var next=self
        if sceneID==current.sceneID,UUID(uuidString:contextID) != nil {
            for i in next.lampBindings?.indices ?? (0..<0) {
                guard let incoming=next.lampBindings?[i],let saved=current.lampBindings?.first(where:{ $0.objectID==incoming.objectID && $0.sourceScanDigest==incoming.sourceScanDigest }),let target=saved.localControls?[contextID] else { continue }
                next.lampBindings?[i]=try incoming.mapped(to:target,contextID:contextID,circuitConfirmed:saved.approvesCircuit(contextID:contextID))
            }
        };return next
    }
}
extension WholeHomeStore {
    func lampTargets(for scene:SceneDocument,contextID:String)->[FurnitureLampTarget] {
        document.rooms.first(where:{ $0.sceneID==scene.id })?.lampTargets(in:scene,contextID:contextID) ?? []
    }
}
struct FurnitureLampProposal {
    let roomID:UUID
    let objectID:UUID
    let binding:FurnitureLampBinding?
    private let roomFingerprint:Data
    private let sceneFingerprint:Data
    private let model:FurnitureModelRecord?
    static func prepare(scene:SceneDocument,room:HomeRoomRecord,objectID:UUID,selected:DeviceControl?,contextID:String,policy:FurnitureLampPolicy,circuitConfirmed:Bool=false)throws->Self {
        let scene=try scene.validated();guard room.sceneID==scene.id,room.validLampBindings(in:scene) else { throw Failure.changed }
        let binding:FurnitureLampBinding?,model:FurnitureModelRecord?
        if let selected {
            guard policy.supports(selected,circuitConfirmed:circuitConfirmed),UUID(uuidString:contextID) != nil,
                  let pose=room.furniturePlacements?.first(where:{ $0.objectID==objectID }),let record=room.furnitureModels?.first(where:{ $0.id==pose.modelID }),room.matches(model:record,in:scene) else { throw Failure.invalid }
            let previous=room.lampBindings?.first { $0.objectID==objectID && $0.sourceScanDigest==record.sourceScanDigest }
            binding=try (previous ?? FurnitureLampBinding(objectID:objectID,sourceScanDigest:record.sourceScanDigest,control:selected.id)).mapped(to:selected.id,contextID:contextID,circuitConfirmed:policy.isCircuit(selected) && circuitConfirmed);model=record
        } else {
            guard room.lampBindings?.contains(where:{ $0.objectID==objectID })==true else { throw Failure.invalid };binding=nil;model=nil
        }
        return try Self(roomID:room.id,objectID:objectID,binding:binding,roomFingerprint:LampBindingFingerprint.encode(room),sceneFingerprint:LampBindingFingerprint.encode(scene),model:model)
    }
    fileprivate func validate(room:HomeRoomRecord,root:URL,projectDirectory:URL)throws {
        guard room.id==roomID,try LampBindingFingerprint.encode(room)==roomFingerprint else { throw Failure.changed }
        let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:root.appendingPathComponent("scene.json"))).validated()
        guard try LampBindingFingerprint.encode(scene)==sceneFingerprint else { throw Failure.changed }
        for file in [root.appendingPathComponent("scene.json"),root.appendingPathComponent(scene.modelFile),root.appendingPathComponent(scene.modelFile+".json")] {
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]);guard values.isRegularFile==true,values.isSymbolicLink != true else { throw Failure.changed }
        }
        let assets=try SceneAssetDigests(modelURL:root.appendingPathComponent(scene.modelFile),scanURL:root.appendingPathComponent(scene.modelFile+".json"))
        guard scene.assets?.model==assets.model,scene.assets?.scan==assets.scan,try SceneObjectCatalog.read(Data(contentsOf:root.appendingPathComponent(scene.modelFile+".json")),sceneID:scene.id,assets:assets).objects==scene.catalog?.objects else { throw Failure.changed }
        if let model { try FurnitureModelFiles.validate(projectDirectory.appendingPathComponent("furniture").appendingPathComponent(model.filename),digest:model.digest) }
    }
    enum Failure:LocalizedError {
        case invalid,changed
        var errorDescription:String? { self == .invalid ? "请选择当前已摆放模型和可读写的灯光电源开关。":"房间、项目或模型已变化，请关闭绑定页后重开；原资料已保留。" }
    }
}
extension WholeHomeStore {
    @discardableResult func saveLampBinding(_ proposal:FurnitureLampProposal,expectedRevision:Int)->Bool {
        do {
            guard document.revision==expectedRevision,let index=document.rooms.firstIndex(where:{ $0.id==proposal.roomID }) else { throw FurnitureLampProposal.Failure.changed }
            try proposal.validate(room:document.rooms[index],root:roomDirectory(document.rooms[index]),projectDirectory:directory)
            var next=document,values=next.rooms[index].lampBindings ?? [];values.removeAll { $0.objectID==proposal.objectID };if let binding=proposal.binding { values.append(binding) }
            next.rooms[index].lampBindings=values.isEmpty ? nil:values
            return commit(next)
        } catch { self.error="灯具绑定未保存："+error.localizedDescription;return false }
    }
}

enum LampBindingFingerprint {
    static func encode<T:Encodable>(_ value:T)throws->Data { let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys;return try encoder.encode(value) }
}

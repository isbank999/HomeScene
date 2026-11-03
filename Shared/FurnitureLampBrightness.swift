import Foundation

extension ControlID {
    func sameService(as other:Self)->Bool { home==other.home && accessory==other.accessory && service==other.service }
}

/// A slider chooses an allowed value by index; moving it never submits a command.
struct LampBrightnessScale:Equatable {
    let values:[Double]
    init?(_ metadata:ControlNumberMetadata?) {
        let low=metadata?.minimum ?? 0,high=metadata?.maximum ?? 100,step=metadata?.step ?? 1
        guard low.isFinite,high.isFinite,step.isFinite,low>=0,high<=100,low<high,step>0 else { return nil }
        if let valid=metadata?.validValues {
            guard !valid.isEmpty,valid.count<=1001,valid.allSatisfy({ value in
                value.isFinite && value>=low && value<=high && abs((value-low)/step-((value-low)/step).rounded())<0.00001
            }) else { return nil }
            values=Array(Set(valid)).sorted()
        } else {
            let count=floor((high-low)/step+0.000001)+1
            guard count>=2,count<=1001 else { return nil }
            values=(0..<Int(count)).map { low+Double($0)*step }
        }
        guard values.count>=2 else { return nil }
    }
    func contains(_ value:Double)->Bool { value.isFinite && values.contains { abs($0-value)<0.000001 } }
    func index(nearest value:Double?)->Int {
        guard let value,value.isFinite else { return 0 }
        return values.indices.min { abs(values[$0]-value)<abs(values[$1]-value) } ?? 0
    }
    func value(at index:Double)->Double? {
        guard index.isFinite,index>=0,index<Double(values.count),index==index.rounded() else { return nil }
        return values[Int(index)]
    }
}

struct FurnitureLampBrightness:Equatable {
    let power:ControlID
    let id:ControlID
    let scale:LampBrightnessScale
    static func resolve(power:DeviceControl?,controls:[DeviceControl],policy:FurnitureLampPolicy)->Self? {
        guard let power,policy.supports(power),power.serviceType==policy.lightServiceType,let type=policy.brightnessType else { return nil }
        let matches=controls.filter { $0.id.sameService(as:power.id) && $0.type==type && $0.serviceType==policy.lightServiceType && $0.readable && $0.writable }
        guard matches.count==1,let numeric=matches.first,let scale=LampBrightnessScale(numeric.numberMetadata) else { return nil }
        return .init(power:power.id,id:numeric.id,scale:scale)
    }
    func canSubmit(_ value:Double,target:FurnitureLampTarget,controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,policy:FurnitureLampPolicy)->Bool {
        guard authorized,target.control==power,scale.contains(value),!busy.contains(where:{ $0.sameService(as:power) }),
              let source=controls.first(where:{ $0.id==power }),source.reachable,
              let numeric=controls.first(where:{ $0.id==id }),numeric.reachable,
              Self.resolve(power:source,controls:controls,policy:policy)==self else { return false }
        return true
    }
}

struct FurnitureLampPanelRoom:Identifiable {
    let id:UUID
    let name:String
    let targets:[FurnitureLampTarget]
    let titles:[UUID:String]
    let issue:String?
}

extension WholeHomeStore {
    func lampTargetIsCurrent(_ target:FurnitureLampTarget,roomID:UUID,current:SceneDocument,contextID:String)->Bool {
        guard let data=try? Data(contentsOf:directory.appendingPathComponent("project.json")),
              let disk=try? JSONDecoder().decode(WholeHomeDocument.self,from:data),disk.isValid,
              disk.id==document.id,disk.revision==document.revision else { return false }
        return lampPanelRooms(current:current,contextID:contextID).first(where:{ $0.id==roomID })?.targets.contains(target)==true
    }
    /// Read snapshots without SceneStore initialization or any migration/write side effects.
    func lampPanelRooms(current:SceneDocument,contextID:String)->[FurnitureLampPanelRoom] {
        document.rooms.map { room in
            do {
                let scene:SceneDocument
                if room.sceneID==current.id { scene=try current.validated() }
                else {
                    let url=roomDirectory(room).appendingPathComponent("scene.json")
                    let info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                    guard info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=1_000_000 else { throw ScenePackage.Failure.invalid }
                    scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:url)).validated()
                }
                let targets=room.lampTargets(in:scene,contextID:contextID)
                let titles=Dictionary(uniqueKeysWithValues:(room.furnitureModels ?? []).map { ($0.id,$0.title) })
                let issue=scene.allowsDevicePlacement ? nil:"此房间尚未确认户型；请先打开房间核对。"
                return .init(id:room.id,name:room.name,targets:targets,titles:titles,issue:issue)
            } catch { return .init(id:room.id,name:room.name,targets:[],titles:[:],issue:"房间资料无法读取，请重新打开项目检查。") }
        }
    }
}

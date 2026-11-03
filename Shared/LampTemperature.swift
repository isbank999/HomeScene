import Foundation

struct LampTemperatureScale:Equatable {
    /// Descending mired values present the slider from warm to cool (ascending Kelvin).
    let values:[Double]
    init?(_ metadata:ControlNumberMetadata?) {
        guard let low=metadata?.minimum,let high=metadata?.maximum else { return nil }
        let step=metadata?.step ?? 1
        guard low.isFinite,high.isFinite,step.isFinite,low>=1,high<=1_000_000,low<high,
              low==low.rounded(),high==high.rounded(),step>=1,step==step.rounded() else { return nil }
        if let valid=metadata?.validValues {
            guard !valid.isEmpty,valid.count<=10001,valid.allSatisfy({ $0.isFinite && $0==$0.rounded() && $0>=low && $0<=high && abs(($0-low)/step-(($0-low)/step).rounded())<0.000001 }) else { return nil }
            values=Array(Set(valid)).sorted(by:>)
        } else {
            let count=floor((high-low)/step)+1;guard count>=2,count<=10001 else { return nil }
            values=(0..<Int(count)).reversed().map { low+Double($0)*step }
        }
        guard values.count>=2 else { return nil }
    }
    static func kelvin(_ mired:Double)->Double? { mired.isFinite && mired>0 ? 1_000_000/mired:nil }
    func contains(_ value:Double)->Bool { value.isFinite && values.contains(value) }
    func index(nearestMired value:Double?)->Int {
        guard let value,value.isFinite else { return 0 }
        return values.indices.min { abs(values[$0]-value)<abs(values[$1]-value) } ?? 0
    }
    func index(nearestKelvin value:Double)->Int? {
        guard value.isFinite,value>0 else { return nil }
        return values.indices.min { abs(1_000_000/values[$0]-value)<abs(1_000_000/values[$1]-value) }
    }
    func value(at index:Double)->Double? {
        guard index.isFinite,index>=0,index<Double(values.count),index==index.rounded() else { return nil };return values[Int(index)]
    }
}
struct FurnitureLampTemperature:Equatable {
    let power:ControlID
    let id:ControlID
    let scale:LampTemperatureScale
    static func resolve(power:DeviceControl?,controls:[DeviceControl],policy:FurnitureLampPolicy)->Self? {
        guard let power,policy.supports(power),let type=policy.temperatureType else { return nil }
        let matches=controls.filter { $0.id.sameService(as:power.id) && $0.type==type && $0.serviceType==policy.lightServiceType && $0.readable && $0.writable }
        guard matches.count==1,let numeric=matches.first,let scale=LampTemperatureScale(numeric.numberMetadata) else { return nil }
        return .init(power:power.id,id:numeric.id,scale:scale)
    }
    func canSubmit(_ value:Double,target:FurnitureLampTarget,controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,policy:FurnitureLampPolicy)->Bool {
        guard authorized,target.control==power,scale.contains(value),!busy.contains(where:{ $0.sameService(as:power) }),
              let source=controls.first(where:{ $0.id==power }),source.reachable,controls.first(where:{ $0.id==id })?.reachable==true,
              Self.resolve(power:source,controls:controls,policy:policy)==self else { return false };return true
    }
}

enum LampParameterChange:Equatable {
    case brightness(FurnitureLampBrightness,Double),temperature(FurnitureLampTemperature,Double)
    var id:ControlID { switch self { case .brightness(let d,_):return d.id;case .temperature(let d,_):return d.id } }
    var power:ControlID { switch self { case .brightness(let d,_):return d.power;case .temperature(let d,_):return d.power } }
    var value:Double { switch self { case .brightness(_,let v),.temperature(_,let v):return v } }
    var title:String { switch self { case .brightness:return "亮度";case .temperature:return "色温" } }
    func display(_ actual:Double)->String {
        switch self { case .brightness:return String(format:"%.1f%%",actual);case .temperature:return LampTemperatureScale.kelvin(actual).map { String(format:"约 %.0f K",$0) } ?? "未知" }
    }
    var summary:String { title+" "+display(value) }
    func accepts(_ actual:Double)->Bool {
        switch self { case .brightness(let d,_):return d.scale.contains(actual);case .temperature(let d,_):return d.scale.contains(actual) }
    }
    func canSubmit(target:FurnitureLampTarget,controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,policy:FurnitureLampPolicy)->Bool {
        switch self { case .brightness(let d,let v):return d.canSubmit(v,target:target,controls:controls,authorized:authorized,busy:busy,policy:policy)
        case .temperature(let d,let v):return d.canSubmit(v,target:target,controls:controls,authorized:authorized,busy:busy,policy:policy) }
    }
}
struct LampAdjustment:Equatable {
    let target:FurnitureLampTarget
    let steps:[LampParameterChange]
    var isValid:Bool {
        (1...2).contains(steps.count) && Set(steps.map(\.id)).count==steps.count
        && Set(steps.map(\.title)).count==steps.count && steps.allSatisfy { $0.power==target.control && $0.id != target.control && $0.id.sameService(as:target.control) && $0.accepts($0.value) }
    }
    func canSubmit(controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,policy:FurnitureLampPolicy)->Bool {
        isValid && steps.allSatisfy { $0.canSubmit(target:target,controls:controls,authorized:authorized,busy:busy,policy:policy) }
    }
}

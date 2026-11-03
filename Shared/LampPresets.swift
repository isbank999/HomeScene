import Foundation
import Combine

struct LampPresetSettings:Codable,Equatable {
    var brightness:Double?
    var mired:Double?
    var isValid:Bool {
        (brightness != nil || mired != nil)
        && (brightness.map { $0.isFinite && (0...100).contains($0) } ?? true)
        && (mired.map { $0.isFinite && (1...1_000_000).contains($0) && $0==$0.rounded() } ?? true)
    }
    func plan(target:FurnitureLampTarget,controls:[DeviceControl],policy:FurnitureLampPolicy)throws->LampAdjustment {
        guard isValid else { throw LampPresetFailure.invalid }
        let power=controls.first { $0.id==target.control };var steps:[LampParameterChange]=[]
        if let mired {
            guard let descriptor=FurnitureLampTemperature.resolve(power:power,controls:controls,policy:policy),descriptor.scale.contains(mired) else { throw LampPresetFailure.unsupported }
            steps.append(.temperature(descriptor,mired))
        }
        if let brightness {
            guard let descriptor=FurnitureLampBrightness.resolve(power:power,controls:controls,policy:policy),descriptor.scale.contains(brightness) else { throw LampPresetFailure.unsupported }
            steps.append(.brightness(descriptor,brightness))
        }
        let plan=LampAdjustment(target:target,steps:steps);guard plan.isValid else { throw LampPresetFailure.invalid };return plan
    }
    /// Built-ins are suggestions snapped to this device, always reviewed before sending.
    static func suggestion(brightness:Double,kelvin:Double,target:FurnitureLampTarget,controls:[DeviceControl],policy:FurnitureLampPolicy)throws->Self {
        guard brightness.isFinite,(0...100).contains(brightness),kelvin.isFinite,kelvin>0 else { throw LampPresetFailure.invalid }
        let power=controls.first { $0.id==target.control };var result=Self()
        if let descriptor=FurnitureLampBrightness.resolve(power:power,controls:controls,policy:policy) { result.brightness=descriptor.scale.values[descriptor.scale.index(nearest:brightness)] }
        if let descriptor=FurnitureLampTemperature.resolve(power:power,controls:controls,policy:policy),let index=descriptor.scale.index(nearestKelvin:kelvin) { result.mired=descriptor.scale.values[index] }
        guard result.isValid else { throw LampPresetFailure.unsupported };return result
    }
}
struct LampPreset:Codable,Equatable,Identifiable {
    let id:UUID
    let contextID:String
    let power:ControlID
    var name:String
    var settings:LampPresetSettings
    var isValid:Bool { UUID(uuidString:contextID) != nil && !name.isEmpty && name.count<=40 && name==name.trimmingCharacters(in:.whitespacesAndNewlines) && settings.isValid }
}
struct LampPresetDocument:Codable,Equatable {
    var version=1
    var id=UUID()
    var revision=0
    var presets:[LampPreset]=[]
    var isValid:Bool { version==1 && revision>=0 && presets.count<=100 && Set(presets.map(\.id)).count==presets.count && presets.allSatisfy(\.isValid) }
}
enum LampPresetFailure:LocalizedError {
    case invalid,unsupported,changed
    var errorDescription:String? {
        switch self { case .invalid:return "预设名称或参数无效，原预设保持。"
        case .unsupported:return "这盏灯不再支持预设中的参数或数值；未自动跳过或改写，请重新调节。"
        case .changed:return "预设文件已变化或无法验证，请关闭面板重开；原文件未覆盖。" }
    }
}
@MainActor final class LampPresetStore:ObservableObject {
    @Published private(set) var document=LampPresetDocument()
    @Published var error:String?
    let directory:URL
    var file:URL { directory.appendingPathComponent("LampPresets.json") }
    init(directory:URL?=nil) {
        self.directory=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/Lighting")
        if FileManager.default.fileExists(atPath:file.path) {
            do { document=try read() } catch { self.error=error.localizedDescription }
        }
    }
    private func read()throws->LampPresetDocument {
        let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=1_000_000 else { throw LampPresetFailure.changed }
        let loaded=try JSONDecoder().decode(LampPresetDocument.self,from:Data(contentsOf:file));guard loaded.isValid else { throw LampPresetFailure.changed };return loaded
    }
    func presets(contextID:String,power:ControlID)->[LampPreset] { document.presets.filter { $0.contextID==contextID && $0.power==power } }
    @discardableResult func save(name:String,settings:LampPresetSettings,contextID:String,power:ControlID,expectedRevision:Int)->Bool {
        var next=document
        next.presets.append(.init(id:UUID(),contextID:contextID,power:power,name:name.trimmingCharacters(in:.whitespacesAndNewlines),settings:settings))
        return commit(next,expectedRevision:expectedRevision)
    }
    @discardableResult func remove(_ id:UUID,contextID:String,power:ControlID,expectedRevision:Int)->Bool {
        guard document.presets.contains(where:{ $0.id==id && $0.contextID==contextID && $0.power==power }) else { error=LampPresetFailure.changed.localizedDescription;return false }
        var next=document;next.presets.removeAll { $0.id==id };return commit(next,expectedRevision:expectedRevision)
    }
    private func commit(_ next:LampPresetDocument,expectedRevision:Int)->Bool {
        do {
            guard document.revision==expectedRevision else { throw LampPresetFailure.changed }
            if FileManager.default.fileExists(atPath:file.path) { guard try read()==document else { throw LampPresetFailure.changed } }
            else { guard document.revision==0 else { throw LampPresetFailure.changed } }
            var next=next;next.revision += 1;guard next.isValid else { throw LampPresetFailure.invalid }
            let data=try JSONEncoder().encode(next);guard data.count<=1_000_000 else { throw LampPresetFailure.invalid }
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try data.write(to:file,options:.atomic);document=next;error=nil;return true
        } catch { self.error=error.localizedDescription;return false }
    }
}

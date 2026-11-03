import Foundation
import Combine
import HomeKit

// Swift 5 mode intentionally used for ObjC delegate interoperability.
@MainActor
final class HomeStore: NSObject, ObservableObject, HMHomeManagerDelegate, HMHomeDelegate, HMAccessoryDelegate {
    @Published private(set) var controls: [DeviceControl] = []
    @Published private(set) var authorized = false
    @Published private(set) var ready = false
    @Published private(set) var busy: Set<ControlID> = []
    @Published private(set) var commandPhases: [ControlID: ControlCommandPhase] = [:]
    @Published private(set) var controlErrors: [ControlID: String] = [:]
    private let commands = ControlCommandExecutor()
    private let lampAdjustments=LampAdjustmentExecutor()
    @Published private(set) var lampAdjustmentReports:[ControlID:String]=[:]
    @Published var message: String?
    let bindingContextID: String = {
        let key = "HomeScene.bindingContextID"
        if let value = UserDefaults.standard.string(forKey: key), UUID(uuidString: value) != nil { return value }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }()
    private var manager: HMHomeManager!
    private var characteristics: [ControlID: HMCharacteristic] = [:]
    private var accessories: [ControlID: HMAccessory] = [:]
    private var subscribing: Set<UUID> = []
    private var statusReads:Set<ControlID>=[]
    @Published private(set) var statusUpdates:[ControlID:Date]=[:]
    var readingControls:Set<ControlID> { statusReads }
    private var failedReads: Set<UUID> = []
    override init() {
        super.init()
        commands.onBusyChange = { [weak self] _ in self?.publishBusy() }
        lampAdjustments.onBusyChange = { [weak self] _ in self?.publishBusy() }
        manager = HMHomeManager()
        manager.delegate = self
    }
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in self.ready = true; self.refresh() }
    }
    nonisolated func homeManagerDidUpdateAuthorizationStatus(_ manager: HMHomeManager) {
        Task { @MainActor in
            if manager.authorizationStatus.contains(.determined) { self.ready = true }
            self.refresh()
        }
    }
    nonisolated func home(_ home: HMHome, didAdd accessory: HMAccessory) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func home(_ home: HMHome, didRemove accessory: HMAccessory) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        Task { @MainActor in self.refresh() }
    }
    nonisolated func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        Task { @MainActor in
            guard self.authorized, self.characteristics.values.contains(where: { $0 === characteristic }) else { return }
            self.failedReads.remove(characteristic.uniqueIdentifier)
            for (id,c) in self.characteristics where c === characteristic { self.statusUpdates[id]=Date() }
            self.clearErrors(for: characteristic)
            self.publish()
        }
    }
    private let types: Set<String> = [HMCharacteristicTypePowerState,
        HMCharacteristicTypeBrightness, HMCharacteristicTypeColorTemperature,
        HMCharacteristicTypeCurrentTemperature, HMCharacteristicTypeTargetTemperature,
        HMCharacteristicTypeActive, HMCharacteristicTypeTargetHeatingCooling,
        HMCharacteristicTypeTargetHeaterCoolerState, HMCharacteristicTypeCoolingThreshold,
        HMCharacteristicTypeHeatingThreshold]
    func refresh() {
        authorized = manager.authorizationStatus.contains(.authorized)
        let previous = characteristics,previousBusy=busy
        var readCandidates:[ControlID:HMCharacteristic]=[:]
        characteristics.removeAll(); accessories.removeAll()
        guard authorized else {
            lampAdjustments.cancelAll(issue:.permissionDenied)
            commands.cancelAll(); commandPhases.removeAll(); controlErrors.removeAll()
            statusReads.removeAll(); statusUpdates.removeAll(); subscribing.removeAll(); failedReads.removeAll()
            controls = []; message = ready ? "请在系统设置中允许访问家庭数据" : nil
            return
        }
        for home in manager.homes {
            home.delegate = self
            for accessory in home.accessories {
                accessory.delegate = self
                for service in accessory.services {
                    for c in service.characteristics where types.contains(c.characteristicType) {
                        let key = ControlID(home: home.uniqueIdentifier, accessory: accessory.uniqueIdentifier,
                                            service: service.uniqueIdentifier, characteristic: c.uniqueIdentifier)
                        characteristics[key] = c; accessories[key] = accessory
                        if c.properties.contains(HMCharacteristicPropertyReadable), accessory.isReachable {
                            readCandidates[key]=c
                        }
                        if c.properties.contains(HMCharacteristicPropertySupportsEventNotification),
                           !c.isNotificationEnabled, !subscribing.contains(c.uniqueIdentifier) {
                            subscribing.insert(c.uniqueIdentifier)
                            c.enableNotification(true) { [weak self] error in
                                Task { @MainActor in
                                    self?.subscribing.remove(c.uniqueIdentifier)
                                    if let error { self?.message = "状态订阅失败：\(error.localizedDescription)" }
                                }
                            }
                        }
                    }
                }
            }
        }
        for id in previousBusy where characteristics[id] !== previous[id] || accessories[id]?.isReachable != true {
            lampAdjustments.cancel(id,issue:accessories[id]?.isReachable==true ? .targetChanged:.offline)
            commands.cancel(id);statusReads.remove(id);statusUpdates.removeValue(forKey:id)
            commandPhases.removeValue(forKey: id)
            controlErrors[id] = "设备离线或控制点已变化，请刷新后重试"
        }
        for (id,c) in readCandidates { read(c,id:id) }
        statusUpdates=statusUpdates.filter { characteristics[$0.key] != nil }
        publish()
    }
    /// Bounded read-only requests share timeout/token protection with commands, without a write path.
    private func read(_ c:HMCharacteristic,id:ControlID) {
        guard HomeControlTraffic.canRefresh(id,commands:commands.busy,statusReads:statusReads,adjustments:lampAdjustments.busy) else { return }
        statusReads.insert(id)
        let accepted=commands.submit(id,intent:.readOnly,availability:{ [weak self] in
            guard let self else { return .targetChanged }
            guard self.manager.authorizationStatus.contains(.authorized) else { return .permissionDenied }
            guard self.characteristics[id] === c,c.properties.contains(HMCharacteristicPropertyReadable) else { return .targetChanged }
            guard self.accessories[id]?.isReachable==true else { return .offline };return nil
        },read:{ try await c.readValue();return c.value as? NSNumber },write:{ _ in throw ControlCommandIssue.targetChanged },onPhase:{ [weak self] phase in
            self?.commandPhases[id]=phase
        },completion:{ [weak self] result in
            guard let self else { return };self.statusReads.remove(id);self.commandPhases.removeValue(forKey:id)
            switch result {
            case .success:self.failedReads.remove(c.uniqueIdentifier);self.statusUpdates[id]=Date();self.clearErrors(for:c)
            case .failure(let error):self.failedReads.insert(c.uniqueIdentifier);self.controlErrors[id]=error.localizedDescription
            }
            self.publish()
        })
        if !accepted { statusReads.remove(id) }
    }
    func refreshStatus(_ id:ControlID) {
        guard manager.authorizationStatus.contains(.authorized),let c=characteristics[id],c.properties.contains(HMCharacteristicPropertyReadable),accessories[id]?.isReachable==true else { message="无法读取：请检查家庭权限、设备列表和在线状态。";return }
        read(c,id:id)
    }
    private func clearErrors(for c: HMCharacteristic) {
        for (id, characteristic) in characteristics where characteristic === c {
            if let previous = controlErrors.removeValue(forKey: id), message == previous { message = nil }
        }
    }
    private func publish() {
        controls = characteristics.compactMap { key, c in
            guard let a = accessories[key], let service = c.service else { return nil }
            return DeviceControl(id: key, homeName: manager.homes.first { $0.uniqueIdentifier == key.home }?.name ?? "未知家庭", name: "\(a.name) · \(service.name) · \(c.localizedDescription)",
                room: a.room?.name ?? "未分配房间", type: c.characteristicType, serviceType: service.serviceType,
                reachable: a.isReachable, readable: c.properties.contains(HMCharacteristicPropertyReadable),
                writable: c.properties.contains(HMCharacteristicPropertyWritable),
                value: failedReads.contains(c.uniqueIdentifier) ? nil : c.value as? NSNumber,
                numberMetadata: Self.numberMetadata(c))
        }.sorted { $0.name < $1.name }
    }
    func toggle(_ id: ControlID) {
        guard !serviceBusy(id), let c = characteristics[id] else { message = "控制点不可用或此灯路正在处理"; return }
        guard c.characteristicType == HMCharacteristicTypePowerState || c.characteristicType == HMCharacteristicTypeActive,
              c.properties.contains(HMCharacteristicPropertyReadable),
              c.properties.contains(HMCharacteristicPropertyWritable), accessories[id]?.isReachable == true else {
            message = "该控制点不支持开关或设备离线"; return
        }
        runCommand(id, characteristic: c, intent: .toggle(active: c.characteristicType == HMCharacteristicTypeActive))
    }
    func setPower(_ action:HomeControlAction) {
        guard authorized,!serviceBusy(action.id),let current=controls.first(where:{ $0.id==action.id }),action.matches(current,policy:.homeKit),
              current.reachable,let c=characteristics[action.id] else { message="开关未发送：控制点、权限或在线状态已变化。";return }
        runCommand(action.id,characteristic:c,intent:.setPower(action.enabled,active:action.type==HMCharacteristicTypeActive),validation:{
            c.characteristicType==action.type && c.service?.serviceType==action.serviceType && c.service?.uniqueIdentifier==action.id.service && c.properties.contains(HMCharacteristicPropertyReadable)
        })
    }
    func serviceBusy(_ id:ControlID)->Bool { busy.contains { $0.sameService(as:id) } }
    private func publishBusy() { busy=commands.busy.union(lampAdjustments.busy) }
    func toggleLamp(_ target:FurnitureLampTarget) {
        let device=controls.first { $0.id==target.control }
        let state=FurnitureLampState.evaluate(control:device,authorized:authorized,busy:serviceBusy(target.control),error:controlErrors[target.control],policy:.homeKit,circuitConfirmed:target.circuitConfirmed)
        guard state.canToggle,let c=characteristics[target.control] else { message=state.status.title;return }
        runCommand(target.control,characteristic:c,intent:.toggle(active:false),validation:{
            guard c.characteristicType==HMCharacteristicTypePowerState,c.service?.uniqueIdentifier==target.control.service,
                  c.properties.contains(HMCharacteristicPropertyReadable),let service=c.service?.serviceType else { return false }
            return service==HMServiceTypeLightbulb || (target.circuitConfirmed && (service==HMServiceTypeSwitch || service==HMServiceTypeOutlet))
        })
    }
    func writeLampBrightness(_ value:Double,descriptor:FurnitureLampBrightness,target:FurnitureLampTarget) {
        applyLampAdjustment(.init(target:target,steps:[.brightness(descriptor,value)]))
    }
    func applyLampAdjustment(_ plan:LampAdjustment,stillCurrent:@escaping()->Bool={ true }) {
        guard stillCurrent(),plan.canSubmit(controls:controls,authorized:authorized,busy:busy,policy:.homeKit),
              let power=characteristics[plan.target.control] else { message="灯光参数未发送：绑定、权限、允许范围或在线状态已变化。";return }
        let source=Dictionary(uniqueKeysWithValues:plan.steps.compactMap { step in characteristics[step.id].map { (step.id,$0) } })
        guard source.count==plan.steps.count else { message="控制点已变化，未发送。";return }
        lampAdjustmentReports.removeValue(forKey:plan.target.control)
        let accepted=lampAdjustments.submit(plan,availability:{ [weak self] in
            guard let self else { return .targetChanged }
            guard self.manager.authorizationStatus.contains(.authorized) else { return .permissionDenied }
            guard stillCurrent(),self.characteristics[plan.target.control] === power,
                  power.characteristicType==HMCharacteristicTypePowerState,power.service?.serviceType==HMServiceTypeLightbulb,
                  power.service?.uniqueIdentifier==plan.target.control.service,power.properties.contains(HMCharacteristicPropertyReadable),power.properties.contains(HMCharacteristicPropertyWritable) else { return .targetChanged }
            guard self.accessories[plan.target.control]?.isReachable==true else { return .offline }
            for step in plan.steps {
                guard let c=source[step.id],self.characteristics[step.id] === c,Self.matches(step,c) else { return .targetChanged }
                guard self.accessories[step.id]?.isReachable==true else { return .offline }
            }
            return nil
        },read:{ id in guard let c=source[id] else { throw ControlCommandIssue.targetChanged };try await c.readValue();return c.value as? NSNumber },
        write:{ id,value in guard let c=source[id] else { throw ControlCommandIssue.targetChanged };try await c.writeValue(value) },
        onPhase:{ [weak self] id,phase in self?.commandPhases[id]=phase },onStep:{ [weak self] id,result in
            guard let self,let c=source[id] else { return };self.commandPhases.removeValue(forKey:id)
            switch result { case .success:self.failedReads.remove(c.uniqueIdentifier);self.controlErrors.removeValue(forKey:id);self.statusUpdates[id]=Date()
            case .failure(let error):self.failedReads.insert(c.uniqueIdentifier);self.controlErrors[id]=error.localizedDescription }
            self.publish()
        },completion:{ [weak self] outcome in
            guard let self else { return }
            for step in plan.steps { self.commandPhases.removeValue(forKey:step.id) }
            if let id=outcome.unconfirmed,let c=source[id] { self.failedReads.insert(c.uniqueIdentifier);self.controlErrors[id]=outcome.issue }
            self.lampAdjustmentReports[plan.target.control]=outcome.summary
            self.message=outcome.issue==nil ? nil:outcome.summary;self.publish()
        })
        if !accepted { message="该灯路正在处理，未重复发送。" }
    }
    private static func matches(_ step:LampParameterChange,_ c:HMCharacteristic)->Bool {
        guard c.service?.uniqueIdentifier==step.id.service,c.service?.serviceType==HMServiceTypeLightbulb,
              c.properties.contains(HMCharacteristicPropertyReadable),c.properties.contains(HMCharacteristicPropertyWritable) else { return false }
        switch step {
        case .brightness(let descriptor,_):return c.characteristicType==HMCharacteristicTypeBrightness && LampBrightnessScale(numberMetadata(c))==descriptor.scale
        case .temperature(let descriptor,_):return c.characteristicType==HMCharacteristicTypeColorTemperature && LampTemperatureScale(numberMetadata(c))==descriptor.scale
        }
    }
    private static func numberMetadata(_ c:HMCharacteristic)->ControlNumberMetadata? {
        guard let metadata=c.metadata else { return nil }
        return .init(minimum:metadata.minimumValue?.doubleValue,maximum:metadata.maximumValue?.doubleValue,step:metadata.stepValue?.doubleValue,validValues:metadata.validValues?.map(\.doubleValue))
    }
    private func runCommand(_ id: ControlID, characteristic c: HMCharacteristic, intent: ControlCommandExecutor.Intent,validation:(()->Bool)?=nil) {
        controlErrors.removeValue(forKey: id)
        commands.submit(id, intent: intent, readable: c.properties.contains(HMCharacteristicPropertyReadable),
            availability: { [weak self] in
                guard let self else { return .targetChanged }
                guard self.manager.authorizationStatus.contains(.authorized) else { return .permissionDenied }
                guard self.characteristics[id] === c, c.properties.contains(HMCharacteristicPropertyWritable) else { return .targetChanged }
                guard self.accessories[id]?.isReachable == true else { return .offline }
                guard validation?() != false else { return .targetChanged }
                return nil
            }, read: {
                try await c.readValue()
                return c.value as? NSNumber
            }, write: { value in try await c.writeValue(value) }, onPhase: { [weak self] phase in
                self?.commandPhases[id] = phase
            }, completion: { [weak self] result in
                guard let self else { return }
                self.commandPhases.removeValue(forKey: id)
                switch result {
                case .success(let confirmed):
                    self.failedReads.remove(c.uniqueIdentifier)
                    if confirmed != nil { self.statusUpdates[id]=Date() }
                    self.controlErrors.removeValue(forKey: id)
                    self.message = confirmed == nil ? "命令已发送，设备不支持状态回读" : nil
                case .failure(let error):
                    self.failedReads.insert(c.uniqueIdentifier)
                    self.controlErrors[id] = error.localizedDescription
                    self.message = error.localizedDescription
                }
                self.publish()
            })
    }
    // Numeric controls: metadata validation; temperatures use accessory's units.
    func writeNumber(_ value: Double, to id: ControlID) {
        guard !serviceBusy(id), let c = characteristics[id], value.isFinite,
              accessories[id]?.isReachable == true,
              c.properties.contains(HMCharacteristicPropertyWritable) else { message = "无法写入"; return }
        if let lo = c.metadata?.minimumValue?.doubleValue, value < lo { message = "低于设备允许值"; return }
        if let hi = c.metadata?.maximumValue?.doubleValue, value > hi { message = "高于设备允许值"; return }
        if let valid = c.metadata?.validValues, !valid.contains(NSNumber(value: value)) { message = "设备不支持该值"; return }
        if let step = c.metadata?.stepValue?.doubleValue, step > 0 {
            let base = c.metadata?.minimumValue?.doubleValue ?? 0
            let n = (value - base) / step
            guard abs(n - n.rounded()) < 0.00001 else { message = "不符合设备步长"; return }
        }
        runCommand(id, characteristic: c, intent: .number(value))
    }
}

extension FurnitureLampPolicy {
    static let homeKit=Self(powerType:HMCharacteristicTypePowerState,lightServiceType:HMServiceTypeLightbulb,switchServiceType:HMServiceTypeSwitch,outletServiceType:HMServiceTypeOutlet,brightnessType:HMCharacteristicTypeBrightness,temperatureType:HMCharacteristicTypeColorTemperature)
}

extension HomeControlPolicy { static let homeKit=Self(powerType:HMCharacteristicTypePowerState,activeType:HMCharacteristicTypeActive) }

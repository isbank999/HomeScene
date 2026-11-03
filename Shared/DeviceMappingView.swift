import SwiftUI
import HomeKit

struct DeviceMappingView: View {
    @ObservedObject var scene: SceneStore
    @ObservedObject var home: HomeStore
    let pointID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ControlID?
    private var point: BindingPoint? { scene.document.points.first { $0.id == pointID } }
    private var choices: [DeviceControl] {
        home.controls.filter { $0.readable && $0.writable && ($0.type == HMCharacteristicTypePowerState || $0.type == HMCharacteristicTypeActive) }
    }
    var body: some View {
        NavigationStack {
            Form {
                if let point {
                    Section("当前标记") {
                        Text(String(format: "位置 X %.2f / Y %.2f / Z %.2f m", point.x, point.y, point.z))
                        Text("请按家庭、房间、配件和服务选择对应的实体设备。相同名称不代表同一个控制点。")
                        Text("保存只更新这台设备的匹配关系，保留手机原绑定和三维位置，不改变尺寸验收状态。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("匹配此标记") {
                        Picker("当前设备的控制点", selection: $selected) {
                            Text("请选择").tag(ControlID?.none)
                            ForEach(choices) { control in
                                Text("\(control.homeName) / \(control.room) / \(control.name) [\(control.id.characteristic.uuidString.prefix(6))]")
                                    .tag(Optional(control.id))
                            }
                        }
                        if let chosen = choices.first(where: { $0.id == selected }) {
                            Text("家庭：\(chosen.homeName)\n房间：\(chosen.room)\n控制点：\(chosen.name)")
                            Text(chosen.reachable ? "设备在线" : "当前离线，保存后仍不能控制").foregroundStyle(chosen.reachable ? .green : .orange)
                        }
                        Button("保存本机匹配") {
                            guard let selected, choices.contains(where: { $0.id == selected }) else { return }
                            if scene.mapExistingPoint(pointID, to: selected, contextID: home.bindingContextID) { dismiss() }
                        }.disabled(selected == nil || !home.authorized)
                    }
                    if let error = scene.error { Text(error).foregroundStyle(.red) }
                } else { Text("标记已不存在，请关闭后重新选择") }
            }.navigationTitle("匹配设备")
            .toolbar { Button("取消") { dismiss() } }
            .onAppear {
                if let target = point?.resolvedControl(contextID: home.bindingContextID), choices.contains(where: { $0.id == target }) {
                    selected = target
                }
            }
        }
    }
}

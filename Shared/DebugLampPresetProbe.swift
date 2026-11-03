#if DEBUG
import SwiftUI
import UIKit

/// Native editor screenshots with injected synthetic controls, never a HomeStore writer.
struct DebugLampPresetProbe:View {
    @ObservedObject var project:WholeHomeStore
    private let target:FurnitureLampTarget?
    private let context:String
    private let mode:String
    private let directory:URL
    private let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light",brightnessType:"brightness",temperatureType:"temperature")
    @State private var report:String?
    @State private var started=false
    @State private var mockWrites:[String]=[]
    @StateObject private var windowReference=DebugPresetWindowReference()
    init(project:WholeHomeStore) {
        self.project=project;let args=CommandLine.arguments
        func arg(_ flag:String)->String? { args.firstIndex(of:flag).flatMap { args.indices.contains($0+1) ? args[$0+1]:nil } }
        context=arg("--lamp-context") ?? "";mode=arg("--lamp-state") ?? "ready";directory=URL(fileURLWithPath:arg("--probe-directory") ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
        if let room=project.document.rooms.last,let scene=try? JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:project.roomDirectory(room).appendingPathComponent("scene.json"))) {
            target=room.lampTargets(in:scene,contextID:context).first { !$0.circuitConfirmed }
        } else { target=nil }
    }
    private var controls:[DeviceControl] {
        guard let target else { return [] };let key=target.control
        let power=DeviceControl(id:key,homeName:"模拟家庭",name:"仅模拟 · 无实灯写入",room:"测试房间",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:true)
        let brightness=DeviceControl(id:.init(home:key.home,accessory:key.accessory,service:key.service,characteristic:key.service),homeName:"模拟家庭",name:"亮度",room:"测试房间",type:"brightness",serviceType:"light",reachable:true,readable:true,writable:true,value:mode=="partial" ? nil:55,numberMetadata:.init(minimum:10,maximum:90,step:5))
        let temperature=DeviceControl(id:.init(home:key.home,accessory:key.accessory,service:key.service,characteristic:key.accessory),homeName:"模拟家庭",name:"色温",room:"测试房间",type:"temperature",serviceType:"light",reachable:true,readable:true,writable:true,value:mode=="partial" ? 295:300,numberMetadata:.init(minimum:200,maximum:400,step:5))
        return mode=="missing-temperature" ? [power,brightness]:[power,brightness,temperature]
    }
    var body:some View {
        Group {
            if let target {
                LampParameterEditor(target:target,controls:controls,authorized:true,busy:mode=="busy" ? [target.control]:[],policy:policy,contextID:context,report:report,directory:directory.appendingPathComponent("isolated-presets"),initialSettings:mode=="partial" ? nil:.init(brightness:80,mired:mode=="missing-temperature" ? nil:250),onApply:{ _ in mockWrites.append("mock UI apply") })
            } else { Text("没有可用的隔离灯具") }
        }.frame(minWidth:820,minHeight:950)
        .background(DebugPresetWindowAnchor(reference:windowReference).frame(width:1,height:1))
        .task {
            guard !started,let target else { return };started=true
            if mode=="partial",let plan=try? LampPresetSettings(brightness:80,mired:300).plan(target:target,controls:controls,policy:policy) {
                let executor=LampAdjustmentExecutor()
                let outcome:LampAdjustmentOutcome=await withCheckedContinuation { continuation in
                    _=executor.submit(plan,availability:{ nil },read:{ _ in 295 },write:{ id,value in
                        mockWrites.append(id.id+"="+value.stringValue)
                        if id==plan.steps.last?.id { throw NSError(domain:"模拟亮度写入失败",code:1) }
                    },completion:{ continuation.resume(returning:$0) })
                };report=outcome.summary
            }
            try? await Task.sleep(nanoseconds:600_000_000)
            if let window=windowReference.view?.window {
                window.layoutIfNeeded();let image=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                try? image.pngData()?.write(to:directory.appendingPathComponent("editor-window.png"))
            }
            let settings=LampPresetSettings(brightness:80,mired:mode=="missing-temperature" ? nil:250),plan=try? settings.plan(target:target,controls:controls,policy:policy)
            let summary:[String:Any]=["mode":mode,"temperatureAvailable":FurnitureLampTemperature.resolve(power:controls.first,controls:controls,policy:policy) != nil,"canSubmit":plan?.canSubmit(controls:controls,authorized:true,busy:mode=="busy" ? [target.control]:[],policy:policy) ?? false,"report":report ?? "none","mockWrites":mockWrites,"presetsWritten":FileManager.default.fileExists(atPath:directory.appendingPathComponent("isolated-presets/LampPresets.json").path),"noHomeKitWrites":true]
            try? JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("editor-probe.json"))
        }
    }
}
@MainActor private final class DebugPresetWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugPresetWindowAnchor:UIViewRepresentable {
    let reference:DebugPresetWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
#endif

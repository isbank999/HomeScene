#if DEBUG
import SwiftUI
import RealityKit

/// Runs only against an explicit isolated project, with synthetic controls and a logging callback.
struct DebugLampControlProbe:View {
    @ObservedObject var project:WholeHomeStore
    @StateObject private var scene:SceneStore
    @StateObject private var camera=ViewerCameraControls()
    private let contextID:String
    private let mode:String
    private let sourceTargets:[FurnitureLampTarget]
    private var targets:[FurnitureLampTarget] { sourceTargets.map { value in var next=value;if mode=="circuit-unapproved" { next.circuitConfirmed=false };return next } }
    private let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light",switchServiceType:"switch",outletServiceType:"outlet",brightnessType:"brightness")
    @State private var loading=true
    @State private var didProbe=false
    @State private var callbacks:[String]=[]
    init(project:WholeHomeStore) {
        self.project=project
        let args=CommandLine.arguments
        contextID=args.firstIndex(of:"--lamp-context").flatMap { args.indices.contains($0+1) ? args[$0+1]:nil } ?? ""
        mode=args.firstIndex(of:"--lamp-state").flatMap { args.indices.contains($0+1) ? args[$0+1]:nil } ?? "on"
        let room=project.document.rooms.last!,store=SceneStore(directory:project.roomDirectory(room))
        _scene=StateObject(wrappedValue:store);sourceTargets=project.lampTargets(for:store.document,contextID:contextID)
    }
    private var devices:[DeviceControl] {
        guard mode != "unmatched" else { return [] }
        let power=Array(Set(sourceTargets.map(\.control))).map { id in
            DeviceControl(id:id,homeName:"Synthetic only",name:"Probe lamp",room:"Probe",type:"power",serviceType:sourceTargets.first(where:{ $0.control==id })?.circuitConfirmed==true ? "switch":"light",reachable:mode != "offline",readable:true,writable:true,value:mode=="unknown" ? nil:NSNumber(value:mode != "off"))
        }
        return power+power.filter { $0.serviceType=="light" }.map { control in
            DeviceControl(id:.init(home:control.id.home,accessory:control.id.accessory,service:control.id.service,characteristic:control.id.service),homeName:"Synthetic only",name:"Brightness",room:"Probe",type:"brightness",serviceType:"light",reachable:mode != "brightness-offline",readable:true,writable:true,value:mode=="brightness-unknown" ? nil:55,numberMetadata:.init(minimum:10,maximum:90,step:5))
        }
    }
    private var busy:Set<ControlID> { mode=="busy" ? Set(targets.map(\.control)):mode=="brightness-busy" ? Set(devices.filter { $0.type=="brightness" }.map(\.id)):[] }
    var body:some View {
        VStack {
        RoomViewer(modelURL:scene.modelURL,points:[],controls:devices,busy:busy,onTap:{ callbacks.append($0.id) },onError:{ DebugPreviewTrace.write("Lamp probe error: "+$0) },catalog:scene.document.catalog,appearance:scene.document.appearance,cameraControls:camera,onLoading:{ busy,message in loading=busy || message != nil },furniture:project.furnitureItems(for:scene.document),renderStyle:.original,cutawayWalls:true,lampTargets:targets,lampPolicy:policy,lampAuthorized:mode != "denied",lampErrors:mode=="failed" ? Dictionary(uniqueKeysWithValues:Set(targets.map(\.control)).map { ($0,"synthetic failure") }):[:])
            .frame(minWidth:700,minHeight:500)
        if let target=targets.first(where:{ target in devices.contains(where:{ $0.id==target.control && $0.serviceType=="light" }) }) {
            FurnitureLampControlRow(target:target,title:"模拟灯 · 不发送真实命令",controls:devices,authorized:mode != "denied",busy:busy,errors:[:],phases:[:],policy:policy,onToggle:{ callbacks.append("mock-panel-toggle") },onBrightness:{ value,_ in callbacks.append("mock-brightness-\(value)") }).padding()
        }
        }
            .task(id:loading) {
                guard !loading,!didProbe else { return };didProbe=true
                try? await Task.sleep(nanoseconds:600_000_000)
                await camera.snapshotHandler?("before-orbit")
                let checks=camera.lampProbeHandler?() ?? [:]
                camera.send(.rotate(0.5,0.1));try? await Task.sleep(nanoseconds:300_000_000)
                await camera.snapshotHandler?("after-orbit")
                let args=CommandLine.arguments
                if let index=args.firstIndex(of:"--probe-directory"),args.indices.contains(index+1) {
                    let brightness=targets.compactMap { target -> [String:Any]? in
                        guard let descriptor=FurnitureLampBrightness.resolve(power:devices.first(where:{ $0.id==target.control }),controls:devices,policy:policy) else { return nil }
                        return ["modelID":target.modelID.uuidString,"allowed60":descriptor.canSubmit(60,target:target,controls:devices,authorized:mode != "denied",busy:busy,policy:policy),"allowed62":descriptor.canSubmit(62,target:target,controls:devices,authorized:mode != "denied",busy:busy,policy:policy),"values":descriptor.scale.values]
                    }
                    let summary:[String:Any]=["mode":mode,"targets":targets.count,"mockCallbacks":callbacks,"rays":checks,"brightness":brightness,"noHomeKitWrites":true]
                    try? JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:args[index+1]).appendingPathComponent("lamp-probe.json"))
                }
            }
    }
}
#endif

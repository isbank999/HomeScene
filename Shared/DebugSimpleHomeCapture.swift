#if DEBUG
import SwiftUI
import UIKit

/// Captures only this application's own window for developer validation.
struct DebugSimpleHomeCapture:View {
    let name:String
    let ready:Bool
    var details:[String:Any]=[:]
    @StateObject private var reference=SimpleHomeWindowReference()
    var body:some View {
        SimpleHomeWindowAnchor(reference:reference).frame(width:1,height:1)
            .task(id:name+String(ready)) {
                let args=CommandLine.arguments
                guard ready,args.contains("--simple-home-capture") || args.contains("--cute-home-probe"),
                      let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1) else { return }
                try? await Task.sleep(nanoseconds:1_300_000_000)
                guard !Task.isCancelled,let window=reference.view?.window else { return }
                let directory=URL(fileURLWithPath:args[i+1]);window.layoutIfNeeded()
                let shot=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                try? shot.pngData()?.write(to:directory.appendingPathComponent(name+".png"))
                var state=details;state["ready"]=true;state["automaticHomeKitWrites"]=0
                state["windowSize"]=[window.bounds.width,window.bounds.height]
                if let bytes=try? JSONSerialization.data(withJSONObject:state,options:[.sortedKeys,.prettyPrinted]) {
                    try? bytes.write(to:directory.appendingPathComponent(name+".json"))
                }
            }
    }
}
@MainActor private final class SimpleHomeWindowReference:ObservableObject { weak var view:UIView? }
private struct SimpleHomeWindowAnchor:UIViewRepresentable {
    let reference:SimpleHomeWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}

/// Explicit developer-only comparison using a backed-up model and mocked power
/// states. Has no HomeStore and no path that can issue a device command or save.
struct DebugRefinedLampLighting:View {
    @StateObject private var camera=ViewerCameraControls()
    @State private var state:HomeRefinedModelFiles.State?
    @State private var model:URL?
    @State private var loading=true
    @State private var framed=false
    @State private var on=false
    @State private var error:String?
    private var controls:[DeviceControl] {
        Dictionary(grouping:state?.lamps ?? [],by:{$0.control}).map { id,lamps in
            .init(id:id,homeName:"隔离样例",name:lamps[0].name,room:"样例",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:NSNumber(value:on))
        }
    }
    var body:some View {
        VStack(spacing:12) {
            Text("灯光开关对照 · 仅模拟状态，不控制实体设备").font(.headline)
            if let state,let model {
                RoomViewer(modelURL:model,points:[],controls:controls,busy:[],onTap:{_ in},onError:{ error=$0 },catalog:state.candidate.catalog,cameraControls:camera,onLoading:{ busy,message in
                    loading=busy;error=message
                    if !busy,message==nil,!framed { framed=true;camera.send(.frame(nil,.oblique)) }
                },renderStyle:.original,cutawayWalls:true,lampPolicy:.init(powerType:"power",lightServiceType:"light"),lampAuthorized:true,backgroundOverride:UIColor(HomeShellStyle.stage),miniatureStudio:true,wallObjectNames:state.candidate.wallNames,refinedLamps:state.lamps)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("关灯样例") { on=false }.disabled(loading)
                Button("开灯样例") { on=true }.disabled(loading)
                Text(on ? "样例：开":"样例：关")
            }.buttonStyle(.bordered)
        }.padding(20).background(HomeShellStyle.stage)
            .background(DebugSimpleHomeCapture(name:on ? "lamps-on":"lamps-off",ready:state != nil && !loading && error==nil,details:["mockPowerOn":on,"fixtures":state?.lamps.count ?? 0,"homeKitCommands":0]))
            .task {
                do {
                    let args=CommandLine.arguments
                    guard let index=args.firstIndex(of:"--lamp-lighting-source"),args.indices.contains(index+1) else { throw HomeRefinedModelFiles.Failure.invalid }
                    let source=URL(fileURLWithPath:args[index+1]),data=try Data(contentsOf:source)
                    let value=try JSONDecoder().decode(HomeRefinedModelFiles.State.self,from:data)
                    let url=source.deletingLastPathComponent().appendingPathComponent(value.candidate.id.uuidString+".usdz")
                    guard HomeStructureDraft.digest(try Data(contentsOf:url))==value.candidate.modelDigest else { throw HomeRefinedModelFiles.Failure.invalid }
                    state=value;model=url
                } catch { self.error=error.localizedDescription;loading=false }
            }
    }
}
#endif

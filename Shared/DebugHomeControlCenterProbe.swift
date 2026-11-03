#if DEBUG
import SwiftUI
import UIKit

struct DebugHomeControlCenterProbe:View {
    @StateObject private var favorites:HomeControlFavorites
    @StateObject private var windowReference=DebugControlWindowReference()
    private let mode:String
    private let directory:URL
    private let context="AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
    private let policy=HomeControlPolicy(powerType:"power",activeType:"active")
    @State private var mockActions:[String]=[]
    @State private var started=false
    init() {
        let args=CommandLine.arguments
        func arg(_ name:String)->String? { args.firstIndex(of:name).flatMap { args.indices.contains($0+1) ? args[$0+1]:nil } }
        mode=arg("--control-state") ?? "fresh";directory=URL(fileURLWithPath:arg("--probe-directory") ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
        let store=HomeControlFavorites(directory:directory.appendingPathComponent("isolated-favorites"))
        if store.document.items.isEmpty {
            for device in Self.devices(reachable:true) { _=store.add(device,contextID:context,policy:policy,expectedRevision:store.document.revision) }
        }
        _favorites=StateObject(wrappedValue:store)
    }
    private static func devices(reachable:Bool)->[DeviceControl] {
        let home=UUID(uuidString:"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
        return (0..<2).map { i in
            DeviceControl(id:.init(home:home,accessory:UUID(uuidString:i==0 ? "11111111-1111-4111-8111-111111111111":"22222222-2222-4222-8222-222222222222")!,service:UUID(uuidString:i==0 ? "33333333-3333-4333-8333-333333333333":"44444444-4444-4444-8444-444444444444")!,characteristic:UUID(uuidString:i==0 ? "55555555-5555-4555-8555-555555555555":"66666666-6666-4666-8666-666666666666")!),homeName:"模拟家庭",name:i==0 ? "仅模拟 · 客厅灯":"仅模拟 · 书房插座",room:i==0 ? "客厅":"书房",type:"power",serviceType:i==0 ? "light":"outlet",reachable:reachable,readable:true,writable:true,value:NSNumber(value:i==0))
        }
    }
    private var devices:[DeviceControl] { mode=="missing" || mode=="denied" ? []:Self.devices(reachable:mode != "offline") }
    private var first:ControlID { Self.devices(reachable:true)[0].id }
    private var busy:Set<ControlID> { mode=="reading" ? [first]:[] }
    private var errors:[ControlID:String] { mode=="error" ? [first:"模拟：上次请求超时，结果未确认。"]:[:] }
    private var updates:[ControlID:Date] { Dictionary(uniqueKeysWithValues:devices.map { ($0.id,Date().addingTimeInterval(mode=="stale" ? -150:-2)) }) }
    var body:some View {
        NavigationStack {
            HomeControlCenterContent(controls:devices,ready:true,authorized:mode != "denied",busy:busy,reading:busy,errors:errors,updated:updates,contextID:context,now:Date(),policy:policy,favorites:favorites,onSet:{ mockActions.append("set \($0.enabled)") },onRead:{ mockActions.append("read \($0.id)") },onRefresh:{ mockActions.append("refresh") },onLampPanel:{ mockActions.append("lamp panel") }).navigationTitle("常用控制 · 隔离模拟")
        }.frame(minWidth:820,minHeight:950)
        .background(DebugControlWindowAnchor(reference:windowReference).frame(width:1,height:1))
        .task {
            guard !started else { return };started=true;try? await Task.sleep(nanoseconds:600_000_000)
            if let window=windowReference.view?.window {
                window.layoutIfNeeded();let image=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) };try? image.pngData()?.write(to:directory.appendingPathComponent("control-window.png"))
            }
            let items=HomeControlCenterItem.items(controls:devices,favorites:favorites.items(contextID:context),policy:policy,favoritesOnly:true,search:"",homeID:nil,room:nil)
            let states=items.map { item in HomeControlStatus.evaluate(control:item.control,ready:true,authorized:mode != "denied",busy:busy.contains(item.id),reading:busy.contains(item.id),error:errors[item.id],updatedAt:updates[item.id],now:Date(),policy:policy,identityMatches:item.identityMatches) }
            let summary:[String:Any]=["mode":mode,"states":states.map { $0.kind.rawValue },"canSet":states.map(\.canSet),"canRead":states.map(\.canRead),"favorites":favorites.items(contextID:context).count,"mockActions":mockActions,"noHomeKitWrites":true]
            try? JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("control-probe.json"))
        }
    }
}
@MainActor private final class DebugControlWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugControlWindowAnchor:UIViewRepresentable {
    let reference:DebugControlWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
#endif

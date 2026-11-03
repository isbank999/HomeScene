#if DEBUG
import SwiftUI
import UIKit

struct DebugModelingWorkspaceProbe:View {
    @ObservedObject var project:WholeHomeStore
    @StateObject private var scene:SceneStore
    @StateObject private var reference=DebugWorkspaceWindowReference()
    @State private var started=false
    @State private var actions:[String]=[]
    private let directory:URL
    private let mode:String
    init(project:WholeHomeStore) {
        self.project=project
        let a=CommandLine.arguments
        func arg(_ key:String)->String? { a.firstIndex(of:key).flatMap { a.indices.contains($0+1) ? a[$0+1]:nil } }
        directory=URL(fileURLWithPath:arg("--probe-directory")!)
        mode=arg("--workspace-state") ?? "overview"
        let root=project.document.rooms.first.map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing-current")
        let store=SceneStore(directory:root,createDirectory:false)
        if mode=="different" { store.document.review?.uniformHeight=2.81 }
        _scene=StateObject(wrappedValue:store)
    }
    var body:some View {
        Group {
            if mode=="room",let room=project.document.rooms.last {
                NavigationStack { HomeRoomDetails(project:project,roomID:room.id,onOpen:{ _ in actions.append("open") }) }
            } else {
                ModelingWorkspaceScreen(project:project,scene:scene,onOpen:{ _ in actions.append("open") },onAction:{ _ in actions.append("action") })
            }
        }.frame(minWidth:900,minHeight:1000)
        .background(DebugWorkspaceWindowAnchor(reference:reference).frame(width:1,height:1))
        .task {
            guard !started else { return };started=true
            try? await Task.sleep(nanoseconds:1_500_000_000)
            if let window=reference.view?.window {
                window.layoutIfNeeded();let result=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                try? result.pngData()?.write(to:directory.appendingPathComponent("workspace-window.png"))
            }
            let summaries=project.document.rooms.map { WorkspaceInventory.load(room:$0,directory:project.directory) }
            let values=summaries.map { v in ["name":v.room.name,"models":v.modelCount,"placed":v.states[.placed] ?? 0,"unplaced":v.states[.unplaced] ?? 0,"historical":v.states[.historical] ?? 0,"attention":v.needsAttention,"problem":v.problem != nil,"currentMatches":v.matchesCurrent(scene.document)] as [String:Any] }
            let report:[String:Any]=["mode":mode,"rooms":values,"actions":actions,"noHomeKitWrites":true]
            try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("workspace-probe.json"))
        }
    }
}
@MainActor private final class DebugWorkspaceWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugWorkspaceWindowAnchor:UIViewRepresentable {
    let reference:DebugWorkspaceWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
#endif

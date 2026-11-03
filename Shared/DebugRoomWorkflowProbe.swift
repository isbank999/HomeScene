#if DEBUG
import SwiftUI
import UIKit

struct DebugRoomWorkflowProbe:View {
    @ObservedObject var project:WholeHomeStore
    @StateObject private var reference=DebugRoomWorkflowWindowReference()
    @State private var started=false
    private let directory:URL
    private let mode:String
    init(project:WholeHomeStore) {
        self.project=project;let a=CommandLine.arguments
        func arg(_ key:String)->String? { a.firstIndex(of:key).flatMap { a.indices.contains($0+1) ? a[$0+1]:nil } }
        directory=URL(fileURLWithPath:arg("--probe-directory")!);mode=arg("--workflow-state") ?? "overview"
    }
    private var room:HomeRoomRecord? { project.document.rooms.last }
    var body:some View {
        Group {
            if let room {
                if mode=="addition" {
                    RoomModelingToolView(project:project,request:.init(roomID:room.id,tool:.add,selectedObjectID:nil))
                } else if mode=="model",let model=room.furnitureModels?.first {
                    RoomModelingToolView(project:project,request:.init(roomID:room.id,tool:.refine(model.id),selectedObjectID:model.objectID))
                } else { FurnitureQuickLayoutScreen(project:project,initialRoomID:room.id) }
            } else { Text("No isolated room") }
        }.frame(minWidth:900,minHeight:1000)
        .background(DebugRoomWorkflowWindowAnchor(reference:reference).frame(width:1,height:1))
        .task {
            guard !started else { return };started=true;try? await Task.sleep(nanoseconds:3_000_000_000)
            if let window=reference.view?.window {
                window.layoutIfNeeded();let result=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                try? result.pngData()?.write(to:directory.appendingPathComponent("workflow-window.png"))
            }
            let report:[String:Any]=["mode":mode,"rooms":project.document.rooms.count,"models":project.document.furnitureModels.count,"revision":project.document.revision,"noAutomaticSaves":true,"noHomeKitWrites":true]
            try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("workflow-probe.json"))
        }
    }
}
@MainActor private final class DebugRoomWorkflowWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugRoomWorkflowWindowAnchor:UIViewRepresentable {
    let reference:DebugRoomWorkflowWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
struct DebugRoomWorkflowDecisionCapture:View {
    let changedCount:Int
    let canSave:Bool
    let roomID:UUID
    @StateObject private var reference=DebugRoomWorkflowWindowReference()
    var body:some View {
        DebugRoomWorkflowWindowAnchor(reference:reference).frame(width:1,height:1)
            .task(id:canSave) {
                let a=CommandLine.arguments
                guard a.contains("--workflow-confirmation-probe"),let i=a.firstIndex(of:"--probe-directory"),a.indices.contains(i+1) else { return }
                try? await Task.sleep(nanoseconds:1_000_000_000);guard !Task.isCancelled else { return }
                let directory=URL(fileURLWithPath:a[i+1])
                if let window=reference.view?.window {
                    window.layoutIfNeeded();let result=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                    try? result.pngData()?.write(to:directory.appendingPathComponent("decision-window.png"))
                }
                try? JSONSerialization.data(withJSONObject:["changedCount":changedCount,"canSave":canSave,"roomID":roomID.uuidString,"noAutomaticSaves":true],options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("decision-probe.json"))
            }
    }
}
#endif

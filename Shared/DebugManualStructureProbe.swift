#if DEBUG
import SwiftUI
import UIKit

struct DebugManualStructureProbe:View {
    @ObservedObject var project:WholeHomeStore
    var body:some View {
        if let room=CommandLine.arguments.contains("--manual-edit-first-room") ? project.document.rooms.first:project.document.rooms.last {
            ManualRoomStructureScreen(project:project,roomID:room.id,scanMode:CommandLine.arguments.contains("--scan-edit-probe")).frame(minWidth:900,minHeight:1000)
        } else { Text("No isolated room") }
    }
}
struct DebugManualStructureCapture:View {
    let source:ManualRoomEditSource?
    let prepared:ManualRoomStructureDraft?
    let ready:Bool
    let error:String?
    var repair:ScanOutlineRepairSource?=nil
    var plan:ManualRoomPlan?=nil
    @StateObject private var reference=DebugManualStructureWindowReference()
    private var phase:String { if repair != nil { return "repair" };return error != nil && source==nil ? "error":prepared==nil ? "editor":"preview" }
    var body:some View {
        DebugManualStructureWindowAnchor(reference:reference).frame(width:1,height:1)
            .task(id:phase+String(ready)+(source?.room.id.uuidString ?? "")) {
                let a=CommandLine.arguments
                guard a.contains("--manual-edit-probe"),let i=a.firstIndex(of:"--probe-directory"),a.indices.contains(i+1),source != nil || repair != nil || error != nil else { return }
                try? await Task.sleep(nanoseconds:1_200_000_000);guard !Task.isCancelled else { return }
                let directory=URL(fileURLWithPath:a[i+1])
                if let window=reference.view?.window {
                    window.layoutIfNeeded();let result=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                    try? result.pngData()?.write(to:directory.appendingPathComponent("structure-"+phase+".png"))
                }
                let value:[String:Any]=["phase":phase,"interiorWalls":plan?.partitions?.count ?? 0,"openingFixtures":(plan?.openings ?? []).filter { $0.fixture != nil }.count+(plan?.partitions ?? []).flatMap(\.openings).filter { $0.fixture != nil }.count,"suppressedOriginals":plan?.suppressedScanWalls?.count ?? 0,"repairWalls":repair?.walls.count ?? 0,"ready":ready,"legacy":source?.legacyRectangle ?? false,"models":prepared?.room.furnitureModels?.count ?? source?.room.furnitureModels?.count ?? 0,"points":prepared?.document.points.count ?? source?.scene.points.count ?? 0,"outsideCenters":prepared?.outsideObjectIDs.count ?? 0,"geometryChanged":prepared?.geometryChanged ?? false,"scannedFurniture":source?.scanStructure?.retainedFurniture ?? 0,"automaticReferences":prepared?.document.scanCapture?.frames.count ?? source?.scene.scanCapture?.frames.count ?? 0,"noAutomaticSaves":true,"noHomeKitWrites":true,"error":error ?? ""]
                try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("structure-"+phase+".json"))
            }
    }
}
@MainActor private final class DebugManualStructureWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugManualStructureWindowAnchor:UIViewRepresentable {
    let reference:DebugManualStructureWindowReference
    func makeUIView(context:Context)->UIView { let v=UIView();reference.view=v;return v }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
#endif

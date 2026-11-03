#if DEBUG
import SwiftUI
import UIKit
struct DebugFloorPlanTraceCapture:View {
    var state:FloorPlanTraceState?=nil
    let ready:Bool
    let phase:String
    let error:String?
    var plan:ManualRoomPlan?=nil
    var reference:FloorPlanReference?=nil
    var canAdopt:Bool?=nil
    var pendingDistance=false
    @StateObject private var window=DebugFloorPlanWindowReference()
    private var calibrated:Bool { state?.calibration != nil || reference?.calibration != nil }
    private var key:String { phase+String(ready)+String(state?.corners.count ?? 0)+String(state?.ruler.count ?? 0)+String(calibrated)+String(state?.closed ?? false)+String(pendingDistance) }
    var body:some View {
        DebugFloorPlanWindowAnchor(reference:window).frame(width:1,height:1)
            .task(id:key) {
                let a=CommandLine.arguments
                guard a.contains("--floor-plan-trace-probe"),let i=a.firstIndex(of:"--probe-directory"),a.indices.contains(i+1),state != nil || reference != nil else { return }
                try? await Task.sleep(nanoseconds:1_000_000_000);guard !Task.isCancelled else { return }
                let root=URL(fileURLWithPath:a[i+1])
                if let view=window.view?.window {
                    view.layoutIfNeeded();let image=UIGraphicsImageRenderer(bounds:view.bounds).image { _ in view.drawHierarchy(in:view.bounds,afterScreenUpdates:true) };try? image.pngData()?.write(to:root.appendingPathComponent(phase+".png"))
                }
                let value:[String:Any]=["phase":phase,"pendingDistance":pendingDistance,"canAdopt":canAdopt ?? false,"ready":ready,"calibrated":calibrated,"rulerMarks":state?.ruler.count ?? 0,"corners":state?.corners.count ?? plan?.vertices.count ?? 0,"closed":state?.closed ?? true,"meters":state?.calibration?.meters ?? reference?.calibration?.meters ?? 0,"noAutomaticSaves":true,"noHomeKitWrites":true,"error":error ?? ""]
                try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]).write(to:root.appendingPathComponent(phase+".json"))
            }
    }
}
@MainActor private final class DebugFloorPlanWindowReference:ObservableObject { weak var view:UIView? }
private struct DebugFloorPlanWindowAnchor:UIViewRepresentable {
    let reference:DebugFloorPlanWindowReference
    func makeUIView(context:Context)->UIView { let value=UIView();reference.view=value;return value }
    func updateUIView(_ view:UIView,context:Context) { reference.view=view }
}
#endif

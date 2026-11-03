#if DEBUG
import SwiftUI
import UIKit
struct DebugHomeOverviewCapture:View {
    @ObservedObject var camera:ViewerCameraControls
    let loading:Bool
    let error:String?
    let selected:UUID?
    let visible:[UUID]
    @StateObject private var reference=HomeOverviewWindowReference()
    var body:some View {
        HomeOverviewWindowAnchor(reference:reference).frame(width:1,height:1)
            .task(id:"\(loading)-\(selected?.uuidString ?? "all")-\(visible)-\(camera.handledCount)") {
                let args=CommandLine.arguments
                guard args.contains("--home-overview-probe"),let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1),!loading else { return }
                try? await Task.sleep(nanoseconds:1_100_000_000);guard !Task.isCancelled else { return }
                let folder=URL(fileURLWithPath:args[i+1]),pose=camera.currentPose?()
                if let window=reference.view?.window {
                    window.layoutIfNeeded();let result=UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
                    try? result.pngData()?.write(to:folder.appendingPathComponent("overview-window.png"))
                }
                await camera.snapshotHandler?("overview-render")
                let report:[String:Any]=["ready":error==nil,"error":error ?? "","selected":selected?.uuidString ?? "all","visible":visible.map(\.uuidString),"center":pose?.center ?? [],"distance":pose?.distance ?? 0,"yaw":pose?.yaw ?? 0,"pitch":pose?.pitch ?? 0,"actions":camera.handledCount,"noAutomaticSaves":true,"noHomeKitWrites":true]
                try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("overview.json"))
            }
    }
}
@MainActor private final class HomeOverviewWindowReference:ObservableObject { weak var view:UIView? }
private struct HomeOverviewWindowAnchor:UIViewRepresentable {
    let reference:HomeOverviewWindowReference
    func makeUIView(context:Context)->UIView { let view=UIView();reference.view=view;return view }
    func updateUIView(_ uiView:UIView,context:Context) { reference.view=uiView }
}
#endif

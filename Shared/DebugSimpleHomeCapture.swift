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
#endif

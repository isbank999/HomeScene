import AppKit
import RealityKit

@main @MainActor struct PrototypeRender {
    static func main() {
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        let output=URL(fileURLWithPath:CommandLine.arguments[2])
        let window=NSWindow(contentRect:NSRect(x:100,y:100,width:1000,height:850),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="HomeScene · Blender 独立样机（只读）"
        // Native macOS ARView uses its non-AR renderer and the frame initializer.
        let view=ARView(frame:NSRect(x:0,y:0,width:1000,height:850))
        view.environment.background = .color(NSColor(calibratedWhite:0.93,alpha:1))
        window.contentView=view;window.makeKeyAndOrderFront(nil)
        func report(_ result:[String:Any]) {
            try? JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("render-result.json"))
        }
        Task { @MainActor in
            do {
                let model=try await Entity(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
                let anchor=AnchorEntity(world:.zero);anchor.addChild(model)
                let camera=PerspectiveCamera();camera.camera.fieldOfViewInDegrees=35
                let bounds=model.visualBounds(relativeTo:nil),center=bounds.center
                camera.look(at:center,from:center+SIMD3<Float>(2.7,1.7,4.1),relativeTo:nil);anchor.addChild(camera)
                let light=DirectionalLight();light.light.intensity=2500
                light.look(at:center,from:center+SIMD3<Float>(-3,5,4),relativeTo:nil);anchor.addChild(light)
                let fill=DirectionalLight();fill.light.intensity=900
                fill.look(at:center,from:center+SIMD3<Float>(3,3,-2),relativeTo:nil);anchor.addChild(fill)
                view.scene.addAnchor(anchor)
                try? await Task.sleep(nanoseconds:3_000_000_000)
                view.snapshot(saveToHDR:false) { snapshot in
                    guard let snapshot,let tiff=snapshot.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]) else {
                        report(["rendered":false,"error":"snapshot unavailable"]);app.terminate(nil);return
                    }
                    try? png.write(to:output.appendingPathComponent("reality-kit.png"))
                    report(["rendered":true,"loader":"RealityKit ARView nonAR","width":bitmap.pixelsWide,"height":bitmap.pixelsHigh,"adopted":false,"homeKitWrites":0])
                    app.terminate(nil)
                }
            } catch { report(["rendered":false,"error":String(describing:error)]);app.terminate(nil) }
        }
        app.run()
    }
}

#if DEBUG
import SwiftUI

/// Explicit developer fixture, isolated from both live stores and HomeKit.
struct DebugNativeRoomProbe:View {
    @StateObject private var draft:SceneStore
    @StateObject private var camera=ViewerCameraControls()
    @State private var status="准备"
    @State private var captured=false
    private let sourceDirectory:URL,output:URL
    init() {
        func argument(_ key:String)->String? { let a=CommandLine.arguments;guard let i=a.firstIndex(of:key),a.indices.contains(i+1) else { return nil };return a[i+1] }
        sourceDirectory=URL(fileURLWithPath:argument("--native-room-source") ?? "/missing")
        let destination=URL(fileURLWithPath:argument("--probe-directory") ?? "/missing");output=destination
        _draft=StateObject(wrappedValue:SceneStore(directory:destination.appendingPathComponent("draft")))
    }
    var body:some View {
        VStack {
            Text(status)
            RoomViewer(modelURL:draft.modelURL,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ status=$0 },cameraControls:camera,onLoading:{ loading,failure in
                if !loading,failure==nil,draft.modelURL != nil,!captured {
                    captured=true;camera.send(.frame(nil,.oblique))
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds:1_500_000_000)
                        await camera.snapshotHandler?("native-room")
                        camera.send(.rotate(0.35,0.08));try? await Task.sleep(nanoseconds:500_000_000)
                        await camera.snapshotHandler?("native-orbit")
                        try? Data("ready".utf8).write(to:output.appendingPathComponent("preview-ready.txt"))
                    }
                }
            },renderStyle:.original,presentationLighting:.original,captureRepresentation:.solidMesh)
        }.frame(minWidth:950,minHeight:800).task {
            guard sourceDirectory.path.contains("/lu/work/"),output.path.contains("/lu/work/"),!output.path.hasPrefix(sourceDirectory.path+"/") else { status="隔离路径无效";return }
            let source=SceneStore(directory:sourceDirectory,createDirectory:false)
            do {
                guard let model=source.modelURL,let assets=source.document.assets else { throw NativeRoomFailure.insufficient }
                let result=try await NativeRoomReconstruction.generate(source:.init(model:model,scan:model.appendingPathExtension("json"),expectedModelDigest:assets.model,expectedScanDigest:assets.scan,frames:source.document.scanCapture?.frames ?? []),directory:draft.directory,progress:{ value in
                    Task { @MainActor in status="本机生成 \(Int(value*100))%" }
                })
                try draft.installScan(modelFile:result.export.modelFile,scanCapture:source.document.scanCapture,captureRepresentation:.solidMesh)
                let r=result.record,a=r.alignment
                let report:[String:Any]=["generated":true,"inputViews":r.inputViews,"skipped":r.skipped,"invalid":r.invalid,"seconds":r.seconds,"matchedViews":a.matchedViews,"inlierViews":a.inlierViews,"scale":a.scale,"medianPositionErrorMeters":a.medianPositionErrorMeters,"maximumPositionErrorMeters":a.maximumPositionErrorMeters,"medianAngleDegrees":a.medianAngleDegrees,"vertices":r.statistics.vertexCount,"triangles":r.statistics.triangleCount,"preservedEntries":r.originalEntries.count,"portableFrames":r.portableFrames?.count ?? 0,"sourceUnchanged":try SceneAssetDigests.hash(model)==assets.model,"outputBytes":try result.export.modelURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0]
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("result.json"))
                status="独立草稿 · 原扫描保留"
            } catch {
                status=error.localizedDescription
                try? JSONSerialization.data(withJSONObject:["error":error.localizedDescription],options:.prettyPrinted).write(to:output.appendingPathComponent("result.json"))
            }
        }
    }
}
#endif

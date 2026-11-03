#if DEBUG
import SwiftUI
import UIKit
import Darwin

private func nativeProbeMemorySnapshot()->[String:Any] {
    var info=task_vm_info_data_t(),count=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/MemoryLayout<integer_t>.size)
    let result=withUnsafeMutablePointer(to:&info) { ptr in ptr.withMemoryRebound(to:integer_t.self,capacity:Int(count)) { task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count) } }
    guard result==KERN_SUCCESS else { return [:] }
    return ["residentBytes":info.resident_size,"processResidentPeakBytes":info.resident_size_peak,"physicalFootprintBytes":info.phys_footprint,"ledgerFootprintPeakBytes":info.ledger_phys_footprint_peak]
}

/// Explicit developer-only run. Reads one digest-pinned model in Documents;
/// all generated assets, measurements and screenshots stay in a fresh Cache.
struct DebugNativeTextureProbe:View {
    @StateObject private var camera=ViewerCameraControls()
    @State private var model:URL?
    @State private var status="准备本机验证"
    @State private var boundary:Int?
    @State private var loaded=false
    @State private var recording=false
    @State private var showBoundary=true
    @State private var report:[String:Any]=[:]
    @State private var output:URL?
    @State private var idleBefore=false
    var body:some View {
        VStack {
            Text(status).font(.headline)
            RoomViewer(modelURL:model,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ failure($0) },cameraControls:camera,onLoading:{ busy,error in
                if let error { failure(error) }
                loaded = !busy && error==nil && model != nil
                if loaded { camera.send(.frame(nil,.oblique));recordIfReady() }
            },renderStyle:.original,presentationLighting:.original,captureRepresentation:.solidMesh,showScanBoundary:showBoundary,onScanBoundary:{ count in
                if count==nil { failure("开放边缘预览未完成") } else { boundary=count;recordIfReady() }
            })
        }.task { await run() }.onDisappear { UIApplication.shared.isIdleTimerDisabled=idleBefore }
    }
    private func argument(_ key:String)->String? {
        let args=CommandLine.arguments
        guard let i=args.firstIndex(of:key),args.indices.contains(i+1) else { return nil };return args[i+1]
    }
    private func memory()->[String:Any] {
        nativeProbeMemorySnapshot()
    }
    private func persist(_ phase:String) {
        report["phase"]=phase;report["memory"]=memory()
        guard let output,let data=try? JSONSerialization.data(withJSONObject:report,options:[.sortedKeys,.prettyPrinted]) else { return }
        try? data.write(to:output.appendingPathComponent("report.json"),options:.atomic)
        print("HomeSceneNativeTextureQA: \(phase)")
    }
    private func failure(_ text:String) { status=text;report["error"]=text;persist("failed") }
    private func run()async {
        idleBefore=UIApplication.shared.isIdleTimerDisabled;UIApplication.shared.isIdleTimerDisabled=true
        do {
            guard let id=argument("--native-texture-probe-id"),UUID(uuidString:id) != nil,
                  let relative=argument("--native-texture-source"),relative.hasPrefix("Scene/.area-captures/"),relative.hasSuffix(".usdz"),
                  !relative.split(separator:"/").contains(".."),let expected=argument("--native-texture-digest"),SceneObjectCatalog.isDigest(expected) else { throw NativeRoomFailure.insufficient }
            let fm=FileManager.default,docs=fm.urls(for:.documentDirectory,in:.userDomainMask)[0],cache=fm.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            let source=docs.appendingPathComponent(relative),destination=cache.appendingPathComponent("HomeSceneNativeTextureQA/"+id)
            var cursor=docs
            for part in relative.split(separator:"/") {
                cursor.appendPathComponent(String(part))
                guard try cursor.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw NativeRoomFailure.changed }
            }
            guard source.resolvingSymlinksInPath().path.hasPrefix(docs.resolvingSymlinksInPath().path+"/"),!fm.fileExists(atPath:destination.path) else { throw NativeRoomFailure.changed }
            try fm.createDirectory(at:destination,withIntermediateDirectories:true);output=destination
            report=["version":1,"deviceOS":ProcessInfo.processInfo.operatingSystemVersionString,"physicalMemory":ProcessInfo.processInfo.physicalMemory,
                    "sourceSHA256":expected,"sourceReadOnly":true,"cameraStarted":false,"sceneCommitted":false,"homeKitCommands":false,"memoryBefore":memory()]
            persist("generating");status="仅验证缓存副本，不更改房间"
            if CommandLine.arguments.contains("--native-supplement-seed-probe") {
                let began=ProcessInfo.processInfo.systemUptime
                let worker=Task.detached { try NativeSupplementSeedQA.run(source:source,expected:expected,output:destination) }
                let summary=try await worker.value
                report["supplementSeed"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(summary))
                report["supplementSeedSeconds"]=ProcessInfo.processInfo.systemUptime-began
            }
            let began=ProcessInfo.processInfo.systemUptime
            let profile=destination.appendingPathComponent("profile.jsonl")
            fm.createFile(atPath:profile.path,contents:nil)
            let result=try await NativeAreaReconstruction.enhanceExisting(model:source,expectedDigest:expected,directory:destination,stage:{ name in
                let row:[String:Any]=["stage":name,"seconds":ProcessInfo.processInfo.systemUptime-began,"memory":nativeProbeMemorySnapshot()]
                if let data=try? JSONSerialization.data(withJSONObject:row,options:.sortedKeys),let handle=try? FileHandle(forWritingTo:profile) {
                    defer { try? handle.close() };_=try? handle.seekToEnd();try? handle.write(contentsOf:data+Data([10]))
                }
            },onViewpoints:{ summary in
                if let summary,let data=try? JSONEncoder().encode(summary) { try? data.write(to:destination.appendingPathComponent("viewpoints.json"),options:.atomic) }
            })
            report["generationSeconds"]=ProcessInfo.processInfo.systemUptime-began
            if let bytes=try? Data(contentsOf:destination.appendingPathComponent("viewpoints.json")),let summary=try? JSONDecoder().decode(NativeAreaViewpointSummary.self,from:bytes) {
                report["viewpoints"]=["views":summary.views,"downwardViews":summary.downwardViews,"sideViews":summary.sideViews,"needsSideViews":summary.needsSideViews]
            }
            let check=Task.detached { try SceneAssetDigests.hash(source)==expected }
            guard try await check.value else { throw NativeRoomFailure.changed };report["sourceSHAUnchanged"]=true
            report["modelBytes"]=try result.modelURL.resourceValues(forKeys:[.fileSizeKey]).fileSize
            report["modelFile"]=result.modelFile
            persist("loading-preview");status="等待模型和开放边缘预览";model=result.modelURL
        } catch { failure(error.localizedDescription) }
    }
    private func recordIfReady() {
        guard loaded,boundary != nil,!recording,let output else { return };recording=true
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds:600_000_000)
                guard let capture=camera.capturePNG else { throw SceneShowcaseFailure.notReady }
                try await capture().write(to:output.appendingPathComponent("boundary.png"))
                showBoundary=false;try await Task.sleep(nanoseconds:500_000_000)
                try await capture().write(to:output.appendingPathComponent("model.png"))
                camera.send(.rotate(0.3,0.08));try await Task.sleep(nanoseconds:500_000_000)
                try await capture().write(to:output.appendingPathComponent("orbit.png"))
                report["openEdges"]=boundary;report["previewLoaded"]=true;report["snapshotCount"]=3
                report["cameraCommandsHandled"]=camera.handledCount
                status="验证完成，原房间未更改";persist("complete")
            } catch { failure(error.localizedDescription) }
        }
    }
}

/// Exercises only copied files under this run's Cache. No session is started.
enum NativeSupplementSeedQA {
    struct Report:Codable,Sendable {
        let imageCount:Int,rawBytes:Int
        let baselineCopyUnchanged:Bool,sourceFilesUnchanged:Bool,cancelRestoresParent:Bool
        let cameraStarted=false,jointReconstructionTested=false
    }
    static func run(source:URL,expected:String,output:URL)throws->Report {
        let fm=FileManager.default,sourceFolder=source.deletingLastPathComponent(),manifest=sourceFolder.appendingPathComponent("scene.json")
        let doc=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest))
        guard source.lastPathComponent==doc.modelFile,doc.assets?.model==expected else { throw NativeRoomFailure.changed }
        let originals=[source,source.appendingPathExtension("json"),manifest],before=try originals.map { try SceneAssetDigests.hash($0) }
        let root=output.appendingPathComponent("seed-qa")
        try fm.createDirectory(at:root,withIntermediateDirectories:true);defer { try? fm.removeItem(at:root) }
        var parent=try NativeAreaCaptureJob.create(in:root,sceneID:doc.id,revision:nil,replacing:false)
        let folder=parent.directory(in:root).appendingPathComponent("draft");try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        for file in originals { try fm.copyItem(at:file,to:folder.appendingPathComponent(file.lastPathComponent)) }
        let sourceJob=try JSONDecoder().decode(NativeAreaCaptureJob.self,from:Data(contentsOf:sourceFolder.deletingLastPathComponent().appendingPathComponent("job.json")))
        parent.phase = .ready;parent.imageCount=sourceJob.imageCount;try parent.save(in:root)
        let child=try NativeAreaSupplementSeed.create(from:parent,in:root)
        guard let seed=child.supplement,seed.modelDigest==expected,
              try SceneAssetDigests.hash(child.directory(in:root).appendingPathComponent("baseline").appendingPathComponent(seed.modelFile))==expected else { throw NativeRoomFailure.changed }
        try fm.removeItem(at:child.directory(in:root))
        let restored=NativeAreaCaptureJob.latest(in:root,sceneID:doc.id,replacing:false)?.id==parent.id
        let unchanged=try originals.map { try SceneAssetDigests.hash($0) }==before
        guard restored,unchanged,try SceneAssetDigests.hash(folder.appendingPathComponent(doc.modelFile))==expected else { throw NativeRoomFailure.changed }
        return .init(imageCount:seed.imageCount,rawBytes:seed.rawBytes,baselineCopyUnchanged:true,sourceFilesUnchanged:true,cancelRestoresParent:true)
    }
}
#endif

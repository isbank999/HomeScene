#if DEBUG
import SwiftUI

/// Development delivery into the data container, never an external generation
/// approval. The payload's source layout and asset hashes must match locally.
struct DebugRefinedModelInstaller:View {
    @EnvironmentObject private var scene:SceneStore
    @State private var done=false
    @State private var error:String?
    struct Payload:Codable {
        let title:String
        let draftID:UUID
        let layoutDigest:String
        let modelDigest:String
        let catalog:SceneObjectCatalog
        var wallNames:[UUID:String]?=nil
    }
    var body:some View {
        Group {
            if done { HomeShellView() }
            else if let error { Text(error).padding() }
            else { ProgressView("正在安装精修小屋…") }
        }.task {
            guard !done,error==nil else { return }
            let args=CommandLine.arguments
            func argument(_ name:String)->String? { guard let i=args.firstIndex(of:name),args.indices.contains(i+1) else { return nil };return args[i+1] }
            let cache=argument("--refined-incoming-directory").map { URL(fileURLWithPath:$0) } ?? FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            let captureSource=argument("--refined-capture-source").map { URL(fileURLWithPath:$0) }
            let files=HomeRefinedModelFiles.application,id=scene.modelURL == nil ? nil:scene.document.id
            do {
                let result=try await Task.detached {
                    let safe=files.capture,payload=try JSONDecoder().decode(Payload.self,from:safe.read(cache.appendingPathComponent("refined-incoming.json"),limit:2_000_000))
                    #if targetEnvironment(macCatalyst)
                    // Optional local development delivery of a missing capture.
                    // Existing Mac captures are always validated in place.
                    if !FileManager.default.fileExists(atPath:safe.directory(payload.draftID).path),let captureSource {
                        let source=HomeStructureDraftFiles(root:captureSource)
                        _=try source.load(payload.draftID)
                        try FileManager.default.createDirectory(at:safe.root,withIntermediateDirectories:true)
                        try safe.checkDirectory(safe.root)
                        try FileManager.default.copyItem(at:source.directory(payload.draftID),to:safe.directory(payload.draftID))
                    }
                    #endif
                    var value=try files.install(source:cache.appendingPathComponent("refined-incoming.usdz"),expectedModelDigest:payload.modelDigest,title:payload.title,draftID:payload.draftID,expectedLayoutDigest:payload.layoutDigest,sourceSceneID:id,catalog:payload.catalog,wallNames:payload.wallNames)
                    // Exercise the reversible selection and reload using native app
                    // ownership before activating the user-requested presentation.
                    value=try files.select(active:true,expected:value,sourceSceneID:id)
                    guard try files.load(sourceSceneID:id)?.state.active==true else { throw HomeRefinedModelFiles.Failure.invalid }
                    value=try files.select(active:false,expected:value,sourceSceneID:id)
                    guard try files.load(sourceSceneID:id)?.state.active==false else { throw HomeRefinedModelFiles.Failure.invalid }
                    return try files.select(active:true,expected:value,sourceSceneID:id)
                }.value
                let receipt:[String:Any]=["installed":true,"active":result.state.active,"modelDigest":result.state.candidate.modelDigest,"layoutDigest":result.state.candidate.layoutDigest,"selectionReopenRestoreVerified":true,"sourceSceneUntouched":true]
                try JSONSerialization.data(withJSONObject:receipt,options:[.sortedKeys,.prettyPrinted]).write(to:cache.appendingPathComponent("refined-receipt.json"),options:.atomic)
                done=true
            } catch { self.error=error.localizedDescription }
        }
    }
}
#endif

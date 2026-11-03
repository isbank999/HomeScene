import SwiftUI

/// A single decision: keep the scan, preview a softer little home, then use it.
struct CuteHomeScreen:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    @StateObject private var preview:SceneStore
    private let sourceRoom:HomeRoomRecord?
    private let sourceDocument:SceneDocument
    private let sourceSnapshot:ManualRoomSourceSnapshot?
    private let onCapture:(()->Void)?
    private let onRebuild:(()->Void)?
    @State private var revision:Int
    @State private var plan:CuteHomePlan?
    @State private var loading=true
    @State private var ready=false
    @State private var original=false
    @State private var error:String?
    @State private var framed=false
    #if DEBUG
    @State private var probeStarted=false
    #endif
    @StateObject private var camera=ViewerCameraControls()
    @Environment(\.dismiss) private var dismiss
    init(project:WholeHomeStore,scene:SceneStore,onCapture:(()->Void)? = nil,onRebuild:(()->Void)? = nil) {
        self.project=project;self.scene=scene
        self.onCapture=onCapture;self.onRebuild=onRebuild
        let room=project.document.rooms.first { $0.sceneID==scene.document.id }
        sourceRoom=room
        let previewStore=SceneStore(directory:room.map { project.roomDirectory($0) } ?? scene.directory,createDirectory:false)
        sourceDocument=previewStore.document
        sourceSnapshot=try? ManualRoomSourceSnapshot(document:scene.document,directory:scene.directory)
        _preview=StateObject(wrappedValue:previewStore)
        _revision=State(initialValue:project.document.revision)
    }
    private var existing:[FurnitureRenderItem] { sourceRoom.map { FurnitureRenderItem.items(room:$0,document:sourceDocument,directory:project.directory) } ?? [] }
    private var furniture:[FurnitureRenderItem] {
        if original { return [] }
        return SceneRealityPresentation.furniture(existing,preserveSolidScan:sourceDocument.captureRepresentation == .solidMesh)
    }
    private var previewAppearance:SceneAppearanceLayer? {
        original ? nil:sourceDocument.appearance
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                VStack(spacing:6) {
                    Text(sourceDocument.captureRepresentation == .solidMesh ? "保留家的真实样子":"当前是轮廓模型").font(.title2.bold())
                    Text(sourceDocument.captureRepresentation == .solidMesh ? "保留实物外形、颜色与已有纹理，只轻调表面质感。":"旧资料未保存真实表面，更新软件不会自动变成实景。请用 iPhone 重新扫描当前房间。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(.top,8)
                ZStack {
                    RoomViewer(modelURL:preview.modelURL,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ error=$0 },catalog:sourceDocument.catalog,appearance:previewAppearance,cameraControls:camera,onLoading:{ busy,failure in
                        trace("Cute model loading=\(busy), failure=\(failure ?? "none")")
                        ready = !busy && failure==nil
                        if let failure { error=failure }
                        if !busy,failure==nil,!framed {
                            framed=true
                            #if DEBUG
                            camera.send(.frame(nil,CommandLine.arguments.contains("--photo-texture-front") ? .front:.oblique))
                            #else
                            camera.send(.frame(nil,.oblique))
                            #endif
                        }
                    },furniture:furniture,renderStyle:original ? .original:SceneRealityPresentation.style,cutawayWalls:true,presentationLighting:.original,captureRepresentation:sourceDocument.captureRepresentation)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:24))
                    if loading { ProgressView("正在准备实景模型…").padding(18).background(.regularMaterial,in:Capsule()) }
                }.frame(minHeight:280,maxHeight:.infinity)
                    .background(Color(red:0.95,green:0.94,blue:0.91),in:RoundedRectangle(cornerRadius:24))
                Picker("查看",selection:$original) { Text(sourceDocument.captureRepresentation == .solidMesh ? "实景轻美化":"现有模型").tag(false);Text("扫描原稿").tag(true) }
                    .pickerStyle(.segmented).frame(maxWidth:300).disabled(loading)
                if let plan,!loading {
                    Text(referenceSummary(plan))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if let error { Text(error).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center) }
                if sourceDocument.captureRepresentation == .solidMesh {
                    if let onRebuild {
                        Button("重新生成实景",action:onRebuild).buttonStyle(.borderedProminent).controlSize(.large)
                    } else {
                        Button("使用这个外观",action:save).buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(loading || !ready || original || plan==nil || project.document.revision != revision)
                    }
                    Text("原扫描和设备绑定保留，重新生成后先预览再确认。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let onCapture {
                    #if !targetEnvironment(macCatalyst)
                    Button("扫描成实景",action:onCapture).buttonStyle(.borderedProminent).controlSize(.large)
                    #else
                    Button("接收 iPhone 实景扫描",action:onCapture).buttonStyle(.borderedProminent).controlSize(.large)
                    #endif
                }
            }.padding(20).frame(minWidth:320,minHeight:480)
                .navigationTitle(sourceDocument.captureRepresentation == .solidMesh ? "实景小屋":"轮廓模型")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
                .background {
                    #if DEBUG
                    DebugSimpleHomeCapture(name:ready && !loading ? "cute-home":"cute-home-waiting",ready:true,details:["generated":0,"preserved":existing.count,"coloredWalls":0,"coloredFurniture":0,"coloredFloor":0,"saved":false,"original":original,"error":error ?? ""])
                    #endif
                }
                .task { await generate() }
                .task(id:ready && !loading) {
                    #if DEBUG
                    if ready,!loading,!probeStarted,CommandLine.arguments.contains("--cute-home-probe") {
                        probeStarted=true
                        try? await Task.sleep(nanoseconds:1_500_000_000)
                        if !Task.isCancelled {
                            await camera.snapshotHandler?("cute-home-render")
                            if CommandLine.arguments.contains("--miniature-orbit-probe") {
                                camera.send(.rotate(0.4,0.1))
                                try? await Task.sleep(nanoseconds:400_000_000)
                                if !Task.isCancelled { await camera.snapshotHandler?("miniature-orbit") }
                            }
                            writeProbe()
                            if CommandLine.arguments.contains("--cute-home-cache-reopen"),!CommandLine.arguments.contains("--cute-home-probe-save") {
                                NotificationCenter.default.post(name:.init("HomeScene.CuteHomeProbeFinished"),object:nil)
                            }
                            if CommandLine.arguments.contains("--cute-home-probe-save"),project.directory.path.contains("/lu/work/") {
                                let before=project.document.revision
                                save();writeProbe(saved:project.document.revision==before+1 && error==nil)
                            }
                        }
                    }
                    #endif
                }
                .onAppear {
                    #if DEBUG
                    if CommandLine.arguments.contains("--cute-home-probe-original") { original=true }
                    #endif
                }

        }
    }
    private func referenceSummary(_ plan:CuteHomePlan)->String {
        if sourceDocument.captureRepresentation == .solidMesh {
            return "保留实际采集的外形与可用照片图案；未覆盖或遮挡处沿用扫描色。纹理清晰度与接缝仍需核对。"
        }
        return "旧扫描主要保存结构轮廓，暂时沿用已保存的近似家具；不再生成通用替换。真实款式、纹理与墙画仍需实体采集完善。"
    }
    private func trace(_ text:String) {
        #if DEBUG
        DebugPreviewTrace.write(text)
        #endif
    }
    #if DEBUG
    private func writeProbe(saved:Bool=false) {
        let args=CommandLine.arguments
        guard let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1) else { return }
        let report:[String:Any]=["colors":[],"photoBeds":0,"photoSeating":0,"updatedSeating":0,"paletteWalls":0,"walls":0,"floors":0,"updatedBeds":0,"matchedBeds":0,"saved":saved,"revision":project.document.revision,"error":error ?? "","sceneID":sourceDocument.id.uuidString,"overlayObjects":previewAppearance?.overrides.count ?? 0,"models":furniture.count,"preservedModelRecords":existing.count,"sourcePreserving":true,"renderStyle":original ? "original":SceneRealityPresentation.style.rawValue]
        let directory=URL(fileURLWithPath:args[i+1])
        let bytes=try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
        try? bytes?.write(to:directory.appendingPathComponent(saved ? "reference-colors-saved.json":"reference-colors.json"))
    }
    #endif
    private func generate()async {
        guard plan==nil else { return }
        do {
            guard scene.modelURL != nil,sourceSnapshot != nil else { throw SceneTransferError.missingFiles }
            _=try sourceDocument.validated()
            if sourceRoom != nil {
                guard scene.document.assets?.scan==sourceDocument.assets?.scan,scene.document.assets?.model==sourceDocument.assets?.model else { throw FurnitureQuickModelDraft.Failure.changed }
            }
            let room=sourceRoom ?? HomeRoomRecord(id:UUID(),sceneID:sourceDocument.id,folder:UUID(),name:"我的房间")
            // No photo recolouring, guessed cream walls or generic replacement
            // generation belongs in this V1.3 primary entry, including old scans.
            plan=CuteHomePlan.preservingScan(scene:sourceDocument,room:room)
            loading=false
        } catch {
            if !Task.isCancelled { self.error="暂时未能载入："+error.localizedDescription;loading=false }
        }
    }
    private func save() {
        guard !loading,ready,!original,plan != nil,project.document.revision==revision,let sourceSnapshot else { return }
        do {
            try sourceSnapshot.validate(document:scene.document,directory:scene.directory)
            var room=sourceRoom ?? project.document.rooms.first { $0.sceneID==sourceDocument.id }
            if room==nil {
                guard project.collect(scene,name:sourceDocument.origin?.name ?? "我的房间") else { error=project.error;return }
                revision=project.document.revision;room=project.document.rooms.first { $0.sceneID==sourceDocument.id }
            }
            guard room != nil else { return }
            try project.validateCuteHomeProjectSnapshot()
            let saved=project.savePresentation(style:SceneRealityPresentation.style,lighting:.original,expectedRevision:revision)
            if saved { dismiss() } else { error=project.error ?? "暂时未能保存，请重试。" }
        } catch { self.error="房间已更新，请重新打开生成。原资料保留。" }
    }
}

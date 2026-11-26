import SwiftUI
import UIKit

/// A single offline preview, with no approval or replacement side effects.
struct HomeLocalMiniatureScreen:View {
    let files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan
    @State private var result:HomeLocalMiniature.Result?
    @State private var error:String?
    @State private var loading=true
    @State private var framed=false
    @StateObject private var camera=ViewerCameraControls()
    var body:some View {
        ZStack {
            HomeShellStyle.canvas.ignoresSafeArea()
            if let result {
                RoomViewer(modelURL:result.url,points:[],controls:[],busy:[],onTap:{_ in},onError:{error=$0},catalog:result.displayCatalog,cameraControls:camera,
                    onLoading:{busy,problem in
                        loading=busy;error=problem
                        if !busy,problem==nil,!framed {
                            framed=true;frameMiniature(result)
                        }
                    },
                    renderStyle:.softCartoon,cutawayWalls:true,presentationLighting:.day,backgroundOverride:UIColor(HomeShellStyle.canvas),miniatureStudio:true)
            }
        }.safeAreaInset(edge:.bottom,spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                if result==nil,error==nil { ProgressView("正在本机整理小屋…") }
                else if loading,error==nil { ProgressView("正在打开小屋…") }
                if let error { Text(error).foregroundStyle(.orange) }
                if result != nil {
                    Text("结构核对稿").font(.headline)
                    Text("这里核对房间、门窗和家具位置。材质与款式使用简化模型。") .font(.callout).foregroundStyle(.secondary)
                    Text("拖动旋转 · 双指缩放。关闭预览会保留原小屋与灯位。") .font(.caption).foregroundStyle(.secondary)
                    Button("全屋视角",systemImage:"arrow.up.left.and.arrow.down.right") {
                        if let result { frameMiniature(result) }
                    }.buttonStyle(.bordered).disabled(loading)
                }
            }.padding(20).frame(maxWidth:520).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24)).padding()
        }.navigationTitle("核对结构").navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .background(DebugSimpleHomeCapture(name:"local-miniature",ready:(!loading && result != nil) || error != nil,
            details:["error":error ?? "","layoutDigest":layout.digest,"alignedPhotos":result?.report.alignedPhotos ?? 0,
                     "photographedSurfaces":result?.report.photographedSurfaces ?? 0,"catalogFurniture":result?.report.catalogFurniture ?? 0,"curtainWindows":result?.report.windowDetails.filter{$0.curtain != nil}.count ?? 0,"wallArt":result?.report.wallDecor.count ?? 0,"surfaceMaterials":result?.report.surfaceMaterials.count ?? 0,"adopted":false,"providerCalls":0]))
        #endif
        .task {
            loading=true;framed=false;error=nil
            let worker=Task.detached(priority:.userInitiated) { try HomeLocalMiniature.prepare(files:files,draft:draft,layout:layout) }
            do {
                let value=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                guard !Task.isCancelled else { try? FileManager.default.removeItem(at:value.directory);return }
                result=value
            } catch { if !Task.isCancelled { self.error=error.localizedDescription;loading=false } }
        }
        #if DEBUG
        .task(id:loading) {
            guard !loading,result != nil,CommandLine.arguments.contains("--local-miniature-probe"),CommandLine.arguments.contains("--local-miniature-angles") else { return }
            do {
                try await Task.sleep(nanoseconds:2_500_000_000)
                try Task.checkCancellation();await camera.snapshotHandler?("local-oblique")
                camera.send(.rotate(.pi,0))
                try await Task.sleep(nanoseconds:700_000_000)
                try Task.checkCancellation();await camera.snapshotHandler?("local-reverse")
                camera.send(.frame(nil,.top))
                try await Task.sleep(nanoseconds:700_000_000)
                try Task.checkCancellation();await camera.snapshotHandler?("local-top")
                if CommandLine.arguments.contains("--local-window-detail"),
                   let room=layout.rooms.first(where:{$0.plan.openings.contains{$0.kind == .window}}),
                   let anchor=HomeWindowDetails.anchors(room:room).first,
                   let sign=anchor.inwardSign,let floor=HomeDesignGeometry.floorElevation(room) {
                    let t=anchor.transform,yaw=atan2(t[8]*sign,t[10]*sign)+0.25
                    camera.send(.pose(.init(center:[t[12],floor+room.height/2,t[14]],distance:4.2,yaw:yaw,pitch:0.20)))
                    try await Task.sleep(nanoseconds:700_000_000)
                    try Task.checkCancellation();await camera.snapshotHandler?("window-detail")
                    if let desk=room.furniture.first(where:{$0.category=="table"}) {
                        let transform=desk.transform
                        camera.send(.pose(.init(center:[transform[12],floor+1.35,transform[14]],distance:4.2,yaw:atan2(transform[8],transform[10])+0.15,pitch:0.30)))
                        try await Task.sleep(nanoseconds:700_000_000)
                        try Task.checkCancellation();await camera.snapshotHandler?("desk-detail")
                    }
                    if let art=result?.report.wallDecor.first {
                        let t=art.transform
                        camera.send(.pose(.init(center:[t[12],t[13]-0.12,t[14]],distance:1.65,yaw:atan2(t[8],t[10]),pitch:0.18)))
                        try await Task.sleep(nanoseconds:700_000_000)
                        try Task.checkCancellation();await camera.snapshotHandler?("art-detail")
                    }
                }
                if let result { frameMiniature(result) }
            } catch { }
        }
        #endif
        .onDisappear { if let result { try? FileManager.default.removeItem(at:result.directory);self.result=nil } }
    }
    @MainActor private func frameMiniature(_ result:HomeLocalMiniature.Result) {
        camera.send(.frame(nil,.oblique))
        if let pose=camera.currentPose?() {
            let yaw=HomeMiniaturePresentation.preferredYaw(layout:layout,displayCatalog:result.displayCatalog,pose:pose)
            camera.send(.pose(pose.angled(yaw:yaw,pitch:pose.pitch)));camera.send(.frame(nil,nil))
        }
    }
}

#if DEBUG
struct DebugLocalMiniatureProbe:View {
    @State private var input:(HomeStructureDraftFiles,HomeStructureDraft,HomeFloorPlan)?
    @State private var error:String?
    var body:some View {
        NavigationStack {
            if let input { HomeLocalMiniatureScreen(files:input.0,draft:input.1,layout:input.2) }
            else if let error { Text(error) }
            else { ProgressView("读取本地测试副本…") }
        }.task {
            do {
                let args=CommandLine.arguments
                guard let i=args.firstIndex(of:"--capture-root"),args.indices.contains(i+1),
                      let j=args.firstIndex(of:"--draft-id"),args.indices.contains(j+1),let id=UUID(uuidString:args[j+1]) else { throw HomeDesignServiceFailure.invalid }
                let root=URL(fileURLWithPath:args[i+1]).resolvingSymlinksInPath()
                guard root.path.contains("/lu/work/") else { throw HomeDesignServiceFailure.invalid }
                let files=HomeStructureDraftFiles(root:root),draft=try files.load(id)
                input=(files,draft,try HomeFloorPlanFiles(capture:files).load(draft:draft).plan)
            } catch { self.error=error.localizedDescription }
        }
    }
}
#endif

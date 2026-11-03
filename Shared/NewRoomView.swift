import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import PDFKit

struct NewRoomView: View {
    @ObservedObject var scene: SceneStore
    let assisted: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name="我的房间"
    @State private var width="4.0"
    @State private var depth="3.0"
    @State private var height="2.8"
    @State private var design=ManualRoomDesignDraft(.rectangle())
    @State private var reference:FloorPlanReference?
    @State private var importing=false
    @State private var tracing:FloorPlanTraceRoute?
    @State private var draft:SceneStore?
    @State private var ownedDirectory:URL?
    @State private var cutaway=false
    @State private var ready=false
    @State private var error:String?
    @State private var confirm=false
    @State private var discard=false
    @State private var busy=false
    @State private var token:UUID?
    @State private var task:Task<Void,Never>?
    @State private var source:ManualRoomSourceSnapshot?
    private var hasChanges:Bool { busy || draft != nil || design.hasChanges || name != "我的房间" || width != "4.0" || depth != "3.0" || height != "2.8" || reference != nil }
    var body: some View {
        NavigationStack {
            if let draft {
                VStack {
                    SceneModelPreview(scene:draft,points:[],appearance:draft.document.appearance,onReady:{ ready=$0 },cutawayWalls:cutaway)
                    Form {
                        Toggle("隐藏近侧墙，查看内部",isOn:$cutaway)
                        Text("轮廓与门窗草稿 · 手动估算尺寸，未添加家具")
                        Text("检查外形、洞口与比例。确认后创建新房间，不迁移旧房间的设备绑定。切换前自动备份旧场景，可从首页菜单恢复。已有房间可从建模工作台的房间页另行编辑。")
                        if let origin=draft.document.origin { Text(String(format:"净轮廓外接范围 %.2f × %.2f m · 层高 %.2f m",origin.width,origin.depth,origin.height)) }
                        Button("确认新建并使用") { confirm=true }.disabled(!ready)
                        Button("返回修改轮廓与门窗") { clearDraft() }
                        if !ready { ProgressView("正在验证模型…") }
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                }.navigationTitle("新房间预览")
                .confirmationDialog("确认切换到新房间？",isPresented:$confirm,titleVisibility:.visible) {
                    Button("确认新建并切换") { install(draft) }
                    Button("取消",role:.cancel) { }
                }
                .toolbar { Button("取消新建") { requestCancel() } }
            } else {
                Form {
                    if assisted { referenceSection }
                    Section("房间信息") {
                        TextField("房间名称",text:$name)
                        TextField("层高（米，1–6）",text:$height)
                        HStack { TextField("外接净长（米）",text:$width);TextField("外接净宽（米）",text:$depth) }
                        Button("按长宽缩放轮廓") { do { design.set(try design.plan.resized(width:number(width),depth:number(depth)));error=nil } catch { self.error=error.localizedDescription } }
                        Text("长宽修改后点缩放按钮；按外接长宽分别缩放坐标，门窗宽高保持。墙厚10厘米，支持小数坐标与1厘米拖动。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.disabled(busy)
                    ManualPlanEditor(draft:$design,height:number(height),reference:reference).disabled(busy)
                    if !assisted { referenceSection }
                    Button("生成三维草稿预览") { build() }.disabled(busy || source==nil || (assisted && reference==nil))
                    if busy { ProgressView("正在生成轮廓与洞口…");Button("停止生成") { clearDraft() } }
                    if assisted && reference==nil { Text("请先选择图纸；无图可返回首页选择“从零手动建模”。") }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle(assisted ? "户型图辅助建模" : "从零手动建模")
                .toolbar { Button("取消") { requestCancel() } }
                .fileImporter(isPresented:$importing,allowedContentTypes:[.image,.pdf]) { result in
                    do { reference=try readReference(result.get());error=nil } catch { if (error as NSError).code != NSUserCancelledError { self.error="无法读取户型图：\(error.localizedDescription)" } }
                }
            }
        }.interactiveDismissDisabled(hasChanges)
        .sheet(item:$tracing) { route in
            FloorPlanTracingView(reference:route.reference,plan:route.plan,roomHeight:number(height)) { next,plan in
                guard reference==route.reference,design.plan==route.plan else { error=FloorPlanTraceFailure.changed.localizedDescription;return false }
                reference=next;design.set(plan);error=nil
                #if DEBUG
                if CommandLine.arguments.contains("--floor-plan-trace-preview-probe") { build() }
                #endif
                return true
            }
        }
        .background {
            #if DEBUG
            DebugFloorPlanTraceCapture(ready:ready,phase:draft==nil ? "new-editor":"new-preview",error:error,plan:draft?.document.origin?.plan ?? design.plan,reference:reference)
            #endif
        }
        .confirmationDialog("放弃未完成的新房间草稿？",isPresented:$discard,titleVisibility:.visible) {
            Button("放弃草稿",role:.destructive) { clearDraft();dismiss() }
            Button("继续编辑",role:.cancel) { }
        }
        .onChange(of:design.plan) { _,plan in width=String(format:"%.2f",plan.width);depth=String(format:"%.2f",plan.depth) }
        .onDisappear { clearDraft() }
        .task {
            guard source==nil else { return }
            do { source=try ManualRoomSourceSnapshot(document:scene.document,directory:scene.directory) } catch { self.error=error.localizedDescription }
            #if DEBUG
            if CommandLine.arguments.contains("--floor-plan-trace-probe") {
                let args=CommandLine.arguments
                if let i=args.firstIndex(of:"--floor-plan-reference-probe"),args.indices.contains(i+1) {
                    do { let ref=try readReference(URL(fileURLWithPath:args[i+1]));reference=ref;tracing = .init(reference:ref,plan:design.plan) }
                    catch { self.error=error.localizedDescription }
                }
            } else if CommandLine.arguments.contains("--manual-plan-probe") {
                let args=CommandLine.arguments
                var plan=args.contains("--manual-plan-bay") ? ManualRoomPlan.bay():args.contains("--manual-plan-l") ? .lShape():.rectangle()
                if args.contains("--manual-plan-clockwise") { plan.vertices.reverse() }
                for (index,kind) in [ManualOpeningKind.door,.window,.opening].enumerated() {
                    if let opening=plan.newOpening(kind:kind,wallID:plan.vertices[index].id,height:2.8) { plan.openings.append(opening) }
                }
                design.set(plan);name="轮廓门窗检查";writePlanProbe(plan);build()
            }
            #endif
        }
    }
    private var referenceSection:some View {
        Section(assisted ? "户型图辅助 · 本地参考" : "可选户型图") {
            Button(reference == nil ? "选择图片或 PDF" : "更换户型图") { importing=true }
            if let reference {
                if let image=UIImage(data:reference.jpeg) { Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:220) }
                Text(reference.name).font(.caption)
                Button(reference.calibration==nil ? "描墙与校准比例":"继续描墙 / 调整比例") { tracing = .init(reference:reference,plan:design.plan) }
                if let calibration=reference.calibration { Text(String(format:"已校准标尺 %.3f 米，轮廓可叠加图纸核对",calibration.meters)).font(.caption) }
                Button("移除户型图") { self.reference=nil }
            }
            Text("无户型图也能建模。PDF用第一页。可点选已知长度校准，再手动描墙；也可保留图纸作参考，继续估算建模。没有自动识图或透视矫正；压缩参考图与已应用比例随场景导出，不上传云端。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(busy)
    }
    private func number(_ text:String)->Double { Double(text.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")) ?? .nan }
    private func requestCancel() { if hasChanges { discard=true } else { dismiss() } }
    private func build() {
        guard !busy else { return }
        do { try source?.validate(document:scene.document,directory:scene.directory);_=try design.plan.validated(height:number(height)) } catch { self.error=error.localizedDescription;return }
        guard source != nil else { return }
        let plan=design.plan,definition=ManualRoomDefinition(name:name,width:plan.width,depth:plan.depth,height:number(height),reference:reference,plan:plan)
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("HomeSceneNewRoom-"+UUID().uuidString)
        let ticket=UUID();token=ticket;busy=true;error=nil
        task=Task {
            let worker=Task.detached(priority:.userInitiated) { try definition.buildDraft(in:folder) }
            do {
                _=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                guard !Task.isCancelled,token==ticket else { try? FileManager.default.removeItem(at:folder);return }
                let store=SceneStore(directory:folder)
                guard store.modelURL != nil,store.error==nil else { throw SceneTransferError.invalidModel }
                ownedDirectory=folder;draft=store;ready=false;busy=false;task=nil
            } catch {
                try? FileManager.default.removeItem(at:folder)
                if token==ticket { busy=false;task=nil;if !(error is CancellationError) { self.error=error.localizedDescription } }
            }
        }
    }
    private func install(_ store:SceneStore) {
        do {
            guard let source,scene.pendingImport==nil,!scene.packageBusy else { throw ManualRoomSourceSnapshot.Failure.changed }
            try source.validate(document:scene.document,directory:scene.directory)
        } catch { self.error=error.localizedDescription;return }
        store.setStructureChecked(true)
        guard store.acceptScan() else { error=store.error;return }
        scene.prepareImport(store.exportFiles)
        guard let prepared=scene.pendingImport else { error=scene.error;return }
        if scene.finishImport(prepared) { dismiss() } else { error=scene.error;scene.discardImport() }
    }
    private func clearDraft() {
        token=nil;task?.cancel();task=nil;busy=false;ready=false;draft=nil
        if let ownedDirectory { try? FileManager.default.removeItem(at:ownedDirectory) };ownedDirectory=nil
    }
    #if DEBUG
    private func writePlanProbe(_ plan:ManualRoomPlan) {
        let args=CommandLine.arguments
        guard let i=args.firstIndex(of:"--probe-directory"),args.indices.contains(i+1) else { return }
        let directory=URL(fileURLWithPath:args[i+1])
        let renderer=ImageRenderer(content:ManualPlanCanvas(plan:plan,selected:plan.vertices.first?.id).frame(width:720,height:340).environment(\.colorScheme,.light));renderer.scale=2
        try? renderer.uiImage?.pngData()?.write(to:directory.appendingPathComponent("plan.png"))
        try? JSONEncoder().encode(plan).write(to:directory.appendingPathComponent("manual-plan.json"))
    }
    #endif
    private func readReference(_ url:URL) throws -> FloorPlanReference {
        let scoped=url.startAccessingSecurityScopedResource();defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0 <= 20_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let image:UIImage
        if url.pathExtension.lowercased() == "pdf" {
            guard let pdf=PDFDocument(url:url),let page=pdf.page(at:0) else { throw CocoaError(.fileReadCorruptFile) }
            let bounds=page.bounds(for:.mediaBox), scale=1536/max(bounds.width,bounds.height)
            guard scale.isFinite,scale > 0 else { throw CocoaError(.fileReadCorruptFile) }
            image=page.thumbnail(of:CGSize(width:bounds.width*scale,height:bounds.height*scale),for:.mediaBox)
        } else {
            guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
                  let thumbnail=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1536,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
            image=UIImage(cgImage:thumbnail)
        }
        let factor=min(1,1536/max(image.size.width,image.size.height))
        let size=CGSize(width:max(1,floor(image.size.width*factor)),height:max(1,floor(image.size.height*factor)))
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=true
        let normalized=UIGraphicsImageRenderer(size:size,format:format).image { context in
            UIColor.white.setFill();context.fill(CGRect(origin:.zero,size:size));image.draw(in:CGRect(origin:.zero,size:size))
        }
        guard let jpeg=normalized.jpegData(compressionQuality:0.7),jpeg.count <= 2_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let result=FloorPlanReference(name:String(url.lastPathComponent.prefix(160)),jpeg:jpeg)
        guard result.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }
}

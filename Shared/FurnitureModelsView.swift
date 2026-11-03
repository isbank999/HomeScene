import SwiftUI
import UniformTypeIdentifiers

struct FurnitureModelsView:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let document:SceneDocument
    @State private var objectID:UUID?
    @State private var issue=FurnitureScanIssue.shape
    @State private var scanning=false
    @State private var quickModeling=false
    @State private var adding=false
    @State private var freeImport=false
    @State private var quickLayout=false
    @State private var colorProposing=false
    @State private var importing=false
    @State private var importSource:FurnitureImportSource?
    private var objects:[SceneObject] { document.catalog?.objects.filter { $0.kind == .furniture } ?? [] }
    private var selected:SceneObject? { objects.first { $0.id == objectID } }
    private var selectedTitle:String { guard let index=objects.firstIndex(where: { $0.id == objectID }) else { return "家具" };return "\(objects[index].title) \(index+1)" }
    var body:some View {
        List {
            Section("快速建模 · 无需精扫") {
                Button("房间总览 / 快速摆放",systemImage:"square.grid.2x2") { quickLayout=true }
                Button("添加家具 / 灯具（无需扫描占位）",systemImage:"plus.circle") { adding=true }
                Button("导入家具 USDZ（无需扫描占位）",systemImage:"square.and.arrow.down") { freeImport=true }
                Button("参考配色 · 批量提案",systemImage:"paintpalette") { colorProposing=true }
                Button("参考款式 · 标准家具批量建模",systemImage:"sofa") { quickModeling=true }
                Text("按扫描类别和尺寸生成规整家具，统一配色后一次预览、确认；不满意可保留原扫描，或再精扫少数重点家具。标准款是近似示意，不是实物复刻。").font(.caption).foregroundStyle(.secondary)
            }
            Section("单独补扫扫描不准的家具") {
                Text("为变形或缺少细节的家具单独建立模型草稿，先检查，再决定后续如何修正。原房间继续保留。")
                    .font(.caption).foregroundStyle(.secondary)
                if objects.isEmpty { Text("此房间没有扫描识别的家具。可直接用上方“添加家具 / 灯具”，无需为此重新扫描。") }
                else {
                    Picker("选择家具",selection:$objectID) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(Array(objects.enumerated()),id:\.element.id) { index,item in Text("\(item.title) \(index+1)").tag(Optional(item.id)) }
                    }
                    if let selected { Text(String(format:"原扫描尺寸：%.2f × %.2f × %.2f m",selected.dimensions[0],selected.dimensions[1],selected.dimensions[2])).font(.caption) }
                    Picker("需要改善",selection:$issue) { ForEach(FurnitureScanIssue.allCases,id:\.self) { Text($0.title).tag($0) } }
                    Button("导入已有家具 USDZ") { importing=true }.disabled(selected == nil)
                    #if !targetEnvironment(macCatalyst)
                    Button("为所选家具开始精扫") { scanning=true }.disabled(selected == nil)
                    #else
                    Text("在 iPhone 同一房间的此入口精扫并保存，再用全屋包或二维码发到 Mac，即可查看草稿。")
                        .font(.caption).foregroundStyle(.secondary)
                    #endif
                }
            }
            Section("已保存模型与草稿 · \((project.room(roomID)?.furnitureModels ?? []).count)") {
                ForEach(project.room(roomID)?.furnitureModels ?? []) { model in
                    NavigationLink {
                        FurnitureProjectModelDetails(project:project,roomID:roomID,record:model,document:document)
                    } label: {
                        VStack(alignment:.leading) {
                            Text(model.title+(project.room(roomID)?.addedObjects?.contains(where:{ $0.id==model.objectID }) == true ? "" : " · "+model.issue.title))
                            Text(model.createdAt,style:.date).font(.caption)
                            if project.room(roomID)?.matches(model:model,in:document) != true { Text("来自旧扫描，保留待核对").font(.caption).foregroundStyle(.orange) }
                            else if project.room(roomID)?.addedObjects?.contains(where:{ $0.id==model.objectID }) == true { Text("自行添加 · 独立对象").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                Text("点开草稿可放回房间、调整摆放、扶正与比例修正、背景／碎片清理，边界检查和小平面洞补面、局部推拉与参考取色，随时恢复原家具。模型与修正随全屋项目传输；自动修形待后续。轻卡通可从首页新建 / 导入中的显示风格设置。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("家具精扫与模型草稿")
        .onAppear { if objectID == nil { objectID=objects.first?.id } }
        .sheet(isPresented:$quickLayout) { FurnitureQuickLayoutScreen(project:project,initialRoomID:roomID) }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.usdz]) { result in
            do {
                let url=try result.get()
                if let selected { importSource=FurnitureImportSource(url:url,object:selected,title:selectedTitle,issue:issue) }
            } catch { if (error as NSError).code != NSUserCancelledError { project.error=error.localizedDescription } }
        }
        .sheet(isPresented:$quickModeling) { FurnitureQuickModelingScreen(project:project,roomID:roomID,document:document) }
        .sheet(isPresented:$adding) { FurnitureAdditionScreen(project:project,roomID:roomID) }
        .sheet(isPresented:$freeImport) { FurnitureAdditionScreen(project:project,roomID:roomID,startWithImport:true) }
        .sheet(isPresented:$colorProposing) { FurnitureColorProposalScreen(project:project,roomID:roomID) }
        .sheet(item:$importSource) { source in
            if let digest=document.assets?.scan { FurnitureModelImportView(project:project,roomID:roomID,source:source,scanDigest:digest) }
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented:$scanning) {
            if let selected,let digest=document.assets?.scan {
                FurnitureCaptureView(project:project,roomID:roomID,object:selected,scanDigest:digest,title:selectedTitle,issue:issue)
            }
        }
        #endif
    }
}

struct FurnitureModelPreview:View {
    let url:URL
    var onReady:((Bool)->Void)?
    @StateObject private var camera=ViewerCameraControls()
    @State private var loading=true
    @State private var error:String?
    @State private var reload=UUID()
    var body:some View {
        VStack {
            RoomViewer(modelURL:url,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ error=$0;onReady?(false) },cameraControls:camera,reloadID:reload,onLoading:{ busy,message in loading=busy;error=message;onReady?(!busy && message == nil) })
                .frame(height:280)
            if loading { ProgressView("正在加载家具模型…") }
            if let error { Text(error).foregroundStyle(.red);Button("重试预览") { loading=true;self.error=nil;onReady?(false);reload=UUID() } }
            HStack {
                Button("左转") { camera.send(.rotate(-0.3,0)) }
                Button("右转") { camera.send(.rotate(0.3,0)) }
                Button("俯视") { camera.send(.rotate(0,0.15)) }
                Button("放大") { camera.send(.zoom(0.8)) }
                Button("缩小") { camera.send(.zoom(1.25)) }
                Button("复位") { camera.send(.reset) }
            }.buttonStyle(.bordered).disabled(loading || error != nil)
            Text("拖动旋转，双指缩放；模型中没有设备控制。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SavedFurnitureModelView:View {
    let directory:URL
    let record:FurnitureModelRecord
    let isCurrent:Bool
    var isPlaced=false
    var isAdded=false
    @State private var url:URL?
    @State private var error:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let url {
                    if isAdded { Text("原始文件预览；房间内的比例与扶正方向请从“调整摆放”查看。").font(.caption).foregroundStyle(.secondary) }
                    FurnitureModelPreview(url:url)
                    ShareLink(item:url) { Label("分享此家具 USDZ",systemImage:"square.and.arrow.up") }
                } else if let error { Text(error).foregroundStyle(.red) } else { ProgressView("正在检查模型文件…") }
                Text(isAdded ? "自行添加 · 独立模型" : record.issue.title+(record.imported == true ? " · 独立 USDZ 模型" : " · \(record.imageCount) 张精扫采集画面"))
                if let orientation=record.importOrientation { Text("导入方向："+orientation.title).font(.caption).foregroundStyle(.secondary) }
                Text("分享USDZ使用原始模型文件，不含房间内的摆放、比例和修正；完整设置随全屋项目传输。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(isCurrent ? (isAdded ? (isPlaced ? "自行添加的模型已放入房间，可调整摆放、隐藏或移除。" : "自行添加的模型当前未显示，可放回房间。") : (isPlaced ? "此模型已放入房间，可调整摆放或恢复原家具。" : "独立模型草稿，尚未替换房间里的家具。")) : "房间已重新扫描，原对象关联需重新核对；草稿仍可查看。")
                    .foregroundStyle(isCurrent ? Color.secondary : .orange)
            }.padding()
        }.navigationTitle(record.title)
        .task(id:record.id) {
            let target=directory.appendingPathComponent("furniture").appendingPathComponent(record.filename)
            do {
                try await Task.detached(priority:.userInitiated) { try FurnitureModelFiles.validate(target,digest:record.digest) }.value
                guard !Task.isCancelled else { return };url=target
            } catch { if !Task.isCancelled { self.error="家具模型缺失或校验失败：\(error.localizedDescription)" } }
        }
    }
}

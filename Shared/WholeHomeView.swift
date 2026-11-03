import SwiftUI
import PhotosUI
import ImageIO
import AVFoundation

struct WholeHomeView:View {
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    let onOpen:([URL])->Void
    let onScan:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var roomName=""
    @State private var aligning=false
    @State private var overview=false
    @State private var quickLayout=false
    var body:some View {
        NavigationStack {
            List {
                Section("逐房间采集") {
                    Text("扫描现在可自动采集外观参考，缺失细节再补拍。原始房间坐标独立，可在房间对齐中保存组合布局；尚未自动拼接，参考画面不会自动修改模型。")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("当前房间名称，例如客厅",text:$roomName)
                    Button(project.document.rooms.contains(where: { $0.sceneID == scene.document.id }) ? "更新当前房间快照" : "收录当前房间") {
                        _=project.collect(scene,name:roomName)
                    }.disabled(scene.modelURL == nil)
                    #if !targetEnvironment(macCatalyst)
                    Button("扫描下一个房间") {
                        if scene.modelURL == nil || project.collect(scene,name:roomName) { onScan() }
                    }
                    Text("扫描保存后自动收录并返回本页，可查看自动参考，必要时再补拍。取消扫描保留原房间。")
                        .font(.caption).foregroundStyle(.secondary)
                    #else
                    Text("下一房间请在 iPhone 扫描；Mac 可将导入的房间收录到本机项目。")
                        .font(.caption).foregroundStyle(.secondary)
                    #endif
                }
                Section("全屋布局") {
                    Button("直接查看全屋 / 选择房间") { overview=true }.disabled(project.document.rooms.isEmpty)
                    Button("房间总览 / 快速摆放") { quickLayout=true }.disabled(project.document.rooms.isEmpty)
                    Button("房间对齐与全屋预览") { aligning=true }.disabled(project.document.rooms.isEmpty)
                    Text(project.document.layout == nil ? "尚未保存全屋布局；初排仅作摆放起点。" : "已有手动布局；重扫房间后需重新核对位置，门洞辅助可跳过。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("全屋传输") { Text("关闭此页后，可在新建 / 导入中导出全屋项目或扫码发送全屋项目，包含下列已保存快照与补充照片。") }
                Section("已收录 · \(project.document.rooms.count) 个房间") {
                    ForEach(project.document.rooms) { room in
                        NavigationLink {
                            HomeRoomDetails(project:project,roomID:room.id,onOpen:onOpen)
                        } label: {
                            VStack(alignment:.leading) {
                                Text(room.name)
                                Text("\(room.photos.count) 张参考照片 · 原始房间坐标独立").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if project.document.rooms.isEmpty { Text("尚无房间。可先收录现有扫描，无须重新扫描。") }
                }
                if let error=project.error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("全屋项目")
            .toolbar { Button("关闭") { dismiss() } }
            .sheet(isPresented:$overview) { WholeHomeOverviewScreen(project:project) }
        .sheet(isPresented:$aligning) { WholeHomeLayoutScreen(project:project) }
            .sheet(isPresented:$quickLayout) { FurnitureQuickLayoutScreen(project:project,currentScene:scene) }
            .onAppear { roomName=project.document.rooms.first(where: { $0.sceneID == scene.document.id })?.name ?? scene.document.origin?.name ?? "房间 \(project.document.rooms.count+1)" }
        }
    }
}
struct HomeRoomDetails:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let onOpen:([URL])->Void
    @State private var editingStructure=false
    @State private var contentID=UUID()
    var body:some View {
        HomeRoomDetailsContent(project:project,roomID:roomID,onOpen:onOpen,onStructure:{ editingStructure=true }).id(contentID)
            .sheet(isPresented:$editingStructure,onDismiss:{ contentID=UUID() }) {
                ManualRoomStructureScreen(project:project,roomID:roomID,scanMode:project.room(roomID).map { SceneStore(directory:project.roomDirectory($0),createDirectory:false).document.origin==nil } ?? false)
            }
    }
}
private struct HomeRoomDetailsContent:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let onOpen:([URL])->Void
    let onStructure:()->Void
    @StateObject private var roomScene:SceneStore
    @State private var previewRoom=false
    @State private var modelTool:RoomModelingRequest?
    @State private var modelFilter:WorkspaceModelState?
    @State private var modelSearch=""
    @State private var note=""
    @State private var objectID:UUID?
    @State private var photoPicker:PhotosPickerItem?
    @State private var importing=false
    @State private var camera=false
    @State private var saving=false
    @State private var photoTask:Task<Void,Never>?
    @State private var localError:String?
    @State private var deleting:RoomReferencePhoto?
    @State private var furnitureEditing=false
    @State private var quickLayout=false
    @State private var referenceEditing=false
    @State private var addingFurniture=false
    @State private var freeFurnitureImport=false
    @State private var colorProposing=false
    @State private var styleModeling=false
    init(project:WholeHomeStore,roomID:UUID,onOpen:@escaping ([URL])->Void,onStructure:@escaping()->Void) {
        self.project=project;self.roomID=roomID;self.onOpen=onOpen;self.onStructure=onStructure
        let root=project.room(roomID).map { project.roomDirectory($0) } ?? project.directory.appendingPathComponent("missing")
        _roomScene=StateObject(wrappedValue:SceneStore(directory:root,createDirectory:false))
    }
    var body:some View {
        VStack {
        List {
            if roomScene.error != nil || roomScene.document.id != project.room(roomID)?.sceneID {
                Section("快照暂不可用") { Text("房间文件缺失、损坏或与记录不一致。请返回工作台重新读取，或重新导入完整项目。原记录保留。").foregroundStyle(.orange) }
            } else {
            Section("已保存房间快照") {
                Text("这是独立快照；照片和预览不控制实体设备。打开为当前房间需再次预览确认，切换前会备份原房间。")
                    .font(.caption).foregroundStyle(.secondary)
                if roomScene.document.origin != nil { Button("编辑手建房间结构",systemImage:"square.and.pencil") { onStructure() }.disabled(saving) }
                else { Button("调整扫描房间结构",systemImage:"square.and.pencil") { onStructure() }.disabled(saving) }
                Button("查看三维房间预览") { previewRoom=true }
                Text(roomScene.document.captureRepresentation == .solidMesh ? "此快照为实景模型，可直接放置设备；结构核对与尺寸校准可选。" : (roomScene.document.review?.acceptedAt == nil ? "此快照的户型待确认；当前房间的确认状态可能不同。":"此快照户型已确认；尺寸校准可选。")).font(.caption).foregroundStyle(.secondary)
                Button("打开为当前房间") { onOpen(roomScene.exportFiles) }.disabled(roomScene.exportFiles.count != 3)
            }
            if let capture=roomScene.document.scanCapture {
                Section("扫描自动参考") {
                    NavigationLink("查看自动采集的 \(capture.frames.count) 张参考") { ScanReferenceFramesView(capture:capture) }
                }
            }
            Section("家具建模") {
                Button("房间总览 / 快速摆放") { quickLayout=true }
                Button("添加家具 / 灯具（无需扫描占位）") { addingFurniture=true }
                Button("导入家具 USDZ（无需占位）") { freeFurnitureImport=true }
                Button("快速建模 / 家具模型") { furnitureEditing=true }
                Button("参考款式 · 批量建模") { styleModeling=true }
                Text("先用标准家具批量生成规整模型，少数需要细节的家具再精扫；原扫描保留，模型随全屋项目传输。").font(.caption).foregroundStyle(.secondary)
            }
            Section("已保存模型与草稿 · \(project.room(roomID)?.furnitureModels?.count ?? 0)") {
                TextField("搜索模型名称",text:$modelSearch)
                Picker("模型状态",selection:$modelFilter) {
                    Text("全部").tag(WorkspaceModelState?.none)
                    ForEach(WorkspaceModelState.allCases,id:\.self) { Text($0.title).tag(Optional($0)) }
                }
                ForEach(filteredModels) { model in
                    VStack(alignment:.leading,spacing:8) {
                        NavigationLink {
                            FurnitureProjectModelDetails(project:project,roomID:roomID,record:model,document:roomScene.document)
                        } label: {
                            VStack(alignment:.leading) { Text(model.title);Text(modelState(model).title).font(.caption).foregroundStyle(modelState(model) == .historical ? Color.orange:.secondary) }
                        }
                        if modelState(model) != .historical {
                            HStack {
                                Button("调整 / 修形") { modelTool=RoomModelingRequest(roomID:roomID,tool:.refine(model.id),selectedObjectID:model.objectID) }
                                Button("参考取色") { modelTool=RoomModelingRequest(roomID:roomID,tool:.color(model.id),selectedObjectID:model.objectID) }
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                if filteredModels.isEmpty { Text("此筛选下没有已保存模型；可以从上方添加或批量建模。").foregroundStyle(.secondary) }
                Text("点模型可继续摆放、清理和配色。未放置包含草稿、隐藏或已被其他版本替换的模型；未保存编辑不会出现在这里。").font(.caption).foregroundStyle(.secondary)
            }
            Section("对象外观") {
                Button("对象参考与取色") { referenceEditing=true }
                Button("参考配色 · 批量提案") { colorProposing=true }
                Text("将现有参考关联到家具、墙或地面，再取色预览；无需重新扫描或拍照。").font(.caption).foregroundStyle(.secondary)
            }
            Section("可选补充照片") {
                Text("建议拍：门口全景、对角布局、每件家具正面/侧面，以及墙面和地面细节。照片压缩为最长边 3072 像素的本地参考图，不上传，不自动修形或改色。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("关联对象",selection:$objectID) {
                    Text("整个房间 / 布局").tag(UUID?.none)
                    ForEach(Array(referenceObjects.enumerated()),id:\.element.id) { index, object in
                        Text("\(object.title) \(index+1)").tag(Optional(object.id))
                    }
                }.disabled(saving)
                TextField("备注（最多200字），例如柜门原色",text:$note).disabled(saving)
                #if !targetEnvironment(macCatalyst)
                Button("拍摄实物照片") { requestCamera() }.disabled(saving)
                #endif
                PhotosPicker(selection:$photoPicker,matching:.images) { Text("从照片库选择") }.disabled(saving)
                Button("从文件选择图片") { importing=true }.disabled(saving)
                if saving { ProgressView("正在保存照片…") }
                ForEach(project.room(roomID)?.photos ?? []) { photo in
                    VStack(alignment:.leading) {
                        NavigationLink {
                            if let url=project.verifiedPhotoURL(photo),let image=UIImage(contentsOfFile:url.path) {
                                ScrollView { Image(uiImage:image).resizable().scaledToFit().padding();Text(photo.note) }
                                    .navigationTitle("实物参考照片")
                            } else { Text("照片文件缺失或校验失败") }
                        } label: {
                            HStack {
                                ReferencePhotoThumbnail(url:project.photoURL(photo)).frame(width:80,height:60)
                                VStack(alignment:.leading) {
                                    Text(photo.note.isEmpty ? "参考照片" : photo.note)
                                    Text(photo.objectID == nil ? "整个房间" : "已关联扫描对象").font(.caption)
                                }
                            }
                        }
                        if let id=photo.objectID,project.room(roomID)?.object(id:id,in:roomScene.document) == nil {
                            Text("原对象已变化，照片仍保留，未关联到其他对象").font(.caption).foregroundStyle(.orange)
                        }
                        Button("删除这张照片",role:.destructive) { deleting=photo }.buttonStyle(.borderless)
                    }
                }
                if (project.room(roomID)?.photos.isEmpty ?? true) { Text("尚未添加实物照片") }
            }
            }
            if let error=localError ?? project.error ?? roomScene.error { Text(error).foregroundStyle(.red) }
        }
        }.navigationTitle(project.room(roomID)?.name ?? "房间")
        .sheet(item:$modelTool) { RoomModelingToolView(project:project,request:$0) }
        .sheet(isPresented:$previewRoom) {
            NavigationStack {
                SceneModelPreview(scene:roomScene,points:roomScene.document.points,appearance:project.displayAppearance(for:roomScene.document),furniture:project.furnitureItems(for:roomScene.document),renderStyle:project.document.renderStyle ?? .original,presentationLighting:project.document.presentationLighting ?? .original)
                    .navigationTitle(project.room(roomID)?.name ?? "房间预览").toolbar { Button("关闭预览") { previewRoom=false } }
            }
        }
        .navigationDestination(isPresented:$furnitureEditing) { FurnitureModelsView(project:project,roomID:roomID,document:roomScene.document) }
        .sheet(isPresented:$referenceEditing) { ObjectReferencesScreen(project:project,scene:roomScene,roomID:roomID) }
        .sheet(isPresented:$addingFurniture) { FurnitureAdditionScreen(project:project,roomID:roomID) }
        .sheet(isPresented:$freeFurnitureImport) { FurnitureAdditionScreen(project:project,roomID:roomID,startWithImport:true) }
        .sheet(isPresented:$quickLayout) { FurnitureQuickLayoutScreen(project:project,initialRoomID:roomID) }
        .sheet(isPresented:$colorProposing) { FurnitureColorProposalScreen(project:project,roomID:roomID) }
        .sheet(isPresented:$styleModeling) { FurnitureQuickModelingScreen(project:project,roomID:roomID,document:roomScene.document) }
        .interactiveDismissDisabled()
        .onDisappear { photoTask?.cancel() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.image]) { result in
            do {
                let url=try result.get(),scoped=url.startAccessingSecurityScopedResource();defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0 <= 50_000_000 else { throw CocoaError(.fileReadTooLarge) }
                try savePhotoData(Data(contentsOf:url))
            } catch { if (error as NSError).code != NSUserCancelledError { localError=error.localizedDescription } }
        }
        .fullScreenCover(isPresented:$camera) {
            RoomPhotoCapture { image in
                camera=false
                if let image { do { try saveImage(image) } catch { localError=error.localizedDescription } }
            }.ignoresSafeArea()
        }
        .onChange(of:photoPicker) { _, item in
            guard let item else { return }
            saving=true
            photoTask?.cancel()
            photoTask=Task { @MainActor in
                defer { saving=false;photoPicker=nil }
                do {
                    if let data=try await item.loadTransferable(type:Data.self) {
                        guard !Task.isCancelled else { return };try savePhotoData(data)
                    }
                } catch { if !Task.isCancelled { localError=error.localizedDescription } }
            }
        }
        .confirmationDialog("删除这张本地参考照片？",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting=nil }}),titleVisibility:.visible) {
            Button("删除",role:.destructive) { if let deleting { _=project.removePhoto(deleting.id,roomID:roomID) };deleting=nil }
            Button("取消",role:.cancel) { deleting=nil }
        }
    }
    private func modelState(_ model:FurnitureModelRecord)->WorkspaceModelState {
        guard let room=project.room(roomID) else { return .historical }
        return WorkspaceModelState.state(model,room:room,scene:roomScene.document)
    }
    private var filteredModels:[FurnitureModelRecord] {
        let query=modelSearch.trimmingCharacters(in:.whitespacesAndNewlines)
        return (project.room(roomID)?.furnitureModels ?? []).filter { (modelFilter == nil || modelState($0)==modelFilter) && (query.isEmpty || $0.title.localizedStandardContains(query)) }
    }
    private func requestCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { localError="本机相机不可用，请从照片库或文件选择";return }
        Task { @MainActor in
            if await AVCaptureDevice.requestAccess(for:.video) { camera=true }
            else { localError="请在系统设置中允许 HomeScene 使用相机，或从照片库选择参考图" }
        }
    }
    private var referenceObjects:[SceneObject] {
        (roomScene.document.catalog?.objects ?? [])+(project.room(roomID)?.addedObjects ?? []).filter { project.room(roomID)?.object(id:$0.id,in:roomScene.document) != nil }.map(\.object)
    }
    private func savePhotoData(_ data:Data) throws {
        guard data.count <= 50_000_000,let source=CGImageSourceCreateWithData(data as CFData,nil),
              let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:3072,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        try saveImage(UIImage(cgImage:cg))
    }
    private func saveImage(_ image:UIImage) throws {
        let factor=min(1,3072/max(image.size.width,image.size.height)), format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=true
        let size=CGSize(width:max(1,floor(image.size.width*factor)),height:max(1,floor(image.size.height*factor)))
        let normalized=UIGraphicsImageRenderer(size:size,format:format).image { context in UIColor.white.setFill();context.fill(CGRect(origin:.zero,size:size));image.draw(in:CGRect(origin:.zero,size:size)) }
        guard let data=normalized.jpegData(compressionQuality:0.85) else { throw CocoaError(.fileReadCorruptFile) }
        if project.addPhoto(data,roomID:roomID,objectID:objectID,note:note) { localError=nil;note="" } else { localError=project.error }
    }
}
private struct ReferencePhotoThumbnail:View {
    let url:URL
    @State private var image:UIImage?
    var body:some View {
        Group { if let image { Image(uiImage:image).resizable().scaledToFit() } else { Image(systemName:"photo") } }
            .task(id:url) {
                if let source=CGImageSourceCreateWithURL(url as CFURL,nil),let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:256] as CFDictionary) { image=UIImage(cgImage:cg) }
            }
    }
}

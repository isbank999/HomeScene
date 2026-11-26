import SwiftUI
import PhotosUI
import UIKit
import ImageIO
#if !targetEnvironment(macCatalyst)
import ARKit
import AVFoundation
#endif

struct HomeRoomPhotosScreen:View {
    let files:HomeStructureDraftFiles
    let draft:HomeStructureDraft
    let layout:HomeFloorPlan
    var initialRoomID:UUID?=nil
    var photoReview:HomeDesignPhotoReview?=nil
    var onReadyForDesign:(()->Void)?=nil
    #if !targetEnvironment(macCatalyst)
    var photoSession:ARSession?=nil
    #endif
    var stopPositioning:(()->Void)?=nil
    var onModelAdopted:(()->Void)?=nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedRoom:UUID?
    @State private var document:HomeRoomPhotoDocument?
    @State private var picker:PhotosPickerItem?
    @State private var camera=false
    @State private var busy=false
    @State private var transferring=false
    @State private var captureRoomID:UUID?
    @State private var generating=false
    #if !targetEnvironment(macCatalyst)
    @State private var cameraSession:ARSession?
    @State private var referenceOnlyCamera=false
    @StateObject private var positioning=HomePhotoPositioning()
    #endif
    @State private var error:String?
    @State private var shown:HomeRoomPhoto?
    private var storage:HomeRoomPhotoFiles { .init(capture:files) }
    private var room:HomeFloorRoom { layout.rooms.first(where:{ $0.id==selectedRoom }) ?? layout.rooms[0] }
    private var photos:[HomeRoomPhoto] { document?.photos.filter { $0.roomID==room.id } ?? [] }
    private var missing:Int { layout.rooms.filter { room in !(document?.photos.contains { $0.roomID==room.id && $0.layoutID==layout.id } ?? false) }.count }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Text("留住家的颜色与风格").font(.largeTitle.bold())
                    Text("从不同位置拍到各面墙、窗边和主要家具的侧面。墙上的画也要拍清楚；不用逐件框选。") .foregroundStyle(.secondary)
                    Picker("房间",selection:Binding(get:{ room.id },set:{ selectedRoom=$0 })) { ForEach(layout.rooms) { Text($0.name).tag($0.id) } }.disabled(busy || transferring)
                    if let photoReview,photoReview.rooms.contains(where:{ $0.roomID==room.id }) {
                        HomePhotoNeedsCard(layout:layout,review:photoReview,roomID:room.id)
                        Text("这些位置的识别暂不确定。补充照片为可选，现有照片仍可继续使用。") .font(.caption).foregroundStyle(.secondary)
                    }
                    #if !targetEnvironment(macCatalyst)
                    Button("为\(room.name)拍照",systemImage:"camera") {
                        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { error="本机相机暂不可用，可从照片补充。";return }
                        let id=room.id
                        Task {
                            busy=true;let allowed=await AVCaptureDevice.requestAccess(for:.video);busy=false
                            if allowed { captureRoomID=id;cameraSession=photoSession;referenceOnlyCamera=false;camera=true } else { error="请在系统设置允许相机访问，或从照片补充。" }
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy || transferring)
                    if photoSession==nil { Text("直接拍照即可；拍摄方位可用时自动记录，无需等待定位。") .font(.caption).foregroundStyle(.secondary) }
                    #endif
                    PhotosPicker(selection:$picker,matching:.images,photoLibrary:.shared()) { Label("从照片补充",systemImage:"photo") }.disabled(busy || transferring)
                    if busy || transferring { ProgressView("正在保存照片…") }
                    if let error { Text(error).font(.callout).foregroundStyle(.orange) }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:130),spacing:12)],spacing:12) {
                        ForEach(photos) { photo in
                            Button { shown=photo } label:{ VStack(alignment:.leading,spacing:8) {
                                if let image=thumbnail(photo) { Image(uiImage:image).resizable().scaledToFill().frame(height:120).clipped().clipShape(RoundedRectangle(cornerRadius:16)) }
                                Text(photo.layoutID != layout.id ? "户型已调整，待核对":photo.pose==nil ? "外观参考 · 无机位":"已记录拍摄方位").font(.caption).foregroundStyle(.secondary)
                            } }.buttonStyle(.plain)
                        }
                    }
                    if photos.isEmpty { Text("这间房还没有参考照片。") .foregroundStyle(.secondary).padding(.vertical,24) }
                    Text(missing>0 ? "还有 \(missing) 个房间缺少参考照片。":"各房间已有参考，可以继续准备方案。") .font(.callout).foregroundStyle(.secondary)
                    Button("准备全屋二维方案") { if let onReadyForDesign { stopTracking();onReadyForDesign() } else { generating=true } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(missing>0 || busy || transferring)
                    Label("照片先保存在本机，下一步确认范围与费用后才提交生成。",systemImage:"lock").font(.caption).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth:800)
            }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea()).navigationTitle("房间照片").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("保留并关闭") { stopTracking();dismiss() }.disabled(busy || transferring) } }
                .task { await load() }
                .onChange(of:picker) { _,item in if let item { Task { await importImage(item) } } }
                .sheet(isPresented:$generating) {
                    #if !targetEnvironment(macCatalyst)
                    HomeDesignPreviewScreen(files:files,draft:draft,layout:layout,retainingCamera:photoSession != nil || positioning.isTracking,onBeginGeneration:stopTracking,onModelAdopted:onModelAdopted)
                    #else
                    HomeDesignPreviewScreen(files:files,draft:draft,layout:layout,onBeginGeneration:stopPositioning,onModelAdopted:onModelAdopted)
                    #endif
                }
                .sheet(item:$shown) { photo in
                    NavigationStack {
                        Group { if let image=thumbnail(photo,maximum:2400) { Image(uiImage:image).resizable().scaledToFit() } else { Text("照片无法读取") } }.padding().navigationTitle("参考照片").toolbar { Button("完成") { shown=nil } }
                    }
                }
                #if !targetEnvironment(macCatalyst)
                .fullScreenCover(isPresented:$camera,onDismiss:{ referenceOnlyCamera=false }) {
                    if referenceOnlyCamera { RoomPhotoCapture { image in camera=false;let id=captureRoomID ?? room.id;if let image { Task { if let data=Self.jpeg(image) { _ = await save(data,pose:nil,roomID:id) } else { error="照片过大或无法读取，请换一张。" } } } } .ignoresSafeArea() }
                    else { HomeRoomCameraFlow(files:files,draft:draft,continuous:cameraSession,positioning:positioning,save:{ data,pose in await save(data,pose:pose,roomID:captureRoomID ?? room.id) },referenceOnly:{ stopTracking();referenceOnlyCamera=true }) }
                }
                .onChange(of:photoSession != nil) { _,active in if !active { positioning.borrowedSessionEnded() } }
                .onChange(of:scenePhase) { _,phase in if phase == .background { stopTracking() } }
                #endif
                .onDisappear { if !camera && !generating && shown==nil { stopTracking() } }
                .interactiveDismissDisabled(busy || transferring)
        }.tint(HomeShellStyle.accent).preferredColorScheme(.light)
    }
    private func stopTracking() {
        #if !targetEnvironment(macCatalyst)
        positioning.stop()
        #endif
        stopPositioning?()
    }
    private func load()async {
        if selectedRoom==nil { selectedRoom=initialRoomID }
        busy=true;defer { busy=false };let storage=self.storage,draft=self.draft
        do { let layout=self.layout;let value=try await Task.detached { do { return try storage.attachAutomatic(draft:draft,layout:layout) } catch { return try storage.load(draft:draft) } }.value;guard !Task.isCancelled else { return };document=value;error=nil }
        catch { self.error=error.localizedDescription }
    }
    private func save(_ data:Data,pose:HomePhotoPose?,roomID:UUID)async->String? {
        guard !busy,let document else { return "照片资料尚未准备好，请稍后重试。" }
        busy=true;defer { busy=false };let storage=self.storage,draft=self.draft,layout=self.layout,revision=document.revision
        do {
            let next=try await Task.detached { try storage.add(data,pose:pose,roomID:roomID,layout:layout,draft:draft,expectedRevision:revision) }.value
            self.document=next;error=nil;return nil
        } catch { self.error=error.localizedDescription;return error.localizedDescription }
    }
    private func importImage(_ item:PhotosPickerItem)async {
        guard !busy,!transferring else { return };transferring=true;defer { transferring=false }
        let roomID=room.id
        do {
            guard let bytes=try await item.loadTransferable(type:Data.self),bytes.count<=40_000_000,
                  let image=UIImage(data:bytes),let data=Self.jpeg(image) else { error="照片过大或无法读取，请换一张。";picker=nil;return }
            _ = await save(data,pose:nil,roomID:roomID);picker=nil
        } catch { self.error=error.localizedDescription;picker=nil }
    }
    private static func jpeg(_ image:UIImage)->Data? {
        let factor=min(1,3000/max(image.size.width,image.size.height)),size=CGSize(width:image.size.width*factor,height:image.size.height*factor)
        let normalized=UIGraphicsImageRenderer(size:size,format:{ let f=UIGraphicsImageRendererFormat();f.scale=1;return f }()).image { _ in image.draw(in:.init(origin:.zero,size:size)) }
        guard let data=normalized.jpegData(compressionQuality:0.88),data.count<=6_000_000 else { return nil };return data
    }
    private func thumbnail(_ photo:HomeRoomPhoto,maximum:Int=400)->UIImage? {
        guard let source=CGImageSourceCreateWithURL(storage.imageURL(photo,draftID:draft.id) as CFURL,nil),
              let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:maximum,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { return nil }
        let rotation=photo.pose?.displayRotation ?? 0
        return UIImage(cgImage:cg,scale:1,orientation:rotation==90 ? .right:rotation==180 ? .down:rotation==270 ? .left:.up)
    }
}

struct HomePhotoNeedsCard:View {
    let layout:HomeFloorPlan
    let review:HomeDesignPhotoReview
    var roomID:UUID?=nil
    private var rooms:[HomeDesignPhotoReview.Room] { review.rooms.filter { roomID==nil || $0.roomID==roomID } }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("可选：补充这几个位置").font(.title2.bold())
            Text("AI对这些家具的识别暂不确定，不代表照片一定不足。可以继续使用现有照片，无需重新扫描。") .foregroundStyle(.secondary)
            ForEach(rooms,id:\.roomID) { value in
                if let room=layout.rooms.first(where:{ $0.id==value.roomID }) {
                    let focused:HomeFloorPlan={ var plan=layout;plan.rooms=[room];return plan }()
                    Text(room.name).font(.headline)
                    HomeFloorPlanCanvas(plan:focused,selectedRoom:room.id,editing:false,selection:nil,onSelect:{ _ in },onChange:{ _ in },emphasizedObjects:Set(value.objectIDs))
                        .frame(height:240).clipShape(RoundedRectangle(cornerRadius:18))
                        .accessibilityLabel("\(room.name)，有\(value.objectIDs.count)处家具需要拍清楚")
                    Text(value.objectIDs.sorted(by:{ $0.uuidString<$1.uuidString }).enumerated().compactMap { index,id in room.furniture.first(where:{ $0.id==id }).map { "\(index+1) · \($0.title)" } }.joined(separator:"    "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:22))
    }
}

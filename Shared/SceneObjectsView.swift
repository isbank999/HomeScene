import SwiftUI

struct SceneObjectsView: View {
    @ObservedObject var scene: SceneStore
    var project:WholeHomeStore?=nil
    @State private var solidEvidence:SolidScanObjectEvidence?
    @State private var photoTextures:SolidScanPhotoTextureReport?
    @State private var photoTextureLoaded=false
    @Environment(\.dismiss) private var dismiss
    private var evidenceKey:String { "\(scene.modelURL?.path ?? ""):\(scene.document.assets?.model ?? ""):\(scene.document.assets?.scan ?? "")" }
    var body: some View {
        NavigationStack {
            List {
                if let capture=scene.document.scanCapture {
                    Section("扫描自动参考") {
                        NavigationLink("查看自动采集的 \(capture.frames.count) 张参考") { ScanReferenceFramesView(capture:capture) }
                    }
                }
                if let photoTextures {
                    Section("实景照片纹理") {
                        Text("已保留 \(photoTextures.photoFrames) 张拍摄画面的可见部分")
                        Text("墙画与图案使用本次实拍内容；遮挡或未覆盖处沿用扫描色，未补造画面。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if photoTextureLoaded,scene.document.captureRepresentation == .solidMesh {
                    Section("实景照片纹理") {
                        Text("当前仍使用扫描色，尚未取得可靠照片贴图。")
                        Text("后续扫描时请缓慢移动，让相机看清墙画与家具表面；旧照片不能补出拍摄时未记录的深度。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let catalog = scene.document.catalog {
                    Section {
                        Text("当前房间共 \(catalog.objects.count) 个对象")
                        if let origin=scene.document.origin {
                            Text("来源：\(origin.plan == nil ? "手动估算矩形":"手动轮廓与门窗") · \(origin.name)")
                            if let reference=origin.reference {
                                NavigationLink("查看参考户型图") {
                                    ScrollView {
                                        if let image=UIImage(data:reference.jpeg) { Image(uiImage:image).resizable().scaledToFit().padding() }
                                        Text(reference.name)
                                        Text("本地图纸参考，未完成比例对齐，不作为实测精度依据。").font(.caption)
                                    }.navigationTitle("参考户型图")
                                }
                            }
                        }
                        Text("墙段可能来自同一面墙的转角或飘窗分段。家具与设施为扫描识别结果，仍需现场核对。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let solidEvidence {
                            Text("已自动对应 \(solidEvidence.objects.filter { $0.triangleCount>0 }.count) 件家具的实景表面。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(SceneObjectKind.allCases, id: \.self) { kind in
                        let objects = catalog.objects.filter { $0.kind == kind }
                        if !objects.isEmpty {
                            Section("\(kind.title) · \(objects.count)") {
                                ForEach(Array(objects.enumerated()), id: \.element.id) { index, object in
                                    NavigationLink {
                                        SceneObjectDetails(scene:scene,objectID:object.id,project:project,observation:solidEvidence?.objects.first { $0.id==object.id })
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text("\(object.title) \(index + 1)")
                                            Text(String(format: "对象尺寸 %.2f × %.2f × %.2f m", object.dimensions[0], object.dimensions[1], object.dimensions[2]))
                                                .font(.caption).foregroundStyle(.secondary)
                                            if let observation=solidEvidence?.objects.first(where:{ $0.id==object.id }) {
                                                HStack(spacing:6) {
                                                    if let rgb=observation.dominantRGB {
                                                        Circle().fill(Color(red:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255))
                                                            .frame(width:10,height:10).accessibilityLabel("已观察到的主色")
                                                    }
                                                    Text(observation.statusText)
                                                }.font(.caption).foregroundStyle(.secondary)
                                                if let shape=observation.shapeMatch,!shape.candidates.isEmpty {
                                                    Text(shape.statusText).font(.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if !scene.document.orphanedAppearance.isEmpty {
                        Section("未应用的外观") {
                            Text("有 \(scene.document.orphanedAppearance.count) 条外观记录未找到对应扫描对象，已保留但不会应用到其他对象。")
                        }
                    }
                } else {
                    if scene.document.solidCapture != nil {
                        Text("实体扫描已保存，家具分类尚未完成。可以继续查看房间和放置设备标记。")
                    } else {
                        Text("当前没有可读取的扫描对象，请检查完整场景文件。")
                        Button("重新读取扫描对象") { scene.recoverObjectCatalog() }
                    }
                }
                if let error = scene.error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("房间对象")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id:evidenceKey) {
                solidEvidence=nil;photoTextures=nil;photoTextureLoaded=false
                guard scene.document.captureRepresentation == .solidMesh,let url=scene.modelURL else { return }
                let catalog=scene.document.catalog
                let key=evidenceKey
                let worker=Task.detached(priority:.utility) { ()->(SolidScanObjectEvidence?,SolidScanPhotoTextureReport?) in
                    guard let prefix=try? SolidScanStoredArchive.rootLayerPrefix(url,maximumBytes:256_000) else { return (nil,nil) }
                    let objects=catalog.flatMap { try? SolidScanObjectEvidence.read(modelURL:url,catalog:$0,rootPrefix:prefix) }
                    return (objects,SolidScanPhotoTextureReport.read(prefix:prefix))
                }
                let evidence=await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
                guard !Task.isCancelled,evidenceKey==key else { return };solidEvidence=evidence.0;photoTextures=evidence.1;photoTextureLoaded=true
            }
            .background {
                #if DEBUG
                DebugSimpleHomeCapture(name:"object-evidence",ready:solidEvidence != nil || photoTextures != nil,details:[
                    "objects":solidEvidence?.objects.count ?? 0,
                    "matchedObjects":solidEvidence?.objects.filter { $0.triangleCount>0 }.count ?? 0,
                    "assignedTriangles":solidEvidence?.assignedTriangleCount ?? 0,
                    "ambiguousTriangles":solidEvidence?.ambiguousTriangleCount ?? 0,
                    "colors":solidEvidence?.objects.compactMap { $0.dominantRGB.map { String(format:"#%06X",$0) } } ?? [],
                    "shapeCandidates":solidEvidence?.objects.reduce(0) { $0+($1.shapeMatch?.candidates.count ?? 0) } ?? 0,
                    "shapeStatuses":solidEvidence?.objects.compactMap { $0.shapeMatch?.status.rawValue } ?? [],
                    "photoViews":solidEvidence?.objects.reduce(0) { $0+($1.photoEvidence?.views.count ?? 0) } ?? 0,
                    "multiviewObjects":solidEvidence?.objects.filter { ($0.photoEvidence?.views.count ?? 0)>=2 }.count ?? 0,
                    "photoTextureFrames":photoTextures?.photoFrames ?? 0,
                    "photoTextureTriangles":photoTextures?.photoTriangles ?? 0
                ])
                #endif
            }
        }
    }
}
private struct SceneObjectDetails: View {
    @ObservedObject var scene: SceneStore
    let objectID: UUID
    var project:WholeHomeStore?
    var observation:SolidScanObjectObservation?=nil
    private var room:HomeRoomRecord? { project?.document.rooms.first { $0.sceneID==scene.document.id } }
    private var placedRecord:FurnitureModelRecord? {
        guard let room,let pose=room.furniturePlacements?.first(where:{ $0.objectID==objectID }) else { return nil }
        return room.furnitureModels?.first { $0.id==pose.modelID }
    }
    @State private var editingFurniture=false
    var body: some View {
        Form {
            if let object = scene.document.catalog?.objects.first(where: { $0.id == objectID }) {
                Section("原始几何") {
                    Text("类别：\(object.title)")
                    Text(String(format: "局部 X/Y/Z 尺寸：%.2f / %.2f / %.2f m", object.dimensions[0], object.dimensions[1], object.dimensions[2]))
                    Text(String(format: "房间坐标 X/Y/Z：%.2f / %.2f / %.2f m", object.transform[12], object.transform[13], object.transform[14]))
                    Text("这些是原始房间坐标和局部尺寸，未进行居中、缩放或实测校正。")
                        .font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("对象标识") { Text(object.id.uuidString).font(.caption.monospaced()).textSelection(.enabled) }
                }
                Section("外观记录") {
                    if [.wall, .floor, .furniture].contains(object.kind) {
                        if placedRecord != nil {
                            Button("编辑当前家具模型配色") { editingFurniture=true }
                        } else {
                            NavigationLink("编辑颜色、材质与纹理") { SceneAppearanceEditor(scene:scene,objectID:objectID,project:project,roomID:room?.id) }
                        }
                    }
                    if let appearance = scene.document.appearanceForObject(objectID) {
                        if let color = appearance.tintHex { Text("颜色：\(color)") }
                        if let material = appearance.material { Text("材质：\(material.rawValue)") }
                        if let texture=appearance.texture { Text("图案："+texture.pattern.title+String(format:" · %.2f m · %.0f°",texture.repeatMeters,texture.rotationDegrees)) }
                        Text("外观覆盖会应用到可唯一匹配的三维对象。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("清除此对象的外观覆盖") { _ = scene.resetAppearance(objectID) }
                    } else {
                        Text("使用原始扫描外观")
                        Text("墙地可选择木纹或地砖图案，家具可从参考照片取色；实际照片贴图尚未提供。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let observation {
                    Section("实景自动对应") {
                        Text(observation.statusText)
                        if observation.triangleCount>0 {
                            Text(String(format:"已对应表面的采色比例：%.0f%%",observation.colorCoverage*100))
                            if let color=observation.dominantRGB { Text(String(format:"已观察主色：#%06X",color)) }
                        }
                        if observation.ambiguousTriangleCount>0 { Text("重叠或靠近门窗的表面保留原样，未强行归类。") }
                        if let shape=observation.shapeMatch {
                            Text(shape.statusText)
                            if !shape.candidates.isEmpty {
                                Text("造型参考："+Array(Set(shape.candidates.map { $0.family.title })).sorted().joined(separator:"、"))
                                Text("候选来自已见外形的局部比较，原实景模型继续保留。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let photos=observation.photoEvidence {
                            SolidObjectReferenceStrip(scene:scene.document,photos:photos)
                        }
                        Text("这里只说明已看到的部分表面，不代表家具背面已扫描完整，也不等于款式识别置信度。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = scene.error { Text(error).foregroundStyle(.red) }
            } else { Text("当前场景中已找不到该对象，未将外观应用到其他对象。") }
        }.navigationTitle("对象详情")
        .sheet(isPresented:$editingFurniture) {
            if let project,let room,let record=placedRecord { FurniturePlacementScreen(project:project,roomID:room.id,record:record) }
        }
    }
}

private struct SolidObjectReferenceStrip:View {
    let scene:SceneDocument
    let photos:SolidObjectPhotoEvidence
    private var current:[SolidObjectPhotoView] { photos.views.filter { $0.frame(in:scene) != nil } }
    var body:some View {
        if !current.isEmpty {
            Text(current.count==photos.views.count ? photos.title:"部分实物参考已变更，保留仍有效的画面")
            ScrollView(.horizontal) {
                HStack(alignment:.top,spacing:12) {
                    ForEach(current,id:\.frameID) { reference in
                        if let frame=reference.frame(in:scene) {
                            SolidObjectReferenceThumbnail(frame:frame,reference:reference)
                        }
                    }
                }
            }
            Text("按拍摄时深度核对已见表面，自动截取局部参考；裁图仍可能包含背景。原图与实景颜色不改变。")
                .font(.caption).foregroundStyle(.secondary)
            if current.count>=2,current.count==photos.views.count {
                Text(photos.consistentRGB == nil ? "不同机位的照片颜色有差异，暂不自动统一配色。":"不同机位的参考主色接近，保留作后续美化依据。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SolidObjectReferenceThumbnail:View {
    let frame:ScanReferenceFrame
    let reference:SolidObjectPhotoView
    @State private var image:UIImage?
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            if let image { Image(uiImage:image).resizable().scaledToFit().frame(width:150,height:120).clipShape(RoundedRectangle(cornerRadius:10)) }
            Text("实物局部参考").font(.caption).foregroundStyle(.secondary)
        }.task(id:reference.frameFingerprint) {
            guard let raw=UIImage(data:frame.jpeg)?.cgImage else { return }
            let b=reference.crop
            let rect=CGRect(x:b[0]*Double(raw.width),y:b[1]*Double(raw.height),width:b[2]*Double(raw.width),height:b[3]*Double(raw.height)).integral
            guard let cropped=raw.cropping(to:rect) else { return }
            image=UIImage(cgImage:cropped,scale:1,orientation:frame.displayRotation == 90 ? .right:frame.displayRotation == 180 ? .down:frame.displayRotation == 270 ? .left:.up)
        }
    }
}

#if DEBUG
/// The production reference strip, read from an explicitly isolated probe project.
struct DebugSceneObjectPhotos:View {
    @ObservedObject var scene:SceneStore
    @State private var photos:SolidObjectPhotoEvidence?
    var body:some View {
        NavigationStack {
            Form {
                Section("实景自动对应") {
                    if let photos { SolidObjectReferenceStrip(scene:scene.document,photos:photos) }
                }
            }.navigationTitle("自动实物参考")
        }.task {
            guard let url=scene.modelURL,let catalog=scene.document.catalog else { return }
            let report=await Task.detached(priority:.utility) { try? SolidScanObjectEvidence.read(modelURL:url,catalog:catalog) }.value
            photos=report?.objects.compactMap(\.photoEvidence).first
        }.background {
            DebugSimpleHomeCapture(name:"object-photos",ready:photos != nil,details:["views":photos?.views.count ?? 0,"consistentRGB":photos?.consistentRGB.map { String(format:"#%06X",$0) } ?? "unavailable","buttonsAdded":0])
        }
    }
}
#endif

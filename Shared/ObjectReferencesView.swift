import SwiftUI

struct ObjectReferencesScreen: View {
    @ObservedObject var project: WholeHomeStore
    @ObservedObject var scene: SceneStore
    let roomID: UUID
    @Environment(\.dismiss) private var dismiss
    private var objects: [SceneObject] {
        (scene.document.catalog?.objects ?? [])+(room?.addedObjects ?? []).filter { room?.object(id:$0.id,in:scene.document) != nil }.map(\.object)
    }
    private var room: HomeRoomRecord? { project.room(roomID) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("先选家具、墙面或地板，再勾选能看清它的参考。保存关联后可直接取色，在三维模型中预览；现有扫描和照片即可使用，无需重扫。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if room?.sceneID != scene.document.id {
                    Text("此房间已更新，请关闭此页后重新打开。")
                } else if objects.isEmpty {
                    Text("此房间还没有可关联的扫描对象。")
                } else {
                    ForEach(SceneObjectKind.allCases, id: \.self) { kind in
                        let group = Array(objects.enumerated()).filter { $0.element.kind == kind }
                        if !group.isEmpty {
                            Section(kind.title) {
                                ForEach(group, id: \.element.id) { index, object in
                                    NavigationLink {
                                        ObjectReferenceDetails(project: project, scene: scene, roomID: roomID,
                                                               object: object, title: "\(object.title) \(index + 1)")
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(object.title) \(index + 1)")
                                            Text(referenceSummary(object)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("对象与外观参考")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }

    private func referenceSummary(_ object: SceneObject) -> String {
        let sources = ReferenceColorSource.sources(scene: scene, project: project, roomID: roomID, objectID: object.id)
        let count = sources.filter(\.isAssociated).count
        let replaced = project.furnitureItems(for: scene.document).contains { $0.placement.objectID == object.id }
        let added=room?.addedObjects?.contains(where:{ $0.id==object.id }) == true
        return "\(count) 张已关联参考" + (added ? " · 自行添加" : (replaced ? " · 使用家具模型" : ""))
    }
}

private struct ObjectReferenceDetails: View {
    @ObservedObject var project: WholeHomeStore
    @ObservedObject var scene: SceneStore
    let roomID: UUID
    let object: SceneObject
    let title: String
    @State private var photoIDs: Set<UUID>
    @State private var frameIDs: Set<UUID>
    @State private var savedPhotoIDs: Set<UUID>
    @State private var savedFrameIDs: Set<UUID>
    @State private var expectedRevision: Int
    @State private var didSave = false
    @State private var discarding = false
    @State private var editingAppearance = false
    @State private var editingFurniture: FurnitureModelRecord?
    @Environment(\.dismiss) private var dismiss

    init(project: WholeHomeStore, scene: SceneStore, roomID: UUID, object: SceneObject, title: String) {
        self.project = project; self.scene = scene; self.roomID = roomID; self.object = object; self.title = title
        let room = project.room(roomID)
        let photos = Set((room?.photos ?? []).filter { $0.objectID == object.id }.map(\.id))
        let available = Set(ReferenceColorSource.currentFrames(scene: scene.document).map(\.id))
        let frames = Set((room?.scanReferences ?? []).filter {
            $0.objectID == object.id && $0.scanDigest == scene.document.assets?.scan && available.contains($0.frameID)
        }.map(\.frameID))
        _photoIDs = State(initialValue: photos); _savedPhotoIDs = State(initialValue: photos)
        _frameIDs = State(initialValue: frames); _savedFrameIDs = State(initialValue: frames)
        _expectedRevision = State(initialValue: project.document.revision)
    }
    private var room: HomeRoomRecord? { project.room(roomID) }
    private var sources: [ReferenceColorSource] { ReferenceColorSource.sources(scene: scene, project: project, roomID: roomID, objectID: object.id) }
    private var frames: [ScanReferenceFrame] { ReferenceColorSource.currentFrames(scene: scene.document) }
    private var hasChanges: Bool { photoIDs != savedPhotoIDs || frameIDs != savedFrameIDs }
    private var stale: Bool { project.document.revision != expectedRevision || room?.sceneID != scene.document.id }
    private var count: Int { photoIDs.count + frameIDs.count }
    private var supportsColor: Bool { [.furniture, .wall, .floor].contains(object.kind) }
    private var canUseColor: Bool { supportsColor && !hasChanges && !stale && count > 0 }
    private var activeFurniture: FurnitureModelRecord? {
        guard object.kind == .furniture else { return nil }
        if let active=project.furnitureItems(for:scene.document).first(where:{ $0.placement.objectID==object.id })?.record { return active }
        if room?.addedObjects?.contains(where:{ $0.id==object.id }) == true {
            return room?.furnitureModels?.last { $0.objectID==object.id && room?.matches(model:$0,in:scene.document) == true }
        }
        return nil
    }

    var body: some View {
        List {
            Section {
                Text("勾选此对象的正面、侧面或颜色细节。关联只用于整理参考和优先取色，不会修改模型形状或自动改色。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("已选 \(photoIDs.count) 张补充照片、\(frameIDs.count) 张自动参考")
                if hasChanges { Text("当前选择尚未保存，离开前可保存或取消。").font(.caption).foregroundStyle(.orange) }
            }
            photoSection
            frameSection
            Section("保存后继续") {
                Button("从参考取色并预览", systemImage: "eyedropper") {
                    if let record = activeFurniture { editingFurniture = record }
                    else { editingAppearance = true }
                }.disabled(!canUseColor)
                if !supportsColor {
                    Text("此类别仅整理参考；颜色编辑支持家具、墙面和地板。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if hasChanges {
                    Text("先点右上角「保存关联」，再取色，避免把未保存的选择当成正式参考。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if count == 0 {
                    Text("至少勾选一张参考并保存后，即可从照片取色。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text((didSave ? "关联已保存。" : "将使用已保存的关联。") + (activeFurniture == nil ? "取色后查看原对象的外观预览，确认后再保存颜色。" : "取色后查看当前家具模型的预览，确认后再保存摆放与颜色。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if stale { Text("项目已更新，请返回对象列表后重新打开此对象。未保存选择仍留在本页。").foregroundStyle(.orange) }
                if let error = project.error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(title + " · 参考")
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(hasChanges ? "取消选择" : "返回") { if hasChanges { discarding = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button("保存关联") { save() }.disabled(!hasChanges || stale) }
        }
        .confirmationDialog("放弃尚未保存的参考选择？", isPresented: $discarding, titleVisibility: .visible) {
            Button("放弃选择并返回", role: .destructive) { dismiss() }
            Button("继续选择", role: .cancel) {}
        }
        .interactiveDismissDisabled(hasChanges)
        .navigationDestination(isPresented: $editingAppearance) {
            SceneAppearanceEditor(scene: scene, objectID: object.id, project: project, roomID: roomID, startWithReferenceColor: true)
        }
        .sheet(item: $editingFurniture) { record in
            FurniturePlacementScreen(project: project, roomID: roomID, record: record, startWithReferenceColor: true)
        }
    }

    private var photoSection: some View {
        Section("补充照片") {
            if (room?.photos ?? []).isEmpty {
                Text("暂无补充照片，可返回房间页添加；也可直接使用下方已有的自动参考。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(room?.photos ?? []) { photo in
                if let source = sources.first(where: { $0.photoID == photo.id }) {
                    referenceRow(source, selected: selection(for: photo.id, photos: true), subtitle: photoRelationship(photo))
                }
            }
        }
    }
    private var frameSection: some View {
        Section("扫描自动参考") {
            if frames.isEmpty {
                Text("此扫描没有自动参考；可使用现有补充照片，无需为关联功能重扫。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(frames) { frame in
                if let source = sources.first(where: { $0.frameID == frame.id }) {
                    referenceRow(source, selected: selection(for: frame.id, photos: false), subtitle: "可同时关联多个对象；图片保持原样")
                }
            }
        }
    }
    private func referenceRow(_ source: ReferenceColorSource, selected: Binding<Bool>, subtitle: String) -> some View {
        Button { selected.wrappedValue.toggle() } label: {
            HStack(spacing: 12) {
                ReferenceSourceThumbnail(source: source).frame(width: 84, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: selected.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.wrappedValue ? Color.accentColor : Color.secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.title + (selected.wrappedValue ? "，已勾选" : "，未勾选"))
        .disabled(stale)
    }
    private func selection(for id: UUID, photos: Bool) -> Binding<Bool> {
        Binding(get: { photos ? photoIDs.contains(id) : frameIDs.contains(id) }, set: { selected in
            if photos { if selected { photoIDs.insert(id) } else { photoIDs.remove(id) } }
            else { if selected { frameIDs.insert(id) } else { frameIDs.remove(id) } }
        })
    }
    private func photoRelationship(_ photo: RoomReferencePhoto) -> String {
        guard let linked = photo.objectID else { return "房间参考，尚未关联对象" }
        if linked == object.id { return "已关联此对象；取消勾选并保存可解除关联" }
        let name = room?.object(id:linked,in:scene.document)?.title ?? "原对象"
        return "现关联「\(name)」；勾选保存后将改绑到此对象"
    }
    private func save() {
        if project.saveObjectReferences(roomID: roomID, objectID: object.id, photoIDs: photoIDs, frameIDs: frameIDs,
                                        sourceScene: scene.document, expectedRevision: expectedRevision) {
            savedPhotoIDs = photoIDs; savedFrameIDs = frameIDs
            expectedRevision = project.document.revision; didSave = true
        }
    }
}

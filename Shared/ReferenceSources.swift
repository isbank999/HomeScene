import Foundation

/// Metadata is cheap to list. Only the chosen image is opened by the image picker.
struct ReferenceColorSource: Identifiable {
    let id: String
    let title: String
    var jpeg: Data? = nil
    var url: URL? = nil
    var digest: String? = nil
    var rotation: Int = 0
    var photoID: UUID? = nil
    var frameID: UUID? = nil
    var isAssociated: Bool = false
    var relationshipTitle: String { isAssociated ? "此对象已关联" : "房间其他参考" }

    func raster()throws->ReferenceColorRaster {
        let data:Data
        if let jpeg { data=jpeg }
        else if let url,let digest { try WholeHomePackage.validPhoto(url,digest:digest);data=try Data(contentsOf:url) }
        else { throw SceneTransferError.invalidManifest }
        return try ReferenceColorRaster(data:data,rotation:rotation)
    }

    static func currentFrames(scene: SceneDocument) -> [ScanReferenceFrame] {
        guard let assets = scene.assets, let capture = scene.scanCapture,
              capture.roomSceneID == scene.id, capture.scanDigest == assets.scan else { return [] }
        return capture.frames
    }

    @MainActor static func sources(scene: SceneStore, project: WholeHomeStore? = nil,
                                   roomID: UUID? = nil, objectID: UUID? = nil) -> [Self] {
        let source = scene.document
        let room = roomID.flatMap { project?.room($0) }.flatMap { $0.sceneID == source.id ? $0 : nil }
        let currentObject = objectID.flatMap { id in
            source.catalog?.sceneID == source.id
                && source.catalog?.modelDigest == source.assets?.model
                && source.catalog?.scanDigest == source.assets?.scan
                && (source.catalog?.objects.contains(where: { $0.id == id }) == true || room?.object(id:id,in:source) != nil) ? id : nil
        }
        let links = (room?.scanReferences ?? []).filter { $0.scanDigest == source.assets?.scan }
        var values: [(priority: Int, order: Int, value: Self)] = []
        for (index, photo) in (room?.photos ?? []).enumerated() {
            let linked = currentObject.map { photo.objectID == $0 } ?? false
            let value = Self(id: "photo:" + photo.id.uuidString,
                             title: photo.note.isEmpty ? "补充照片 \(index + 1)" : photo.note,
                             url: project?.photoURL(photo), digest: photo.digest,
                             photoID: photo.id, isAssociated: linked)
            values.append((linked ? 0 : (photo.objectID == nil ? 1 : 2), index, value))
        }
        let photoCount = values.count
        for (index, frame) in currentFrames(scene: source).enumerated() {
            let linked = currentObject.map { id in links.contains { $0.objectID == id && $0.frameID == frame.id } } ?? false
            let value = Self(id: "frame:" + frame.id.uuidString, title: "自动参考 \(index + 1)",
                             jpeg: frame.jpeg, rotation: frame.displayRotation, frameID: frame.id,
                             isAssociated: linked)
            values.append((linked ? 0 : 1, photoCount + index, value))
        }
        return values.sorted { left, right in
            left.priority == right.priority ? left.order < right.order : left.priority < right.priority
        }.map(\.value)
    }
}

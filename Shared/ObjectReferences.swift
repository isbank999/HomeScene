import Foundation

/// A frame identity is meaningful only for the scan that captured it.
struct ObjectScanReference: Codable, Equatable, Hashable {
    let objectID: UUID
    let frameID: UUID
    let scanDigest: String

    static func valid(_ values: [Self]) -> Bool {
        values.count <= 1_000 && Set(values).count == values.count
            && values.allSatisfy { SceneObjectCatalog.isDigest($0.scanDigest) }
    }
}

extension WholeHomeStore {
    /// Changes relationships only. The room, model, JPEGs and captures stay byte-for-byte intact.
    @discardableResult func saveObjectReferences(roomID: UUID, objectID: UUID,
                                                photoIDs: Set<UUID>, frameIDs: Set<UUID>,
                                                sourceScene: SceneDocument, expectedRevision: Int) -> Bool {
        do {
            guard expectedRevision == document.revision else {
                throw referenceError("项目已更新，请关闭此页并重新打开后再关联")
            }
            guard let index = document.rooms.firstIndex(where: { $0.id == roomID }) else {
                throw referenceError("房间已变更，请重新选择房间")
            }
            let room = document.rooms[index]
            let source = try sourceScene.validated()
            guard source.id == room.sceneID, let assets = source.assets, let catalog = source.catalog,
                  catalog.sceneID == source.id, catalog.modelDigest == assets.model, catalog.scanDigest == assets.scan,
                  room.object(id:objectID,in:source) != nil else {
                throw referenceError("对象已不属于此房间的当前扫描，请重新打开对象列表")
            }
            let roomRoot = roomDirectory(room)
            let disk = try JSONDecoder().decode(SceneDocument.self, from: Data(contentsOf: roomRoot.appendingPathComponent("scene.json"))).validated()
            guard disk.id == source.id, disk.assets?.model == assets.model, disk.assets?.scan == assets.scan,
                  disk.catalog?.objects == catalog.objects,room.object(id:objectID,in:disk) != nil else {
                throw referenceError("房间扫描或对象已更新，请重新打开此页后再关联")
            }
            let actual = try SceneAssetDigests(modelURL: roomRoot.appendingPathComponent(disk.modelFile),
                                              scanURL: roomRoot.appendingPathComponent(disk.modelFile + ".json"))
            guard actual.model == assets.model, actual.scan == assets.scan else {
                throw referenceError("房间模型或扫描文件已变更，未保存关联")
            }
            guard photoIDs.isSubset(of: Set(room.photos.map(\.id))),
                  frameIDs.isSubset(of: Set(ReferenceColorSource.currentFrames(scene: source).map(\.id))) else {
                throw referenceError("所选参考已失效，请重新打开此页后再选择")
            }
            // Local filenames, bindings and appearance can differ from the collected room snapshot.
            // An explicitly chosen frame must still be exactly the captured frame in that snapshot.
            let currentFrames = ReferenceColorSource.currentFrames(scene: source)
            let archivedFrames = ReferenceColorSource.currentFrames(scene: disk)
            for frameID in frameIDs {
                guard let current = currentFrames.first(where: { $0.id == frameID }),
                      let archived = archivedFrames.first(where: { $0.id == frameID }),
                      try referenceFingerprint(current) == referenceFingerprint(archived) else {
                    throw referenceError("所选自动参考已变更，请更新房间快照后再关联")
                }
            }
            // The selection can explicitly move a photo from another object, without copying it.
            for photo in room.photos where photoIDs.contains(photo.id) {
                guard try SceneAssetDigests.hash(photoURL(photo)) == photo.digest else {
                    throw referenceError("所选补充照片缺失或已变更，未保存关联")
                }
            }
            var next = document
            for photoIndex in next.rooms[index].photos.indices {
                if photoIDs.contains(next.rooms[index].photos[photoIndex].id) {
                    next.rooms[index].photos[photoIndex].objectID = objectID
                } else if next.rooms[index].photos[photoIndex].objectID == objectID {
                    next.rooms[index].photos[photoIndex].objectID = nil
                }
            }
            // Retain historical links for recovery, but never use them for another scan.
            var links = (room.scanReferences ?? []).filter { !($0.objectID == objectID && $0.scanDigest == assets.scan) }
            links.append(contentsOf: frameIDs.sorted { $0.uuidString < $1.uuidString }.map {
                ObjectScanReference(objectID: objectID, frameID: $0, scanDigest: assets.scan)
            })
            guard ObjectScanReference.valid(links) else { throw referenceError("参考关联已达上限，未保存更改") }
            next.rooms[index].scanReferences = links.isEmpty ? nil : links
            return commit(next)
        } catch {
            self.error = "参考关联保存失败：\(error.localizedDescription)；原资料已保留"
            return false
        }
    }

    private func referenceFingerprint<T: Encodable>(_ scene: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(scene)
    }
    private func referenceError(_ message: String) -> NSError {
        NSError(domain: "HomeScene.ObjectReferences", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

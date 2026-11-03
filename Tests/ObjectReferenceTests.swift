import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class ObjectReferenceTests: XCTestCase {
    private let identity: [Double] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]
    private func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                             bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
    private func frame(_ time: Double) throws -> ScanReferenceFrame {
        let data = try jpeg()
        return ScanReferenceFrame(id: UUID(), timestamp: time, capturedAt: Date(), cameraTransform: identity,
                                  intrinsics: [6,0,0,0,6,0,4,4,1], width: 8, height: 8, nativeWidth: 8, nativeHeight: 8,
                                  displayRotation: 90, ambientColorTemperature: nil, jpeg: data, digest: ScanReferenceFrame.hash(data))
    }
    @MainActor private func fixture(_ root: URL) throws -> (WholeHomeStore, SceneStore) {
        let source = root.appendingPathComponent("source")
        _ = try ManualRoomDefinition().buildDraft(in: source)
        let scene = SceneStore(directory: source)
        var document = scene.document
        document.scanCapture = ScanAppearanceCapture(sessionID: UUID(), roomSceneID: document.id,
                                                    scanDigest: document.assets?.scan, frames: [try frame(0), try frame(2)])
        XCTAssertTrue(scene.commit(document))
        let project = WholeHomeStore(directory: root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene, name: "客厅"))
        let room = project.document.rooms[0], objects = try XCTUnwrap(scene.document.catalog?.objects)
        XCTAssertTrue(project.addPhoto(try jpeg(), roomID: room.id, objectID: objects[0].id, note: "对象 A"))
        XCTAssertTrue(project.addPhoto(try jpeg(), roomID: room.id, objectID: nil, note: "房间整体"))
        XCTAssertTrue(project.addPhoto(try jpeg(), roomID: room.id, objectID: objects[1].id, note: "对象 B"))
        return (project, scene)
    }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ObjectReferences-" + UUID().uuidString) }
    private func manifest(_ store: WholeHomeStore) throws -> Data { try Data(contentsOf: store.directory.appendingPathComponent("project.json")) }
    private func assetSnapshot(_ directory: URL) throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]))
        var result: [String: Data] = [:]
        for case let url as URL in enumerator where url.lastPathComponent != "project.json" {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[String(url.path.dropFirst(directory.path.count + 1))] = try Data(contentsOf: url)
            }
        }
        return result
    }

    func testLinkValidationRejectsDuplicatesInvalidDigestsAndExcessiveMetadata() {
        let link = ObjectScanReference(objectID: UUID(), frameID: UUID(), scanDigest: String(repeating: "a", count: 64))
        XCTAssertTrue(ObjectScanReference.valid([link]))
        XCTAssertFalse(ObjectScanReference.valid([link, link]))
        XCTAssertFalse(ObjectScanReference.valid([.init(objectID: UUID(), frameID: UUID(), scanDigest: "bad")]))
        XCTAssertFalse(ObjectScanReference.valid((0...1_000).map { _ in .init(objectID: UUID(), frameID: UUID(), scanDigest: link.scanDigest) }))
        XCTAssertTrue(ObjectScanReference.valid([link, .init(objectID: UUID(), frameID: link.frameID, scanDigest: link.scanDigest)]))
        var home = WholeHomeDocument()
        home.rooms = [HomeRoomRecord(id: UUID(), sceneID: UUID(), folder: UUID(), name: "房间", scanReferences: [link, link])]
        XCTAssertFalse(home.isValid)
    }

    @MainActor func testSaveReopenChangesOnlyProjectMetadataAndKeepsAssets() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id)
        let frame = try XCTUnwrap(scene.document.scanCapture?.frames.first?.id)
        let before = try assetSnapshot(project.directory)
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [room.photos[1].id],
                                                   frameIDs: [frame], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(try assetSnapshot(project.directory), before)
        let reopened = WholeHomeStore(directory: project.directory), saved = reopened.document.rooms[0]
        XCTAssertNil(saved.photos[0].objectID)
        XCTAssertEqual(saved.photos[1].objectID, object)
        XCTAssertEqual(saved.photos[2].objectID, room.photos[2].objectID)
        XCTAssertEqual(saved.scanReferences, [.init(objectID: object, frameID: frame, scanDigest: try XCTUnwrap(scene.document.assets?.scan))])
    }

    @MainActor func testExplicitReassignmentAndClearKeepUnrelatedObjectLinks() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let objects = try XCTUnwrap(scene.document.catalog?.objects), frames = try XCTUnwrap(scene.document.scanCapture?.frames)
        let digest = try XCTUnwrap(scene.document.assets?.scan)
        var next = project.document
        let other = ObjectScanReference(objectID: objects[1].id, frameID: frames[1].id, scanDigest: digest)
        next.rooms[0].scanReferences = [other]
        XCTAssertTrue(project.commit(next))
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: objects[0].id, photoIDs: [room.photos[2].id], frameIDs: [frames[0].id], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(project.document.rooms[0].photos[2].objectID, objects[0].id)
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: objects[0].id, photoIDs: [], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertTrue(project.document.rooms[0].photos.allSatisfy { $0.objectID == nil })
        XCTAssertEqual(project.document.rooms[0].scanReferences, [other])
    }

    @MainActor func testStaleRevisionUnknownObjectPhotoAndFrameDoNotWrite() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id)
        let before = try manifest(project), assets = try assetSnapshot(project.directory), revision = project.document.revision
        for (objectID, photos, frames, expected) in [
            (object, Set<UUID>(), Set<UUID>(), revision - 1),
            (UUID(), Set<UUID>(), Set<UUID>(), revision),
            (object, Set([UUID()]), Set<UUID>(), revision),
            (object, Set<UUID>(), Set([UUID()]), revision)
        ] {
            XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: objectID, photoIDs: photos, frameIDs: frames, sourceScene: scene.document, expectedRevision: expected))
            XCTAssertEqual(try manifest(project), before)
            XCTAssertEqual(try assetSnapshot(project.directory), assets)
        }
    }

    @MainActor func testChangedRoomScanAndModelAreRejected() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id), before = try manifest(project)
        let roomRoot = project.roomDirectory(room), manifestURL = roomRoot.appendingPathComponent("scene.json")
        let original = try Data(contentsOf: manifestURL)
        var changed = scene.document
        changed.id = UUID()
        changed.catalog = nil; changed.appearance = nil; changed.scanCapture = nil
        try JSONEncoder().encode(changed).write(to: manifestURL)
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(try manifest(project), before)
        try original.write(to: manifestURL)
        try Data([1, 2, 3]).write(to: roomRoot.appendingPathComponent(scene.document.modelFile))
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(try manifest(project), before)
    }

    @MainActor func testLocalizedFilenameBindingsAppearanceAndReviewDoNotBlockMetadataLinks() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id), frame = try XCTUnwrap(scene.document.scanCapture?.frames.first?.id)
        var current = scene.document
        current.modelFile = "localized-import.usdz"
        current.points = [BindingPoint(control: ControlID(home: UUID(), accessory: UUID(), service: UUID(), characteristic: UUID()), x: 1, y: 2, z: 3)]
        current.review?.uniformHeight = 2.79
        current.appearance?.overrides = [.init(objectID: object, tintHex: "#ABCDEF")]
        let before = try assetSnapshot(project.directory)
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [room.photos[1].id], frameIDs: [frame], sourceScene: current, expectedRevision: project.document.revision))
        XCTAssertEqual(try assetSnapshot(project.directory), before)
    }

    @MainActor func testChangedObjectCatalogAndSelectedFrameContentAreRejected() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let originalCatalog = try XCTUnwrap(scene.document.catalog), object = try XCTUnwrap(originalCatalog.objects.first)
        let before = try manifest(project)
        var source = scene.document
        var objects = originalCatalog.objects
        objects[0] = SceneObject(id: object.id, kind: object.kind, category: object.category, dimensions: [100, 100, 1], transform: object.transform)
        source.catalog = SceneObjectCatalog(sceneID: originalCatalog.sceneID, modelDigest: originalCatalog.modelDigest, scanDigest: originalCatalog.scanDigest, objects: objects)
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object.id, photoIDs: [], frameIDs: [], sourceScene: source, expectedRevision: project.document.revision))
        source = scene.document
        let originalFrame = try XCTUnwrap(source.scanCapture?.frames.first)
        let changedFrame = ScanReferenceFrame(id: originalFrame.id, timestamp: originalFrame.timestamp, capturedAt: originalFrame.capturedAt,
                                             cameraTransform: originalFrame.cameraTransform, intrinsics: originalFrame.intrinsics,
                                             width: originalFrame.width, height: originalFrame.height, nativeWidth: originalFrame.nativeWidth,
                                             nativeHeight: originalFrame.nativeHeight, displayRotation: 180, ambientColorTemperature: nil,
                                             jpeg: originalFrame.jpeg, digest: originalFrame.digest)
        source.scanCapture?.frames[0] = changedFrame
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object.id, photoIDs: [], frameIDs: [originalFrame.id], sourceScene: source, expectedRevision: project.document.revision))
        XCTAssertEqual(try manifest(project), before)
    }

    @MainActor func testHistoricalLinksRemainRecoverableButNeverPrioritizeCurrentFrames() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id), frame = try XCTUnwrap(scene.document.scanCapture?.frames.first?.id)
        let historical = ObjectScanReference(objectID: object, frameID: frame, scanDigest: String(repeating: "0", count: 64))
        var next = project.document; next.rooms[0].scanReferences = [historical]
        XCTAssertTrue(project.commit(next))
        XCTAssertFalse(try XCTUnwrap(ReferenceColorSource.sources(scene: scene, project: project, roomID: room.id, objectID: object).first { $0.frameID == frame }).isAssociated)
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(project.document.rooms[0].scanReferences, [historical])
        var stale = scene.document; stale.scanCapture?.scanDigest = String(repeating: "0", count: 64)
        XCTAssertTrue(ReferenceColorSource.currentFrames(scene: stale).isEmpty)
    }

    @MainActor func testSourcesPrioritizeLinkedPhotoAndFrameWithoutOpeningImages() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let object = try XCTUnwrap(scene.document.catalog?.objects.first?.id), frame = try XCTUnwrap(scene.document.scanCapture?.frames.first?.id)
        XCTAssertTrue(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [room.photos[0].id], frameIDs: [frame], sourceScene: scene.document, expectedRevision: project.document.revision))
        try FileManager.default.removeItem(at: project.photoURL(room.photos[0]))
        let values = ReferenceColorSource.sources(scene: scene, project: project, roomID: room.id, objectID: object)
        XCTAssertEqual(values.count, 5)
        XCTAssertEqual(values.prefix(2).map(\.isAssociated), [true, true])
        XCTAssertEqual(values[0].photoID, room.photos[0].id)
        XCTAssertEqual(values[1].frameID, frame)
        XCTAssertEqual(values.last?.photoID, room.photos[2].id)
        XCTAssertEqual(values.map(\.id), ReferenceColorSource.sources(scene: scene, project: project, roomID: room.id, objectID: object).map(\.id))
        let before = try manifest(project)
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [room.photos[0].id], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(try manifest(project), before)
    }

    @MainActor func testPhotoAndFrameWithSameUUIDHaveDistinctSourceIdentities() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0], frame = try XCTUnwrap(scene.document.scanCapture?.frames.first)
        let original = room.photos[0]
        let sameID = RoomReferencePhoto(id: frame.id, digest: original.digest, objectID: original.objectID, note: "同 UUID", createdAt: original.createdAt)
        try Data(contentsOf: project.photoURL(original)).write(to: project.photoURL(sameID))
        var next = project.document; next.rooms[0].photos.append(sameID); XCTAssertTrue(project.commit(next))
        let values = ReferenceColorSource.sources(scene: scene, project: project, roomID: room.id)
        XCTAssertEqual(Set(values.map(\.id)).count, values.count)
        XCTAssertNotNil(values.first { $0.id == "photo:" + frame.id.uuidString })
        XCTAssertNotNil(values.first { $0.id == "frame:" + frame.id.uuidString })
        XCTAssertTrue(values.allSatisfy { !$0.isAssociated })
    }

    @MainActor func testWrongRoomAndUnknownObjectDoNotBorrowObjectAssociations() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        XCTAssertTrue(ReferenceColorSource.sources(scene: scene, project: project, roomID: room.id, objectID: UUID()).allSatisfy { !$0.isAssociated })
        let framesOnly = ReferenceColorSource.sources(scene: scene, project: project, roomID: UUID(), objectID: nil)
        XCTAssertEqual(framesOnly.count, 2)
        XCTAssertTrue(framesOnly.allSatisfy { $0.photoID == nil && $0.frameID != nil })
        var wrongScene = scene.document; wrongScene.id = UUID()
        XCTAssertTrue(ReferenceColorSource.currentFrames(scene: wrongScene).isEmpty)
    }

    @MainActor func testConcurrentProjectWindowCannotOverwriteLaterChanges() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let (project, scene) = try fixture(root), room = project.document.rooms[0]
        let other = WholeHomeStore(directory: project.directory), object = try XCTUnwrap(scene.document.catalog?.objects.first?.id)
        var changed = other.document; changed.rooms[0].name = "其他窗口的名字"; XCTAssertTrue(other.commit(changed))
        let before = try manifest(other)
        XCTAssertFalse(project.saveObjectReferences(roomID: room.id, objectID: object, photoIDs: [], frameIDs: [], sourceScene: scene.document, expectedRevision: project.document.revision))
        XCTAssertEqual(try manifest(other), before)
        XCTAssertEqual(WholeHomeStore(directory: project.directory).document.rooms[0].name, "其他窗口的名字")
    }
}

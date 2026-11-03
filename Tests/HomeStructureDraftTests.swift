import XCTest

final class HomeStructureDraftTests:XCTestCase {
    func testRawAppendAndModelSaveHonorTheSameDraftLockAsPhotosAndRecovery()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let files=HomeStructureDraftFiles(root:root),id=UUID(),session=UUID()
        let draft=try files.append(data:Data([1]),to:nil,id:id,sessionID:session,name:"房间")
        try files.withDraftLock(id) {
            XCTAssertThrowsError(try files.append(data:Data([2]),to:draft,id:id,sessionID:session,name:"另一间"))
            XCTAssertThrowsError(try files.saveModel(Data([3]),draft:draft))
        }
        XCTAssertEqual(try files.load(id),draft)
        XCTAssertEqual(try files.append(data:Data([2]),to:draft,id:id,sessionID:session,name:"另一间").rooms.count,2)
    }
    private func root()->URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString) }
    func testIndependentRoomAppendSurvivesReopenWithoutChangingOriginalScene()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let original=root.appendingPathComponent("scene.json"),bytes=Data("original-scene".utf8)
        try bytes.write(to:original)
        let files=HomeStructureDraftFiles(root:root.appendingPathComponent("drafts")),id=UUID(),session=UUID()
        var value=try files.append(data:Data("room-a".utf8),to:nil,id:id,sessionID:session,name:"客厅")
        value=try files.append(data:Data("room-b".utf8),to:value,id:id,sessionID:session,name:"卧室")
        XCTAssertEqual(try files.load(id),value);XCTAssertEqual(try files.recent(),[value])
        XCTAssertEqual(value.rooms.map(\.name),["客厅","卧室"]);XCTAssertEqual(try Data(contentsOf:original),bytes)
        XCTAssertNil(value.modelDigest)
    }
    func testDifferentSessionCannotBeAppendedOrSilentlyOverwriteDraft()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let files=HomeStructureDraftFiles(root:root),id=UUID(),session=UUID()
        let value=try files.append(data:Data([1]),to:nil,id:id,sessionID:session,name:"房间")
        XCTAssertThrowsError(try files.append(data:Data([2]),to:value,id:id,sessionID:UUID(),name:"新房间"))
        XCTAssertThrowsError(try files.append(data:Data([2]),to:nil,id:id,sessionID:session,name:"新房间"))
        XCTAssertEqual(try files.load(id),value)
    }
    func testTamperedRoomAndStaleManifestAreRefused()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let files=HomeStructureDraftFiles(root:root),id=UUID(),session=UUID()
        let value=try files.append(data:Data([1]),to:nil,id:id,sessionID:session,name:"房间")
        let next=try files.append(data:Data([2]),to:value,id:id,sessionID:session,name:"另一间")
        XCTAssertThrowsError(try files.saveModel(Data([1,2]),draft:value))
        let folder=files.directory(id),manifest=try Data(contentsOf:folder.appendingPathComponent("draft.json"))
        try Data([3]).write(to:folder.appendingPathComponent(next.rooms[0].filename))
        XCTAssertThrowsError(try files.load(id));XCTAssertThrowsError(try files.saveModel(Data([1,2]),draft:next))
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("draft.json")),manifest)
    }
    func testModelDigestVerifiedAfterReopenAndNewRoomInvalidatesPreview()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let files=HomeStructureDraftFiles(root:root),id=UUID(),session=UUID()
        let value=try files.append(data:Data([1]),to:nil,id:id,sessionID:session,name:"房间")
        let model=Data([3,4,5]),saved=try files.saveModel(model,draft:value)
        XCTAssertEqual(try files.load(id),saved);XCTAssertEqual(saved.modelDigest,HomeStructureDraft.digest(model))
        let next=try files.append(data:Data([2]),to:saved,id:id,sessionID:session,name:"另一间")
        XCTAssertNil(next.modelDigest);XCTAssertEqual(try files.load(id),next)
    }
    func testSymlinkCannotWriteOutsideOwnedDraftFolder()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let outside=root.appendingPathComponent("outside"),link=root.appendingPathComponent("link")
        try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:outside)
        let files=HomeStructureDraftFiles(root:link)
        XCTAssertThrowsError(try files.append(data:Data([1]),to:nil,id:UUID(),sessionID:UUID(),name:"房间"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:outside.path),[])
    }
    func testReadingMissingDraftRootDoesNotCreateAnything()throws {
        let root=root(),files=HomeStructureDraftFiles(root:root)
        XCTAssertEqual(try files.recent(),[]);XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
    }
}

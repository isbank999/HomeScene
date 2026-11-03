import XCTest

final class WholeHomeOverviewTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("HomeOverview-"+UUID().uuidString) }
    private func files(_ root:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) { let f=root.appendingPathComponent(name);if try f.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { result[name]=try SceneAssetDigests.hash(f) } };return result
    }
    @MainActor private func fixture(_ root:URL)throws->WholeHomeStore {
        let p=WholeHomeStore(directory:root.appendingPathComponent("project"))
        for i in 0..<2 {
            let room=root.appendingPathComponent("scene-\(i)");var plan=ManualRoomPlan.rectangle()
            if i==1 { var wall=plan.suggestedPartition(height:2.79)!;wall.openings=[wall.newOpening(.door)!];plan.partitions=[wall] }
            _=try ManualRoomDefinition(name:"房间\(i)",height:2.79,plan:plan).buildDraft(in:room)
            XCTAssertTrue(p.collect(SceneStore(directory:room),name:"房间\(i)"),p.error ?? "")
        };return p
    }
    @MainActor func testUnsavedInitialLayoutIsReadOnlyAndDoesNotCreateBackup()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=try fixture(r),before=try files(p.directory)
        let value=try HomeOverviewSnapshot.load(project:p.document,directory:p.directory)
        XCTAssertEqual(value.rooms.count,2);XCTAssertFalse(value.hasSavedLayout);XCTAssertEqual(value.temporaryRoomIDs,Set(p.document.rooms.map(\.id)));XCTAssertTrue(value.staleRoomIDs.isEmpty)
        XCTAssertNil(p.document.layout);XCTAssertEqual(try files(p.directory),before)
        XCTAssertEqual(value.rooms[1].document.origin?.plan?.partitions?.count,1)
    }
    @MainActor func testSavedPoseAndStaleSourceArePreservedWithoutAutomaticCorrection()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=try fixture(r)
        var doc=p.document;let id=doc.rooms[0].id
        doc.layout = .init(poses:[.init(roomID:id,sourceScanDigest:String(repeating:"a",count:64),x:12.3,y:0.4,z:-8.2,heading:13.7)])
        XCTAssertTrue(p.commit(doc));let before=try files(p.directory),value=try HomeOverviewSnapshot.load(project:p.document,directory:p.directory)
        XCTAssertTrue(value.hasSavedLayout);XCTAssertEqual(value.layout.poses.first,doc.layout?.poses.first);XCTAssertEqual(value.staleRoomIDs,[id]);XCTAssertEqual(value.temporaryRoomIDs,[doc.rooms[1].id]);XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testSameRevisionDiskChangeRefused()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=try fixture(r);var changed=p.document;changed.rooms[0].name="其他窗口";try JSONEncoder().encode(changed).write(to:p.directory.appendingPathComponent("project.json"))
        let before=try files(p.directory);XCTAssertThrowsError(try HomeOverviewSnapshot.load(project:p.document,directory:p.directory));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testMissingAndTamperedRoomFilesAreNotRecreated()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=try fixture(r),folder=p.roomDirectory(p.document.rooms[0]),scene=SceneStore(directory:folder)
        try Data("bad".utf8).write(to:folder.appendingPathComponent(scene.document.modelFile));var before=try files(p.directory)
        XCTAssertThrowsError(try HomeOverviewSnapshot.load(project:p.document,directory:p.directory));XCTAssertEqual(try files(p.directory),before)
        try FileManager.default.removeItem(at:folder.appendingPathComponent("scene.json"));before=try files(p.directory)
        XCTAssertThrowsError(try HomeOverviewSnapshot.load(project:p.document,directory:p.directory));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testRoomDirectorySymlinkRejected()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=try fixture(r),folder=p.roomDirectory(p.document.rooms[0]),outside=r.appendingPathComponent("original")
        try FileManager.default.moveItem(at:folder,to:outside);try FileManager.default.createSymbolicLink(at:folder,withDestinationURL:outside)
        let before=try files(outside);XCTAssertThrowsError(try HomeOverviewSnapshot.load(project:p.document,directory:p.directory));XCTAssertEqual(try files(outside),before)
    }
    @MainActor func testEmptyProjectRejectedWithoutCreatingFiles()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let p=WholeHomeStore(directory:r),before=try files(r)
        XCTAssertThrowsError(try HomeOverviewSnapshot.load(project:p.document,directory:r));XCTAssertEqual(try files(r),before)
    }
}

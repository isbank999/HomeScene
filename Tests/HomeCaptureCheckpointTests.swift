import XCTest

final class HomeCaptureCheckpointTests:XCTestCase {
    private func authorize(_ recovery:inout HomePhotoCoordinateRecovery,attempt:UUID,point:HomeCaptureCheckpoint,start:Double=1) {
        _=recovery.observe(attempt:attempt,timestamp:start,now:start,tracking:.relocalizing,anchorID:point.anchorID,anchorName:point.anchorName)
        for i in 1...7 { _=recovery.observe(attempt:attempt,timestamp:start+Double(i)/5,now:start+Double(i)/5,tracking:.normal,anchorID:point.anchorID,anchorName:point.anchorName) }
    }
    func testPhotoRecoveryRequiresThisDraftAndAStableMatchingMapMarker()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let point=try HomeCaptureCheckpointFiles(capture:files).save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        var recovery=HomePhotoCoordinateRecovery();let attempt=try XCTUnwrap(recovery.begin(point:point,draft:draft))
        XCTAssertFalse(recovery.permits(draft))
        for i in 1...10 { XCTAssertFalse(recovery.observe(attempt:attempt,timestamp:Double(i),now:Double(i),tracking:.normal,anchorID:point.anchorID,anchorName:point.anchorName)) }
        XCTAssertFalse(recovery.permits(draft))
        authorize(&recovery,attempt:attempt,point:point,start:20);XCTAssertTrue(recovery.permits(draft))
        let other=HomeStructureDraft(id:draft.id,coordinateSessionID:UUID(),createdAt:draft.createdAt,rooms:draft.rooms)
        XCTAssertFalse(recovery.permits(other));XCTAssertNil(recovery.begin(point:point,draft:other));XCTAssertFalse(recovery.permits(draft))
    }
    func testPhotoRecoveryInterruptionAndLateAttemptsCannotAuthorizeANewCamera()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let point=try HomeCaptureCheckpointFiles(capture:files).save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        var recovery=HomePhotoCoordinateRecovery();let old=try XCTUnwrap(recovery.begin(point:point,draft:draft))
        authorize(&recovery,attempt:old,point:point);XCTAssertTrue(recovery.permits(draft))
        recovery.invalidate();XCTAssertFalse(recovery.permits(draft))
        XCTAssertFalse(recovery.observe(attempt:old,timestamp:5,now:5,tracking:.normal,anchorID:point.anchorID,anchorName:point.anchorName))
        let current=try XCTUnwrap(recovery.begin(point:point,draft:draft));XCTAssertNotEqual(current,old)
        authorize(&recovery,attempt:old,point:point,start:10);XCTAssertFalse(recovery.permits(draft))
        authorize(&recovery,attempt:current,point:point,start:20);XCTAssertTrue(recovery.permits(draft))
        XCTAssertFalse(recovery.observe(attempt:old,timestamp:30,now:30,tracking:.limited,anchorID:nil,anchorName:nil))
        XCTAssertTrue(recovery.permits(draft),"Late callbacks must not damage the current authorization")
    }
    func testPhotoRecoveryRejectsForeignAnchorNamesAndKeepsSavedDataUntouched()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files),map=Data([1,2,3])
        let point=try storage.save(map:map,reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        var recovery=HomePhotoCoordinateRecovery();let attempt=try XCTUnwrap(recovery.begin(point:point,draft:draft))
        _=recovery.observe(attempt:attempt,timestamp:1,now:1,tracking:.relocalizing,anchorID:point.anchorID,anchorName:point.anchorName)
        for i in 2...10 { XCTAssertFalse(recovery.observe(attempt:attempt,timestamp:Double(i),now:Double(i),tracking:.normal,anchorID:point.anchorID,anchorName:"foreign")) }
        XCTAssertFalse(recovery.permits(draft));XCTAssertEqual(try storage.load(draft:draft),point)
        XCTAssertEqual(try Data(contentsOf:storage.worldMapURL(point)),map);XCTAssertEqual(try files.load(draft.id),draft)
    }
    private func fixture()throws->(URL,HomeStructureDraftFiles,HomeStructureDraft) {
        let root=HomeFloorTestFixture.root()
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()])
        return (root,files,draft)
    }
    func testCheckpointReopensWithoutChangingRawRoomsOrConfirmedLayout()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let floor=HomeFloorPlanFiles(capture:files),layout=try floor.confirm(floor.load(draft:draft).plan,draft:draft,expectedDigest:nil)
        let raw=try Data(contentsOf:files.directory(draft.id).appendingPathComponent(draft.rooms[0].filename))
        let storage=HomeCaptureCheckpointFiles(capture:files),map=Data("opaque-world-map-fixture-not-ARKit-validation".utf8),image=HomeFloorTestFixture.jpeg()
        let point=try storage.save(map:map,reference:image,draft:draft,anchorID:UUID(),rotation:90,createdAt:Date())
        XCTAssertEqual(try storage.load(draft:draft),point);XCTAssertEqual(try files.load(draft.id),draft)
        XCTAssertEqual(try Data(contentsOf:storage.worldMapURL(point)),map)
        XCTAssertEqual(try Data(contentsOf:files.directory(draft.id).appendingPathComponent(draft.rooms[0].filename)),raw)
        XCTAssertEqual(try floor.load(draft:draft).plan,layout.plan)
    }
    func testMapCannotBeReusedForAnotherDraftOrChangedCoordinateIdentity()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files)
        let point=try storage.save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        let other=HomeStructureDraft(id:draft.id,coordinateSessionID:UUID(),createdAt:draft.createdAt,rooms:draft.rooms)
        XCTAssertFalse(point.matches(other))
        XCTAssertFalse(point.matches(.init(id:UUID(),coordinateSessionID:draft.coordinateSessionID,createdAt:draft.createdAt,rooms:draft.rooms)))
        XCTAssertThrowsError(try storage.save(map:Data([2]),reference:nil,draft:other,anchorID:UUID(),rotation:0,createdAt:Date().addingTimeInterval(1)))
        XCTAssertEqual(try storage.load(draft:draft),point)
    }
    func testTamperedMapOrCheckpointIsRejectedWithoutRepairingIt()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files)
        let point=try storage.save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        try Data([2]).write(to:storage.worldMapURL(point));XCTAssertThrowsError(try storage.load(draft:draft))
        XCTAssertEqual(try Data(contentsOf:storage.worldMapURL(point)),Data([2]))
        XCTAssertEqual(try files.load(draft.id),draft)
    }
    func testLateMapDoesNotReplaceNewerRecoveryPointAndOnlyTwoGeneratedMapsRemain()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files),now=Date()
        let first=try storage.save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now)
        _ = try storage.save(map:Data([2]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now.addingTimeInterval(2))
        XCTAssertThrowsError(try storage.save(map:Data([3]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now.addingTimeInterval(1)))
        let last=try storage.save(map:Data([4]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now.addingTimeInterval(4))
        XCTAssertEqual(try storage.load(draft:draft),last)
        XCTAssertFalse(FileManager.default.fileExists(atPath:storage.directory(first).path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:files.directory(draft.id).appendingPathComponent("relocalization").path).count,2)
        XCTAssertEqual(try files.load(draft.id),draft)
    }
    func testPreviousMappedRoomPrefixSurvivesAddingRoomButReorderedSourcesCannotResume()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files)
        let point=try storage.save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:Date())
        var adjacent=ManualRoomPlan.rectangle();for i in adjacent.vertices.indices { adjacent.vertices[i].x += 4 }
        let next=try files.append(data:HomeFloorTestFixture.json(adjacent),to:draft,id:draft.id,sessionID:draft.coordinateSessionID,name:"下一间")
        XCTAssertEqual(try storage.load(draft:next),point)
        var reversed=next;reversed.rooms.reverse();XCTAssertFalse(point.matches(reversed))
        XCTAssertThrowsError(try storage.load(draft:draft))
    }
    func testForeignFilesAndSymlinksAreNotPrunedOrFollowed()throws {
        let (root,files,draft)=try fixture();defer { try? FileManager.default.removeItem(at:root) }
        let storage=HomeCaptureCheckpointFiles(capture:files),now=Date()
        let point=try storage.save(map:Data([1]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now)
        let foreign=storage.directory(point).deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:foreign,withIntermediateDirectories:false)
        try Data([9]).write(to:foreign.appendingPathComponent("user.data"))
        _ = try storage.save(map:Data([2]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now.addingTimeInterval(1))
        _ = try storage.save(map:Data([3]),reference:nil,draft:draft,anchorID:UUID(),rotation:0,createdAt:now.addingTimeInterval(2))
        XCTAssertEqual(try Data(contentsOf:foreign.appendingPathComponent("user.data")),Data([9]))
        let current=try XCTUnwrap(storage.load(draft:draft)),file=storage.worldMapURL(current)
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createSymbolicLink(at:file,withDestinationURL:foreign.appendingPathComponent("user.data"))
        XCTAssertThrowsError(try storage.load(draft:draft))
    }
    func testPausedNormalFramesAndMissingMapMarkerCannotAuthorizeContinuing() {
        var gate=HomeRelocalizationGate()
        for i in 0..<30 { XCTAssertFalse(gate.observe(timestamp:10,now:Double(i)/5,tracking:.normal,markerFound:true)) }
        XCTAssertFalse(gate.sawRelocalizing)
        _ = gate.observe(timestamp:11,now:6,tracking:.relocalizing,markerFound:false)
        for i in 1...20 { XCTAssertFalse(gate.observe(timestamp:11+Double(i)/5,now:6+Double(i)/5,tracking:.normal,markerFound:false)) }
        XCTAssertFalse(gate.ready)
    }
    func testOnlyStableAdvancingNormalFramesAfterRelocalizationCanContinue() {
        var gate=HomeRelocalizationGate()
        _ = gate.observe(timestamp:1,now:1,tracking:.relocalizing,markerFound:true)
        for i in 1...5 { XCTAssertFalse(gate.observe(timestamp:1+Double(i)/5,now:1+Double(i)/5,tracking:.normal,markerFound:true)) }
        XCTAssertTrue(gate.observe(timestamp:2.4,now:2.4,tracking:.normal,markerFound:true))
        XCTAssertFalse(gate.observe(timestamp:2.5,now:2.5,tracking:.limited,markerFound:true))
        XCTAssertFalse(gate.ready)
    }
}

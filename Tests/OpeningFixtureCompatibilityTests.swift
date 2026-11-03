import XCTest
import CryptoKit

/// Fixtures are real authored geometry, so format gates must survive file/whole-home transfer.
final class OpeningFixtureCompatibilityTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("OpeningFormats-"+UUID().uuidString) }
    private func plan(interior:Bool=false)throws->ManualRoomPlan {
        var p=ManualRoomPlan.rectangle()
        if interior {
            var wall=InteriorWall(startX:-1.5,startZ:0,endX:1.5,endZ:0,height:2.6)
            var door=try XCTUnwrap(wall.newOpening(.door));door.fixture = .init(style:.doorPanel,palette:.wood,projection:0.3,doorAngle:45)
            wall.openings=[door];p.partitions=[wall]
        } else {
            var door=try XCTUnwrap(p.newOpening(kind:.door,wallID:p.vertices[0].id,height:2.8))
            door.fixture = .init(style:.doorPanel,palette:.wood,projection:0.3,doorAngle:45);p.openings=[door]
        }
        return p
    }
    private func assets()throws->SceneAssetDigests {
        try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(String(repeating:"a",count:64))\",\"scan\":\"\(String(repeating:"b",count:64))\"}".utf8))
    }
    private func clearFixtures(_ input:ManualRoomPlan)->ManualRoomPlan {
        var p=input
        for i in p.openings.indices { p.openings[i].fixture=nil }
        if p.partitions != nil { for i in p.partitions!.indices { for j in p.partitions![i].openings.indices { p.partitions![i].openings[j].fixture=nil } } }
        return p
    }
    private func header(_ file:URL)throws->[String:Any] {
        let bytes=try Data(contentsOf:file),length=bytes[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset*8) }
        let offset=bytes.prefix(8)==WholeHomePackage.magic ? 44:12
        return try XCTUnwrap(JSONSerialization.jsonObject(with:bytes.subdata(in:offset..<offset+length)) as? [String:Any])
    }
    private func disguise(_ file:URL,version:Int,to output:URL)throws {
        let bytes=try Data(contentsOf:file),length=bytes[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset*8) }
        let offset=bytes.prefix(8)==WholeHomePackage.magic ? 44:12
        var value=try header(file);value["version"]=version
        let raw=try JSONSerialization.data(withJSONObject:value),count=Data((0..<4).map { UInt8((raw.count >> ($0*8)) & 255) })
        let digest=offset==44 ? Data(SHA256.hash(data:raw)):Data()
        try (bytes.prefix(8)+count+digest+raw+bytes.dropFirst(offset+length)).write(to:output)
    }
    func testLegacyOpeningOmitsFixtureAndUsesOriginalVersion()throws {
        var p=ManualRoomPlan.rectangle();p.openings=[try XCTUnwrap(p.newOpening(kind:.door,wallID:p.vertices[0].id,height:2.8))]
        let raw=try JSONEncoder().encode(p),decoded=try JSONDecoder().decode(ManualRoomPlan.self,from:raw)
        XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains("fixture"));XCTAssertNil(decoded.openings[0].fixture);XCTAssertFalse(decoded.hasOpeningFixtures)
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        XCTAssertEqual(try ManualRoomDefinition(plan:decoded).buildDraft(in:r).schemaVersion,3)
    }
    func testFixtureSceneFiveRoundTripAndOlderSchemasReject()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        let p=try plan(),doc=try ManualRoomDefinition(plan:p).buildDraft(in:r)
        XCTAssertTrue(p.hasOpeningFixtures);XCTAssertEqual(doc.schemaVersion,5);XCTAssertEqual(doc.normalizedSchemaVersion().schemaVersion,5)
        XCTAssertEqual(try JSONDecoder().decode(SceneDocument.self,from:JSONEncoder().encode(doc)).validated().origin?.plan,p)
        for version in 1...4 { var old=doc;old.schemaVersion=version;XCTAssertThrowsError(try old.validated(),"version \(version)") }
        var future=doc;future.schemaVersion=6;XCTAssertThrowsError(try future.validated());XCTAssertEqual(future.normalizedSchemaVersion().schemaVersion,6)
    }
    func testClearingFixtureDowngradesAuthoredFormats()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        for interior in [false,true] {
            let original=try plan(interior:interior),p=clearFixtures(original),doc=try ManualRoomDefinition(plan:original).buildDraft(in:r.appendingPathComponent(interior ? "inner":"outer"))
            XCTAssertFalse(p.hasOpeningFixtures)
            var cleared=doc;cleared.origin?.plan=p
            XCTAssertEqual(cleared.normalizedSchemaVersion().schemaVersion,interior ? 4:3)
            let rebuilt=try ManualRoomDefinition(plan:p).buildDraft(in:r.appendingPathComponent(interior ? "cleared-inner":"cleared-outer"))
            XCTAssertEqual(rebuilt.schemaVersion,interior ? 4:3)
        }
        var simple=SceneDocument(schemaVersion:5)
        XCTAssertEqual(simple.normalizedSchemaVersion().schemaVersion,1)
        simple.origin=ManualRoomDefinition().origin
        XCTAssertEqual(simple.normalizedSchemaVersion().schemaVersion,1)
    }
    func testSinglePackageFiveRoundTripRejectsOlderAndFutureHeader()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        let doc=try ManualRoomDefinition(plan:plan(interior:true)).buildDraft(in:r),file=r.appendingPathComponent("room.homescene")
        try ScenePackage.create(document:doc,directory:r,output:file)
        XCTAssertEqual(try header(file)["version"] as? Int,5)
        XCTAssertEqual(try ScenePackage.manifest(in:file).origin?.plan,doc.origin?.plan)
        let extracted=try ScenePackage.extract(file,to:r.appendingPathComponent("stage"));XCTAssertEqual(extracted.count,3)
        XCTAssertEqual(try SceneAssetDigests.hash(extracted[1]),doc.assets?.model)
        for version in [4,6] {
            let forged=r.appendingPathComponent("forged-\(version).homescene"),stage=r.appendingPathComponent("forged-stage-\(version)")
            try disguise(file,version:version,to:forged)
            XCTAssertThrowsError(try ScenePackage.manifest(in:forged));XCTAssertThrowsError(try ScenePackage.extract(forged,to:stage))
            XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        }
    }
    func testScanMetadataFourRejectsLowerFormatsAndClearsToOriginalRules()throws {
        let p=try plan(),a=try assets()
        let record=ScanStructurePlan(version:4,originalAssets:a,originalEntry:"room.usda",floorY:-1.2,height:2.8,plan:p)
        XCTAssertTrue(record.isValid);XCTAssertEqual(ScanStructurePlan.requiredVersion(plan:p,wallGroups:nil,retainedWalls:nil),4)
        let roundtrip=try JSONDecoder().decode(ScanStructurePlan.self,from:JSONEncoder().encode(record));XCTAssertEqual(roundtrip.plan,p);XCTAssertTrue(roundtrip.isValid)
        for version in [1,2,3,5] { var bad=record;bad.version=version;XCTAssertFalse(bad.isValid,"version \(version)") }
        XCTAssertEqual(ScanStructurePlan.requiredVersion(plan:clearFixtures(p),wallGroups:nil,retainedWalls:nil),1)
        let inner=try plan(interior:true)
        XCTAssertTrue(ScanStructurePlan(version:4,originalAssets:a,originalEntry:"room.usda",floorY:0,height:2.8,plan:inner).isValid)
        XCTAssertEqual(ScanStructurePlan.requiredVersion(plan:clearFixtures(inner),wallGroups:nil,retainedWalls:nil),3)
        XCTAssertEqual(ScanStructurePlan.requiredVersion(plan:clearFixtures(p),wallGroups:["Wall_0_grp"],retainedWalls:[]),2)
    }
    @MainActor func testWholeHomeEighteenRoundTripAndOldHeaderRejects()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        let current=r.appendingPathComponent("scene");let doc=try ManualRoomDefinition(plan:plan(interior:true)).buildDraft(in:current)
        let store=WholeHomeStore(directory:r.appendingPathComponent("home"));XCTAssertTrue(store.collect(SceneStore(directory:current),name:"有真实门的房间"))
        let file=r.appendingPathComponent("home.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:file)
        XCTAssertEqual(try header(file)["version"] as? Int,18)
        let stage=r.appendingPathComponent("stage"),extracted=try WholeHomePackage.extract(file,to:stage)
        XCTAssertEqual(extracted.version,18);XCTAssertEqual(extracted.project.rooms.map(\.sceneID),[doc.id])
        let innerPackage=stage.appendingPathComponent("room-"+store.document.rooms[0].id.uuidString)
        XCTAssertEqual(try ScenePackage.manifest(in:innerPackage).origin?.plan,doc.origin?.plan)
        for version in [17,19] {
            let forged=r.appendingPathComponent("forged-\(version).homescene"),target=r.appendingPathComponent("forged-stage-\(version)")
            try disguise(file,version:version,to:forged)
            XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:target));XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        }
    }
    @MainActor func testWholeHomeWithoutFixturesRetainsPriorFormatVersions()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        for interior in [false,true] {
            let p=clearFixtures(try plan(interior:interior)),folder=r.appendingPathComponent(interior ? "inner":"outer"),source=folder.appendingPathComponent("scene")
            _=try ManualRoomDefinition(plan:p).buildDraft(in:source)
            let store=WholeHomeStore(directory:folder.appendingPathComponent("home"));XCTAssertTrue(store.collect(SceneStore(directory:source),name:"原格式房间"))
            let file=folder.appendingPathComponent("home.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:file)
            XCTAssertEqual(try header(file)["version"] as? Int,interior ? 17:14)
            XCTAssertNoThrow(try WholeHomePackage.extract(file,to:folder.appendingPathComponent("stage")))
        }
    }
}

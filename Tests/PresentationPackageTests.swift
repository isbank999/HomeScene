import XCTest
import CryptoKit

final class PresentationPackageTests:XCTestCase {
    private func canonical<T:Encodable>(_ value:T)throws->Data { let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys;return try encoder.encode(value) }
    @MainActor private func fixture(_ root:URL)throws->WholeHomeStore {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"客厅").buildDraft(in:source)
        let scene=SceneStore(directory:source);var doc=scene.document
        doc.points=[BindingPoint(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:1.5,z:1)]
        XCTAssertTrue(scene.commit(doc))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"客厅"))
        let room=project.document.rooms[0],draft=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:[0.5,0.9,0.6],silhouette:.soft),title:"椅",position:[1,0.2,0],heading:12.3,stagingParent:root)
        defer { draft.discard() };XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:project.document.revision))
        let rooms=try HomeLayoutRoom.load(project:project.document,directory:project.directory);XCTAssertTrue(project.saveLayout(.init(project:project.document,rooms:rooms)))
        return project
    }
    @MainActor func testDayNightSingleCommitReopenV12RoundTripPreservesRoomAndOldAssets() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let project=try fixture(root),rooms=try canonical(project.document.rooms),layout=project.document.layout,record=project.document.furnitureModels[0]
        let original=try Data(contentsOf:project.furnitureURL(record))
        for profile in [ScenePresentationLighting.day,.night] {
            let revision=project.document.revision
            XCTAssertTrue(project.savePresentation(style:.toonOutlined,lighting:profile,expectedRevision:revision));XCTAssertEqual(project.document.revision,revision+1)
            XCTAssertEqual(WholeHomeStore(directory:project.directory).document.presentationLighting,profile)
            XCTAssertEqual(try canonical(project.document.rooms),rooms);XCTAssertEqual(project.document.layout,layout)
            let file=root.appendingPathComponent(profile.rawValue+".homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
            XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent(profile.rawValue+"-extract")).version,12)
            let target=WholeHomeStore(directory:root.appendingPathComponent(profile.rawValue+"-target"));await target.prepareProjectPackage(file)
            XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
            XCTAssertEqual(target.document.presentationLighting,profile);XCTAssertEqual(target.document.renderStyle,.toonOutlined)
            let normalized=target.document.rooms.map { value->HomeRoomRecord in
                var value=value
                let original=project.document.rooms.first { $0.id==value.id }!
                XCTAssertNotEqual(value.folder,original.folder)
                value.folder=original.folder;return value
            }
            XCTAssertEqual(try canonical(normalized),rooms);XCTAssertEqual(target.document.layout,layout)
            XCTAssertEqual(try Data(contentsOf:target.furnitureURL(record)),original)
        }
    }
    @MainActor func testStaleMemoryAndDiskSaveRejectedAndNeutralRestoresOldMinimumVersion() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let project=try fixture(root),old=project.document.revision
        XCTAssertTrue(project.savePresentation(style:.softCartoon,lighting:.night,expectedRevision:old))
        XCTAssertFalse(project.savePresentation(style:.original,lighting:.original,expectedRevision:old))
        XCTAssertTrue(project.saveRenderStyle(.toonOutlined,expectedRevision:project.document.revision));XCTAssertEqual(project.document.presentationLighting,.night)
        let concurrent=WholeHomeStore(directory:project.directory)
        XCTAssertTrue(concurrent.savePresentation(style:.flatCartoon,lighting:.day,expectedRevision:concurrent.document.revision))
        let bytes=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(project.savePresentation(style:.original,lighting:.original,expectedRevision:project.document.revision))
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),bytes)
        XCTAssertTrue(concurrent.savePresentation(style:.original,lighting:.original,expectedRevision:concurrent.document.revision))
        XCTAssertNil(concurrent.document.presentationLighting);XCTAssertNil(concurrent.document.renderStyle)
        let file=root.appendingPathComponent("neutral.homescene");try WholeHomePackage.create(document:concurrent.document,directory:concurrent.directory,output:file)
        XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent("neutral-extract")).version,11)
    }
    @MainActor func testForgedOldPackageHeaderCannotSilentlyDropLighting() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let project=try fixture(root);XCTAssertTrue(project.savePresentation(style:.original,lighting:.night,expectedRevision:project.document.revision))
        let file=root.appendingPathComponent("night.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
        let bytes=try Data(contentsOf:file),length=(0..<4).reduce(0) { $0 | Int(bytes[8+$1]) << (8*$1) }
        var header=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+length)]) as? [String:Any]);header["version"]=11
        let raw=try JSONSerialization.data(withJSONObject:header),size=raw.count
        var forged=WholeHomePackage.magic;forged.append(contentsOf:(0..<4).map { UInt8((size >> ($0*8)) & 255) });forged.append(Data(SHA256.hash(data:raw)));forged.append(raw);forged.append(bytes[(44+length)...])
        let bad=root.appendingPathComponent("bad.homescene"),target=root.appendingPathComponent("rejected");try forged.write(to:bad)
        XCTAssertThrowsError(try WholeHomePackage.extract(bad,to:target));XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
    }
}

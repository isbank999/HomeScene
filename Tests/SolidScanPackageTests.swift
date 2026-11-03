import XCTest
import CryptoKit

final class SolidScanPackageTests: XCTestCase {
    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SolidScanPackageTests-"+UUID().uuidString)
    }
    /// The semantic sidecar deliberately describes a room while the USDZ contains
    /// a different legal mesh. Import must not require parametric room node names.
    @MainActor private func scene(_ directory: URL, solid: Bool) throws -> SceneStore {
        _ = try ManualRoomDefinition().buildDraft(in:directory)
        let store = SceneStore(directory:directory)
        if solid {
            try FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:[0.6,1,0.6],silhouette:.soft)
                .writeUSDZ(to:try XCTUnwrap(store.modelURL))
            try store.installScan(modelFile:store.document.modelFile,geometry:store.document.geometry,captureRepresentation:.solidMesh)
        }
        var document = store.document
        document.points = [BindingPoint(control:ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0.2,y:0.8,z:-0.3)]
        XCTAssertTrue(store.commit(document),store.error ?? "")
        return store
    }
    private func version(_ file: URL, whole: Bool = false) throws -> Int {
        let bytes = try Data(contentsOf:file)
        let length = bytes[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) }
        let offset = whole ? 44 : 12
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[offset..<offset+length]) as? [String:Any])
        return try XCTUnwrap(json["version"] as? Int)
    }
    private func changedHeader(_ file: URL, version: Int, whole: Bool) throws -> URL {
        let bytes = try Data(contentsOf:file)
        let length = bytes[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) }
        let offset = whole ? 44 : 12
        var header = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[offset..<offset+length]) as? [String:Any])
        header["version"] = version
        let encoded = try JSONSerialization.data(withJSONObject:header,options:.sortedKeys)
        var result = Data(bytes.prefix(8))
        result.append(contentsOf:(0..<4).map { UInt8((encoded.count>>($0*8))&255) })
        if whole { result.append(Data(SHA256.hash(data:encoded))) }
        result.append(encoded)
        result.append(bytes.subdata(in:(offset+length)..<bytes.count))
        let output = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".homescene")
        try result.write(to:output)
        return output
    }
    @MainActor func testRepresentationRequiresSchemaSixAndNilKeepsLegacyEncoding() throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at:root) }
        let legacy = try scene(root.appendingPathComponent("legacy"),solid:false)
        let encoded = try JSONEncoder().encode(legacy.document)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        XCTAssertNil(json["captureRepresentation"])
        XCTAssertEqual(legacy.document.schemaVersion,1)
        var next = legacy.document
        next.captureRepresentation = .solidMesh
        XCTAssertThrowsError(try next.validated())
        XCTAssertTrue(legacy.commit(next),legacy.error ?? "")
        XCTAssertEqual(legacy.document.schemaVersion,6)
        XCTAssertEqual(SceneStore(directory:legacy.directory).document.captureRepresentation,.solidMesh)
        for old in 1...5 {
            var disguised = legacy.document; disguised.schemaVersion = old
            XCTAssertThrowsError(try disguised.validated())
        }
        var cleared = legacy.document; cleared.captureRepresentation = nil
        XCTAssertTrue(legacy.commit(cleared),legacy.error ?? "")
        XCTAssertEqual(legacy.document.schemaVersion,1)
        var unknown = json; unknown["captureRepresentation"] = "futureMesh"
        XCTAssertThrowsError(try JSONDecoder().decode(SceneDocument.self,from:JSONSerialization.data(withJSONObject:unknown)))
    }
    @MainActor func testSolidMeshSinglePackageAndThreeFileRoundTripKeepModelAndBindings() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at:root) }
        let source = try scene(root.appendingPathComponent("source"),solid:true)
        let model = try Data(contentsOf:XCTUnwrap(source.modelURL))
        let manifest = try Data(contentsOf:source.directory.appendingPathComponent("scene.json"))
        let file = root.appendingPathComponent("solid.homescene")
        try ScenePackage.create(document:source.document,directory:source.directory,output:file)
        XCTAssertEqual(try version(file),6)
        XCTAssertEqual(try ScenePackage.manifest(in:file).captureRepresentation,.solidMesh)
        let target = SceneStore(directory:root.appendingPathComponent("target"))
        await target.prepareSceneInput([file])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        let reopened = SceneStore(directory:target.directory)
        XCTAssertEqual(reopened.document.captureRepresentation,.solidMesh)
        XCTAssertEqual(reopened.document.schemaVersion,6)
        XCTAssertEqual(reopened.document.points,source.document.points)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(reopened.modelURL)),model)
        target.prepareImport(source.exportFiles)
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(target.document.captureRepresentation,.solidMesh)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),model)
        XCTAssertEqual(try Data(contentsOf:source.directory.appendingPathComponent("scene.json")),manifest)
        for old in [1,5] {
            let forged = try changedHeader(file,version:old,whole:false),stage = root.appendingPathComponent("single-reject-\(old)")
            XCTAssertThrowsError(try ScenePackage.manifest(in:forged))
            XCTAssertThrowsError(try ScenePackage.extract(forged,to:stage))
            XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        }
    }
    @MainActor func testSolidMeshWholeHomeUsesV23AndRejectsOlderOuterHeaders() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at:root) }
        let source = try scene(root.appendingPathComponent("source"),solid:true)
        let model = try Data(contentsOf:XCTUnwrap(source.modelURL))
        let project = WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(source,name:"实景房间"),project.error ?? "")
        let file = root.appendingPathComponent("whole.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
        XCTAssertEqual(try version(file,whole:true),23)
        for old in [1,18,21,22] {
            let forged = try changedHeader(file,version:old,whole:true),stage = root.appendingPathComponent("whole-reject-\(old)")
            XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:stage))
            XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        }
        let target = WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)),target.error ?? "")
        let reopened = WholeHomeStore(directory:target.directory)
        let room = try XCTUnwrap(reopened.document.rooms.first)
        let imported = SceneStore(directory:reopened.roomDirectory(room))
        XCTAssertEqual(imported.document.captureRepresentation,.solidMesh)
        XCTAssertEqual(imported.document.points,source.document.points)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(imported.modelURL)),model)
        let legacy = try scene(root.appendingPathComponent("legacy"),solid:false)
        let legacyProject = WholeHomeStore(directory:root.appendingPathComponent("legacy-project"))
        XCTAssertTrue(legacyProject.collect(legacy,name:"旧房间"),legacyProject.error ?? "")
        let legacyFile = root.appendingPathComponent("legacy.homescene")
        try WholeHomePackage.create(document:legacyProject.document,directory:legacyProject.directory,output:legacyFile)
        XCTAssertEqual(try version(legacyFile,whole:true),1)
    }
    @MainActor func testRescanKeepsSolidRepresentationAndMarksExistingPositionsForReview() throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at:root) }
        let original = try scene(root.appendingPathComponent("original"),solid:false)
        let draft = try scene(root.appendingPathComponent("draft"),solid:true)
        let identity = original.document.id,point = try XCTUnwrap(original.document.points.first)
        let mesh = try Data(contentsOf:XCTUnwrap(draft.modelURL))
        try original.replaceWithRescan(draft,expectedRevision:XCTUnwrap(original.rescanRevision))
        XCTAssertEqual(original.document.id,identity)
        XCTAssertEqual(original.document.captureRepresentation,.solidMesh)
        XCTAssertEqual(original.document.schemaVersion,6)
        XCTAssertEqual(original.document.points.first?.id,point.id)
        XCTAssertTrue(original.document.points.first?.positionNeedsReview == true)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(original.modelURL)),mesh)
    }
}

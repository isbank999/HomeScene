import XCTest
import RealityKit
import CryptoKit

final class SolidScanFallbackTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("SolidFallback-"+UUID().uuidString) }
    private func mesh()->SolidScanSnapshot {
        .init(chunks:[.init(id:UUID(),transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],
            positions:[[-2,0,-2],[2,0,-2],[2,0,2],[-2,0,2]],indices:[0,2,1,0,3,2],
            faceColors:[0xB78A59,UInt32.max],faceClassifications:[2,2])])
    }
    @MainActor private func fallback(_ directory:URL)throws->SceneStore {
        let exported=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:nil,directory:directory)
        let store=SceneStore(directory:directory)
        try store.installScan(modelFile:exported.modelFile,captureRepresentation:.solidMesh)
        return store
    }
    private func version(_ file:URL,whole:Bool)throws->Int {
        let data=try Data(contentsOf:file),n=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },start=whole ? 44:12
        return try XCTUnwrap((JSONSerialization.jsonObject(with:data[start..<start+n]) as? [String:Any])?["version"] as? Int)
    }
    private func forgeVersion(_ file:URL,version:Int,whole:Bool)throws->URL {
        let data=try Data(contentsOf:file),n=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },start=whole ? 44:12
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:data[start..<start+n]) as? [String:Any]);json["version"]=version
        let header=try JSONSerialization.data(withJSONObject:json,options:.sortedKeys)
        var bytes=Data(data.prefix(8));bytes.append(contentsOf:(0..<4).map { UInt8((header.count>>($0*8))&255) })
        if whole { bytes.append(Data(SHA256.hash(data:header))) }
        bytes.append(header);bytes.append(data.suffix(from:start+n))
        let target=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".homescene");try bytes.write(to:target);return target
    }
    @MainActor func testRawGeometryAndObservedColorSurviveSaveReloadWithoutInventedRoomObjects() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let store=try fallback(root),model=try Data(contentsOf:XCTUnwrap(store.modelURL))
        XCTAssertEqual(store.document.schemaVersion,7);XCTAssertEqual(store.document.solidCapture?.statistics.colouredFaceCount,1)
        XCTAssertNil(store.document.catalog);XCTAssertNil(store.document.geometry);XCTAssertNil(store.document.review)
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        store.bind(id,x:0,y:1,z:0)
        let reopened=SceneStore(directory:root)
        XCTAssertEqual(reopened.document.points.map(\.control),[id]);XCTAssertNotNil(reopened.document.solidCapture)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(reopened.modelURL)),model)
        let entity=try Entity.load(contentsOf:XCTUnwrap(reopened.modelURL))
        XCTAssertFalse(entity.children.isEmpty)
        reopened.recoverObjectCatalog();XCTAssertNil(reopened.error)
        for old in 1...6 { var value=reopened.document;value.schemaVersion=old;XCTAssertThrowsError(try value.validated()) }
    }
    @MainActor func testValidRoomPlanSidecarIsKeptAndInvalidSemanticsFallBackToRealMesh() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("semantic"))
        let source=SceneStore(directory:root.appendingPathComponent("semantic"))
        let bytes=try Data(contentsOf:source.directory.appendingPathComponent(source.document.modelFile+".json"))
        let valid=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:bytes,directory:root.appendingPathComponent("valid"))
        XCTAssertTrue(valid.hasSemanticRoom);XCTAssertEqual(try Data(contentsOf:valid.scanURL),bytes)
        let store=SceneStore(directory:valid.directory)
        try store.installScan(modelFile:valid.modelFile,geometry:source.document.geometry,captureRepresentation:.solidMesh)
        XCTAssertEqual(store.document.schemaVersion,6);XCTAssertNotNil(store.document.catalog);XCTAssertNil(store.document.solidCapture)
        let invalid=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:Data("{\"walls\":[]}".utf8),directory:root.appendingPathComponent("invalid"))
        XCTAssertFalse(invalid.hasSemanticRoom)
        XCTAssertEqual(try SolidScanSidecar.read(Data(contentsOf:invalid.scanURL)).statistics.triangleCount,2)
    }
    @MainActor func testNewSceneAndWholeHomePackagesRoundTripAndRejectDowngradedHeaders() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try fallback(root.appendingPathComponent("source")),original=try Data(contentsOf:XCTUnwrap(source.modelURL))
        let single=root.appendingPathComponent("single.homescene")
        try ScenePackage.create(document:source.document,directory:source.directory,output:single)
        XCTAssertEqual(try version(single,whole:false),7)
        let target=SceneStore(directory:root.appendingPathComponent("target"))
        await target.prepareSceneInput([single]);XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(target.document.solidCapture,source.document.solidCapture)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),original)
        XCTAssertThrowsError(try ScenePackage.manifest(in:forgeVersion(single,version:6,whole:false)))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(source,name:"实景"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        XCTAssertEqual(try version(whole,whole:true),24)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("imported"))
        await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=try XCTUnwrap(imported.document.rooms.first),reopened=SceneStore(directory:imported.roomDirectory(room))
        XCTAssertEqual(reopened.document.solidCapture,source.document.solidCapture)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(reopened.modelURL)),original)
        XCTAssertThrowsError(try WholeHomePackage.extract(forgeVersion(whole,version:23,whole:true),to:root.appendingPathComponent("reject")))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("reject").path))
    }
    @MainActor func testMatchingChecksumsDoNotExcuseSidecarManifestDisagreement() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try fallback(root.appendingPathComponent("source"))
        let changed=SolidScanSidecar(statistics:.init(chunkCount:1,vertexCount:4,triangleCount:2,colouredFaceCount:2))
        let scan=source.directory.appendingPathComponent(source.document.modelFile+".json")
        try JSONEncoder().encode(changed).write(to:scan)
        var document=source.document;document.assets=try SceneAssetDigests(modelURL:XCTUnwrap(source.modelURL),scanURL:scan)
        XCTAssertTrue(source.commit(document))
        let file=root.appendingPathComponent("forged.homescene")
        try ScenePackage.create(document:source.document,directory:source.directory,output:file)
        let target=try fallback(root.appendingPathComponent("target")),before=try Data(contentsOf:target.directory.appendingPathComponent("scene.json"))
        await target.prepareSceneInput([file]);XCTAssertNil(target.pendingImport)
        XCTAssertEqual(try Data(contentsOf:target.directory.appendingPathComponent("scene.json")),before)
    }
    @MainActor func testRescanFallbackKeepsRoomIdentityAndBindingsButRequiresPositionReview() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let original=try fallback(root.appendingPathComponent("original")),draft=try fallback(root.appendingPathComponent("draft"))
        original.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:1,z:1)
        let id=original.document.id,point=try XCTUnwrap(original.document.points.first)
        try original.replaceWithRescan(draft,expectedRevision:XCTUnwrap(original.rescanRevision))
        XCTAssertEqual(original.document.id,id);XCTAssertEqual(original.document.points.first?.id,point.id)
        XCTAssertTrue(original.document.points.first?.positionNeedsReview == true);XCTAssertNil(original.document.review)
        XCTAssertNotNil(original.document.solidCapture);XCTAssertTrue(original.document.resolvedPoints(contextID:UUID().uuidString).isEmpty)
        XCTAssertNotNil(SceneStore(directory:original.directory).modelURL)
    }
    @MainActor func testCancellationOrDiscardDoesNotReplaceTheOriginalRoom() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try fallback(root),before=try Data(contentsOf:root.appendingPathComponent("scene.json")),existing=Set(try FileManager.default.contentsOfDirectory(atPath:root.path))
        let snapshot=mesh(),job=Task { try SolidScanExport.prepare(snapshot:snapshot,semanticJSON:nil,directory:root) }
        job.cancel()
        do { _=try await job.value;XCTFail("Cancelled export must not return new assets") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:root.path)),existing)
        let draft=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:nil,directory:root);draft.discard()
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent("scene.json")),before)
        XCTAssertNotNil(source.modelURL);XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath:root.path)),existing)
        var state=ScanLifecycle();let attempt=try XCTUnwrap(state.begin(supported:true))
        XCTAssertTrue(state.permit(attempt,allowed:true));_ = state.stop();XCTAssertTrue(state.beginExport(attempt))
        XCTAssertTrue(state.saved(attempt,semanticRoom:false));XCTAssertTrue(state.status.contains("分类尚未完成"))
    }
}

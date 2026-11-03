import XCTest
import RealityKit

/// Opt-in local QA only. No residence fixture or device path is in the repo.
/// Run this test separately with HOMESCENE_NATIVE_AREA_FIXTURE and OUTPUT set.
final class NativeAreaRuntimeFixtureTests:XCTestCase {
    func testActualNativeViewpointsAreReadWithoutChangingPhotos()throws {
        let env=ProcessInfo.processInfo.environment
        guard let path=env["HOMESCENE_NATIVE_VIEWPOINT_IMAGES"],let target=env["HOMESCENE_NATIVE_VIEWPOINT_OUTPUT"] else { throw XCTSkip("Local viewpoint fixture is not configured") }
        let dir=URL(fileURLWithPath:path),output=URL(fileURLWithPath:target)
        let files=try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter { $0.pathExtension.lowercased()=="heic" }
        let before=try files.map { try SceneAssetDigests.hash($0) }
        let first=try NativeAreaViewpoints.read(images:dir),second=try NativeAreaViewpoints.read(images:dir,previous:first)
        let summary=try XCTUnwrap(first.summary)
        XCTAssertEqual(summary.views,files.count);XCTAssertEqual(first.samples.count,second.samples.count)
        XCTAssertEqual(first.summary,second.summary);XCTAssertEqual(try files.map { try SceneAssetDigests.hash($0) },before)
        XCTAssertFalse(FileManager.default.fileExists(atPath:output.path))
        try JSONEncoder().encode(summary).write(to:output)
    }
    private func load(_ url:URL)throws->Entity { try Entity.load(contentsOf:url) }
    @MainActor func testActualNativeTexturePreservesGeometryAndRecovery()async throws {
        let env=ProcessInfo.processInfo.environment
        guard let path=env["HOMESCENE_NATIVE_TEXTURE_FIXTURE"],let target=env["HOMESCENE_NATIVE_TEXTURE_OUTPUT"] else { throw XCTSkip("Local texture fixture is not configured") }
        let source=URL(fileURLWithPath:path),destination=URL(fileURLWithPath:target)
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("NativeTextureFixture-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        let originalHash=try SceneAssetDigests.hash(source),begin=Date()
        let export=try await NativeAreaReconstruction.enhanceExisting(model:source,expectedDigest:originalHash,directory:temp)
        let originalFolder=temp.appendingPathComponent("original"),afterFolder=temp.appendingPathComponent("after")
        let original=try NativeRoomArchive.extract(source,to:originalFolder),after=try NativeRoomArchive.extract(export.modelURL,to:afterFolder)
        let surface=try NativeRoomTexture.Surface.load(source),updated=try NativeRoomTexture.Surface.load(export.modelURL)
        XCTAssertEqual(surface.points,updated.points);XCTAssertEqual(surface.indices,updated.indices);XCTAssertEqual(surface.uv,updated.uv)
        var unchanged=0
        for e in original where e.name != surface.texture {
            XCTAssertEqual(after.first { $0.name==e.name }?.digest,e.digest,"Changed \(e.name)");unchanged+=1
        }
        let diffuse=try XCTUnwrap(original.first { $0.name==surface.texture })
        XCTAssertEqual(after.first { $0.name==surface.texture+NativeRoomTextureArchive.originalSuffix }?.digest,diffuse.digest)
        XCTAssertNotEqual(after.first { $0.name==surface.texture }?.digest,diffuse.digest)
        let root=try SolidScanStoredArchive.rootLayerPrefix(export.modelURL,maximumBytes:256000)
        let payload=try XCTUnwrap(NativeAreaSensorArchive.read(extracted:afterFolder,root:root))
        XCTAssertEqual(payload.record.images.count,16)
        let entity=try load(export.modelURL);XCTAssertGreaterThan(entity.visualBounds(relativeTo:nil).extents.x,0.1)
        XCTAssertEqual(try NativeRoomReconstruction.meshStatistics(export.modelURL),try NativeRoomReconstruction.meshStatistics(source))
        XCTAssertEqual(try SceneAssetDigests.hash(source),originalHash)
        let layer=try String(contentsOf:afterFolder.appendingPathComponent(NativeRoomTextureArchive.reportEntry),encoding:.utf8)
        let encoded=try XCTUnwrap(layer.components(separatedBy:"\"").dropFirst().first),bytes=try XCTUnwrap(Data(base64Encoded:encoded))
        let report=try JSONDecoder().decode(NativeRoomTexture.Report.self,from:bytes)
        XCTAssertGreaterThan(report.writtenPixels,1000);XCTAssertEqual(report.atlasSide,4096)
        // Re-running starts at the saved native colour, never at an already
        // enhanced texture. This also checks namespace-stable recovery names.
        let repeated=try await NativeAreaReconstruction.enhanceExisting(model:export.modelURL,expectedDigest:SceneAssetDigests.hash(export.modelURL),directory:temp)
        let again=try NativeRoomArchive.extract(repeated.modelURL,to:temp.appendingPathComponent("again"))
        XCTAssertEqual(again.first { $0.name==surface.texture }?.digest,after.first { $0.name==surface.texture }?.digest)
        XCTAssertEqual(again.filter { $0.name.hasSuffix(NativeRoomTextureArchive.originalSuffix) }.count,1)
        let sceneDirectory=temp.appendingPathComponent("roundtrip");try FileManager.default.createDirectory(at:sceneDirectory,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:export.modelURL,to:sceneDirectory.appendingPathComponent("room.usdz"))
        try FileManager.default.copyItem(at:export.scanURL,to:sceneDirectory.appendingPathComponent("room.usdz.json"))
        let scene=SceneStore(directory:sceneDirectory);try scene.installScan(modelFile:"room.usdz",captureRepresentation:.solidMesh)
        let package=temp.appendingPathComponent("room.homescene")
        try ScenePackage.create(document:scene.document,directory:sceneDirectory,output:package)
        let imported=SceneStore(directory:temp.appendingPathComponent("imported"));await imported.prepareSceneInput([package])
        XCTAssertTrue(imported.finishImport(try XCTUnwrap(imported.pendingImport)),imported.error ?? "")
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(imported.modelURL)),try SceneAssetDigests.hash(export.modelURL))
        try FileManager.default.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:export.modelURL,to:destination)
        let summary:[String:Any]=["sourceUnchanged":true,"nativeRenderAndSensorEntriesUnchanged":unchanged,"originalDiffusePreserved":true,
            "geometryPositionsIndicesUVExactlyEqual":true,"realityKitLoaded":true,"images":payload.record.images.count,"repeatEnhancementIdenticalTexture":true,"scenePackageRoundtrip":true,
            "sourceViewsUsed":report.sourceViews,"faces":report.faces,"selectedFaces":report.selectedFaces,"texturePixelWrites":report.writtenPixels,
            "atlasSide":report.atlasSide,"bakeSeconds":report.seconds,"totalSeconds":Date().timeIntervalSince(begin),
            "newModelBytes":try export.modelURL.resourceValues(forKeys:[.fileSizeKey]).fileSize!]
        try JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:destination.appendingPathExtension("qa.json"))
    }
    @MainActor func testActualNativeCropsShareCoordinatesAndPreserveTextures()throws {
        guard let path=ProcessInfo.processInfo.environment["HOMESCENE_NATIVE_TILE_FIXTURE"] else { throw XCTSkip("Local native crop fixture is not configured") }
        let input=URL(fileURLWithPath:path),output=input.appendingPathComponent("assembly")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let request=try JSONSerialization.jsonObject(with:Data(contentsOf:input.appendingPathComponent("requests-private.json"))) as! [String:Any]
        let axis=(request["axis"] as! NSNumber).intValue,boxes=request["bounds"] as! [[String:Any]]
        let plan=NativeRoomTilePlan(cells:boxes.enumerated().map { i,b in
            .init(index:i,x:axis==0 ? i:0,z:axis==2 ? i:0,low:(b["min"] as! [NSNumber]).map(\.doubleValue),high:(b["max"] as! [NSNumber]).map(\.doubleValue))
        })
        let models=plan.cells.map { input.appendingPathComponent("tile-\($0.index).usdz") }
        let (model,report)=try NativeRoomTileArchive.assemble(models:models,plan:plan,directory:output)
        let entity=try load(model);XCTAssertFalse(entity.children.isEmpty)
        let stats=try NativeRoomReconstruction.meshStatistics(model),baseline=try NativeRoomReconstruction.meshStatistics(input.appendingPathComponent("full.usdz"))
        let extracted=output.appendingPathComponent("verify"),entries=try NativeRoomArchive.extract(model,to:extracted)
        var preserved=0
        for (i,url) in models.enumerated() {
            let original=try NativeRoomArchive.extract(url,to:output.appendingPathComponent("source-\(i)"))
            for e in original { XCTAssertEqual(entries.first { $0.name=="Tiles/\(i)/"+e.name }?.digest,e.digest);preserved+=1 }
        }
        let summary:[String:Any]=["cells":models.count,"sharedPlanes":report.sharedPlanes,"sampledPlanes":report.sampledPlanes,"maximumGapMeters":report.maximumGapMeters ?? -1,
            "combinedTriangles":stats.triangleCount,"baselineTriangles":baseline.triangleCount,"allNativeRenderEntriesPreserved":true,"entriesPreserved":preserved,"realityKitLoaded":true]
        try JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("real-crop-summary.json"))
    }
    @MainActor func testActualPhoneArchiveRepackAndPackageRoundtrip()async throws {
        let env=ProcessInfo.processInfo.environment
        guard let path=env["HOMESCENE_NATIVE_AREA_FIXTURE"],let destination=env["HOMESCENE_NATIVE_AREA_OUTPUT"] else {
            throw XCTSkip("Local phone fixture is not configured")
        }
        let source=URL(fileURLWithPath:path),output=URL(fileURLWithPath:destination)
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("AreaPhoneQA-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        XCTAssertFalse(FileManager.default.fileExists(atPath:output.path))
        let sourceDigest=try SceneAssetDigests.hash(source),start=Date()
        let extracted=temp.appendingPathComponent("legacy"),entries=try NativeRoomArchive.extract(source,to:extracted)
        let rootURL=extracted.appendingPathComponent("SolidScan.usda"),originalRoot=try Data(contentsOf:rootURL)
        let legacy=try XCTUnwrap(NativeAreaCapturePayload.read(extracted:extracted,root:originalRoot))
        let restored=temp.appendingPathComponent("raw");try legacy.restore(to:restored)
        let sensor=try NativeAreaSensorArchive.prepare(images:restored)
        XCTAssertEqual(sensor.record.images.count,legacy.record.images.count)
        XCTAssertEqual(sensor.record.images.map(\.digest),legacy.record.images.map(\.digest))
        XCTAssertTrue(sensor.record.images.allSatisfy { $0.info.usable })
        let text=try XCTUnwrap(String(data:originalRoot,encoding:.utf8))
            .replacingOccurrences(of:NativeAreaCapturePayload.key,with:NativeAreaSensorArchive.key)
            .replacingOccurrences(of:legacy.digest,with:sensor.digest)
        let root=temp.appendingPathComponent("SolidScan.usda");try Data(text.utf8).write(to:root)
        let model=temp.appendingPathComponent("native-v2.usdz"),render=entries.filter { $0.name.hasPrefix("Render/") }
        XCTAssertFalse(render.isEmpty)
        try SolidScanStoredArchive.write([("SolidScan.usda",root)]+sensor.archiveFiles(manifestAt:temp.appendingPathComponent(NativeAreaSensorArchive.entry))+render.map { ($0.name,extracted.appendingPathComponent($0.name)) },to:model)
        let unpacked=temp.appendingPathComponent("v2"),v2Entries=try NativeRoomArchive.extract(model,to:unpacked)
        let checked=try XCTUnwrap(NativeAreaSensorArchive.read(extracted:unpacked,root:SolidScanStoredArchive.rootLayerPrefix(model,maximumBytes:256000)))
        XCTAssertEqual(checked.record.images.map(\.digest),legacy.record.images.map(\.digest))
        for e in render { XCTAssertEqual(v2Entries.first { $0.name==e.name }?.digest,e.digest) }
        let entity=try load(model),bounds=entity.visualBounds(relativeTo:nil)
        XCTAssertGreaterThan(bounds.extents.x,0.1)
        let stats=try NativeRoomReconstruction.meshStatistics(model)
        let originalStats=try NativeRoomReconstruction.meshStatistics(source)
        XCTAssertEqual(stats,originalStats)
        let directory=temp.appendingPathComponent("scene");try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:model,to:directory.appendingPathComponent("phone.usdz"))
        try JSONEncoder().encode(SolidScanSidecar(statistics:stats)).write(to:directory.appendingPathComponent("phone.usdz.json"))
        let scene=SceneStore(directory:directory);try scene.installScan(modelFile:"phone.usdz",captureRepresentation:.solidMesh)
        let package=temp.appendingPathComponent("room.homescene");try ScenePackage.create(document:scene.document,directory:directory,output:package)
        let imported=SceneStore(directory:temp.appendingPathComponent("imported"));await imported.prepareSceneInput([package])
        XCTAssertTrue(imported.finishImport(try XCTUnwrap(imported.pendingImport)),imported.error ?? "")
        let whole=WholeHomeStore(directory:temp.appendingPathComponent("home"));XCTAssertTrue(whole.collect(imported,name:"实扫验证"))
        let full=temp.appendingPathComponent("home.homescene");try WholeHomePackage.create(document:whole.document,directory:whole.directory,output:full)
        let restoredHome=WholeHomeStore(directory:temp.appendingPathComponent("home-copy"));await restoredHome.prepareProjectPackage(full)
        XCTAssertTrue(restoredHome.finishProjectImport(try XCTUnwrap(restoredHome.pendingProjectImport)),restoredHome.error ?? "")
        let room=SceneStore(directory:restoredHome.roomDirectory(try XCTUnwrap(restoredHome.document.rooms.first)))
        XCTAssertEqual(try SceneAssetDigests.hash(try XCTUnwrap(room.modelURL)),try SceneAssetDigests.hash(model))
        XCTAssertEqual(try SceneAssetDigests.hash(source),sourceDigest)
        try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:model,to:output)
        let summary:[String:Any]=["images":sensor.record.images.count,"rawBytes":sensor.record.images.reduce(0) { $0+$1.size },"manifestBytes":sensor.layer.count,
            "originalModelBytes":try source.resourceValues(forKeys:[.fileSizeKey]).fileSize!,"newModelBytes":try model.resourceValues(forKeys:[.fileSizeKey]).fileSize!,
            "allSensorBytesPreserved":true,"allRenderEntriesPreserved":true,"sourceUnchanged":true,"realityKitLoaded":true,
            "triangleCount":stats.triangleCount,"vertexCount":stats.vertexCount,"scenePackageRoundtrip":true,"wholeHomePackageRoundtrip":true,"repackAndQATotalSeconds":Date().timeIntervalSince(start)]
        try JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:output.deletingLastPathComponent().appendingPathComponent("real-fixture-summary.json"))
    }
}

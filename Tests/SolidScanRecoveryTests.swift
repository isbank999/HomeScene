import XCTest
import RealityKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class SolidScanRecoveryTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func mesh()->SolidScanSnapshot {
        .init(chunks:[.init(id:UUID(),transform:identity,positions:[[-0.5,0.5,-2],[-0.5,-0.5,-2],[0.5,0.5,-2]],
            normals:Array(repeating:[0,0,1],count:3),indices:[0,1,2],faceColors:[0xeadbc2],faceClassifications:[1])])
    }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("ScanRecovery-"+UUID().uuidString) }
    private func frame(time:Double=1,high:Bool=true)throws->ScanReferenceFrame {
        let width=high ? 1920:320,height=width*3/4,dw=high ? 256:80,dh=dw*3/4
        var pixels=[UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width {
            let i=(y*width+x)*4;pixels[i]=UInt8(x*255/width);pixels[i+1]=UInt8(y*255/height);pixels[i+2]=100
        } }
        let image=try XCTUnwrap(CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
            provider:CGDataProvider(data:Data(pixels) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.85] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var depth=Data((0..<(dw*dh)).flatMap { _ in [UInt8(0xd0),UInt8(0x07)] })
        depth[0]=0;depth[1]=0 // unknown remains unknown, including after transfer
        let value=ScanReferenceFrame(id:UUID(),timestamp:time,capturedAt:Date(timeIntervalSince1970:time),
            cameraTransform:identity.map(Double.init),intrinsics:[Double(width)/2,0,0,0,Double(width)/2,0,Double(width)/2,Double(height)/2,1],
            width:width,height:height,nativeWidth:1920,nativeHeight:1440,displayRotation:90,ambientColorTemperature:4800,
            jpeg:data as Data,digest:ScanReferenceFrame.hash(data as Data),depth:.init(width:dw,height:dh,millimeters:depth),textureKeyframe:high ? true:nil)
        XCTAssertTrue(value.isValid);return value
    }
    func testFullResolutionPoseDepthAndOriginalGeometrySurviveModelReopenAndRender()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let scan=mesh(),high=try frame(),reference=try frame(high:false)
        let recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:scan,references:[reference],textures:[high]))
        let url=root.appendingPathComponent("recoverable.usdz");try scan.exportUSDZ(to:url,recovery:recovery)
        let reopened=try XCTUnwrap(SolidScanRecovery.read(modelURL:url))
        XCTAssertEqual(reopened.layer,recovery.layer);XCTAssertEqual(reopened.snapshot,scan)
        XCTAssertEqual(reopened.textures.first?.fingerprint,high.fingerprint);XCTAssertEqual(reopened.references.first?.fingerprint,reference.fingerprint)
        XCTAssertEqual(reopened.textures.first?.width,1920);XCTAssertEqual(reopened.textures.first?.depth?.width,256)
        XCTAssertNil(reopened.textures.first?.depth?.meters(x:0,y:0))
        let entity=try Entity.load(contentsOf:url);XCTAssertFalse(entity.children.isEmpty)
        XCTAssertEqual(entity.visualBounds(relativeTo:nil).extents.x,1,accuracy:0.001)
    }
    func testAllSixtyFourFramesAreRetainedBeyondTwentyPortableReferences()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let sample=try frame()
        let frames=(0..<64).map { i in ScanReferenceFrame(id:UUID(),timestamp:Double(i),capturedAt:Date(timeIntervalSince1970:Double(i)),cameraTransform:sample.cameraTransform,
            intrinsics:sample.intrinsics,width:sample.width,height:sample.height,nativeWidth:1920,nativeHeight:1440,displayRotation:0,ambientColorTemperature:nil,
            jpeg:sample.jpeg,digest:sample.digest,depth:sample.depth,textureKeyframe:true) }
        let scan=mesh(),recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:scan,references:[],textures:frames))
        let model=root.appendingPathComponent("all.usdz");try scan.exportUSDZ(to:model,recovery:recovery)
        let reopened=try XCTUnwrap(SolidScanRecovery.read(modelURL:model))
        XCTAssertEqual(reopened.textures.map(\.fingerprint),frames.map(\.fingerprint))
        XCTAssertThrowsError(try SolidScanRecovery.prepare(snapshot:scan,references:[],textures:frames+[sample]))
    }
    func testInvalidOrDuplicateFramesCannotBecomeRecoverableInputAndStaleGeometryCannotBeAttached()throws {
        let scan=mesh(),photo=try frame(),root=root();defer { try? FileManager.default.removeItem(at:root) }
        var missing=photo;missing.depth=nil
        XCTAssertThrowsError(try SolidScanRecovery.prepare(snapshot:scan,references:[],textures:[missing]))
        XCTAssertThrowsError(try SolidScanRecovery.prepare(snapshot:scan,references:[photo],textures:[]))
        XCTAssertThrowsError(try SolidScanRecovery.prepare(snapshot:scan,references:[],textures:[photo,photo]))
        let recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:scan,references:[],textures:[photo]))
        XCTAssertThrowsError(try mesh().exportUSDZ(to:root.appendingPathComponent("stale.usdz"),recovery:recovery))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
    }
    func testMissingDamagedAndSwappedRecoveryAreDifferentFromLegacyAbsence()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let scan=mesh(),photo=try frame(),model=root.appendingPathComponent("model.usdz")
        try scan.exportUSDZ(to:model);XCTAssertNil(try SolidScanRecovery.read(modelURL:model))
        XCTAssertThrowsError(try SolidScanExport.reprocess(modelURL:model,directory:root.appendingPathComponent("absent")))
        let recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:scan,references:[],textures:[photo]))
        try scan.exportUSDZ(to:model,recovery:recovery)
        let original=try Data(contentsOf:model),entries=try ScanStructureArchive.read(original)
        let missing=try ScanStructureArchive.pack(entries.filter { $0.name != SolidScanRecovery.entryName })
        try missing.write(to:model);XCTAssertThrowsError(try SolidScanRecovery.read(modelURL:model))
        let swapped=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:scan,references:[],textures:[frame(time:2)]))
        try ScanStructureArchive.pack(entries.map { .init(name:$0.name,data:$0.name==SolidScanRecovery.entryName ? swapped.layer:$0.data) }).write(to:model)
        XCTAssertThrowsError(try SolidScanRecovery.read(modelURL:model)) // valid ZIP CRC, wrong root binding
        var corrupt=original
        let body=try XCTUnwrap(corrupt.range(of:recovery.layer.prefix(80)));corrupt[body.lowerBound+75] ^= 1
        try corrupt.write(to:model);XCTAssertThrowsError(try SolidScanRecovery.read(modelURL:model))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("absent").path))
    }
    @MainActor func testProductionSaveAndReprocessCreateIndependentDraftWithExactlySameRawInputs()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let scan=mesh(),photo=try frame()
        let first=try SolidScanExport.prepare(snapshot:scan,semanticJSON:nil,directory:root,textureFrames:[photo])
        let source=SceneStore(directory:root);try source.installScan(modelFile:first.modelFile,captureRepresentation:.solidMesh)
        let before=try Data(contentsOf:first.modelURL),manifest=try Data(contentsOf:root.appendingPathComponent("scene.json"))
        let second=try SolidScanExport.reprocess(modelURL:first.modelURL,directory:root)
        XCTAssertNotEqual(first.modelFile,second.modelFile)
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:first.modelURL)?.layer,try SolidScanRecovery.read(modelURL:second.modelURL)?.layer)
        XCTAssertNotNil(try SolidScanPhotoTextureReport.read(modelURL:second.modelURL))
        XCTAssertEqual(try Data(contentsOf:first.modelURL),before);XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent("scene.json")),manifest)
        second.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:second.modelURL.path));XCTAssertEqual(try Data(contentsOf:first.modelURL),before)
    }
    @MainActor func testRescanSingleAndWholeHomeTransferKeepRecoverableInputAndExistingLightIdentity()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let scan=mesh(),photo=try frame(),directory=root.appendingPathComponent("scan")
        let export=try SolidScanExport.prepare(snapshot:scan,semanticJSON:nil,directory:directory,textureFrames:[photo])
        let draft=SceneStore(directory:directory);try draft.installScan(modelFile:export.modelFile,captureRepresentation:.solidMesh)
        let originalExport=try SolidScanExport.prepare(snapshot:mesh(),semanticJSON:nil,directory:root.appendingPathComponent("original"))
        let source=SceneStore(directory:originalExport.directory);try source.installScan(modelFile:originalExport.modelFile,captureRepresentation:.solidMesh)
        source.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0)
        let id=source.document.id,points=source.document.points
        try source.replaceWithRescan(draft,expectedRevision:XCTUnwrap(source.rescanRevision))
        XCTAssertEqual(source.document.id,id);XCTAssertEqual(source.document.points.map(\.id),points.map(\.id));XCTAssertTrue(source.document.points[0].positionNeedsReview==true)
        let expected=try XCTUnwrap(SolidScanRecovery.read(modelURL:XCTUnwrap(source.modelURL))).layer
        let single=root.appendingPathComponent("single.homescene");try ScenePackage.create(document:source.document,directory:source.directory,output:single)
        let target=SceneStore(directory:root.appendingPathComponent("imported"));await target.prepareSceneInput([single])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:XCTUnwrap(target.modelURL))?.layer,expected)
        let project=WholeHomeStore(directory:root.appendingPathComponent("whole"));XCTAssertTrue(project.collect(target,name:"实景"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("whole-imported"));await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:XCTUnwrap(room.modelURL))?.layer,expected)
    }
    func testCancelledExportLeavesNoRecoveryOrStagedAssets()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let scan=mesh(),photo=try frame(),job=Task { try SolidScanExport.prepare(snapshot:scan,semanticJSON:nil,directory:root,textureFrames:[photo]) }
        job.cancel()
        do { _=try await job.value;XCTFail("Cancelled export cannot publish a model") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
    }
}

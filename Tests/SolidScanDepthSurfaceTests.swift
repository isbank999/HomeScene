import XCTest
import RealityKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class SolidScanDepthSurfaceTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("DepthSurface-"+UUID().uuidString) }
    private func wall(hole:Bool=true,transform:[Float]?=nil)->SolidScanSnapshot {
        let rects: [(Float,Float,Float,Float)] = hole ? [(-1.5,-1,-0.2,1),(0.2,-1,1.5,1),(-0.2,-1,0.2,-0.2),(-0.2,0.2,0.2,1)]:[(-1.5,-1,1.5,1)]
        var points:[[Float]]=[],indices:[UInt32]=[]
        for (x0,y0,x1,y1) in rects {
            let i=UInt32(points.count);points.append(contentsOf:[[x0,y0,-2],[x1,y0,-2],[x0,y1,-2],[x1,y1,-2]])
            indices.append(contentsOf:[i,i+1,i+2,i+1,i+3,i+2])
        }
        return .init(chunks:[.init(id:UUID(),transform:transform ?? identity,positions:points,indices:indices,faceColors:Array(repeating:0xc2a080,count:indices.count/3))])
    }
    private func frame(x:Double=0,depth:UInt16=2000,pose:[Double]?=nil)throws->ScanReferenceFrame {
        var camera=pose ?? identity.map(Double.init);if pose==nil { camera[12]=x }
        let pixels=[UInt8](repeating:180,count:320*240*4)
        let image=try XCTUnwrap(CGImage(width:320,height:240,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:320*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(pixels) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        return .init(id:UUID(),timestamp:x+10,capturedAt:Date(),cameraTransform:camera,intrinsics:[160,0,0,0,160,0,160,120,1],width:320,height:240,nativeWidth:320,nativeHeight:240,displayRotation:0,ambientColorTemperature:nil,
            jpeg:bytes as Data,digest:ScanReferenceFrame.hash(bytes as Data),depth:.init(width:96,height:72,millimeters:Data((0..<96*72).flatMap { _ in [UInt8(depth&255),UInt8(depth>>8)] })))
    }
    func testTwoTranslatedRealDepthViewsRestoreOnlyTheMissingSurfaceWithoutMovingOriginal()throws {
        let raw=wall(),copy=raw,frames=try [frame(),frame(x:0.2)]
        let plan=try XCTUnwrap(SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames))
        XCTAssertTrue(plan.matches(raw));XCTAssertEqual(plan.original,copy);XCTAssertEqual(plan.combined.chunks.first,copy.chunks.first)
        XCTAssertGreaterThan(plan.report.addedTriangles,10);XCTAssertEqual(plan.report.sourceFrames.count,2)
        for chunk in plan.additions { for p in chunk.positions {
            XCTAssertEqual(p[2],-2,accuracy:0.00001);XCTAssertLessThan(abs(p[0]),0.2);XCTAssertLessThan(abs(p[1]),0.2)
        } }
        XCTAssertEqual(raw,copy)
    }
    func testCoveredWallsSinglePoseUnknownDepthAndBackgroundBeyondDoorStayUnchanged()throws {
        let raw=wall(),first=try frame()
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:wall(hole:false),frames:[first,frame(x:0.2)]))
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:[first]))
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:[first,frame()]))
        for depth:UInt16 in [0,1000,2050,3000] {
            XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:[first,frame(x:0.2,depth:depth)]))
        }
        var tiny=try frame(x:0.2);tiny.depth = .init(width:1,height:1,millimeters:Data([0xd0,0x07]))
        XCTAssertTrue(tiny.isValid);XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:[first,tiny]))
    }
    func testUnobservedHalfOfOpeningIsNeverBridgedByNeighbouringMeasuredPixels()throws {
        var frames=try [frame(),frame(x:0.2)]
        for i in frames.indices {
            var bytes=frames[i].depth!.millimeters
            for y in 0..<72 { for x in 0..<96 {
                let worldX=frames[i].cameraTransform[12]+((Double(x)+0.5)/96-0.5)*4
                if worldX<0 { let p=(y*96+x)*2;bytes[p]=0;bytes[p+1]=0 }
            } }
            frames[i].depth = .init(width:96,height:72,millimeters:bytes)
        }
        let plan=try XCTUnwrap(SolidScanDepthReconstruction.prepare(snapshot:wall(),frames:frames))
        for chunk in plan.additions { for p in chunk.positions { XCTAssertGreaterThanOrEqual(p[0],0) } }
    }
    func testRoomRotationAndTranslationKeepMeasuredSurfaceInRoomCoordinates()throws {
        let pose:[Float]=[0,0,-1,0,0,1,0,0,1,0,0,0,3,0,1,1]
        var other=pose.map(Double.init);other[14]-=0.2
        let raw=wall(transform:pose),plan=try XCTUnwrap(SolidScanDepthReconstruction.prepare(snapshot:raw,frames:[frame(pose:pose.map(Double.init)),frame(x:0.2,pose:other)]))
        for chunk in plan.additions { for p in chunk.positions { XCTAssertEqual(p[0],1,accuracy:0.00001);XCTAssertLessThan(abs(p[2]-1),0.2) } }
        XCTAssertTrue(plan.matches(raw))
    }
    func testBudgetsAndCancellationKeepRawDataAndNeverPublishPartialExclusionIndex()async throws {
        let raw=wall(),frames=try [frame(),frame(x:0.2)]
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames,maximumChecks:0))
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames,maximumSeconds:0))
        XCTAssertNil(try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames,maximumSeconds:Double.leastNonzeroMagnitude))
        let limited=try XCTUnwrap(SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames,maximumTriangles:8))
        XCTAssertEqual(limited.report.addedTriangles,8);XCTAssertEqual(limited.original,raw)
        let cancelled=Task { ()throws->SolidScanDepthSurfaces? in
            withUnsafeCurrentTask { $0?.cancel() };return try SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames)
        }
        do { _=try await cancelled.value;XCTFail("Cancelled reconstruction must stop") } catch { XCTAssertTrue(error is CancellationError) }
    }
    func testRestoredSurfaceExportsRendersAndKeepsOriginalRecoveryInput()throws {
        let raw=wall(),frames=try [frame(),frame(x:0.2)],root=root();defer { try? FileManager.default.removeItem(at:root) }
        let plan=try XCTUnwrap(SolidScanDepthReconstruction.prepare(snapshot:raw,frames:frames))
        let recovery=try XCTUnwrap(SolidScanRecovery.prepare(snapshot:raw,references:frames,textures:[]))
        let file=root.appendingPathComponent("surface.usdz")
        try raw.exportUSDZ(to:file,recovery:recovery,depthSurfaces:plan)
        XCTAssertEqual(try SolidScanDepthSurfaceReport.read(file)?.output,plan.combined.statistics)
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:file)?.layer,recovery.layer)
        let model=try Entity.load(contentsOf:file);XCTAssertFalse(model.children.isEmpty)
        XCTAssertEqual(model.visualBounds(relativeTo:nil).extents.x,3,accuracy:0.001)
        let before=try Data(contentsOf:file)
        XCTAssertThrowsError(try wall().exportUSDZ(to:file,recovery:recovery,depthSurfaces:plan));XCTAssertEqual(try Data(contentsOf:file),before)
    }
    @MainActor func testProductionReprocessingAndBothPackagesKeepRawAndDerivedDataSeparate()async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let raw=wall(),frames=try [frame(),frame(x:0.2)]
        let exported=try SolidScanExport.prepare(snapshot:raw,semanticJSON:nil,directory:root.appendingPathComponent("source"),referenceFrames:frames)
        let store=SceneStore(directory:exported.directory);try store.installScan(modelFile:exported.modelFile,captureRepresentation:.solidMesh)
        let originalModel=try Data(contentsOf:exported.modelURL),manifest=try Data(contentsOf:store.directory.appendingPathComponent("scene.json"))
        let original=try XCTUnwrap(SolidScanRecovery.read(modelURL:exported.modelURL)),report=try XCTUnwrap(SolidScanDepthSurfaceReport.read(exported.modelURL))
        XCTAssertEqual(original.snapshot,raw);XCTAssertEqual(store.document.solidCapture?.statistics,report.output)
        let rebuilt=try SolidScanExport.reprocess(modelURL:exported.modelURL,directory:store.directory)
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:rebuilt.modelURL)?.layer,original.layer)
        XCTAssertEqual(try Data(contentsOf:exported.modelURL),originalModel);XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("scene.json")),manifest)
        rebuilt.discard()
        let file=root.appendingPathComponent("single.homescene");try ScenePackage.create(document:store.document,directory:store.directory,output:file)
        let target=SceneStore(directory:root.appendingPathComponent("imported"));await target.prepareSceneInput([file]);XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),originalModel)
        let whole=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(whole.collect(target,name:"实测"),whole.error ?? "")
        let package=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:whole.document,directory:whole.directory,output:package)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("whole-imported"));await imported.prepareProjectPackage(package);XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:XCTUnwrap(room.modelURL))?.layer,original.layer)
        XCTAssertEqual(try SolidScanDepthSurfaceReport.read(XCTUnwrap(room.modelURL))?.output,report.output)
    }
}

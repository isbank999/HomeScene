import XCTest
import RealityKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class SolidScanDepthFilterTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func raw(falseZ:Float = -1.5,pose:[Float]?=nil)->SolidScanSnapshot {
        var p:[[Float]]=[],indices:[UInt32]=[]
        // Twelve independently supported background faces protect against a
        // global registration error. The false foreground is its own chunk.
        for y in 0..<2 { for x in 0..<3 {
            let x0=Float(x)*0.6-0.9,y0=Float(y)*0.6-0.6,i=UInt32(p.count)
            p.append(contentsOf:[[x0,y0,-2],[x0+0.6,y0,-2],[x0,y0+0.6,-2],[x0+0.6,y0+0.6,-2]])
            indices.append(contentsOf:[i,i+1,i+2,i+1,i+3,i+2])
        } }
        return .init(chunks:[
            .init(id:UUID(),transform:pose ?? identity,positions:p,normals:Array(repeating:[0,0,1],count:p.count),indices:indices,faceColors:Array(repeating:0xaaaabb,count:12),faceClassifications:Array(repeating:1,count:12)),
            .init(id:UUID(),transform:pose ?? identity,positions:[[-0.12,-0.12,falseZ],[0.12,-0.12,falseZ],[0,0.12,falseZ]],indices:[0,1,2],faceColors:[0x776655],faceClassifications:[0])])
    }
    private func frame(x:Double=0,depth:UInt16=2000,pose:[Double]?=nil)throws->ScanReferenceFrame {
        var camera=pose ?? identity.map(Double.init);if pose==nil { camera[12]=x }
        let data=Data(repeating:160,count:320*240*4),provider=try XCTUnwrap(CGDataProvider(data:data as CFData))
        let image=try XCTUnwrap(CGImage(width:320,height:240,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:1280,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        return .init(id:UUID(),timestamp:10+x,capturedAt:Date(),cameraTransform:camera,intrinsics:[160,0,0,0,160,0,160,120,1],width:320,height:240,nativeWidth:320,nativeHeight:240,displayRotation:0,ambientColorTemperature:nil,
            jpeg:bytes as Data,digest:ScanReferenceFrame.hash(bytes as Data),depth:.init(width:96,height:72,millimeters:Data((0..<6912).flatMap { _ in [UInt8(depth&255),UInt8(depth>>8)] })))
    }
    func testTwoTranslatedViewsRemoveOnlyContradictedFaceAndKeepRawNormalsLabelsAndColours()throws {
        let original=raw(),copy=original,plan=try XCTUnwrap(SolidScanDepthFiltering.prepare(snapshot:original,frames:[frame(),frame(x:0.2)]))
        XCTAssertEqual(plan.report.removedTriangles,1);XCTAssertEqual(plan.report.sourceFrames.count,2)
        XCTAssertEqual(plan.filtered.chunks,[original.chunks[0]]);XCTAssertTrue(plan.matches(original))
        XCTAssertEqual(original,copy);XCTAssertEqual(plan.original,try original.validated())
        XCTAssertFalse(plan.matches(raw())) // Identical-looking geometry with different anchor identity.
    }
    func testSinglePoseOcclusionUnknownDepthAndSmallDisagreementNeverDelete()throws {
        let original=raw(),first=try frame()
        for frames in [[first],[first,try frame()],[first,try frame(x:0.1)],
                       [first,try frame(x:0.2,depth:0)],[first,try frame(x:0.2,depth:1000)],
                       [first,try frame(x:0.2,depth:1550)]] {
            XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:frames))
        }
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:raw(falseZ:-2),frames:[first,frame(x:0.2)]))
    }
    func testThirdViewSupportVetoIncludesOnlyOneMeasuredPixelWithUnknownNeighbours()throws {
        let original=raw(),first=try frame(),second=try frame(x:0.2)
        var witness=try frame(x:-0.2,depth:0)
        // Project the false triangle centroid into the third frame, recording
        // only its centre. It still protects the face despite unknown neighbours.
        let p=SIMD3<Double>(0,-0.04,-1.5),inverse=ScanPhotoProjection.matrix(witness.cameraTransform)!.inverse
        let uv=try XCTUnwrap(ScanPhotoProjection.project(p,inverseCamera:inverse,frame:witness))
        let index=(Int(uv.y*72)*96+Int(uv.x*96))*2
        var bytes=witness.depth!.millimeters;bytes[index]=0xdc;bytes[index+1]=0x05
        witness.depth = .init(width:96,height:72,millimeters:bytes)
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[first,second,witness]))
        // Input ordering cannot hide a protecting view behind two witnesses.
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[witness,first,second]))
    }
    func testUnknownInteriorAndKnownForegroundDepthEdgeCannotSupplyContradiction()throws {
        let original=raw(),first=try frame()
        for mm:UInt16 in [0,1000] {
            var second=try frame(x:0.2),bytes=second.depth!.millimeters
            let uv=try XCTUnwrap(ScanPhotoProjection.project(SIMD3(0.0,-0.04,-1.5),inverseCamera:ScanPhotoProjection.matrix(second.cameraTransform)!.inverse,frame:second))
            let index=(Int(uv.y*72)*96+Int(uv.x*96))*2
            bytes[index]=UInt8(mm&255);bytes[index+1]=UInt8(mm>>8)
            second.depth = .init(width:96,height:72,millimeters:bytes)
            XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[first,second]))
        }
    }
    func testMeasuredIslandAndUnknownInteriorBetweenSevenSamplesProtectLargeTriangle()throws {
        var chunks=raw().chunks;let old=chunks[1]
        chunks[1] = .init(id:old.id,transform:old.transform,positions:[[-0.65,-0.65,-1.5],[0.65,-0.65,-1.5],[0,0.65,-1.5]],indices:old.indices,faceColors:old.faceColors)
        let original=SolidScanSnapshot(chunks:chunks),first=try frame(),second=try frame(x:0.2)
        XCTAssertNotNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[first,second]))
        let island=SIMD3<Double>(0.18,-0.3,-1.5)
        var third=try frame(x:-0.2,depth:0),bytes=third.depth!.millimeters
        let uv=try XCTUnwrap(ScanPhotoProjection.project(island,inverseCamera:ScanPhotoProjection.matrix(third.cameraTransform)!.inverse,frame:third))
        let index=(Int(uv.y*72)*96+Int(uv.x*96))*2
        bytes[index]=0xdc;bytes[index+1]=0x05;third.depth = .init(width:96,height:72,millimeters:bytes)
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[first,second,third]))
        var unknown=second;bytes=unknown.depth!.millimeters
        let uv2=try XCTUnwrap(ScanPhotoProjection.project(island,inverseCamera:ScanPhotoProjection.matrix(unknown.cameraTransform)!.inverse,frame:unknown))
        let i2=(Int(uv2.y*72)*96+Int(uv2.x*96))*2
        bytes[i2]=0;bytes[i2+1]=0;unknown.depth = .init(width:96,height:72,millimeters:bytes)
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:[first,unknown]))
    }
    func testRoomTransformAndGlobalMismatchSafeguard()throws {
        let pose:[Float]=[0,0,-1,0,0,1,0,0,1,0,0,0,3,0,1,1]
        var other=pose.map(Double.init);other[14]-=0.2
        let original=raw(pose:pose),plan=try XCTUnwrap(SolidScanDepthFiltering.prepare(snapshot:original,frames:[frame(pose:pose.map(Double.init)),frame(pose:other)]))
        XCTAssertEqual(plan.filtered.chunks,[original.chunks[0]])
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:raw(),frames:[frame(depth:3000),frame(x:0.2,depth:3000)]))
    }
    func testIncompleteBudgetsAndCancellationKeepEntireOriginal()async throws {
        let original=raw(),frames=try [frame(),frame(x:0.2)]
        for checks in [0,1,30] { XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:frames,maximumChecks:checks)) }
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:frames,maximumSeconds:0))
        XCTAssertNil(try SolidScanDepthFiltering.prepare(snapshot:original,frames:frames,maximumSeconds:Double.leastNonzeroMagnitude))
        let task=Task { ()throws->SolidScanDepthFilter? in
            withUnsafeCurrentTask { $0?.cancel() };return try SolidScanDepthFiltering.prepare(snapshot:original,frames:frames)
        }
        do { _=try await task.value;XCTFail("Cancelled") } catch is CancellationError { }
    }
    func testProductionExportReprocessKeepsRawRecoveryAndValidatesDerivedStatistics()async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("DepthFilter-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let original=raw(),frames=try [frame(),frame(x:0.2)]
        let output=try SolidScanExport.prepare(snapshot:original,semanticJSON:nil,directory:directory,referenceFrames:frames)
        let filter=try XCTUnwrap(SolidScanDepthFilterReport.read(output.modelURL))
        XCTAssertEqual(filter.removedTriangles,1);XCTAssertEqual(filter.original,original.statistics)
        let recovery=try XCTUnwrap(SolidScanRecovery.read(modelURL:output.modelURL))
        XCTAssertTrue(recovery.matches(try original.validated()));XCTAssertEqual(recovery.references.map(\.fingerprint),frames.map(\.fingerprint))
        let model=try Entity.load(contentsOf:output.modelURL);XCTAssertFalse(model.children.isEmpty)
        let bytes=try Data(contentsOf:output.modelURL),before=try Data(contentsOf:output.scanURL)
        let rerun=try SolidScanExport.reprocess(modelURL:output.modelURL,directory:directory.appendingPathComponent("rerun"))
        XCTAssertEqual(try SolidScanDepthFilterReport.read(rerun.modelURL)?.removedTriangles,1)
        XCTAssertEqual(try Data(contentsOf:output.modelURL),bytes);XCTAssertEqual(try Data(contentsOf:output.scanURL),before)
        // A sidecar claiming the unfiltered count must fail closed.
        try JSONEncoder().encode(SolidScanSidecar(statistics:original.statistics)).write(to:output.scanURL)
        XCTAssertThrowsError(try SolidScanExport.reprocess(modelURL:output.modelURL,directory:directory.appendingPathComponent("bad")))
    }
    @MainActor func testFilteredGeometryAndDepthAdditionsRoundTripBothPackages()async throws {
        var positions:[[Float]]=[],indices:[UInt32]=[]
        let rects:[(Float,Float,Float,Float)]=[(-1.5,-1,-0.2,1),(0.2,-1,1.5,1),(-0.2,-1,0.2,-0.2),(-0.2,0.2,0.2,1)]
        for (x0,y0,x1,y1) in rects {
            let i=UInt32(positions.count);positions.append(contentsOf:[[x0,y0,-2],[x1,y0,-2],[x0,y1,-2],[x1,y1,-2]])
            indices.append(contentsOf:[i,i+1,i+2,i+1,i+3,i+2])
        }
        let original=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:identity,positions:positions,indices:indices),raw().chunks[1]])
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("FilterPackages-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let output=try SolidScanExport.prepare(snapshot:original,semanticJSON:nil,directory:directory.appendingPathComponent("source"),referenceFrames:[frame(),frame(x:0.2)])
        let filter=try XCTUnwrap(SolidScanDepthFilterReport.read(output.modelURL)),additions=try XCTUnwrap(SolidScanDepthSurfaceReport.read(output.modelURL))
        XCTAssertEqual(filter.original,original.statistics);XCTAssertEqual(filter.removedTriangles,1);XCTAssertEqual(filter.output,additions.original)
        let source=SceneStore(directory:output.directory);try source.installScan(modelFile:output.modelFile,captureRepresentation:.solidMesh)
        XCTAssertEqual(source.document.solidCapture?.statistics,additions.output)
        let model=try Data(contentsOf:output.modelURL),manifest=try Data(contentsOf:source.directory.appendingPathComponent("scene.json"))
        let rerun=try SolidScanExport.reprocess(modelURL:output.modelURL,directory:directory.appendingPathComponent("rerun"))
        XCTAssertEqual(try SolidScanDepthFilterReport.read(rerun.modelURL)?.original,original.statistics)
        XCTAssertEqual(try Data(contentsOf:source.directory.appendingPathComponent("scene.json")),manifest)
        let file=directory.appendingPathComponent("single.homescene");try ScenePackage.create(document:source.document,directory:source.directory,output:file)
        let target=SceneStore(directory:directory.appendingPathComponent("imported"));await target.prepareSceneInput([file]);XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),model)
        let whole=WholeHomeStore(directory:directory.appendingPathComponent("project"));XCTAssertTrue(whole.collect(target,name:"实测"),whole.error ?? "")
        let package=directory.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:whole.document,directory:whole.directory,output:package)
        let imported=WholeHomeStore(directory:directory.appendingPathComponent("whole-imported"));await imported.prepareProjectPackage(package)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(room.modelURL)),model)
        XCTAssertEqual(try SolidScanRecovery.read(modelURL:XCTUnwrap(room.modelURL))?.snapshot,try original.validated())
        XCTAssertEqual(try SolidScanDepthFilterReport.read(XCTUnwrap(room.modelURL))?.output,filter.output)
    }
    func testExportRejectsForeignMaskWithoutReplacingDestination()throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("DepthMask-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let original=raw(),frames=try [frame(),frame(x:0.2)],plan=try XCTUnwrap(SolidScanDepthFiltering.prepare(snapshot:original,frames:frames))
        let file=directory.appendingPathComponent("kept.usdz");try original.exportUSDZ(to:file)
        let before=try Data(contentsOf:file)
        XCTAssertThrowsError(try raw().exportUSDZ(to:file,depthFilter:plan));XCTAssertEqual(try Data(contentsOf:file),before)
    }
}

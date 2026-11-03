import XCTest
import CoreGraphics
import CoreVideo
import ImageIO
import UniformTypeIdentifiers

final class SolidScanPhotoEvidenceTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func depth(_ meters:Double=2)->ScanReferenceDepth {
        let value=UInt16((meters*1000).rounded())
        return ScanReferenceDepth(width:96,height:72,millimeters:Data((0..<(96*72)).flatMap { _ in [UInt8(value&255),UInt8(value>>8)] }))
    }
    private func frame(_ time:Double,x:Double=0,yaw:Double=0,rgb:UInt32=0x765742,meters:Double?=2,rotation:Int=0)throws->ScanReferenceFrame {
        let context=try XCTUnwrap(CGContext(data:nil,width:128,height:96,bitsPerComponent:8,bytesPerRow:128*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255,alpha:1)
        context.fill(CGRect(x:0,y:0,width:128,height:96))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var pose=identity;pose[12]=x;pose[0]=cos(yaw);pose[2] = -sin(yaw);pose[8]=sin(yaw);pose[10]=cos(yaw)
        return ScanReferenceFrame(id:UUID(),timestamp:time,capturedAt:Date(timeIntervalSince1970:time),cameraTransform:pose,intrinsics:[80,0,0,0,80,0,64,48,1],width:128,height:96,nativeWidth:128,nativeHeight:96,displayRotation:rotation,ambientColorTemperature:nil,jpeg:data as Data,digest:ScanReferenceFrame.hash(data as Data),depth:meters.map(depth))
    }
    /// Dense measured front patch; same camera-plane depth at both test positions.
    /// This is deliberately synthetic, not a claim of real sensor accuracy.
    private func fixture()throws->(SolidScanSnapshot,SceneObjectCatalog) {
        var transform=identity;transform[14] = -2
        let object=SceneObject(id:UUID(),kind:.furniture,category:"table",dimensions:[2,1.5,0.2],transform:transform)
        var wallTransform=identity;wallTransform[14] = -4
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],transform:wallTransform)
        let catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:String(repeating:"1",count:64),scanDigest:String(repeating:"2",count:64),objects:[object,wall])
        var points:[[Float]]=[],indices:[UInt32]=[]
        for y in 0...16 { for x in 0...16 { points.append([Float(x)/8-1,Float(y)*1.5/16-0.75,0]) } }
        for y in 0..<16 { for x in 0..<16 {
            let a=UInt32(y*17+x),b=a+1,c=a+17,d=c+1
            indices += [a,b,d,a,d,c]
        } }
        let chunk=SolidMeshChunk(id:UUID(),transform:transform.map(Float.init),positions:points,indices:indices,faceColors:Array(repeating:0x765742,count:indices.count/3))
        return (try SolidScanSnapshot(chunks:[chunk]).validated(),catalog)
    }
    private func match(_ frames:[ScanReferenceFrame],budget:Int=200_000)throws->SolidScanObjectPartition {
        let value=try fixture(),base=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:value.0,catalog:value.1))
        return try SolidScanPhotoMatcher.enrich(snapshot:value.0,partition:base,catalog:value.1,frames:frames,maximumProjectionChecks:budget)
    }
    func testDepthSupportedDifferentPositionsProduceAutomaticCropsAndMeasuredColorConsensus()throws {
        let frames=try [frame(0),frame(2,x:0.7)]
        let plan=try match(frames),record=try XCTUnwrap(plan.evidence.objects[0].photoEvidence)
        XCTAssertEqual(record.views.count,2);XCTAssertTrue(record.isValid)
        XCTAssertNotNil(record.consistentRGB)
        for view in record.views {
            XCTAssertGreaterThanOrEqual(view.sampleCount,12)
            XCTAssertEqual(view.frameFingerprint,frames.first { $0.id==view.frameID }?.fingerprint)
            XCTAssertLessThan(view.crop[2],1);XCTAssertLessThan(view.crop[3],1)
        }
    }
    func testTurningInPlaceAndRepeatedNearbyAnglesAreNotCountedAsMultipleObjectViews()throws {
        let plan=try match([frame(0),frame(2,yaw:0.01),frame(4,x:0.03)])
        let record=try XCTUnwrap(plan.evidence.objects[0].photoEvidence)
        XCTAssertEqual(record.views.count,1);XCTAssertNil(record.consistentRGB)
    }
    func testForegroundOcclusionMissingDepthAndInvalidDepthLeaveBaseGeometryUnchanged()throws {
        for frames in [try [frame(0,meters:1),frame(2,x:0.7,meters:1)],try [frame(0,meters:nil),frame(2,x:0.7,meters:nil)]] {
            let result=try match(frames)
            XCTAssertNil(result.evidence.objects[0].photoEvidence)
            XCTAssertEqual(result.evidence.assignedTriangleCount,512)
        }
        let invalid=ScanReferenceDepth(width:96,height:72,millimeters:Data(count:1))
        XCTAssertFalse(invalid.isValid);XCTAssertFalse(invalid.supports(u:0.5,v:0.5,depth:2))
        XCTAssertFalse(depth().supports(u:.nan,v:0.5,depth:2))
        XCTAssertFalse(depth().supports(u:1,v:0.5,depth:2))
        var hole=depth();var bytes=hole.millimeters
        let offset=(36*96+48)*2;bytes[offset]=0;bytes[offset+1]=0
        hole=ScanReferenceDepth(width:96,height:72,millimeters:bytes)
        XCTAssertFalse(hole.supports(u:0.5,v:0.5,depth:2))
    }
    func testConflictingPhotoColoursNeverUnifyOrRepaintTheScan()throws {
        let result=try match([frame(0,rgb:0xBB3333),frame(2,x:0.7,rgb:0x3377BB)])
        let evidence=try XCTUnwrap(result.evidence.objects[0].photoEvidence)
        XCTAssertEqual(evidence.views.count,2);XCTAssertNil(evidence.consistentRGB)
        XCTAssertEqual(result.evidence.objects[0].dominantRGB,0x765742)
    }
    func testSpatialDepthMaskExcludesRedForegroundFromTheBrownObjectReference()throws {
        let original=try frame(0)
        let context=try XCTUnwrap(CGContext(data:nil,width:128,height:96,bitsPerComponent:8,bytesPerRow:128*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red:118.0/255,green:87.0/255,blue:66.0/255,alpha:1)
        context.fill(CGRect(x:0,y:0,width:128,height:96))
        context.setFillColor(red:0.8,green:0.1,blue:0.1,alpha:1)
        context.fill(CGRect(x:0,y:0,width:64,height:96))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var pixels=Data(count:96*72*2)
        for y in 0..<72 { for x in 0..<96 {
            let mm:UInt16=x<48 ? 1000:2000,offset=(y*96+x)*2
            pixels[offset]=UInt8(mm&255);pixels[offset+1]=UInt8(mm>>8)
        } }
        let image=ScanReferenceFrame(id:original.id,timestamp:original.timestamp,capturedAt:original.capturedAt,cameraTransform:original.cameraTransform,intrinsics:original.intrinsics,width:128,height:96,nativeWidth:128,nativeHeight:96,displayRotation:90,ambientColorTemperature:nil,jpeg:data as Data,digest:ScanReferenceFrame.hash(data as Data),depth:ScanReferenceDepth(width:96,height:72,millimeters:pixels))
        let result=try match([image]),reference=try XCTUnwrap(result.evidence.objects[0].photoEvidence?.views.first)
        XCTAssertTrue(SolidObjectPhotoEvidence.similar(reference.dominantRGB,0x765742))
        XCTAssertGreaterThan(reference.crop[0],0.48)
        XCTAssertLessThan(reference.crop[2],0.5)
    }
    func testRawSensorProjectionDoesNotApplyDisplayRotation()throws {
        let a=try match([frame(0),frame(2,x:0.7)])
        let b=try match([frame(0,rotation:90),frame(2,x:0.7,rotation:270)])
        XCTAssertEqual(a.evidence.objects[0].photoEvidence?.views.map(\.sampleCount).sorted(),b.evidence.objects[0].photoEvidence?.views.map(\.sampleCount).sorted())
        XCTAssertEqual(a.evidence.objects[0].photoEvidence?.consistentRGB,b.evidence.objects[0].photoEvidence?.consistentRGB)
    }
    func testBudgetAndCancellationDoNotPublishPartialReferenceResults()async throws {
        let result=try match([frame(0),frame(2,x:0.7)],budget:1)
        XCTAssertNil(result.evidence.objects[0].photoEvidence)
        let value=try fixture(),base=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:value.0,catalog:value.1)),frames=try [frame(0)]
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanPhotoMatcher.enrich(snapshot:value.0,partition:base,catalog:value.1,frames:frames);return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    func testDepthEncoderScalesSensorGridAndRejectsLowConfidenceOrNonFinitePixels()throws {
        func buffer(_ format:OSType)throws->CVPixelBuffer {
            var value:CVPixelBuffer?;XCTAssertEqual(CVPixelBufferCreate(nil,128,96,format,nil,&value),kCVReturnSuccess)
            return try XCTUnwrap(value)
        }
        let sensor=try buffer(kCVPixelFormatType_DepthFloat32),quality=try buffer(kCVPixelFormatType_OneComponent8)
        CVPixelBufferLockBaseAddress(sensor,[]);CVPixelBufferLockBaseAddress(quality,[])
        for y in 0..<96 { for x in 0..<128 {
            CVPixelBufferGetBaseAddress(sensor)!.advanced(by:y*CVPixelBufferGetBytesPerRow(sensor)+x*4).storeBytes(of:Float(2),as:Float.self)
            CVPixelBufferGetBaseAddress(quality)!.advanced(by:y*CVPixelBufferGetBytesPerRow(quality)+x).storeBytes(of:UInt8(2),as:UInt8.self)
        } }
        CVPixelBufferUnlockBaseAddress(sensor,[]);CVPixelBufferUnlockBaseAddress(quality,[])
        let record=try XCTUnwrap(ScanFrameEncoder.referenceDepth(depth:sensor,confidence:quality))
        XCTAssertEqual(record.width,96);XCTAssertEqual(record.height,72);XCTAssertEqual(record.meters(x:48,y:36),2)
        CVPixelBufferLockBaseAddress(quality,[])
        memset(CVPixelBufferGetBaseAddress(quality),1,CVPixelBufferGetBytesPerRow(quality)*96)
        CVPixelBufferUnlockBaseAddress(quality,[])
        XCTAssertNil(ScanFrameEncoder.referenceDepth(depth:sensor,confidence:quality))
        XCTAssertNil(ScanFrameEncoder.referenceDepth(depth:sensor,confidence:nil))
        CVPixelBufferLockBaseAddress(sensor,[]);CVPixelBufferLockBaseAddress(quality,[])
        for y in 0..<96 { for x in 0..<128 {
            CVPixelBufferGetBaseAddress(sensor)!.advanced(by:y*CVPixelBufferGetBytesPerRow(sensor)+x*4).storeBytes(of:Float.nan,as:Float.self)
        } }
        memset(CVPixelBufferGetBaseAddress(quality),2,CVPixelBufferGetBytesPerRow(quality)*96)
        CVPixelBufferUnlockBaseAddress(sensor,[]);CVPixelBufferUnlockBaseAddress(quality,[])
        XCTAssertNil(ScanFrameEncoder.referenceDepth(depth:sensor,confidence:quality))
    }
    @MainActor func testExportReopenSingleAndWholePackagesKeepDepthReferencesAndSourceColors()async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("SolidPhoto-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try fixture(),frames=try [frame(0),frame(2,x:0.7)]
        var json:[String:Any]=["walls":[],"objects":[],"doors":[],"windows":[],"openings":[]]
        for object in source.1.objects {
            let key=object.kind == .wall ? "walls":"objects"
            var list=json[key] as! [[String:Any]]
            list.append(["identifier":object.id.uuidString,"category":[object.category:[:]],"dimensions":object.dimensions,"transform":object.transform]);json[key]=list
        }
        let semantic=try JSONSerialization.data(withJSONObject:json,options:.sortedKeys)
        let staged=try SolidScanExport.prepare(snapshot:source.0,semanticJSON:semantic,directory:root.appendingPathComponent("source"),referenceFrames:frames)
        let store=SceneStore(directory:staged.directory)
        try store.installScan(modelFile:staged.modelFile,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:frames),captureRepresentation:.solidMesh)
        let report=try XCTUnwrap(SolidScanObjectEvidence.read(modelURL:staged.modelURL,catalog:XCTUnwrap(store.document.catalog)))
        let evidence=try XCTUnwrap(report.objects.first?.photoEvidence)
        XCTAssertEqual(evidence.views.count,2)
        let view=try XCTUnwrap(evidence.views.first)
        XCTAssertNotNil(view.frame(in:store.document))
        var changed=store.document;changed.scanCapture?.frames[0].depth=nil
        let first=try XCTUnwrap(evidence.views.first { $0.frameID==frames[0].id })
        XCTAssertNil(first.frame(in:changed))
        var wrong=store.document;wrong.scanCapture?.roomSceneID=UUID();XCTAssertNil(view.frame(in:wrong))
        let package=root.appendingPathComponent("single.homescene")
        try ScenePackage.create(document:store.document,directory:store.directory,output:package)
        let target=SceneStore(directory:root.appendingPathComponent("target"));await target.prepareSceneInput([package])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(target.document.scanCapture?.frames.map(\.depth),frames.map(\.depth))
        XCTAssertNotNil(view.frame(in:target.document))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(store,name:"多视角合成验证"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("imported"));await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=try XCTUnwrap(imported.document.rooms.first),reopened=SceneStore(directory:imported.roomDirectory(room))
        XCTAssertEqual(reopened.document.scanCapture?.frames.map(\.depth),frames.map(\.depth))
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:XCTUnwrap(reopened.modelURL),catalog:XCTUnwrap(reopened.document.catalog)),report)
        XCTAssertNotNil(view.frame(in:reopened.document))
        XCTAssertEqual(try Data(contentsOf:staged.scanURL),semantic)
        let raw=root.appendingPathComponent("raw.usdz");try source.0.exportUSDZ(to:raw)
        let a=try ScanStructureArchive.read(Data(contentsOf:raw)),b=try ScanStructureArchive.read(Data(contentsOf:staged.modelURL))
        XCTAssertEqual(a.first { $0.name=="colours.png" }?.data,b.first { $0.name=="colours.png" }?.data)
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_PHOTO_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            let fixture=WholeHomeStore(directory:URL(fileURLWithPath:path));XCTAssertTrue(fixture.collect(store,name:"合成多视角参考"),fixture.error ?? "")
        }
    }
    func testLegacyFramesRemainValidAndMalformedEvidenceOrSensorAspectIsRejected()throws {
        let legacy=try frame(0,meters:nil)
        let bytes=try JSONEncoder().encode(legacy)
        XCTAssertNil(try JSONDecoder().decode(ScanReferenceFrame.self,from:bytes).depth)
        XCTAssertTrue(legacy.isValid)
        var invalid=legacy;invalid.depth=ScanReferenceDepth(width:96,height:1,millimeters:Data(count:192))
        XCTAssertFalse(invalid.isValid)
        let bad=SolidObjectPhotoView(frameID:UUID(),frameFingerprint:String(repeating:"1",count:64),crop:[0.5,0.5,0.6,0.6],sampleCount:12,dominantRGB:0x765742)
        XCTAssertFalse(bad.isValid)
        XCTAssertFalse(SolidObjectPhotoEvidence(version:1,views:[bad],consistentRGB:0x765742).isValid)
    }
}

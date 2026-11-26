import XCTest
import CoreGraphics
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
final class ScanAppearanceCaptureTests:XCTestCase {
 private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
 private func frame(_ time:Double,x:Double=0) throws -> ScanReferenceFrame {
  let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
  let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
  CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
  let data=bytes as Data;var transform=identity;transform[12]=x
  return ScanReferenceFrame(id:UUID(),timestamp:time,capturedAt:Date(),cameraTransform:transform,intrinsics:[6,0,0,0,6,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:90,ambientColorTemperature:nil,jpeg:data,digest:ScanReferenceFrame.hash(data))
 }
 func testLevelingUsesWorldUpAndDisplayRotationWithoutChangingSource() throws {
  let original=try frame(0)
  func candidate(_ rotation:Int,_ x:Double,_ y:Double) throws -> ScanReferenceFrame {
   var json=try JSONSerialization.jsonObject(with:JSONEncoder().encode(original)) as! [String:Any]
   var pose=identity;pose[1]=x;pose[5]=y
   json["cameraTransform"]=pose;json["displayRotation"]=rotation
   return try JSONDecoder().decode(ScanReferenceFrame.self,from:JSONSerialization.data(withJSONObject:json))
  }
  for (rotation,x,y) in [(0,0.0,1.0),(90,-1.0,0.0),(180,0.0,-1.0),(270,1.0,0.0)] {
   XCTAssertEqual(try XCTUnwrap(candidate(rotation,x,y).levelingDegrees),0,accuracy:0.0001)
  }
  XCTAssertEqual(try XCTUnwrap(candidate(0,sin(Double.pi/6),cos(Double.pi/6)).levelingDegrees),-30,accuracy:0.0001)
  XCTAssertEqual(try XCTUnwrap(candidate(0,-sin(Double.pi/6),cos(Double.pi/6)).levelingDegrees),30,accuracy:0.0001)
  XCTAssertNil(try candidate(0,0,0).levelingDegrees)
  XCTAssertEqual(original.jpeg,try candidate(90,-1,0).jpeg)
 }
 func testQualitySeparatesWarningsFromAccuracyAndIgnoresMissingDistance() {
  var quality=ScanQualityObservations()
  quality.observe(tracking:true,roll:0,distance:nil)
  quality.observe(tracking:false,roll:16,distance:0.3)
  quality.observe(tracking:true,roll:-20,distance:4)
  quality.observe(tracking:true,roll:nil,distance:.nan)
  XCTAssertEqual(quality.samples,4);XCTAssertEqual(quality.unstable,1)
  XCTAssertEqual(quality.tilted,2);XCTAssertEqual(quality.distanceWarnings,2)
  XCTAssertTrue(quality.summary.contains("不代表尺寸精度合格"))
 }
 func testSamplerRequiresSpacingMovementOrMaximumGap() throws {
  var buffer=ScanReferenceBuffer();XCTAssertTrue(buffer.shouldSample(timestamp:0,transform:identity))
  buffer.append(try frame(0))
  var moved=identity;moved[12]=1
  XCTAssertFalse(buffer.shouldSample(timestamp:1,transform:moved))
  XCTAssertFalse(buffer.shouldSample(timestamp:2,transform:identity))
  XCTAssertTrue(buffer.shouldSample(timestamp:2,transform:moved))
  XCTAssertTrue(buffer.shouldSample(timestamp:8,transform:identity))
  XCTAssertFalse(buffer.shouldSample(timestamp:.nan,transform:moved))
  var rotated=identity;rotated[8]=sin(0.5);rotated[10]=cos(0.5);rotated[0]=cos(0.5);rotated[2] = -sin(0.5)
  XCTAssertTrue(buffer.shouldSample(timestamp:2,transform:rotated))
 }
 func testBufferThinsOverTimeAndPreservesFirstAndLatest() throws {
  var buffer=ScanReferenceBuffer()
  for i in 0...40 { buffer.append(try frame(Double(i*2),x:Double(i))) }
  XCTAssertEqual(buffer.frames.count,20);XCTAssertEqual(buffer.frames.first?.timestamp,0);XCTAssertEqual(buffer.frames.last?.timestamp,80)
  XCTAssertTrue(zip(buffer.frames,buffer.frames.dropFirst()).allSatisfy { pair in pair.0.timestamp < pair.1.timestamp })
 }
 func testInvalidDigestAndPoseDoNotEnterBuffer() throws {
  let good=try frame(0)
  var json=try JSONSerialization.jsonObject(with:JSONEncoder().encode(good)) as! [String:Any]
  json["digest"]=String(repeating:"0",count:64)
  let invalid=try JSONDecoder().decode(ScanReferenceFrame.self,from:JSONSerialization.data(withJSONObject:json))
  XCTAssertFalse(invalid.isValid);var buffer=ScanReferenceBuffer();buffer.append(invalid);XCTAssertTrue(buffer.frames.isEmpty)
  json["digest"]=good.digest;var pose=identity;pose[15]=0;json["cameraTransform"]=pose
  XCTAssertFalse(try JSONDecoder().decode(ScanReferenceFrame.self,from:JSONSerialization.data(withJSONObject:json)).isValid)
 }
 @MainActor func testScanCommitAndThreeFileImportKeepCaptureBoundToRoom() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("source"))
  let source=SceneStore(directory:root.appendingPathComponent("source"))
  let capture=ScanAppearanceCapture(sessionID:UUID(),frames:[try frame(0),try frame(2,x:1)])
  try source.installScan(modelFile:source.document.modelFile,geometry:source.document.geometry,scanCapture:capture)
  XCTAssertTrue(source.document.scanCapture?.isValid == true)
  XCTAssertEqual(source.document.scanCapture?.roomSceneID,source.document.id)
  XCTAssertEqual(source.document.scanCapture?.scanDigest,source.document.assets?.scan)
  let target=SceneStore(directory:root.appendingPathComponent("target"));target.prepareImport(source.exportFiles)
  XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)))
  XCTAssertEqual(target.document.scanCapture?.frames.count,2)
  XCTAssertEqual(target.document.scanCapture?.frames[0].jpeg,capture.frames[0].jpeg)
  var wrong=target.document;wrong.scanCapture?.roomSceneID=UUID();XCTAssertThrowsError(try wrong.validated())
 }
 func testEncoderResizesPixelsAndIntrinsicsTogether() throws {
  var pixel:CVPixelBuffer?
  XCTAssertEqual(CVPixelBufferCreate(nil,1920,1440,kCVPixelFormatType_32BGRA,[kCVPixelBufferCGImageCompatibilityKey:true,kCVPixelBufferCGBitmapContextCompatibilityKey:true] as CFDictionary,&pixel),kCVReturnSuccess)
  let buffer=try XCTUnwrap(pixel);CVPixelBufferLockBaseAddress(buffer,[])
  memset(CVPixelBufferGetBaseAddress(buffer),128,CVPixelBufferGetBytesPerRow(buffer)*1440);CVPixelBufferUnlockBaseAddress(buffer,[])
  let encoded=try XCTUnwrap(ScanFrameEncoder.encode(ScanFrameInput(buffer:buffer,timestamp:1,transform:identity,intrinsics:[900,0,0,0,900,0,960,720,1],rotation:90,temperature:0)))
  XCTAssertTrue(encoded.isValid);XCTAssertEqual(encoded.width,1280);XCTAssertEqual(encoded.height,960)
  XCTAssertEqual(encoded.intrinsics[0],600,accuracy:0.001);XCTAssertEqual(encoded.intrinsics[6],640,accuracy:0.001)
  XCTAssertLessThanOrEqual(encoded.jpeg.count,100_000);XCTAssertNil(encoded.ambientColorTemperature)
 }
 func testHighDetailEncoderKeepsCameraResolutionAndFullSensorDepthSeparateFromReferences() throws {
  func pixel(_ width:Int,_ height:Int,_ format:OSType)throws->CVPixelBuffer {
   var result:CVPixelBuffer?;XCTAssertEqual(CVPixelBufferCreate(nil,width,height,format,nil,&result),kCVReturnSuccess);return try XCTUnwrap(result)
  }
  let rgb=try pixel(1920,1440,kCVPixelFormatType_32BGRA),depth=try pixel(256,192,kCVPixelFormatType_DepthFloat32),confidence=try pixel(256,192,kCVPixelFormatType_OneComponent8)
  CVPixelBufferLockBaseAddress(rgb,[]);memset(CVPixelBufferGetBaseAddress(rgb),128,CVPixelBufferGetBytesPerRow(rgb)*1440);CVPixelBufferUnlockBaseAddress(rgb,[])
  CVPixelBufferLockBaseAddress(depth,[]);CVPixelBufferLockBaseAddress(confidence,[])
  for y in 0..<192 { for x in 0..<256 {
   CVPixelBufferGetBaseAddress(depth)!.advanced(by:y*CVPixelBufferGetBytesPerRow(depth)+x*4).storeBytes(of:Float(2),as:Float.self)
  } }
  memset(CVPixelBufferGetBaseAddress(confidence),2,CVPixelBufferGetBytesPerRow(confidence)*192)
  CVPixelBufferUnlockBaseAddress(depth,[]);CVPixelBufferUnlockBaseAddress(confidence,[])
  let input=ScanFrameInput(buffer:rgb,timestamp:1,transform:identity,intrinsics:[900,0,0,0,900,0,960,720,1],rotation:90,temperature:nil,depth:depth,confidence:confidence)
  let detail=try XCTUnwrap(ScanFrameEncoder.encode(input,textureDetail:true)),reference=try XCTUnwrap(ScanFrameEncoder.encode(input))
  XCTAssertTrue(detail.isValid);XCTAssertEqual(detail.textureKeyframe,true);XCTAssertEqual(detail.width,1920);XCTAssertEqual(detail.height,1440)
  XCTAssertEqual(detail.intrinsics[0],900);XCTAssertEqual(detail.depth?.width,256);XCTAssertEqual(detail.depth?.height,192)
  XCTAssertLessThanOrEqual(detail.jpeg.count,350_000);XCTAssertEqual(detail.depth?.meters(x:128,y:96),2)
  XCTAssertEqual(reference.width,1280);XCTAssertEqual(reference.depth?.width,96);XCTAssertNil(reference.textureKeyframe)
  var small=ScanReferenceBuffer();small.append(detail);XCTAssertTrue(small.frames.isEmpty)
  var dense=ScanTextureBuffer();dense.append(detail);XCTAssertEqual(dense.frames.count,1)
  let capture=ScanAppearanceCapture(sessionID:UUID(),roomSceneID:UUID(),scanDigest:String(repeating:"a",count:64),frames:[detail])
  XCTAssertFalse(capture.isValid,"Transient texture input must not inflate the portable reference manifest")
 }
 func testTextureSamplingIsDenserWhileBoundedAndPreservesFirstAndLatest() throws {
  var buffer=ScanTextureBuffer();var sample=try frame(0);sample.textureKeyframe=true
  sample.depth = .init(width:1,height:1,millimeters:Data([0xd0,0x07]));buffer.append(sample)
  var moved=identity;moved[12]=0.16
  XCTAssertFalse(buffer.shouldSample(timestamp:0.5,transform:moved));XCTAssertTrue(buffer.shouldSample(timestamp:1,transform:moved))
  XCTAssertFalse(buffer.shouldSample(timestamp:1,transform:identity));XCTAssertTrue(buffer.shouldSample(timestamp:3,transform:identity))
  for i in 1...80 {
   var value=try frame(Double(i),x:Double(i)*0.2);value.textureKeyframe=true
   value.depth = .init(width:1,height:1,millimeters:Data([0xd0,0x07]));buffer.append(value)
  }
  XCTAssertEqual(buffer.frames.count,64);XCTAssertEqual(buffer.frames.first?.timestamp,0);XCTAssertEqual(buffer.frames.last?.timestamp,80)
  XCTAssertLessThanOrEqual(buffer.frames.reduce(0) { $0+$1.jpeg.count },ScanTextureBuffer.maximumJPEGBytes)
  XCTAssertTrue(zip(buffer.frames,buffer.frames.dropFirst()).allSatisfy { $0.0.timestamp<$0.1.timestamp })
  var cleared=ScanTextureBuffer();cleared.append(try frame(0));XCTAssertTrue(cleared.frames.isEmpty)
 }

 func testFineDepthAllowsActualSurfaceNextToForegroundWithoutAcceptingOcclusion() throws {
  func pixel(_ w:Int,_ h:Int,_ format:OSType)throws->CVPixelBuffer {
   var value:CVPixelBuffer?;XCTAssertEqual(CVPixelBufferCreate(nil,w,h,format,nil,&value),kCVReturnSuccess);return try XCTUnwrap(value)
  }
  let rgb=try pixel(1920,1440,kCVPixelFormatType_32BGRA),depth=try pixel(256,192,kCVPixelFormatType_DepthFloat32),confidence=try pixel(256,192,kCVPixelFormatType_OneComponent8)
  CVPixelBufferLockBaseAddress(rgb,[]);memset(CVPixelBufferGetBaseAddress(rgb),128,CVPixelBufferGetBytesPerRow(rgb)*1440);CVPixelBufferUnlockBaseAddress(rgb,[])
  CVPixelBufferLockBaseAddress(depth,[]);CVPixelBufferLockBaseAddress(confidence,[])
  for y in 0..<192 { for x in 0..<256 {
   CVPixelBufferGetBaseAddress(depth)!.advanced(by:y*CVPixelBufferGetBytesPerRow(depth)+x*4).storeBytes(of:Float(x==134 ? 1:2),as:Float.self)
  } }
  memset(CVPixelBufferGetBaseAddress(confidence),2,CVPixelBufferGetBytesPerRow(confidence)*192)
  CVPixelBufferUnlockBaseAddress(depth,[]);CVPixelBufferUnlockBaseAddress(confidence,[])
  let input=ScanFrameInput(buffer:rgb,timestamp:1,transform:identity,intrinsics:[960,0,0,0,960,0,960,720,1],rotation:90,temperature:nil,depth:depth,confidence:confidence)
  let small=try XCTUnwrap(ScanFrameEncoder.encode(input)),detail=try XCTUnwrap(ScanFrameEncoder.encode(input,textureDetail:true))
  let scan=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:identity.map(Float.init),positions:[[0.16,-0.02,-2],[0.20,-0.02,-2],[0.16,0.02,-2]],indices:[0,1,2],faceColors:[0x999999])])
  XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:[small]))
  XCTAssertEqual(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:[detail])?.report.photoTriangles,1)
  let hidden=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:identity.map(Float.init),positions:[[0.092,-0.01,-2],[0.10,-0.01,-2],[0.092,0.01,-2]],indices:[0,1,2],faceColors:[0x999999])])
  XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:hidden,frames:[detail]),"Foreground depth must still reject the wall behind it")
 }

 func testKeyframeSamplerPoseDrivenRequiresDepthAndThinsAt120() throws {
  var sampler=HomeKeyframeSampler()
  XCTAssertFalse(sampler.shouldSample(timestamp:0,transform:identity,hasDepth:false))
  XCTAssertTrue(sampler.shouldSample(timestamp:0,transform:identity,hasDepth:true))
  sampler.append(id:UUID(),timestamp:0,transform:identity)
  var moved=identity;moved[12]=0.2
  XCTAssertFalse(sampler.shouldSample(timestamp:0.1,transform:moved,hasDepth:true))
  XCTAssertTrue(sampler.shouldSample(timestamp:0.35,transform:moved,hasDepth:true))
  XCTAssertFalse(sampler.shouldSample(timestamp:0.5,transform:identity,hasDepth:true))
  XCTAssertTrue(sampler.shouldSample(timestamp:2.1,transform:identity,hasDepth:true))
  var rotated=identity;let a=10.0 * Double.pi/180
  rotated[0]=cos(a);rotated[2] = -sin(a);rotated[8]=sin(a);rotated[10]=cos(a)
  XCTAssertTrue(sampler.shouldSample(timestamp:0.35,transform:rotated,hasDepth:true))
  var evictedTotal=0
  for i in 1...140 {
   var t=identity;t[12]=Double(i)*0.15
   evictedTotal += sampler.append(id:UUID(),timestamp:Double(i)*0.4,transform:t).count
  }
  XCTAssertEqual(sampler.entries.count,120)
  XCTAssertEqual(evictedTotal,21)
  XCTAssertEqual(sampler.entries.first?.timestamp,0)
  XCTAssertEqual(try XCTUnwrap(sampler.entries.last?.timestamp),56,accuracy:0.001)
  XCTAssertTrue(zip(sampler.entries,sampler.entries.dropFirst()).allSatisfy { $0.0.timestamp < $0.1.timestamp })
 }

 func testKeyframeRecorderStreamsCommitsVerifiesAndRejectsTampering() async throws {
  func pixel(_ w:Int,_ h:Int,_ format:OSType)throws->CVPixelBuffer {
   var value:CVPixelBuffer?;XCTAssertEqual(CVPixelBufferCreate(nil,w,h,format,nil,&value),kCVReturnSuccess);return try XCTUnwrap(value)
  }
  let rgb=try pixel(1920,1440,kCVPixelFormatType_32BGRA),depth=try pixel(256,192,kCVPixelFormatType_DepthFloat32),conf=try pixel(256,192,kCVPixelFormatType_OneComponent8)
  CVPixelBufferLockBaseAddress(rgb,[]);memset(CVPixelBufferGetBaseAddress(rgb),140,CVPixelBufferGetBytesPerRow(rgb)*1440);CVPixelBufferUnlockBaseAddress(rgb,[])
  CVPixelBufferLockBaseAddress(depth,[]);CVPixelBufferLockBaseAddress(conf,[])
  for y in 0..<192 { for x in 0..<256 {
   CVPixelBufferGetBaseAddress(depth)!.advanced(by:y*CVPixelBufferGetBytesPerRow(depth)+x*4).storeBytes(of:Float(1.8),as:Float.self)
   CVPixelBufferGetBaseAddress(conf)!.advanced(by:y*CVPixelBufferGetBytesPerRow(conf)+x).storeBytes(of:UInt8(x<128 ? 2:1),as:UInt8.self)
  } }
  CVPixelBufferUnlockBaseAddress(depth,[]);CVPixelBufferUnlockBaseAddress(conf,[])
  let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("KeyframeTest-"+UUID().uuidString)
  let draftsDir=root.appendingPathComponent("drafts")
  try FileManager.default.createDirectory(at:draftsDir,withIntermediateDirectories:true)
  defer { try? FileManager.default.removeItem(at:root) }
  let draftFiles=HomeStructureDraftFiles(root:draftsDir)
  let draft=try draftFiles.append(data:Data("{\"walls\":[]}".utf8),to:nil,id:UUID(),sessionID:UUID(),name:"房间 1")
  let room=try XCTUnwrap(draft.rooms.first)
  var sampler=HomeKeyframeSampler();sampler.maximumFrames=3
  let recorder=try HomeKeyframeRecorder(stagingRoot:root,sampler:sampler)
  for i in 0..<4 {
   var t=identity;t[12]=Double(i)*0.25
   let input=ScanFrameInput(buffer:rgb,timestamp:Double(i)*0.5,transform:t,intrinsics:[960,0,0,0,960,0,960,720,1],rotation:90,temperature:5200,depth:depth,confidence:conf)
   XCTAssertTrue(recorder.submit(input))
   try await Task.sleep(nanoseconds:120_000_000)
  }
  let records=try await recorder.finish()
  XCTAssertEqual(records.count,3,"Recorder should thin to maximumFrames and drop evicted temp files")
  let keyframeFiles=HomeKeyframeFiles(capture:draftFiles)
  let manifest=try keyframeFiles.commit(stagingDirectory:recorder.stagingDirectory,records:records,room:room,draft:draft)
  XCTAssertEqual(manifest.frames.count,3)
  XCTAssertEqual(manifest.frames[0].depthWidth,256)
  XCTAssertEqual(manifest.frames[0].depthHeight,192)
  let loaded=try keyframeFiles.load(draft:draft)
  XCTAssertEqual(loaded.count,1)
  XCTAssertEqual(loaded[0],manifest)
  // Verify raw confidence preserves medium (1) and high (2) values separately
  let confURL=keyframeFiles.roomDirectory(draftID:draft.id,roomID:room.id).appendingPathComponent(manifest.frames[0].confidenceFile)
  let confBytes=try Data(contentsOf:confURL)
  XCTAssertEqual(confBytes.count,256*192)
  XCTAssertEqual(confBytes[0],2)
  XCTAssertEqual(confBytes[200],1)
  // Verify tampering fails integrity check
  try Data([0,1,2]).write(to:confURL,options:.atomic)
  XCTAssertThrowsError(try keyframeFiles.load(draft:draft))
 }

}

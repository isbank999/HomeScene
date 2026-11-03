import XCTest
import CryptoKit
final class FurnitureModelTests:XCTestCase {
 @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneStore,SceneObject) {
  let folder=root.appendingPathComponent("scene");_=try ManualRoomDefinition(name:"客厅").buildDraft(in:folder)
  let scene=SceneStore(directory:folder),url=folder.appendingPathComponent(scene.document.modelFile+".json")
  var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any])
  let object: [String:Any] = ["identifier":UUID().uuidString,"dimensions":[0.6,0.9,0.6],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,1,0.45,1,1],"category":["chair":[:]]]
  raw["objects"]=[object]
  try JSONSerialization.data(withJSONObject:raw).write(to:url)
  try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
  let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(scene,name:"客厅"))
  return (project,scene,try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .furniture }))
 }
 private func record(_ object:SceneObject,scene:SceneDocument,url:URL)throws->FurnitureModelRecord {
  FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:try XCTUnwrap(scene.assets?.scan),title:"椅子 1",issue:.shape,digest:try SceneAssetDigests.hash(url),sourceDimensions:object.dimensions,imageCount:80,createdAt:Date())
 }
 @MainActor func testFurnitureDraftSaveReopenAndWholeHomeTransferPreserveOriginalScene() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let before=try Data(contentsOf:project.roomDirectory(room).appendingPathComponent("scene.json"))
  let model=try record(object,scene:scene.document,url:try XCTUnwrap(scene.modelURL))
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  XCTAssertEqual(try Data(contentsOf:project.roomDirectory(room).appendingPathComponent("scene.json")),before)
  XCTAssertEqual(WholeHomeStore(directory:project.directory).document.furnitureModels,[model])
  XCTAssertNotNil(project.verifiedFurnitureURL(model));XCTAssertTrue(model.matches(scene.document))
  let output=root.appendingPathComponent("furniture.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
  await target.prepareProjectPackage(output)
  let staged=try XCTUnwrap(target.pendingProjectImport)
  XCTAssertEqual(staged.document.furnitureModels,[model]);XCTAssertTrue(target.document.rooms.isEmpty)
  target.discardProjectImport();XCTAssertFalse(FileManager.default.fileExists(atPath:staged.directory.path))
  await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(target.document.furnitureModels,[model])
  XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),try Data(contentsOf:scene.modelURL!))
 }
 @MainActor func testChangedSourceAndInvalidModelNeverPublishOrDeleteUnrelatedFiles() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0],url=try XCTUnwrap(scene.modelURL)
  let model=try record(object,scene:scene.document,url:url)
  let current=project.document.revision
  try FileManager.default.createDirectory(at:project.furnitureURL(model).deletingLastPathComponent(),withIntermediateDirectories:true)
  let sentinel=Data("existing unrelated file".utf8);try sentinel.write(to:project.furnitureURL(model))
  XCTAssertFalse(project.saveFurnitureModel(model,from:url,roomID:room.id))
  XCTAssertEqual(try Data(contentsOf:project.furnitureURL(model)),sentinel)
  try FileManager.default.removeItem(at:project.furnitureURL(model))
  let invalid=root.appendingPathComponent("bad.usdz");try Data("not a model".utf8).write(to:invalid)
  XCTAssertFalse(project.saveFurnitureModel(model,from:invalid,roomID:room.id))
  XCTAssertTrue(project.document.furnitureModels.isEmpty);XCTAssertEqual(project.document.revision,current)
  var changed=scene.document;changed.assets=try JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:["model":model.digest,"scan":String(repeating:"a",count:64)]))
  XCTAssertFalse(model.matches(changed))
  let wrong=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:String(repeating:"a",count:64),title:model.title,issue:.shape,digest:model.digest,sourceDimensions:object.dimensions,imageCount:80,createdAt:Date())
  XCTAssertFalse(project.saveFurnitureModel(wrong,from:url,roomID:room.id));XCTAssertTrue(project.document.furnitureModels.isEmpty)
 }
 @MainActor func testDraftSurvivesSnapshotUpdateWithoutRebindingToNewObjects() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let folder=root.appendingPathComponent("newscan");_=try ManualRoomDefinition(name:"客厅",width:8).buildDraft(in:folder)
  try scene.replaceWithRescan(SceneStore(directory:folder),expectedRevision:try XCTUnwrap(scene.rescanRevision))
  XCTAssertTrue(project.collect(scene,name:"客厅"))
  XCTAssertEqual(project.document.furnitureModels,[model]);XCTAssertFalse(model.matches(scene.document));XCTAssertNotNil(project.verifiedFurnitureURL(model))
 }
 @MainActor func testTamperedModelPreventsExportAndPreparedImportCommit() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let output=root.appendingPathComponent("models.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  let prepared=try XCTUnwrap(target.pendingProjectImport),file=prepared.directory.appendingPathComponent("furniture").appendingPathComponent(model.filename)
  try Data("broken".utf8).write(to:file)
  XCTAssertFalse(target.finishProjectImport(prepared));XCTAssertTrue(target.document.rooms.isEmpty)
  XCTAssertFalse(FileManager.default.fileExists(atPath:target.furnitureURL(model).path))
  try Data("broken".utf8).write(to:project.furnitureURL(model))
  XCTAssertNil(project.verifiedFurnitureURL(model))
  XCTAssertThrowsError(try WholeHomePackage.create(document:project.document,directory:project.directory,output:root.appendingPathComponent("bad.homescene")))
 }
 @MainActor func testPlacementSaveRestoreAndV3TransferKeepScanAndBindings() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let source=project.roomDirectory(room).appendingPathComponent("scene.json"),before=try Data(contentsOf:source)
  let placement=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1.25,y:0.1,z:2,heading:-12.3,scale:0.8)
  let revision=project.document.revision
  XCTAssertTrue(project.saveFurniturePlacement(placement,objectID:object.id,roomID:room.id,expectedRevision:revision))
  XCTAssertEqual(try Data(contentsOf:source),before)
  XCTAssertEqual(WholeHomeStore(directory:project.directory).document.rooms[0].furniturePlacements,[placement])
  XCTAssertFalse(project.saveFurniturePlacement(nil,objectID:object.id,roomID:room.id,expectedRevision:revision))
  XCTAssertEqual(project.furnitureItems(for:scene.document).map(\.placement),[placement])
  let output=root.appendingPathComponent("placed.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  let header=try WholeHomePackage.extract(output,to:root.appendingPathComponent("extracted"));XCTAssertEqual(header.version,3)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(target.document.rooms[0].furniturePlacements,[placement]);XCTAssertNotNil(target.verifiedFurnitureURL(model))
  XCTAssertTrue(target.saveFurniturePlacement(nil,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  XCTAssertNil(target.document.rooms[0].furniturePlacements);XCTAssertNotNil(target.verifiedFurnitureURL(model))
 }
 @MainActor func testCorrectionAndStyleV4TransferRestoreAndRevisionGuard() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let source=project.roomDirectory(room).appendingPathComponent("scene.json"),before=try Data(contentsOf:source)
  let pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:2,heading:12.3,scale:0.5,shapeCorrection:FurnitureShapeCorrection(tiltX:2,tiltZ:-1.5,width:1.2,height:0.9,depth:1))
  XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  let revision=project.document.revision
  XCTAssertTrue(project.saveRenderStyle(.softCartoon,expectedRevision:revision))
  XCTAssertFalse(project.saveRenderStyle(.original,expectedRevision:revision));XCTAssertEqual(project.document.renderStyle,.softCartoon)
  let output=root.appendingPathComponent("corrected.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  let header=try WholeHomePackage.extract(output,to:root.appendingPathComponent("extracted"));XCTAssertEqual(header.version,4)
  let bytes=try Data(contentsOf:output)
  let oldLength=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
  var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+oldLength)]) as? [String:Any]);raw["version"]=3
  let olderHeader=try JSONSerialization.data(withJSONObject:raw),count=olderHeader.count
  var downgraded=WholeHomePackage.magic;downgraded.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) })
  downgraded.append(Data(SHA256.hash(data:olderHeader)));downgraded.append(olderHeader);downgraded.append(bytes[(44+oldLength)...])
  let invalid=root.appendingPathComponent("wrong-version.homescene");try downgraded.write(to:invalid)
  XCTAssertThrowsError(try WholeHomePackage.extract(invalid,to:root.appendingPathComponent("invalid")))

  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  let reopened=WholeHomeStore(directory:target.directory)
  XCTAssertEqual(reopened.document.renderStyle,.softCartoon);XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,[pose])
  XCTAssertEqual(try Data(contentsOf:source),before)
  XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),try Data(contentsOf:scene.modelURL!))
  XCTAssertTrue(target.saveRenderStyle(.original,expectedRevision:target.document.revision));XCTAssertNil(target.document.renderStyle)
  var plain=pose;plain.shapeCorrection=nil
  XCTAssertTrue(target.saveFurniturePlacement(plain,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  XCTAssertEqual(target.document.rooms[0].furniturePlacements,[plain])
 }
 @MainActor func testCleanupV5TransferReopenClearAndOlderHeaderRejection() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0],original=try Data(contentsOf:scene.modelURL!)
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let options=FurnitureMeshCleanup(lower:[0.1,0,0],upper:[0.9,1,1],minimumIslandAreaRatio:0.0005)
  let pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:2,heading:0,scale:0.5,meshCleanup:options)
  XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  let revision=project.document.revision
  var invalid=pose;invalid.meshCleanup?.lower[0]=0.95
  XCTAssertFalse(project.saveFurniturePlacement(invalid,objectID:object.id,roomID:room.id,expectedRevision:revision));XCTAssertEqual(project.document.revision,revision)
  let output=root.appendingPathComponent("cleaned.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  XCTAssertEqual(try WholeHomePackage.extract(output,to:root.appendingPathComponent("extracted")).version,5)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(WholeHomeStore(directory:target.directory).document.rooms[0].furniturePlacements,[pose])
  XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),original)
  let bytes=try Data(contentsOf:output),oldLength=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
  var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+oldLength)]) as? [String:Any]);raw["version"]=4
  let header=try JSONSerialization.data(withJSONObject:raw),count=header.count
  var downgraded=WholeHomePackage.magic;downgraded.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) })
  downgraded.append(Data(SHA256.hash(data:header)));downgraded.append(header);downgraded.append(bytes[(44+oldLength)...])
  let bad=root.appendingPathComponent("bad-version.homescene");try downgraded.write(to:bad)
  XCTAssertThrowsError(try WholeHomePackage.extract(bad,to:root.appendingPathComponent("bad")))
  var plain=pose;plain.meshCleanup=nil
  XCTAssertTrue(target.saveFurniturePlacement(plain,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  XCTAssertEqual(target.document.rooms[0].furniturePlacements,[plain])
  let restored=root.appendingPathComponent("without-cleanup.homescene");try WholeHomePackage.create(document:target.document,directory:target.directory,output:restored)
  XCTAssertEqual(try WholeHomePackage.extract(restored,to:root.appendingPathComponent("restored")).version,3)
 }
 @MainActor func testBoundaryV6RoundTripClearAndDowngradedHeaderRejection() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0],original=try Data(contentsOf:scene.modelURL!)
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  var options=FurnitureMeshCleanup();options.boundaryMode = .smallPlanarHoles
  let pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:2,heading:17,scale:0.5,meshCleanup:options)
  XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  let output=root.appendingPathComponent("repaired.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  XCTAssertEqual(try WholeHomePackage.extract(output,to:root.appendingPathComponent("extracted")).version,6)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(WholeHomeStore(directory:target.directory).document.rooms[0].furniturePlacements,[pose]);XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),original)
  let bytes=try Data(contentsOf:output),oldLength=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
  var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+oldLength)]) as? [String:Any]);raw["version"]=5
  let header=try JSONSerialization.data(withJSONObject:raw),count=header.count
  var bad=WholeHomePackage.magic;bad.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) });bad.append(Data(SHA256.hash(data:header)));bad.append(header);bad.append(bytes[(44+oldLength)...])
  let forged=root.appendingPathComponent("forged.homescene");try bad.write(to:forged)
  XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:root.appendingPathComponent("bad")))
  var inspected=pose;inspected.meshCleanup?.boundaryMode = .inspect
  XCTAssertTrue(target.saveFurniturePlacement(inspected,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  var clear=inspected;clear.meshCleanup?.boundaryMode=nil
  XCTAssertTrue(target.saveFurniturePlacement(clear,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  let legacy=root.appendingPathComponent("without-boundary.homescene");try WholeHomePackage.create(document:target.document,directory:target.directory,output:legacy)
  XCTAssertEqual(try WholeHomePackage.extract(legacy,to:root.appendingPathComponent("legacy")).version,5)
 }
 @MainActor func testRescanKeepsPlacementMetadataButNeverAppliesOrResavesIt() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0]
  let model=try record(object,scene:scene.document,url:scene.modelURL!)
  XCTAssertTrue(project.saveFurnitureModel(model,from:scene.modelURL!,roomID:room.id))
  let placement=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:1,heading:0,scale:1)
  XCTAssertTrue(project.saveFurniturePlacement(placement,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  let folder=root.appendingPathComponent("newscan");_=try ManualRoomDefinition(name:"客厅",width:8).buildDraft(in:folder)
  try scene.replaceWithRescan(SceneStore(directory:folder),expectedRevision:try XCTUnwrap(scene.rescanRevision))
  XCTAssertTrue(project.collect(scene,name:"客厅"));XCTAssertEqual(project.document.rooms[0].furniturePlacements,[placement])
  XCTAssertTrue(project.furnitureItems(for:scene.document).isEmpty)
  XCTAssertFalse(project.saveFurniturePlacement(placement,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  var invalid=project.document
  invalid.rooms[0].furnitureModels=[];XCTAssertFalse(invalid.isValid)
  XCTAssertTrue(project.saveFurniturePlacement(nil,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
 }
 @MainActor func testV7CombinedToolsRoundTripAndRejectOldHeader() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0],asset=try XCTUnwrap(scene.modelURL)
  let original=try Data(contentsOf:asset),model=try record(object,scene:scene.document,url:asset)
  XCTAssertTrue(project.saveFurnitureModel(model,from:asset,roomID:room.id))
  var pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:2,heading:17,scale:0.4)
  pose.meshCleanup=FurnitureMeshCleanup(boundaryMode:.inspect,localDeformations:[FurnitureLocalDeformation(center:[0.4,0.6,0.5],axis:0,strength:-0.1)])
  pose.surfaceColor=FurnitureSurfaceColor(hex:"#C9B49D")
  XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  XCTAssertTrue(project.saveRenderStyle(.flatCartoon,expectedRevision:project.document.revision))
  let output=root.appendingPathComponent("combined.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  XCTAssertEqual(try WholeHomePackage.extract(output,to:root.appendingPathComponent("header")).version,7)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  let reopened=WholeHomeStore(directory:target.directory)
  XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,[pose]);XCTAssertEqual(reopened.document.renderStyle,.flatCartoon)
  XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),original)
  let bytes=try Data(contentsOf:output),oldLength=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
  let originalHeader=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+oldLength)]) as? [String:Any])
  for version in [4,5,6] {
   var raw=originalHeader;raw["version"]=version
   let header=try JSONSerialization.data(withJSONObject:raw),count=header.count
   var bad=WholeHomePackage.magic;bad.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) });bad.append(Data(SHA256.hash(data:header)));bad.append(header);bad.append(bytes[(44+oldLength)...])
   let forged=root.appendingPathComponent("forged-\(version).homescene");try bad.write(to:forged)
   XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:root.appendingPathComponent("bad-\(version)")))
  }
  var clear=pose;clear.surfaceColor=nil;clear.meshCleanup?.localDeformations=nil
  XCTAssertTrue(target.saveFurniturePlacement(clear,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  XCTAssertTrue(target.saveRenderStyle(.original,expectedRevision:target.document.revision))
  let legacy=root.appendingPathComponent("clear.homescene");try WholeHomePackage.create(document:target.document,directory:target.directory,output:legacy)
  XCTAssertEqual(try WholeHomePackage.extract(legacy,to:root.appendingPathComponent("clear-header")).version,6)
 }

 @MainActor func testV8PartColorsRoundTripAndRejectV7Header() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let (project,scene,object)=try fixture(root),room=project.document.rooms[0],asset=try XCTUnwrap(scene.modelURL)
  let model=try record(object,scene:scene.document,url:asset),original=try Data(contentsOf:asset)
  XCTAssertTrue(project.saveFurnitureModel(model,from:asset,roomID:room.id))
  let color=FurniturePartColor(nodePath:[0],materialIndex:0,signature:String(repeating:"b",count:64),color:.init(hex:"#AA3322"))
  var pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:1,y:0,z:2,heading:17,scale:0.4,meshCleanup:FurnitureMeshCleanup(localDeformations:[FurnitureLocalDeformation()]),partColors:[color])
  XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
  let output=root.appendingPathComponent("parts.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:output)
  XCTAssertEqual(try WholeHomePackage.extract(output,to:root.appendingPathComponent("header")).version,8)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(output)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(WholeHomeStore(directory:target.directory).document.rooms[0].furniturePlacements,[pose]);XCTAssertEqual(try Data(contentsOf:target.furnitureURL(model)),original)
  let bytes=try Data(contentsOf:output),oldLength=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
  var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+oldLength)]) as? [String:Any]);raw["version"]=7
  let header=try JSONSerialization.data(withJSONObject:raw),count=header.count
  var bad=WholeHomePackage.magic;bad.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) });bad.append(Data(SHA256.hash(data:header)));bad.append(header);bad.append(bytes[(44+oldLength)...])
  let forged=root.appendingPathComponent("forged.homescene");try bad.write(to:forged)
  XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:root.appendingPathComponent("bad")))
  pose.partColors=nil;XCTAssertTrue(target.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:target.document.revision))
  let cleared=root.appendingPathComponent("clear.homescene");try WholeHomePackage.create(document:target.document,directory:target.directory,output:cleared)
  XCTAssertEqual(try WholeHomePackage.extract(cleared,to:root.appendingPathComponent("clear-header")).version,7)
 }

}

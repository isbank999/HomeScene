import XCTest
final class WholeHomeLayoutTests:XCTestCase {
 private let digest=String(repeating:"a",count:64)
 private func room(_ name:String) throws ->HomeLayoutRoom {
  let door=PlanSurface(id:UUID(),kind:.door,startX:-0.5,startZ:0,endX:0.5,endZ:0,width:1,height:2,confidence:"high",curved:false)
  let wall=PlanSurface(id:UUID(),kind:.wall,startX:-2,startZ:0,endX:2,endZ:0,width:4,height:2.8,confidence:"high",curved:false)
  let assets=try JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:["model":digest,"scan":digest]))
  let scene=SceneDocument(geometry:ScanGeometry(surfaces:[wall,door]),assets:assets)
  return HomeLayoutRoom(record:HomeRoomRecord(id:UUID(),sceneID:scene.id,folder:UUID(),name:name),document:scene,modelURL:URL(fileURLWithPath:"/unused"))
 }
 func testPlanHeadingAndTranslation() {
  let pose=HomeRoomPose(roomID:UUID(),sourceScanDigest:digest,x:5,z:3,heading:90)
  let p=pose.world(x:1,z:0);XCTAssertEqual(p.0,5,accuracy:0.00001);XCTAssertEqual(p.1,4,accuracy:0.00001)
 }
 func testDraftUndoAndConnectionGapDoNotMutateProject() throws {
  let a=try room("客厅"),b=try room("卧室")
  var project=WholeHomeDocument();project.rooms=[a.record,b.record]
  var draft=WholeHomeLayoutDraft(project:project,rooms:[a,b])
  XCTAssertNil(project.layout);XCTAssertFalse(draft.hasChanges);XCTAssertTrue(draft.needsSave)
  var pa=draft.layout.poses[0],pb=draft.layout.poses[1];pa.x=0;pa.z=0;pb.x=0.1;pb.z=0
  draft.setPose(pa);draft.setPose(pb)
  let connection=HomeOpeningConnection(aRoom:a.record.id,aOpening:a.openings[0].id,bRoom:b.record.id,bOpening:b.openings[0].id)
  draft.addConnection(connection);XCTAssertEqual(try XCTUnwrap(draft.gap(connection,rooms:[a,b])),0.1,accuracy:0.00001)
  draft.addConnection(HomeOpeningConnection(aRoom:b.record.id,aOpening:b.openings[0].id,bRoom:a.record.id,bOpening:a.openings[0].id))
  XCTAssertEqual(draft.layout.connections.count,1)
  draft.undo();XCTAssertTrue(draft.layout.connections.isEmpty);draft.redo();XCTAssertEqual(draft.layout.connections.count,1)
  var invalid=pa;invalid.x = .nan;draft.setPose(invalid);XCTAssertTrue(draft.layout.poses.allSatisfy(\.isValid))
  XCTAssertNil(project.layout)
 }
 func testSubdegreeRotationKeepsNonzeroRoomCenterAndSupportsUndo() throws {
  let original=try room("客厅");var document=original.document
  document.geometry=ScanGeometry(surfaces:original.surfaces.map { surface in PlanSurface(id:surface.id,kind:surface.kind,startX:surface.startX+2,startZ:surface.startZ+3,endX:surface.endX+2,endZ:surface.endZ+3,width:surface.width,height:surface.height,confidence:surface.confidence,curved:surface.curved) })
  let source=HomeLayoutRoom(record:original.record,document:document,modelURL:original.modelURL)
  var project=WholeHomeDocument();project.rooms=[source.record]
  var draft=WholeHomeLayoutDraft(project:project,rooms:[source])
  let before=draft.layout.poses[0],center=before.world(x:2,z:3)
  draft.rotateRoom(source,to:0.1)
  let after=draft.layout.poses[0],rotatedCenter=after.world(x:2,z:3)
  XCTAssertEqual(after.heading,0.1,accuracy:0.0000001)
  XCTAssertEqual(rotatedCenter.0,center.0,accuracy:0.0000001);XCTAssertEqual(rotatedCenter.1,center.1,accuracy:0.0000001)
  XCTAssertNotEqual(after.x,before.x)
  draft.undo();XCTAssertEqual(draft.layout.poses[0],before)
  draft.redo();XCTAssertEqual(draft.layout.poses[0],after)
  draft.rotateRoom(source,to:.nan);XCTAssertEqual(draft.layout.poses[0],after)
 }
 func testOpeningAlignmentSolvesFractionalAngleAndFlipAsOneUndoStep() throws {
  let a=try room("客厅"),original=try room("卧室");var document=original.document
  let angle=13.7*Double.pi/180
  document.geometry=ScanGeometry(surfaces:original.surfaces.map { surface in
   if surface.kind != .door { return surface }
   return PlanSurface(id:surface.id,kind:.door,startX:2-cos(angle)*0.6,startZ:3-sin(angle)*0.6,endX:2+cos(angle)*0.6,endZ:3+sin(angle)*0.6,width:1.2,height:2,confidence:"high",curved:false)
  })
  let b=HomeLayoutRoom(record:original.record,document:document,modelURL:original.modelURL)
  var project=WholeHomeDocument();project.rooms=[a.record,b.record]
  var draft=WholeHomeLayoutDraft(project:project,rooms:[a,b])
  var pa=draft.layout.poses[0],pb=draft.layout.poses[1];pa.heading=37.2;pa.x=1.2;pa.z = -3.4;pb.heading=12.3;pb.x=20;pb.z=4.8
  draft.setPose(pa);draft.setPose(pb)
  let connection=HomeOpeningConnection(aRoom:a.record.id,aOpening:a.openings[0].id,bRoom:b.record.id,bOpening:b.openings[0].id)
  XCTAssertTrue(draft.alignOpenings(connection,rooms:[a,b]))
  XCTAssertEqual(draft.layout.poses[0],pa);XCTAssertEqual(draft.layout.poses[1].heading,23.5,accuracy:0.000001)
  XCTAssertEqual(try XCTUnwrap(draft.gap(connection,rooms:[a,b])),0,accuracy:0.000001)
  let differences=try XCTUnwrap(draft.openingDifferences(connection,rooms:[a,b]))
  XCTAssertEqual(differences.angle,0,accuracy:0.000001);XCTAssertEqual(differences.width,0.2,accuracy:0.000001)
  draft.undo();XCTAssertEqual(draft.layout.poses[1],pb);XCTAssertTrue(draft.layout.connections.isEmpty)
  draft.redo();XCTAssertEqual(draft.layout.connections.count,1)
  XCTAssertTrue(draft.alignOpenings(connection,rooms:[a,b],flip:true))
  XCTAssertEqual(draft.layout.poses[1].heading,-156.5,accuracy:0.000001)
  XCTAssertEqual(try XCTUnwrap(draft.gap(connection,rooms:[a,b])),0,accuracy:0.000001)
  XCTAssertEqual(draft.layout.connections.count,1)
 }
 func testInvalidOpeningSelectionDoesNotMoveRooms() throws {
  let a=try room("客厅"),b=try room("卧室")
  var project=WholeHomeDocument();project.rooms=[a.record,b.record]
  var draft=WholeHomeLayoutDraft(project:project,rooms:[a,b]);let before=draft.layout
  XCTAssertFalse(draft.alignOpenings(HomeOpeningConnection(aRoom:a.record.id,aOpening:UUID(),bRoom:b.record.id,bOpening:b.openings[0].id),rooms:[a,b]))
  XCTAssertFalse(draft.alignOpenings(HomeOpeningConnection(aRoom:a.record.id,aOpening:a.openings[0].id,bRoom:a.record.id,bOpening:a.openings[0].id),rooms:[a,b]))
  XCTAssertEqual(draft.layout,before)
 }
 @MainActor private func fixture(_ root:URL)throws->WholeHomeStore {
  let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  for name in ["客厅","卧室"] {
   let folder=root.appendingPathComponent(name);_=try ManualRoomDefinition(name:name).buildDraft(in:folder)
   XCTAssertTrue(project.collect(SceneStore(directory:folder),name:name))
  }
  return project
 }
 @MainActor func testSaveAndWholeProjectTransferKeepLayoutAndOriginalScans() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let project=try fixture(root),sources=try HomeLayoutRoom.load(project:project.document,directory:project.directory)
  let original=try sources.map { try Data(contentsOf:$0.modelURL.deletingLastPathComponent().appendingPathComponent("scene.json")) }
  var draft=WholeHomeLayoutDraft(project:project.document,rooms:sources),pose=draft.layout.poses[0]
  pose.x += 2;pose.heading=45;draft.setPose(pose)
  XCTAssertTrue(project.saveLayout(draft))
  XCTAssertEqual(WholeHomeStore(directory:project.directory).document.layout,project.document.layout)
  for (index,source) in sources.enumerated() { XCTAssertEqual(try Data(contentsOf:source.modelURL.deletingLastPathComponent().appendingPathComponent("scene.json")),original[index]) }
  let package=root.appendingPathComponent("layout.homescene")
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(package)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(target.document.layout,project.document.layout)
 }
 @MainActor func testOptionalOldOpeningRecordNeverBlocksSavingRoomPlacement() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let project=try fixture(root),sources=try HomeLayoutRoom.load(project:project.document,directory:project.directory)
  var draft=WholeHomeLayoutDraft(project:project.document,rooms:sources)
  let stale=HomeOpeningConnection(aRoom:sources[0].record.id,aOpening:UUID(),bRoom:sources[1].record.id,bOpening:UUID())
  draft.addConnection(stale)
  XCTAssertNil(draft.gap(stale,rooms:sources))
  XCTAssertTrue(project.saveLayout(draft));XCTAssertEqual(project.document.layout?.connections.count,1)
  XCTAssertNil(WholeHomeStore(directory:project.directory).error)
 }
 @MainActor func testRescanRequiresLayoutRecheckAndStaleEditorCannotSave() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let project=try fixture(root)
  var sources=try HomeLayoutRoom.load(project:project.document,directory:project.directory)
  let original=WholeHomeLayoutDraft(project:project.document,rooms:sources);XCTAssertTrue(project.saveLayout(original))
  let room=SceneStore(directory:root.appendingPathComponent("客厅"))
  _=try ManualRoomDefinition(width:7).buildDraft(in:root.appendingPathComponent("rescan"))
  try room.replaceWithRescan(SceneStore(directory:root.appendingPathComponent("rescan")),expectedRevision:try XCTUnwrap(room.rescanRevision))
  XCTAssertTrue(project.collect(room,name:"客厅"))
  XCTAssertFalse(project.saveLayout(original))
  XCTAssertNil(WholeHomeStore(directory:project.directory).error)
  sources=try HomeLayoutRoom.load(project:project.document,directory:project.directory)
  var updated=WholeHomeLayoutDraft(project:project.document,rooms:sources)
  XCTAssertFalse(project.saveLayout(updated))
  var pose=updated.layout.poses.first { $0.roomID == sources[0].record.id }!
  pose.sourceScanDigest=sources[0].document.assets!.scan;updated.setPose(pose)
  XCTAssertTrue(project.saveLayout(updated))
 }
}

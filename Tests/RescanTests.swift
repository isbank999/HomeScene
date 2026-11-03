import XCTest
final class RescanTests:XCTestCase {
 @MainActor func testRescanKeepsIdentityMappingsAndProjectRoomButRequiresNewPositionReview() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("current"))
  _=try ManualRoomDefinition(width:6).buildDraft(in:root.appendingPathComponent("draft"))
  let current=SceneStore(directory:root.appendingPathComponent("current")),draft=SceneStore(directory:root.appendingPathComponent("draft"))
  let id=current.document.id
  let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
  var document=current.document
  document.points=[BindingPoint(control:control,x:1,y:1,z:1,localControls:[UUID().uuidString:control])]
  document.review?.uniformHeight=2.79
  XCTAssertTrue(current.commit(document))
  let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(current,name:"客厅"))
  let room=try XCTUnwrap(project.document.rooms.first)
  let oldURL=try XCTUnwrap(current.modelURL)
  try current.replaceWithRescan(draft,expectedRevision:try XCTUnwrap(current.rescanRevision))
  XCTAssertEqual(current.document.id,id)
  XCTAssertNotEqual(current.modelURL,oldURL)
  XCTAssertEqual(current.document.points.first?.control,control)
  XCTAssertEqual(current.document.points.first?.localControls,document.points.first?.localControls)
  XCTAssertTrue(current.document.points.first?.positionNeedsReview == true)
  XCTAssertTrue(current.document.resolvedPoints(contextID:"").isEmpty)
  XCTAssertEqual(current.document.review?.uniformHeight,2.79)
  XCTAssertNil(current.document.review?.acceptedAt)
  XCTAssertTrue(current.hasPreviousScene)
  XCTAssertTrue(project.collect(current,name:room.name))
  XCTAssertEqual(project.document.rooms.count,1)
  XCTAssertEqual(project.document.rooms.first?.id,room.id)
  XCTAssertEqual(project.document.rooms.first?.name,"客厅")
  current.setStructureChecked(true);XCTAssertTrue(current.acceptScan())
  XCTAssertTrue(current.saveLayout(BindingLayoutDraft(document:current.document)))
  XCTAssertEqual(current.document.resolvedPoints(contextID:"").count,1)
  XCTAssertNil(current.document.points.first?.positionNeedsReview)
  current.preparePreviousScene()
  XCTAssertEqual(current.pendingImport?.document.points.first?.positionNeedsReview,nil)
 }
 @MainActor func testChangedRoomRejectsRescanWithoutReplacingModel() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("current"))
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("draft"))
  let current=SceneStore(directory:root.appendingPathComponent("current")),draft=SceneStore(directory:root.appendingPathComponent("draft"))
  let revision=try XCTUnwrap(current.rescanRevision),url=current.modelURL
  current.setUniformHeight(2.79)
  XCTAssertThrowsError(try current.replaceWithRescan(draft,expectedRevision:revision))
  XCTAssertEqual(current.modelURL,url)
  XCTAssertEqual(current.document.review?.uniformHeight,2.79)
 }
}

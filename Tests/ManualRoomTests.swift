import XCTest
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics
final class ManualRoomTests:XCTestCase {
 @MainActor func testDraftAndImportKeepCurrentSceneUntilConfirmed() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  let document=try ManualRoomDefinition(name:"客厅",width:4,depth:3,height:2.79).buildDraft(in:root.appendingPathComponent("draft"))
  XCTAssertEqual(document.catalog?.objects.count,5);XCTAssertEqual(document.geometry?.walls.count,4)
  XCTAssertNil(document.review?.acceptedAt);XCTAssertTrue(document.points.isEmpty)
  let current=SceneStore(directory:root.appendingPathComponent("current"))
  let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
  current.bind(control,x:1,y:1,z:1)
  let before=current.document.id, points=current.document.points
  let draft=SceneStore(directory:root.appendingPathComponent("draft"))
  current.prepareImport(draft.exportFiles)
  XCTAssertNotNil(current.pendingImport);XCTAssertEqual(current.document.id,before);XCTAssertEqual(current.document.points,points)
  current.discardImport();XCTAssertEqual(current.document.points,points)
  current.prepareImport(draft.exportFiles)
  XCTAssertTrue(current.finishImport(try XCTUnwrap(current.pendingImport)))
  XCTAssertEqual(current.document.origin?.name,"客厅");XCTAssertTrue(current.document.points.isEmpty)
 }
 @MainActor func testPreviousRoomCanBeRestoredAfterSwitch() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition(name:"旧房间").buildDraft(in:root.appendingPathComponent("current"))
  let store=SceneStore(directory:root.appendingPathComponent("current"));store.setStructureChecked(true);XCTAssertTrue(store.acceptScan())
  let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
  store.bind(control,x:1,y:1,z:1)
  let before=store.document
  _=try ManualRoomDefinition(name:"新房间").buildDraft(in:root.appendingPathComponent("new"))
  let next=SceneStore(directory:root.appendingPathComponent("new"))
  store.prepareImport(next.exportFiles);XCTAssertTrue(store.finishImport(try XCTUnwrap(store.pendingImport)))
  XCTAssertTrue(store.hasPreviousScene)
  store.preparePreviousScene();XCTAssertNotNil(store.pendingImport)
  XCTAssertTrue(store.finishImport(try XCTUnwrap(store.pendingImport)))
  XCTAssertEqual(store.document.id,before.id);XCTAssertEqual(store.document.points,before.points)
  XCTAssertEqual(store.document.origin?.name,"旧房间")
 }
 @MainActor func testReferenceImageSurvivesThreeFileImport() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
  let image=try XCTUnwrap(context.makeImage()), data=NSMutableData()
  let destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
  CGImageDestinationAddImage(destination,image,nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
  let reference=FloorPlanReference(name:"参考图.jpg",jpeg:data as Data)
  XCTAssertTrue(reference.isValid)
  _=try ManualRoomDefinition(reference:reference).buildDraft(in:root.appendingPathComponent("source"))
  let source=SceneStore(directory:root.appendingPathComponent("source")), target=SceneStore(directory:root.appendingPathComponent("target"))
  target.prepareImport(source.exportFiles);XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)))
  XCTAssertEqual(target.document.origin?.kind,"floorPlanReference")
  XCTAssertEqual(target.document.origin?.reference?.jpeg,reference.jpeg)
  XCTAssertEqual(target.document.origin?.reference?.name,reference.name)
 }
 func testInvalidDefinitionsAndReferenceAreRejected() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  for definition in [ManualRoomDefinition(width:.nan),ManualRoomDefinition(height:0),ManualRoomDefinition(width:100),ManualRoomDefinition(name:"")] {
   XCTAssertThrowsError(try definition.buildDraft(in:root))
  }
  var definition=ManualRoomDefinition();definition.reference=FloorPlanReference(name:"bad",jpeg:Data([0]))
  XCTAssertThrowsError(try definition.buildDraft(in:root))
 }
 func testZipIsStoredAndDataAlignedAndLegacyOriginAbsent() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  let doc=try ManualRoomDefinition().buildDraft(in:root)
  let bytes=[UInt8](try Data(contentsOf:root.appendingPathComponent(doc.modelFile)))
  func u16(_ offset:Int)->Int { Int(bytes[offset])+Int(bytes[offset+1])*256 }
  XCTAssertEqual(Array(bytes.prefix(4)),[0x50,0x4b,0x03,0x04]);XCTAssertEqual(u16(8),0)
  XCTAssertEqual((30+u16(26)+u16(28))%64,0)
  let legacy=try JSONDecoder().decode(SceneDocument.self,from:Data("{\"schemaVersion\":1,\"id\":\"\(UUID())\",\"modelFile\":\"room.usdz\",\"points\":[]}".utf8))
  XCTAssertNil(legacy.origin)
 }
}

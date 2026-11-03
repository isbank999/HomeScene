import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
final class WholeHomeStoreTests:XCTestCase {
 private func jpeg() throws -> Data {
  let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
  let data=NSMutableData(), image=try XCTUnwrap(context.makeImage())
  let destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
  CGImageDestinationAddImage(destination,image,nil);XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
 }
 @MainActor private func source(_ root:URL,name:String="客厅") throws -> SceneStore {
  _=try ManualRoomDefinition(name:name).buildDraft(in:root)
  return SceneStore(directory:root)
 }
 @MainActor func testCollectMultipleRoomsAndReloadWithoutChangingActiveScene() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let first=try source(root.appendingPathComponent("first")),second=try source(root.appendingPathComponent("second"),name:"卧室")
  let bytes=try Data(contentsOf:first.directory.appendingPathComponent("scene.json"))
  let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(first,name:"客厅"));XCTAssertTrue(project.collect(second,name:"卧室"))
  XCTAssertEqual(project.document.rooms.count,2);XCTAssertEqual(project.document.rooms.map(\.name),["客厅","卧室"])
  XCTAssertEqual(try Data(contentsOf:first.directory.appendingPathComponent("scene.json")),bytes)
  let reload=WholeHomeStore(directory:project.directory);XCTAssertEqual(reload.document.rooms.count,2)
  let snapshot=SceneStore(directory:reload.roomDirectory(reload.document.rooms[0]));XCTAssertEqual(snapshot.document.id,first.document.id)
  XCTAssertEqual(snapshot.document.catalog?.objects,first.document.catalog?.objects)
 }
 @MainActor func testPhotoAssociationPersistenceSnapshotUpdateAndRemoval() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let scene=try source(root.appendingPathComponent("source")),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(scene,name:"客厅"));let room=project.document.rooms[0],object=try XCTUnwrap(scene.document.catalog?.objects.first?.id)
  XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:object,note:"墙面颜色"))
  let photo=project.document.rooms[0].photos[0];XCTAssertNotNil(project.verifiedPhotoURL(photo))
  XCTAssertTrue(project.collect(scene,name:"客厅更新"));XCTAssertEqual(project.document.rooms.count,1)
  XCTAssertEqual(project.document.rooms[0].id,room.id);XCTAssertEqual(project.document.rooms[0].photos[0].id,photo.id)
  let reload=WholeHomeStore(directory:project.directory);XCTAssertEqual(reload.document.rooms[0].photos[0].objectID,object)
  XCTAssertTrue(reload.removePhoto(photo.id,roomID:room.id));XCTAssertFalse(FileManager.default.fileExists(atPath:reload.photoURL(photo).path))
 }
 @MainActor func testInvalidPhotoObjectAndTamperedAssetAreRejected() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let scene=try source(root.appendingPathComponent("source")),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(scene,name:"客厅"));let room=project.document.rooms[0]
  XCTAssertFalse(project.addPhoto(Data([0]),roomID:room.id,objectID:nil,note:""))
  XCTAssertFalse(project.addPhoto(try jpeg(),roomID:room.id,objectID:UUID(),note:""))
  XCTAssertTrue(project.document.rooms[0].photos.isEmpty)
  XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:nil,note:"全景"))
  let photo=project.document.rooms[0].photos[0]
  try Data([0]).write(to:project.photoURL(photo));XCTAssertNil(project.verifiedPhotoURL(photo))
  try Data([1,2,3]).write(to:scene.modelURL!)
  XCTAssertFalse(project.collect(scene,name:"被改动的房间"));XCTAssertEqual(project.document.rooms[0].name,"客厅")
 }
 @MainActor func testStaleWindowCannotOverwriteProject() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let scene=try source(root.appendingPathComponent("source")),first=WholeHomeStore(directory:root.appendingPathComponent("project")),stale=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(first.collect(scene,name:"先保存"));XCTAssertFalse(stale.collect(scene,name:"旧窗口"))
  XCTAssertEqual(WholeHomeStore(directory:first.directory).document.rooms[0].name,"先保存")
  XCTAssertEqual(try FileManager.default.contentsOfDirectory(at:first.directory.appendingPathComponent("rooms"),includingPropertiesForKeys:nil).count,1)
 }
 @MainActor func testFailedManifestWritePreservesProjectAndRemovesNewPhoto() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let scene=try source(root.appendingPathComponent("source")),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  XCTAssertTrue(project.collect(scene,name:"客厅"));let room=project.document.rooms[0]
  let manifest=project.directory.appendingPathComponent("project.json")
  try FileManager.default.removeItem(at:manifest);try FileManager.default.createDirectory(at:manifest,withIntermediateDirectories:true)
  XCTAssertFalse(project.addPhoto(try jpeg(),roomID:room.id,objectID:nil,note:""));XCTAssertTrue(project.document.rooms[0].photos.isEmpty)
  let files=try FileManager.default.contentsOfDirectory(at:project.directory.appendingPathComponent("photos"),includingPropertiesForKeys:nil)
  XCTAssertTrue(files.isEmpty)
 }
}

import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
final class WholeHomePackageTests:XCTestCase {
 @MainActor private func fixture(_ root:URL)throws->WholeHomeStore {
  let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
  for name in ["客厅","卧室"] {
   let directory=root.appendingPathComponent(name)
   _=try ManualRoomDefinition(name:name).buildDraft(in:directory)
   XCTAssertTrue(project.collect(SceneStore(directory:directory),name:name))
  }
  let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
  let data=NSMutableData(),dest=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
  CGImageDestinationAddImage(dest,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(dest))
  XCTAssertTrue(project.addPhoto(data as Data,roomID:project.document.rooms[0].id,objectID:nil,note:"原有风格"))
  return project
 }
 @MainActor func testMultiRoomPhotosCancelImportAndEmptyProjectRecovery() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let source=try fixture(root),file=root.appendingPathComponent("全屋 2.homescene")
  try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target")),originalID=target.document.id
  await target.prepareProjectPackage(file)
  XCTAssertEqual(target.document.id,originalID);XCTAssertTrue(target.document.rooms.isEmpty)
  let staged=try XCTUnwrap(target.pendingProjectImport).directory
  target.discardProjectImport();XCTAssertFalse(FileManager.default.fileExists(atPath:staged.path))
  await target.prepareProjectPackage(file)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertEqual(target.document.id,source.document.id)
  XCTAssertEqual(target.document.rooms.map(\.name),["客厅","卧室"])
  XCTAssertEqual(target.document.rooms.map(\.id),source.document.rooms.map(\.id))
  XCTAssertEqual(target.document.rooms.map(\.sceneID),source.document.rooms.map(\.sceneID))
  let photo=try XCTUnwrap(target.document.rooms[0].photos.first)
  XCTAssertEqual(photo.id,source.document.rooms[0].photos[0].id);XCTAssertEqual(photo.note,"原有风格")
  XCTAssertNotNil(target.verifiedPhotoURL(photo))
  XCTAssertEqual(WholeHomeStore(directory:target.directory).document.rooms.count,2)
  await target.preparePreviousProject(contextID:nil)
  XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
  XCTAssertTrue(target.document.rooms.isEmpty);XCTAssertEqual(target.document.id,originalID)
 }
 @MainActor func testCorruptionAndTruncationKeepProjectAndCleanStage() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let source=try fixture(root),file=root.appendingPathComponent("whole.homescene")
  try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
  let bytes=try Data(contentsOf:file),target=WholeHomeStore(directory:root.appendingPathComponent("target")),original=target.document.id
  var header=bytes,body=bytes;header[44] ^= 1;body[body.count-1] ^= 1
  for corrupt in [header,body,Data(bytes.dropLast()),bytes+Data([0])] {
   try corrupt.write(to:file);await target.prepareProjectPackage(file)
   XCTAssertNil(target.pendingProjectImport);XCTAssertEqual(target.document.id,original);XCTAssertTrue(target.document.rooms.isEmpty)
   XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:target.directory.path).contains { $0.hasPrefix(".project-import-") })
  }
 }
 @MainActor func testConcurrentProjectEditRejectsConfirmation() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let source=try fixture(root),file=root.appendingPathComponent("whole.homescene")
  try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
  let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
  await target.prepareProjectPackage(file);let prepared=try XCTUnwrap(target.pendingProjectImport)
  let room=SceneStore(directory:root.appendingPathComponent("客厅"))
  XCTAssertTrue(target.collect(room,name:"本机新编辑"))
  XCTAssertFalse(target.finishProjectImport(prepared));XCTAssertEqual(target.document.rooms.first?.name,"本机新编辑")
 }
 @MainActor func testRemovingPhotoRetainsBackupAndRecoveryRestoresIt() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let project=try fixture(root),file=root.appendingPathComponent("whole.homescene")
  let room=project.document.rooms[0],photo=room.photos[0]
  try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
  await project.prepareProjectPackage(file)
  XCTAssertTrue(project.finishProjectImport(try XCTUnwrap(project.pendingProjectImport)))
  XCTAssertTrue(project.removePhoto(photo.id,roomID:room.id))
  XCTAssertTrue(project.document.rooms[0].photos.isEmpty)
  XCTAssertNotNil(project.verifiedPhotoURL(photo))
  await project.preparePreviousProject(contextID:nil)
  XCTAssertTrue(project.finishProjectImport(try XCTUnwrap(project.pendingProjectImport)))
  XCTAssertEqual(project.document.rooms[0].photos[0].id,photo.id)
  XCTAssertNotNil(project.verifiedPhotoURL(photo))
 }
 @MainActor func testMissingPhotoPreventsExport() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
  let source=try fixture(root),file=root.appendingPathComponent("whole.homescene")
  try FileManager.default.removeItem(at:source.photoURL(source.document.rooms[0].photos[0]))
  XCTAssertThrowsError(try WholeHomePackage.create(document:source.document,directory:source.directory,output:file))
  XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
 }
}

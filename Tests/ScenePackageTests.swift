import XCTest
final class ScenePackageTests:XCTestCase {
 @MainActor func testSingleFileRoundTripAfterRenamePreservesScene() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("source"))
  let source=SceneStore(directory:root.appendingPathComponent("source"))
  let package=root.appendingPathComponent("房间 2.homescene")
  try ScenePackage.create(document:source.document,directory:source.directory,output:package)
  let target=SceneStore(directory:root.appendingPathComponent("target"))
  await target.prepareSceneInput([package])
  XCTAssertFalse(target.packageBusy)
  XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)))
  XCTAssertEqual(target.document.id,source.document.id)
  XCTAssertEqual(target.document.catalog?.objects,source.document.catalog?.objects)
  let hash=try SceneAssetDigests.hash(XCTUnwrap(target.modelURL))
  XCTAssertEqual(hash,source.document.assets?.model)
  XCTAssertEqual(SceneStore(directory:target.directory).document.id,source.document.id)
 }
 @MainActor func testTamperTruncationAndTrailingBytesNeverReplaceCurrentScene() async throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("source"))
  let source=SceneStore(directory:root.appendingPathComponent("source"))
  let package=root.appendingPathComponent("scene.homescene")
  try ScenePackage.create(document:source.document,directory:source.directory,output:package)
  let original=try Data(contentsOf:package),target=SceneStore(directory:root.appendingPathComponent("target")),id=UUID()
  var document=target.document;document.id=id;XCTAssertTrue(target.commit(document))
  var changed=original;changed[changed.count-1] ^= 1
  for bytes in [changed,Data(original.dropLast()),original+Data([0])] {
   try bytes.write(to:package)
   await target.prepareSceneInput([package])
   XCTAssertNil(target.pendingImport);XCTAssertEqual(target.document.id,id);XCTAssertFalse(target.packageBusy)
   XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:target.directory.path).contains { $0.hasPrefix(".package-") })
  }
 }
 @MainActor func testChangedSourceRejectsExportWithoutPartialOutput() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("source"))
  let source=SceneStore(directory:root.appendingPathComponent("source")),output=root.appendingPathComponent("out/scene.homescene")
  try Data("changed".utf8).write(to:try XCTUnwrap(source.modelURL))
  XCTAssertThrowsError(try ScenePackage.create(document:source.document,directory:source.directory,output:output))
  XCTAssertFalse(FileManager.default.fileExists(atPath:output.path))
 }
 func testOversizedHeaderRejectedBeforeExtraction() throws {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
  defer { try? FileManager.default.removeItem(at:root) }
  let input=root.appendingPathComponent("bad.homescene"),target=root.appendingPathComponent("stage")
  try (Data("HSCENE01".utf8)+Data([255,255,255,255])).write(to:input)
  XCTAssertThrowsError(try ScenePackage.extract(input,to:target))
  XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
 }
}

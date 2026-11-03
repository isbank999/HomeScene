import XCTest
final class OptionalCalibrationTests: XCTestCase {
 @MainActor func testStructureOnlyUnlocksBindingsAndCalibrationPreservesSource() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:root) }
  let store = SceneStore(directory:root)
  let wall = PlanSurface(id:UUID(),kind:.wall,startX:0,startZ:0,endX:4,endZ:0,width:4,height:2.65,confidence:"high",curved:false)
  let bytes = Data([1,2,3]); try bytes.write(to:root.appendingPathComponent("room.usdz"))
  try store.installScan(modelFile:"room.usdz",geometry:ScanGeometry(surfaces:[wall]))
  store.setStructureChecked(true); XCTAssertTrue(store.acceptScan())
  let control = ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
  store.bind(control,x:1,y:1,z:1); XCTAssertEqual(store.document.points.count,1)
  let before = store.document.points, accepted = store.document.review?.acceptedAt
  store.setUniformHeight(2.79)
  XCTAssertEqual(store.document.review?.measuredHeight(for:wall.id),2.79)
  XCTAssertEqual(store.document.geometry?.walls[0].height,2.65)
  XCTAssertEqual(store.document.points,before); XCTAssertEqual(store.document.review?.acceptedAt,accepted)
  store.setMeasurement(wallID:wall.id,length:nil,height:2.8)
  XCTAssertEqual(store.document.review?.measuredHeight(for:wall.id),2.8)
  let reload = SceneStore(directory:root)
  XCTAssertEqual(reload.document.review?.uniformHeight,2.79)
  XCTAssertEqual(try Data(contentsOf:reload.modelURL!),bytes)
  store.setUniformHeight(.nan); XCTAssertEqual(store.document.review?.uniformHeight,2.79)
  store.setUniformHeight(nil); XCTAssertNil(store.document.review?.uniformHeight)
  store.setStructureChecked(false); XCTAssertNil(store.document.review?.acceptedAt)
 }
 func testLegacyReviewDecodesAndInvalidHeightRejected() throws {
  let review = try JSONDecoder().decode(ScanReview.self,from:Data("{\"measurements\":{},\"structureChecked\":false}".utf8))
  XCTAssertNil(review.uniformHeight)
  var document = SceneDocument(); document.review = review
  document.review?.uniformHeight = -1
  XCTAssertThrowsError(try document.validated())
 }
}

import XCTest
final class SceneMaterialMatchingTests:XCTestCase {
 private func wall() -> SceneObject { SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],transform:[1,0,0,0,0,1,0,0,0,0,1,0,2,1,3,1]) }
 func testMatchesByCategoryAndTransformRatherThanArrayOrder() {
  let wall = wall()
  let nodes = [SceneRenderNode(key:"wrong",name:"Floor0",transform:wall.transform),SceneRenderNode(key:"correct",name:"Wall7",transform:wall.transform)]
  XCTAssertEqual(SceneMaterialMatching.match(objects:[wall],nodes:nodes)[wall.id],"correct")
 }
 func testExportScaleIsIgnoredButRotationIsChecked() {
  let wall=wall(); var scaled=wall.transform
  for index in 0..<3 { scaled[index] *= 4; scaled[index+4] *= 3; scaled[index+8] *= 0.0001 }
  XCTAssertEqual(SceneMaterialMatching.match(objects:[wall],nodes:[SceneRenderNode(key:"scaled",name:"Wall0",transform:scaled)])[wall.id],"scaled")
  scaled[0] = -scaled[0]
  XCTAssertTrue(SceneMaterialMatching.match(objects:[wall],nodes:[SceneRenderNode(key:"rotated",name:"Wall0",transform:scaled)]).isEmpty)
 }
 func testMissingAmbiguousAndSharedTargetsAreSkipped() {
  let wall = wall()
  let a = SceneRenderNode(key:"a",name:"Wall0",transform:wall.transform)
  let b = SceneRenderNode(key:"b",name:"Wall1",transform:wall.transform)
  XCTAssertTrue(SceneMaterialMatching.match(objects:[wall],nodes:[a,b]).isEmpty)
  let duplicate = SceneObject(id:UUID(),kind:wall.kind,category:wall.category,dimensions:wall.dimensions,transform:wall.transform)
  XCTAssertTrue(SceneMaterialMatching.match(objects:[wall,duplicate],nodes:[a]).isEmpty)
  var matrix=wall.transform; matrix[12]+=0.1
  XCTAssertTrue(SceneMaterialMatching.match(objects:[wall],nodes:[SceneRenderNode(key:"moved",name:"Wall0",transform:matrix)]).isEmpty)
 }
}

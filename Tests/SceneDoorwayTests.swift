import XCTest
import RealityKit
final class SceneDoorwayTests:XCTestCase {
 private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
 @MainActor private func model(_ name:String,x:Float=0,z:Float=0)->ModelEntity {
  let entity=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(1,2,0.1)),materials:[SimpleMaterial()]);entity.name=name;entity.position=SIMD3<Float>(x,0,z);return entity
 }
 private func object(_ kind:SceneObjectKind,x:Double=0,z:Double=0)->SceneObject {
  var transform=identity;transform[12]=x;transform[14]=z
  return SceneObject(id:UUID(),kind:kind,category:kind.rawValue,dimensions:[1,2,0.1],transform:transform)
 }
 private func catalog(_ objects:[SceneObject])->SceneObjectCatalog { SceneObjectCatalog(sceneID:UUID(),modelDigest:String(repeating:"a",count:64),scanDigest:String(repeating:"b",count:64),objects:objects) }
 @MainActor func testOnlyDoorProxiesHideAndClonesAndOriginalVisibilityRemainIntact() {
  let root=Entity(),door=model("Door0"),opening=model("Opening0",z:2),wall=model("Wall0",x:3),window=model("Window0",x:3,z:2)
  for entity in [door,opening,wall,window] { root.addChild(entity) }
  let untouched=root.clone(recursive:true),renderer=SceneDoorwayRenderer()
  let source=catalog([object(.door),object(.opening,z:2),object(.wall,x:3),object(.window,x:3,z:2)])
  renderer.capture(root);XCTAssertEqual(renderer.apply(catalog:source,to:root),2)
  XCTAssertFalse(door.isEnabled);XCTAssertFalse(opening.isEnabled);XCTAssertTrue(wall.isEnabled);XCTAssertTrue(window.isEnabled)
  XCTAssertTrue(untouched.findEntity(named:"Door0")?.isEnabled == true)
  XCTAssertNotNil(door.components[ModelComponent.self])
  renderer.apply(catalog:source,to:root,asOpenings:false);XCTAssertTrue(door.isEnabled);XCTAssertTrue(opening.isEnabled)
  door.isEnabled=false;renderer.capture(root);renderer.apply(catalog:source,to:root);renderer.apply(catalog:source,to:root,asOpenings:false)
  XCTAssertFalse(door.isEnabled)
 }
 @MainActor func testAmbiguousDoorMatchNeverHidesOtherGeometry() {
  let root=Entity(),first=model("Door0"),second=model("Door1"),wall=model("Wall0",x:3)
  for entity in [first,second,wall] { root.addChild(entity) }
  let renderer=SceneDoorwayRenderer();renderer.capture(root)
  XCTAssertEqual(renderer.apply(catalog:catalog([object(.door),object(.wall,x:3)]),to:root),0)
  XCTAssertTrue(first.isEnabled);XCTAssertTrue(second.isEnabled);XCTAssertTrue(wall.isEnabled)
 }
 @MainActor func testWallCutCreatesGapAndSurvivesMaterialResetWithoutChangingSource() {
  let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(4,3,0.1)),materials:[SimpleMaterial()]),door=model("Door0")
  wall.name="Wall0";root.addChild(wall);root.addChild(door)
  let original=wall.model!,clone=root.clone(recursive:true)
  let source=catalog([SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0.1],transform:identity),object(.door)])
  let renderer=SceneDoorwayRenderer();renderer.capture(root);renderer.apply(catalog:source,to:root)
  XCTAssertEqual(renderer.cutWallCount,1);XCTAssertTrue(wall.isEnabled);XCTAssertFalse(door.isEnabled)
  let mesh=wall.model!.mesh
  XCTAssertFalse(mesh === original.mesh)
  XCTAssertTrue(clone.findEntity(named:"Wall0")!.components[ModelComponent.self]!.mesh === original.mesh)
  for model in mesh.contents.models { for part in model.parts {
   let vertices=part.positions.elements,indices=part.triangleIndices!.elements
   for i in stride(from:0,to:indices.count,by:3) {
    let center=(vertices[Int(indices[i])]+vertices[Int(indices[i+1])]+vertices[Int(indices[i+2])])/3
    // No wall face fills the interior of the doorway rectangle.
    XCTAssertFalse(abs(center.x)<0.4999 && abs(center.y)<0.9999)
   }
  } }
  wall.model=original;renderer.apply(catalog:source,to:root)
  XCTAssertTrue(wall.model!.mesh === mesh)
  renderer.apply(catalog:source,to:root,asOpenings:false)
  XCTAssertTrue(wall.model!.mesh === original.mesh);XCTAssertTrue(door.isEnabled)
 }
 @MainActor func testNonBoxWallIsPreserved() {
  let root=Entity(),wall=ModelEntity(mesh:.generateSphere(radius:2),materials:[SimpleMaterial()]),door=model("Door0")
  wall.name="Wall0";root.addChild(wall);root.addChild(door)
  let original=wall.model!.mesh,renderer=SceneDoorwayRenderer()
  renderer.capture(root);renderer.apply(catalog:catalog([object(.wall),object(.door)]),to:root)
  XCTAssertEqual(renderer.cutWallCount,0);XCTAssertTrue(wall.model!.mesh === original);XCTAssertTrue(wall.isEnabled)
 }
 @MainActor func testCartoonWindowCutsRealWindowOnlyAndRoundTripsWithCutaway()throws {
  let root=Entity(),wall=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(4,3,0.1)),materials:[SimpleMaterial()])
  let pane=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(1.4,1.2,0.001)),materials:[SimpleMaterial()])
  wall.name="Wall0";pane.name="Window0";root.addChild(wall);root.addChild(pane)
  var backTransform=identity;backTransform[14]=4
  let back=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0.1],transform:backTransform)
  let window=SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[1.4,1.2,0],transform:identity)
  let source=catalog([SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0.1],transform:identity),back,window])
  let original=wall.model!.mesh,renderer=SceneDoorwayRenderer(),visibility=SceneWallVisibilityRenderer(),windows=CartoonWindowsRenderer()
  renderer.capture(root);visibility.capture(root);windows.capture(root,catalog:source)
  XCTAssertEqual(renderer.apply(catalog:source,to:root,asOpenings:false),0)
  XCTAssertTrue(pane.isEnabled);XCTAssertTrue(wall.model!.mesh === original)
  XCTAssertEqual(renderer.apply(catalog:source,to:root,asOpenings:false,windowsAsOpenings:true),1)
  XCTAssertFalse(pane.isEnabled);XCTAssertEqual(renderer.cutWallCount,1)
  let cut=wall.model!.mesh;XCTAssertFalse(cut === original)
  for model in cut.contents.models { for part in model.parts {
   let vertices=Array(part.positions),indices=Array(part.triangleIndices!)
   for i in stride(from:0,to:indices.count,by:3) {
    let center=(vertices[Int(indices[i])]+vertices[Int(indices[i+1])]+vertices[Int(indices[i+2])])/3
    XCTAssertFalse(abs(center.x)<0.6999 && abs(center.y)<0.5999,"The original wall must not fill the glazed area")
   }
  } }
  windows.apply(style:.toonShaded,to:root)
  let detail=try XCTUnwrap(root.findEntity(named:"HomeScene-CartoonWindow-\(window.id.uuidString)"))
  visibility.apply(catalog:source,camera:[0,2,-5],cutaway:true);renderer.refreshProxyVisibility();windows.updateVisibility(camera:[0,2,-5],cutaway:true)
  XCTAssertFalse(wall.isEnabled);XCTAssertFalse(pane.isEnabled);XCTAssertFalse(detail.isEnabled)
  visibility.apply(catalog:source,camera:[0,2,8],cutaway:true);renderer.refreshProxyVisibility();windows.updateVisibility(camera:[0,2,8],cutaway:true)
  XCTAssertTrue(wall.isEnabled);XCTAssertFalse(pane.isEnabled);XCTAssertTrue(detail.isEnabled)
  visibility.restore();renderer.apply(catalog:source,to:root,asOpenings:false,windowsAsOpenings:false);windows.apply(style:.original,to:root)
  XCTAssertTrue(pane.isEnabled);XCTAssertTrue(wall.model!.mesh === original);XCTAssertNil(root.findEntity(named:"HomeScene-CartoonWindows"))
 }
}

final class DoorwayWallCutTests:XCTestCase {
 private let wall=DoorwayRect(minX:0,minY:0,maxX:4,maxY:3)
 func testOverlappingAndClippedOpeningsRemoveTheirUnionOnce() {
  let cells=DoorwayWallCut.cells(wall:wall,holes:[DoorwayRect(minX:1,minY:-1,maxX:2,maxY:2),DoorwayRect(minX:1.5,minY:0,maxX:3,maxY:2)])!
  XCTAssertEqual(cells.reduce(0) { $0+$1.area },8,accuracy:0.000001)
  XCTAssertTrue(cells.allSatisfy { $0.isValid && $0.minX >= 0 && $0.maxX <= 4 && $0.minY >= 0 && $0.maxY <= 3 })
 }
 func testUnrelatedAndInvalidOpeningsDoNotReplaceWall() {
  XCTAssertNil(DoorwayWallCut.cells(wall:wall,holes:[DoorwayRect(minX:5,minY:0,maxX:6,maxY:2),DoorwayRect(minX:Double.nan,minY:0,maxX:2,maxY:2)]))
  XCTAssertNil(DoorwayWallCut.cells(wall:wall,holes:Array(repeating:wall,count:33)))
 }
 func testOpeningCoveringWholeWallLeavesNoCells() {
  XCTAssertEqual(DoorwayWallCut.cells(wall:wall,holes:[DoorwayRect(minX:-1,minY:-1,maxX:5,maxY:4)]),[])
 }
}

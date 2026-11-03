import XCTest
import RealityKit
final class FurniturePlacementTests:XCTestCase {
 private let digest=String(repeating:"a",count:64)
 private func object() ->SceneObject {
  let a=30.0*Double.pi/180
  return SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[0.6,1.0,0.6],transform:[cos(a),0,sin(a),0,0,1,0,0,-sin(a),0,cos(a),0,2,0.5,3,1])
 }
 private func model(_ object:SceneObject)->FurnitureModelRecord {
  FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"椅子",issue:.shape,digest:digest,sourceDimensions:object.dimensions,imageCount:0,createdAt:Date(),imported:true)
 }
 private func placement(_ model:FurnitureModelRecord)->FurniturePlacement {
  FurniturePlacement(objectID:model.objectID,modelID:model.id,sourceScanDigest:model.sourceScanDigest,x:2,y:0,z:3,heading:30,scale:0.5)
 }
 private func catalog(_ object:SceneObject)->SceneObjectCatalog { SceneObjectCatalog(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[object]) }
 @MainActor private func original(_ object:SceneObject,name:String="Chair0")->ModelEntity {
  let entity=ModelEntity(mesh:.generateBox(size:0.5),materials:[SimpleMaterial()]);entity.name=name
  let m=object.transform.map(Float.init);entity.transform.matrix=simd_float4x4(columns:(SIMD4(m[0...3]),SIMD4(m[4...7]),SIMD4(m[8...11]),SIMD4(m[12...15])))
  return entity
 }
 func testUniformFittingAndUndoNeverAlterSourceObjectOrIdentity() throws {
  let object=object(),record=model(object),bounds=FurnitureModelBounds(min:[-1,0,-1],max:[1,4,1])
  let fitted=try XCTUnwrap(FurniturePlacement.fitted(record:record,object:object,bounds:bounds))
  XCTAssertEqual(fitted.scale,0.25,accuracy:0.00001);XCTAssertEqual(fitted.y,0);XCTAssertEqual(fitted.heading,30,accuracy:0.00001)
  var draft=FurniturePlacementDraft(fitted),changed=fitted;changed.heading = -61.2;changed.x += 0.25
  draft.set(changed);draft.undo();XCTAssertEqual(draft.value,fitted);draft.redo();XCTAssertEqual(draft.value,changed)
  var invalid=changed;invalid.scale = -.infinity;draft.set(invalid);XCTAssertEqual(draft.value,changed)
  let other=placement(model(object));draft.set(other);XCTAssertEqual(draft.value,changed)
  XCTAssertEqual(object.transform[12],2);XCTAssertEqual(object.dimensions,[0.6,1,0.6])
 }
 @MainActor func testReplacementKeepsBottomPivotOriginalTemplateAndUnrelatedGeometry() throws {
  let object=object(),record=model(object),pose=placement(record),root=Entity(),original=original(object)
  root.addChild(original);let wall=ModelEntity(mesh:.generateBox(size:2),materials:[SimpleMaterial()]);wall.name="Wall0";root.addChild(wall)
  let sourceClone=root.clone(recursive:true),template=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(2,4,2)),materials:[SimpleMaterial()])
  template.position=[4,6,-2]
  let templateTransform=template.transform
  var calls=0,states:[Bool]=[]
  let renderer=FurnitureSceneRenderer { _,completion in calls += 1;completion(.success(template)) }
  renderer.capture(root)
  let item=FurnitureRenderItem(record:record,placement:pose,url:URL(fileURLWithPath:"/fixture.usdz"))
  renderer.apply([item],catalog:catalog(object),to:root) { busy,message in states.append(busy);XCTAssertNil(message) }
  XCTAssertEqual(states,[true,false]);XCTAssertEqual(renderer.activeCount,1);XCTAssertFalse(original.isEnabled);XCTAssertTrue(wall.isEnabled)
  let wrapper=try XCTUnwrap(root.findEntity(named:"HomeSceneFurniture-"+record.id.uuidString)),bounds=wrapper.visualBounds(relativeTo:root)
  XCTAssertEqual(bounds.min.y,Float(pose.y),accuracy:0.0001);XCTAssertEqual(bounds.center.x,Float(pose.x),accuracy:0.0001);XCTAssertEqual(bounds.center.z,Float(pose.z),accuracy:0.0001)
  let axis=wrapper.orientation.act(SIMD3<Float>(1,0,0)),angle=Float(pose.heading*Double.pi/180)
  XCTAssertEqual(axis.x,cos(angle),accuracy:0.0001);XCTAssertEqual(axis.z,sin(angle),accuracy:0.0001)
  XCTAssertEqual(bounds.extents.y,2,accuracy:0.0001);XCTAssertEqual(wrapper.scale.x,Float(pose.scale),accuracy:0.0001)
  XCTAssertEqual(template.transform,templateTransform);XCTAssertTrue(sourceClone.findEntity(named:"Chair0")!.isEnabled)
  var moved=pose;moved.x=5
  renderer.apply([FurnitureRenderItem(record:record,placement:moved,url:item.url)],catalog:catalog(object),to:root) { _,_ in }
  XCTAssertEqual(calls,1);XCTAssertEqual(renderer.activeCount,1)
  renderer.apply([],catalog:catalog(object),to:root) { _,_ in };XCTAssertTrue(original.isEnabled);XCTAssertEqual(renderer.activeCount,0)
 }
 @MainActor func testFailureLateCompletionAndAmbiguityNeverHideOriginal() {
  let object=object(),record=model(object),item=FurnitureRenderItem(record:record,placement:placement(record),url:URL(fileURLWithPath:"/fixture.usdz"))
  let root=Entity(),original=original(object);root.addChild(original)
  var callback:((Result<Entity,Error>)->Void)?
  let renderer=FurnitureSceneRenderer { _,completion in callback=completion };renderer.capture(root)
  var message:String?
  renderer.apply([item],catalog:catalog(object),to:root) { _,error in message=error }
  XCTAssertTrue(original.isEnabled);callback?(.failure(SceneTransferError.invalidModel));XCTAssertNotNil(message);XCTAssertTrue(original.isEnabled)
  renderer.clear();renderer.apply([item],catalog:catalog(object),to:root) { _,_ in }
  renderer.clear();callback?(.success(ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()])))
  XCTAssertEqual(renderer.activeCount,0);XCTAssertTrue(original.isEnabled)
  root.addChild(self.original(object,name:"Chair1"));renderer.capture(root)
  renderer.apply([item],catalog:catalog(object),to:root) { _,error in message=error }
  XCTAssertNotNil(message);XCTAssertEqual(renderer.activeCount,0);XCTAssertTrue(original.isEnabled)
 }
 @MainActor func testModelDigestChangeDoesNotReuseOldTemplate() {
  let object=object(),record=model(object),root=Entity();root.addChild(original(object))
  var calls=0
  let renderer=FurnitureSceneRenderer { _,completion in calls += 1;completion(.success(ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]))) };renderer.capture(root)
  let item=FurnitureRenderItem(record:record,placement:placement(record),url:URL(fileURLWithPath:"/fixture.usdz"))
  renderer.apply([item],catalog:catalog(object),to:root) { _,_ in }
  let changed=FurnitureModelRecord(id:record.id,objectID:record.objectID,sourceScanDigest:digest,title:record.title,issue:.shape,digest:String(repeating:"b",count:64),sourceDimensions:record.sourceDimensions,imageCount:0,createdAt:record.createdAt)
  renderer.apply([FurnitureRenderItem(record:changed,placement:item.placement,url:item.url)],catalog:catalog(object),to:root) { _,_ in }
  XCTAssertEqual(calls,2)
 }
}

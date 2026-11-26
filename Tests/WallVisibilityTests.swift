import XCTest
import RealityKit

final class WallVisibilityTests:XCTestCase {
    @MainActor func testGeneratedWallGroupHidesCellsAndDecorButKeepsWardrobe()throws {
        let c=catalog(),root=Entity(),front=c.objects[2],group=Entity()
        let name="HSWall_"+UUID().uuidString.replacingOccurrences(of:"-",with:"")+"_"+front.id.uuidString.replacingOccurrences(of:"-",with:"")
        group.name=name;root.addChild(group)
        let cell=ModelEntity(mesh:.generateBox(size:0.2),materials:[SimpleMaterial()])
        let art=ModelEntity(mesh:.generateBox(size:0.1),materials:[SimpleMaterial()]);group.addChild(cell);group.addChild(art)
        let wardrobe=ModelEntity(mesh:.generateBox(size:0.3),materials:[SimpleMaterial()]);wardrobe.name="Wardrobe";root.addChild(wardrobe)
        let renderer=SceneWallVisibilityRenderer();renderer.capture(root)
        renderer.apply(catalog:c,camera:[0,3,5],cutaway:true,names:[front.id:name])
        XCTAssertFalse(group.isEnabled);XCTAssertTrue(cell.isEnabled);XCTAssertTrue(art.isEnabled);XCTAssertTrue(wardrobe.isEnabled)
        renderer.restore();XCTAssertTrue(group.isEnabled);XCTAssertTrue(wardrobe.isEnabled)
    }
    private let digest=String(repeating:"a",count:64)
    private func catalog()->SceneObjectCatalog {
        func wall(_ x:Double,_ z:Double,_ side:Bool)->SceneObject {
            let transform:[Double]=side ? [0,0,-1,0,0,1,0,0,1,0,0,0,x,1.4,z,1]:[1,0,0,0,0,1,0,0,0,0,1,0,x,1.4,z,1]
            return .init(id:UUID(),kind:.wall,category:"wall",dimensions:[4,2.8,0.1],transform:transform)
        }
        return .init(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[wall(0,-2,false),wall(2,0,true),wall(0,2,false),wall(-2,0,true)])
    }
    func testCameraSideRotationHysteresisAndInvalidInputs() {
        let c=catalog(),front=c.objects[2].id,right=c.objects[1].id
        XCTAssertEqual(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[0,3,5]),[front])
        XCTAssertEqual(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[5,3,0]),[right])
        XCTAssertEqual(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[0,3,-5]),[c.objects[0].id])
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[2.06,1,0]).isEmpty)
        XCTAssertEqual(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[2.06,1,0],previous:[right]),[right])
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[2.02,1,0],previous:[right]).isEmpty)
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[0,20,0]).isEmpty)
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:c,camera:[.nan,0,0]).isEmpty)
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:nil,camera:[0,1,5]).isEmpty)
    }
    func testWindowFollowsItsWallAndInteriorAmbiguousWallStays() {
        let c=catalog(),front=c.objects[2]
        let window=SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[1,1,0.1],transform:front.transform)
        var middleTransform=front.transform;middleTransform[14]=0
        let interior=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[0.5,2.8,0.1],transform:middleTransform)
        let full=SceneObjectCatalog(sceneID:c.sceneID,modelDigest:digest,scanDigest:digest,objects:c.objects+[window,interior])
        let hidden=SceneCutawayGeometry.hiddenObjects(catalog:full,camera:[0,3,5])
        XCTAssertTrue(hidden.contains(front.id));XCTAssertTrue(hidden.contains(window.id));XCTAssertFalse(hidden.contains(interior.id))
        let distant=SceneCutawayGeometry.hiddenObjects(catalog:full,camera:[0,3,-5])
        XCTAssertFalse(distant.contains(window.id))
    }
    func testRotatedTranslatedCatalogAndUnmatchedWallKeepItsPane() {
        let c=catalog(),angle=37.0*Double.pi/180,cs=cos(angle),sn=sin(angle)
        func rotate(_ m:[Double])->[Double] {
            var result=m
            for column in 0..<4 { let x=m[column*4],z=m[column*4+2];result[column*4]=cs*x+sn*z;result[column*4+2] = -sn*x+cs*z }
            result[12]+=7.3;result[14] -= 4.7;return result
        }
        let rotated=SceneObjectCatalog(sceneID:c.sceneID,modelDigest:digest,scanDigest:digest,objects:c.objects.map { SceneObject(id:$0.id,kind:$0.kind,category:$0.category,dimensions:$0.dimensions,transform:rotate($0.transform)) })
        XCTAssertEqual(SceneCutawayGeometry.hiddenObjects(catalog:rotated,camera:[sn*5+7.3,3,cs*5-4.7]),[c.objects[2].id])
        let window=SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[1,1,0.1],transform:c.objects[2].transform)
        let full=SceneObjectCatalog(sceneID:c.sceneID,modelDigest:digest,scanDigest:digest,objects:c.objects+[window])
        let matched=Set(c.objects.filter { $0.id != c.objects[2].id }.map(\.id))
        XCTAssertTrue(SceneCutawayGeometry.hiddenObjects(catalog:full,camera:[0,3,5],eligibleWalls:matched).isEmpty)
    }
    @MainActor func testDisplayRestorePreservesMeshAndOtherLayersAndAmbiguitySkips() {
        let c=catalog(),root=Entity(),renderer=SceneWallVisibilityRenderer()
        var walls:[ModelEntity]=[]
        for (i,object) in c.objects.enumerated() {
            let node=ModelEntity(mesh:.generateBox(size:[4,2.8,0.1]),materials:[SimpleMaterial()]);node.name="Wall\(i)"
            let t=object.transform
            node.transform=Transform(matrix:.init(columns:(SIMD4<Float>(Float(t[0]),Float(t[1]),Float(t[2]),0),SIMD4<Float>(Float(t[4]),Float(t[5]),Float(t[6]),0),SIMD4<Float>(Float(t[8]),Float(t[9]),Float(t[10]),0),SIMD4<Float>(Float(t[12]),Float(t[13]),Float(t[14]),1))))
            root.addChild(node);walls.append(node)
        }
        let door=Entity();door.isEnabled=false;root.addChild(door)
        let original=walls[2].model!.mesh;walls[0].isEnabled=false
        renderer.capture(root);renderer.apply(catalog:c,camera:[0,3,5],cutaway:true)
        XCTAssertEqual(renderer.hiddenCount,1);XCTAssertFalse(walls[2].isEnabled);XCTAssertFalse(walls[0].isEnabled)
        renderer.apply(catalog:c,camera:[5,3,0],cutaway:true)
        XCTAssertTrue(walls[2].isEnabled);XCTAssertFalse(walls[1].isEnabled)
        renderer.apply(catalog:c,camera:[5,3,0],cutaway:false)
        XCTAssertEqual(renderer.hiddenCount,0);XCTAssertTrue(walls[1].isEnabled);XCTAssertFalse(walls[0].isEnabled);XCTAssertFalse(door.isEnabled)
        XCTAssertTrue(walls[2].model!.mesh === original)
        let duplicate=walls[2].clone(recursive:true);root.addChild(duplicate);renderer.capture(root)
        renderer.apply(catalog:c,camera:[0,3,5],cutaway:true)
        XCTAssertEqual(renderer.hiddenCount,0);XCTAssertTrue(walls[2].isEnabled);XCTAssertTrue(duplicate.isEnabled)
    }
    @MainActor func testAuthoredDoorAndWindowComponentsFollowCutawayWithoutBeingDoorProxies()throws {
        let base=catalog(),front=base.objects[2],root=Entity()
        let wall=ModelEntity(mesh:.generateBox(size:[4,2.8,0.1]),materials:[SimpleMaterial()]);wall.name="Wall2";wall.position=[0,1.4,2];root.addChild(wall)
        let door=SceneObject(id:UUID(),kind:.door,category:"door",dimensions:[0.9,2.1,0.1],transform:front.transform)
        let window=SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[1,1,0.1],transform:front.transform)
        let full=SceneObjectCatalog(sceneID:base.sceneID,modelDigest:digest,scanDigest:digest,objects:base.objects+[door,window])
        let leaf=ModelEntity(mesh:.generateBox(size:0.3),materials:[SimpleMaterial()]);leaf.name="HSFixture_\(door.id.uuidString)_Leaf";root.addChild(leaf)
        let sill=ModelEntity(mesh:.generateBox(size:0.2),materials:[SimpleMaterial()]);sill.name="HSFixture_\(window.id.uuidString)_Sill";root.addChild(sill)
        let unrelated=ModelEntity(mesh:.generateBox(size:0.2),materials:[SimpleMaterial()]);unrelated.name="HSFixture_\(UUID().uuidString)_Frame";root.addChild(unrelated)
        let cut=SceneWallVisibilityRenderer();cut.capture(root);cut.apply(catalog:full,camera:[0,3,5],cutaway:true)
        XCTAssertFalse(wall.isEnabled);XCTAssertFalse(leaf.isEnabled);XCTAssertFalse(sill.isEnabled);XCTAssertTrue(unrelated.isEnabled)
        cut.restore();XCTAssertTrue(wall.isEnabled);XCTAssertTrue(leaf.isEnabled);XCTAssertTrue(sill.isEnabled)
        let doorRenderer=SceneDoorwayRenderer();doorRenderer.capture(root)
        XCTAssertEqual(doorRenderer.apply(catalog:full,to:root,asOpenings:true),0)
        XCTAssertTrue(leaf.isEnabled)
    }

}

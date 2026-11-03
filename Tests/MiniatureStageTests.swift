import XCTest
import RealityKit
import simd

final class MiniatureStageTests:XCTestCase {
    private let digest=String(repeating:"a",count:64)
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func floor(_ points:[SIMD2<Float>],_ faces:[UInt32])->MiniatureStageGeometry.Footprint? {
        MiniatureStageGeometry.footprint(vertices:points.map { [$0.x,0,$0.y] },indices:faces)
    }
    func testConcaveFloorKeepsMissingCornerAndRealArea()throws {
        let p:[SIMD2<Float>]=[[0,0],[4,0],[4,2],[2,2],[2,4],[0,4]]
        let value=try XCTUnwrap(floor(p,[0,1,3,1,2,3,0,3,5,3,4,5]))
        XCTAssertEqual(value.area,12,accuracy:0.0001);XCTAssertEqual(value.boundary.count,6)
        XCTAssertTrue(value.contains([1,3]));XCTAssertTrue(value.contains([3,1]));XCTAssertFalse(value.contains([3,3]))
    }
    func testHoleAndDisconnectedFloorPiecesRemainEmptyBetweenTriangles()throws {
        let ring:[SIMD2<Float>]=[[-2,-2],[2,-2],[2,2],[-2,2],[-1,-1],[1,-1],[1,1],[-1,1]]
        let faces:[UInt32]=[0,1,5,0,5,4,1,2,6,1,6,5,2,3,7,2,7,6,3,0,4,3,4,7]
        let value=try XCTUnwrap(floor(ring,faces))
        XCTAssertEqual(value.area,12,accuracy:0.0001);XCTAssertEqual(value.boundary.count,8)
        XCTAssertFalse(value.contains([0,0]));XCTAssertTrue(value.contains([1.5,0]))
        let islands=try XCTUnwrap(floor([[0,0],[1,0],[0,1],[4,0],[5,0],[4,1]],[0,1,2,3,4,5]))
        XCTAssertFalse(islands.contains([2.5,0.2]));XCTAssertEqual(islands.boundary.count,6)
    }
    func testWeldedFlatShadedTrianglesIgnoreBottomFacesAndRejectUnsafeMesh()throws {
        let raw:[SIMD3<Float>]=[[0,0,0],[2,0,0],[2,0,2],[0,0,0],[2,0,2],[0,0,2],[0,-0.1,0],[2,-0.1,0],[2,-0.1,2]]
        let value=try XCTUnwrap(MiniatureStageGeometry.footprint(vertices:raw,indices:[0,1,2,3,4,5,6,7,8]))
        XCTAssertEqual(value.vertices.count,4);XCTAssertEqual(value.indices.count,6);XCTAssertEqual(value.bottomY,-0.1,accuracy:1e-6)
        XCTAssertNil(MiniatureStageGeometry.footprint(vertices:[[0,0,0],[2,0.2,0],[0,0,2]],indices:[0,1,2]))
        XCTAssertNil(MiniatureStageGeometry.footprint(vertices:[[0,0,0],[2,0,0],[0,0,2]],indices:[0,1,9]))
        XCTAssertNil(MiniatureStageGeometry.footprint(vertices:[[0,0,0],[.nan,0,0],[0,0,2]],indices:[0,1,2]))
        XCTAssertNil(floor([[0,0],[2,0],[0,2],[0,-2],[1,1]],[0,1,2,1,0,3,0,1,4]))
        XCTAssertNil(MiniatureStageGeometry.footprint(vertices:Array(repeating:[0,0,0],count:40_001),indices:[0,1,2]))
    }
    private func catalog(furniture:[SceneObject]=[])->SceneObjectCatalog {
        let floor=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[4,0.1,4],transform:identity)
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,2.8,0.1],transform:identity)
        return .init(sceneID:UUID(),modelDigest:digest,scanDigest:digest,objects:[wall,floor]+furniture)
    }
    private func furniture(_ x:Double=0,_ z:Double=0,bottom:Double=0,width:Double=1,depth:Double=0.6)->SceneObject {
        var t=identity;t[12]=x;t[13]=bottom+0.5;t[14]=z
        return .init(id:UUID(),kind:.furniture,category:"chair",dimensions:[width,1,depth],transform:t)
    }
    func testContactFollowsVisibleReplacementAndSkipsFloatingOutsideAndHoleObjects()throws {
        let floor=try XCTUnwrap(floor([[-2,-2],[2,-2],[2,2],[-2,2]],[0,1,2,0,2,3]))
        let original=furniture(),floating=furniture(1,1,bottom:0.5),outside=furniture(7,7)
        let p=FurniturePlacement(objectID:original.id,modelID:UUID(),sourceScanDigest:digest,x:1,y:0,z:0,heading:37,scale:1)
        let bounds=FurnitureModelBounds(min:[-0.3,0,-0.2],max:[0.3,1,0.2])
        let geometry=FurnitureVisibleGeometry(modelID:p.modelID,digest:digest,placement:p,localBounds:bounds,uncleanedBounds:bounds)
        let contacts=MiniatureStageGeometry.contacts(catalog:catalog(furniture:[original,floating,outside]),visibleGeometry:[p.modelID:geometry],floor:floor)
        XCTAssertEqual(contacts.count,1);XCTAssertEqual(contacts[0].center,[1,0]);XCTAssertEqual(contacts[0].heading,37*Double.pi/180,accuracy:1e-10)
        XCTAssertGreaterThan(MiniatureStageGeometry.opacity(at:[1,0],contacts:contacts),0.2)
        XCTAssertEqual(MiniatureStageGeometry.opacity(at:[-1.8,-1.8],contacts:contacts),0)
        let many=(0..<70).map { _ in furniture() }
        XCTAssertEqual(MiniatureStageGeometry.contacts(catalog:catalog(furniture:many),visibleGeometry:[:],floor:floor).count,32)
    }
    func testObliqueContactLongAxisUsesInverseRotation() {
        let angle=37*Double.pi/180,c=cos(angle),s=sin(angle)
        let contact=MiniatureStageGeometry.Contact(id:UUID(),center:[0,0],radii:[2,0.3],heading:angle,opacity:0.23)
        let along=MiniatureStageGeometry.opacity(at:[c,s],contacts:[contact])
        let across=MiniatureStageGeometry.opacity(at:[-s,c],contacts:[contact])
        XCTAssertEqual(along,0.23*exp(-1.65/4),accuracy:1e-12);XCTAssertGreaterThan(along,0.1);XCTAssertEqual(across,0)
    }
    @MainActor func testRendererIsSiblingPreservesBoundsSourceAndStyleRoundTrip()throws {
        let parent=Entity(),room=Entity();parent.addChild(room);room.position=[7,2,-3];room.orientation=simd_quatf(angle:0.5,axis:[0,1,0])
        let node=ModelEntity(mesh:.generateBox(size:[4,0.1,4]),materials:[SimpleMaterial()]);node.name="Floor0";room.addChild(node)
        let original=node.model!.mesh,before=room.visualBounds(relativeTo:parent),renderer=MiniatureStageRenderer()
        renderer.capture(room,catalog:catalog());XCTAssertEqual(renderer.floorCount,1)
        renderer.apply(style:.toonShaded,to:room,displayParent:parent)
        XCTAssertTrue(renderer.isEnabled);XCTAssertEqual(parent.children.count,2);XCTAssertEqual(room.children.count,1)
        let stage=try XCTUnwrap(parent.children.first { $0.name == "HomeScene-MiniatureStage" })
        let actual=stage.transformMatrix(relativeTo:parent),expected=room.transformMatrix(relativeTo:parent)
        for c in 0..<4 { for r in 0..<4 { XCTAssertEqual(actual[c][r],expected[c][r],accuracy:0.00001) } }
        XCTAssertEqual(room.visualBounds(relativeTo:parent).min,before.min);XCTAssertEqual(room.visualBounds(relativeTo:parent).max,before.max)
        XCTAssertTrue(node.model!.mesh === original);XCTAssertNil(stage.components[CollisionComponent.self])
        for child in stage.children { XCTAssertNil(child.components[CollisionComponent.self]) }
        let plinth=try XCTUnwrap(stage.children.first?.components[ModelComponent.self])
        for model in plinth.mesh.contents.models { for part in model.parts {
            let positions=Array(part.positions),normals=Array(part.normals!)
            for i in positions.indices where abs(normals[i].y)<0.1 {
                XCTAssertGreaterThan(positions[i].x*normals[i].x+positions[i].z*normals[i].z,0,"Side normals must face away from the rectangle center")
            }
        } }
        renderer.apply(style:.original,to:room,displayParent:parent);XCTAssertFalse(renderer.isEnabled);XCTAssertEqual(renderer.floorCount,1);XCTAssertEqual(parent.children.count,1)
        renderer.apply(style:.toonOutlined,to:room,displayParent:parent,lighting:.night);XCTAssertTrue(renderer.isEnabled)
        room.position=[3,1,4];renderer.apply(style:.toonOutlined,to:room,displayParent:parent,lighting:.night)
        let moved=try XCTUnwrap(parent.children.first { $0.name == "HomeScene-MiniatureStage" })
        for axis in 0..<3 { XCTAssertEqual(moved.position[axis],room.position[axis],accuracy:0.00001) }
        renderer.clear();XCTAssertFalse(renderer.isEnabled);XCTAssertEqual(renderer.floorCount,0);XCTAssertEqual(parent.children.count,1)
    }
    @MainActor func testMissingAmbiguousAndTiltedFloorHaveNoInventedStage() {
        let parent=Entity(),room=Entity();parent.addChild(room);let renderer=MiniatureStageRenderer(),c=catalog()
        renderer.capture(room,catalog:c);renderer.apply(style:.toonShaded,to:room,displayParent:parent);XCTAssertFalse(renderer.isEnabled)
        for _ in 0..<2 { let node=ModelEntity(mesh:.generateBox(size:[4,0.1,4]),materials:[SimpleMaterial()]);node.name="Floor0";room.addChild(node) }
        renderer.capture(room,catalog:c);XCTAssertEqual(renderer.floorCount,0)
        Array(room.children).forEach { $0.removeFromParent() };let node=ModelEntity(mesh:.generateBox(size:[4,0.1,4]),materials:[SimpleMaterial()]);node.name="Floor0";node.orientation=simd_quatf(angle:0.2,axis:[1,0,0]);room.addChild(node)
        renderer.capture(room,catalog:c);XCTAssertEqual(renderer.floorCount,0)
    }
}

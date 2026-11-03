import XCTest
import RealityKit
import simd

final class SolidScanDisplayTests: XCTestCase {
    @MainActor private func box(_ kind: String,size: SIMD3<Float>,position: SIMD3<Float>,parent: Entity) -> ModelEntity {
        let entity = ModelEntity(mesh:.generateBox(size:size),materials:[SimpleMaterial()])
        entity.name = "HomeScene_Solid_"+kind+"_"+UUID().uuidString.replacingOccurrences(of:"-",with:"_")
        entity.position = position; parent.addChild(entity); return entity
    }
    @MainActor private func room() -> (Entity,ModelEntity,ModelEntity,ModelEntity,ModelEntity) {
        let root = Entity()
        let floor = box("Floor",size:[4,0.02,4],position:[0,0,0],parent:root)
        let ceiling = box("Ceiling",size:[4,0.02,4],position:[0,2.8,0],parent:root)
        let near = box("Wall",size:[4,2.8,0.02],position:[0,1.4,2],parent:root)
        let far = box("Wall",size:[4,2.8,0.02],position:[0,1.4,-2],parent:root)
        return (root,floor,ceiling,near,far)
    }
    @MainActor func testCutawayRestoresOriginalFlagsMeshAndPoseWithoutChangingCachedSource() {
        let (source,_,_,_,_) = room(),copy = source.clone(recursive:true)
        let renderer = SolidScanDisplayRenderer(),sourceFlags = source.children.map(\.isEnabled)
        let copied = copy.children.compactMap { $0 as? ModelEntity }
        let meshes = copied.map { $0.model!.mesh },transforms = copied.map(\.transform)
        copied[0].isEnabled = false
        renderer.capture(copy)
        renderer.apply(style:.toonShaded,camera:[0,4,8],cutaway:true)
        XCTAssertEqual(renderer.hiddenCount,2)
        XCTAssertFalse(copied[2].isEnabled); XCTAssertTrue(copied[3].isEnabled)
        XCTAssertEqual(source.children.map(\.isEnabled),sourceFlags)
        renderer.apply(style:.original,camera:[0,4,8],cutaway:false)
        XCTAssertEqual(renderer.hiddenCount,0)
        XCTAssertFalse(copied[0].isEnabled)
        XCTAssertTrue(copied[1].isEnabled); XCTAssertTrue(copied[2].isEnabled)
        for index in copied.indices {
            XCTAssertTrue(copied[index].model!.mesh === meshes[index]); XCTAssertEqual(copied[index].transform,transforms[index])
        }
    }
    @MainActor func testOppositeCameraChangesTheNearWallAndInsideCameraKeepsWalls() {
        let (root,floor,ceiling,front,back) = room(),renderer = SolidScanDisplayRenderer()
        renderer.capture(root)
        renderer.apply(style:.toonShaded,camera:[0,4,8],cutaway:true)
        XCTAssertFalse(front.isEnabled); XCTAssertTrue(back.isEnabled)
        renderer.apply(style:.toonOutlined,camera:[0,4,-8],cutaway:true)
        XCTAssertTrue(front.isEnabled); XCTAssertFalse(back.isEnabled)
        renderer.apply(style:.original,camera:[0,1,0],cutaway:true)
        XCTAssertTrue(front.isEnabled); XCTAssertTrue(back.isEnabled)
        XCTAssertTrue(floor.isEnabled); XCTAssertFalse(ceiling.isEnabled)
        XCTAssertEqual(renderer.hiddenCount,1)
        renderer.clear(); XCTAssertTrue(ceiling.isEnabled)
    }
    @MainActor func testUnknownGeometryCentralWallsAndNonPlanarCornerChunksStayVisible() {
        let (root,_,_,_,_) = room(),renderer = SolidScanDisplayRenderer()
        let center = box("Wall",size:[3,2,0.02],position:[0,1,0.2],parent:root)
        let corner = box("Wall",size:[1,2,1],position:[1.5,1,1.5],parent:root)
        let other = box("Other",size:[1,2,1],position:[0,1,2],parent:root)
        let unknown = box("Wall",size:[4,2.8,0.02],position:[0,1.4,2],parent:root)
        unknown.name = "HomeScene_Solid_Wall_unverified"
        renderer.capture(root); renderer.apply(style:.toonShaded,camera:[0,4,8],cutaway:true)
        for entity in [center,corner,other,unknown] { XCTAssertTrue(entity.isEnabled) }
    }
    @MainActor func testRotatedRoomUsesActualWallPlaneAndMeshInstanceCoordinates() {
        let (root,_,_,front,back) = room(),renderer = SolidScanDisplayRenderer(),wrapper = Entity()
        wrapper.addChild(root); root.orientation = simd_quatf(angle:.pi/4,axis:[0,1,0])
        renderer.capture(wrapper)
        let eye = root.convert(position:SIMD3<Float>(0,4,8),to:wrapper)
        renderer.apply(style:.toonShaded,camera:[Double(eye.x),Double(eye.y),Double(eye.z)],cutaway:true)
        XCTAssertFalse(front.isEnabled); XCTAssertTrue(back.isEnabled)
        renderer.restore(); XCTAssertTrue(front.isEnabled)
    }
    @MainActor func testInvalidCameraOnlyHidesCeilingAndRecaptureRestoresPreviousRoom() {
        let (root,_,ceiling,front,back) = room(),renderer = SolidScanDisplayRenderer()
        renderer.capture(root); renderer.apply(style:.toonShaded,camera:[0,4,8],cutaway:true)
        renderer.apply(style:.toonShaded,camera:[Double.nan,0,0],cutaway:true)
        XCTAssertTrue(front.isEnabled); XCTAssertTrue(back.isEnabled); XCTAssertFalse(ceiling.isEnabled)
        renderer.capture(Entity())
        XCTAssertTrue(ceiling.isEnabled); XCTAssertEqual(renderer.hiddenCount,0)
    }
}

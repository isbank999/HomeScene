import XCTest
import RealityKit
import simd

final class CartoonWindowsTests: XCTestCase {
    private let identity: [Double] = [1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private let digest = String(repeating:"a", count:64)
    private func object(_ kind: SceneObjectKind, width: Double = 2, height: Double = 1.5, x: Double = 0, y: Double = 0, z: Double = 0, heading: Double = 0) -> SceneObject {
        var t = identity
        let c = cos(heading), s = sin(heading)
        t[0] = c; t[2] = -s; t[8] = s; t[10] = c; t[12] = x; t[13] = y; t[14] = z
        return .init(id:UUID(), kind:kind, category:kind.rawValue, dimensions:[width,height,0], transform:t)
    }
    private func floor(z: Double = 2) -> SceneObject {
        let t: [Double] = [1,0,0,0,0,0,-1,0,0,1,0,0,0,-1.5,z,1]
        return .init(id:UUID(), kind:.floor, category:"floor", dimensions:[4,4,0], transform:t)
    }
    private func catalog(_ objects: [SceneObject]) -> SceneObjectCatalog {
        .init(sceneID:UUID(), modelDigest:digest, scanDigest:digest, objects:objects)
    }
    private func bay(depth: Double = 0.46, inward: Double = 1) -> (SceneObject, [SceneObject]) {
        let window = object(.window)
        let left = object(.wall, width:depth, height:2.8, x:-1.1, y:-0.1, z:inward*depth/2, heading:.pi/2)
        let right = object(.wall, width:depth, height:2.8, x:1.1, y:-0.1, z:inward*depth/2, heading:.pi/2)
        let inner = object(.opening, width:2.2, height:2.3, y:-0.3, z:inward*depth)
        let rear = object(.wall, width:2.2, height:2.5, y:-0.1)
        return (window, [window,left,right,inner,rear,floor(z:inward*2)])
    }
    func testExplicitWindowsOnlyAndOrdinaryWindowUsesShallowDecoration() throws {
        let window = object(.window), opening = object(.opening, x:4), door = object(.door, x:7)
        let values = CartoonWindowGeometry.proposals(catalog:catalog([window,opening,door,object(.wall),floor()]))
        let value = try XCTUnwrap(values.first)
        XCTAssertEqual(values.count,1); XCTAssertEqual(value.windowID,window.id)
        XCTAssertEqual(value.sillDepth,0.10,accuracy:1e-10); XCTAssertNil(value.confirmedBayDepth)
        XCTAssertEqual(value.inwardSign,1); XCTAssertTrue(value.supportingWallIDs.isEmpty)
        XCTAssertEqual(value.transform,window.transform)
        XCTAssertEqual(value.parts.filter { $0.role == .frame }.count,4)
        XCTAssertEqual(value.parts.filter { $0.role == .glass }.count,1)
        XCTAssertEqual(value.parts.filter { $0.role == .sill }.count,1)
        XCTAssertTrue(value.parts.allSatisfy { $0.size.x > 0 && $0.size.y > 0 && $0.size.z > 0 })
    }
    func testDeepSillRequiresTwoSameScanReturnsAndMatchingInnerOpening() throws {
        let (window, objects) = bay()
        let value = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog(objects)).first)
        XCTAssertEqual(value.windowID,window.id); XCTAssertTrue(value.isConfirmedBay)
        XCTAssertEqual(try XCTUnwrap(value.confirmedBayDepth),0.46,accuracy:1e-9)
        XCTAssertEqual(value.sillDepth,0.46,accuracy:1e-9)
        XCTAssertEqual(value.sillMinX,-1.1,accuracy:1e-9); XCTAssertEqual(value.sillMaxX,1.1,accuracy:1e-9)
        XCTAssertEqual(Set(value.supportingWallIDs),Set([objects[1].id,objects[2].id])); XCTAssertEqual(value.supportingOpeningID,objects[3].id)
        let sill = try XCTUnwrap(value.parts.first { $0.role == .sill })
        XCTAssertEqual(sill.center.z-sill.size.z/2,0,accuracy:1e-9)
        XCTAssertEqual(sill.center.z+sill.size.z/2,0.46,accuracy:1e-9)
        XCTAssertLessThan(sill.center.y+sill.size.y/2,-value.height/2+0.01)
    }
    func testIncompleteUnequalAndAmbiguousReturnsNeverInventDeepBay() throws {
        let (_, source) = bay()
        var cases = [source.filter { $0.id != source[1].id },source.filter { $0.kind != .opening }]
        var wrongOpening = source.filter { $0.kind != .opening }
        wrongOpening.append(object(.opening, width:2.2, height:2.3, z:0.8)); cases.append(wrongOpening)
        var competing = source; competing.append(object(.wall,width:0.46,height:2.8,x:-1.12,z:0.23,heading:.pi/2)); cases.append(competing)
        var unequal = source.filter { $0.id != source[2].id }; unequal.append(object(.wall,width:0.75,height:2.8,x:1.1,z:0.375,heading:.pi/2)); cases.append(unequal)
        for objects in cases {
            let value = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog(objects)).first)
            XCTAssertNil(value.confirmedBayDepth); XCTAssertEqual(value.sillDepth,0.1)
            XCTAssertTrue(value.supportingWallIDs.isEmpty); XCTAssertNil(value.supportingOpeningID)
        }
    }
    func testReversedWindowNormalUsesRoomSideAndUnknownSideHasNoSill() throws {
        let (_, reversed) = bay(inward:-1)
        let value = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog(reversed)).first)
        XCTAssertEqual(value.inwardSign,-1); XCTAssertEqual(try XCTUnwrap(value.confirmedBayDepth),0.46,accuracy:1e-9)
        XCTAssertLessThan(try XCTUnwrap(value.parts.first { $0.role == .sill }).center.z,0)
        let noFloor = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog(reversed.filter { $0.kind != .floor })).first)
        XCTAssertNil(noFloor.inwardSign); XCTAssertEqual(noFloor.sillDepth,0); XCTAssertFalse(noFloor.parts.contains { $0.role == .sill })
        let conflicting = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog(reversed+[floor(z:2)])).first)
        XCTAssertNil(conflicting.inwardSign); XCTAssertEqual(conflicting.sillDepth,0)
        let low = object(.window,height:2.9)
        let lowWindow = try XCTUnwrap(CartoonWindowGeometry.proposals(catalog:catalog([low,object(.wall),floor()])).first)
        XCTAssertEqual(lowWindow.sillDepth,0,"A floor-level opening cannot get a bench from this display heuristic")
    }
    func testInvalidTiltedAndScaledWindowsAreNotReplaced() {
        let base = object(.window)
        for index in [0,5,10] {
            var t = base.transform; t[index] = 1.5
            let scaled = SceneObject(id:base.id,kind:.window,category:"window",dimensions:base.dimensions,transform:t)
            XCTAssertTrue(CartoonWindowGeometry.proposals(catalog:catalog([scaled,object(.wall),floor()])).isEmpty)
        }
        var t = identity; t[0] = .nan
        let invalid = SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[2,1.5,0],transform:t)
        XCTAssertTrue(CartoonWindowGeometry.proposals(catalog:catalog([invalid,object(.wall),floor()])).isEmpty)
        XCTAssertTrue(CartoonWindowGeometry.proposals(catalog:catalog([base,base,object(.wall),floor()])).isEmpty)
        XCTAssertTrue(CartoonWindowGeometry.proposals(catalog:nil).isEmpty)
    }
    @MainActor func testRendererPreservesSourceMeshesOriginalStyleAndAmbiguousMatches() throws {
        let window = object(.window), c = catalog([window,object(.wall),floor()])
        let room = Entity(), source = ModelEntity(mesh:.generateBox(size:[2,1.5,0.0005]),materials:[SimpleMaterial()])
        source.name = "Window0"; room.addChild(source)
        let original = source.model!.mesh, copy = room.clone(recursive:true)
        let renderer = CartoonWindowsRenderer(); renderer.capture(room,catalog:c)
        renderer.apply(style:.toonShaded,to:room)
        XCTAssertEqual(renderer.windowCount,1); XCTAssertEqual(renderer.bayCount,0); XCTAssertEqual(room.children.count,2)
        let group = try XCTUnwrap(room.findEntity(named:"HomeScene-CartoonWindows"))
        XCTAssertEqual(group.children.count,1)
        XCTAssertTrue(source.model!.mesh === original); XCTAssertEqual(copy.children.count,1); XCTAssertTrue(source.isEnabled)
        func inspect(_ entity: Entity) {
            XCTAssertNil(entity.components[CollisionComponent.self])
            for child in entity.children { inspect(child) }
        }
        inspect(group)
        renderer.apply(style:.toonShaded,to:room); XCTAssertEqual(room.children.count,2)
        renderer.apply(style:.original,to:room); XCTAssertEqual(renderer.windowCount,0); XCTAssertEqual(room.children.count,1)
        XCTAssertTrue(source.model!.mesh === original)
        let ambiguous = source.clone(recursive:true); room.addChild(ambiguous)
        renderer.capture(room,catalog:c); renderer.apply(style:.toonShaded,to:room)
        XCTAssertEqual(renderer.windowCount,0); XCTAssertEqual(room.children.count,2)
        ambiguous.removeFromParent(); renderer.capture(room,catalog:c); renderer.apply(style:.toonOutlined,to:room)
        XCTAssertEqual(renderer.windowCount,1); renderer.clear(); XCTAssertEqual(renderer.windowCount,0); XCTAssertEqual(room.children.count,1)
    }
    @MainActor func testCutawayHidesWindowTogetherWithItsWallAndRestoresIt() throws {
        let window = object(.window)
        let front = object(.wall,width:4,height:3), back = object(.wall,width:4,height:3,z:4)
        let room = Entity(), source = ModelEntity(mesh:.generateBox(size:[2,1.5,0.0005]),materials:[SimpleMaterial()])
        source.name = "Window0"; room.addChild(source)
        let renderer = CartoonWindowsRenderer(); renderer.capture(room,catalog:catalog([window,front,back,floor()]))
        renderer.apply(style:.toonShaded,to:room)
        let group = try XCTUnwrap(room.findEntity(named:"HomeScene-CartoonWindow-\(window.id.uuidString)"))
        renderer.updateVisibility(camera:[0,2,-5],cutaway:true); XCTAssertFalse(group.isEnabled)
        renderer.updateVisibility(camera:[0,2,-5],cutaway:false); XCTAssertTrue(group.isEnabled)
        renderer.updateVisibility(camera:[0,2,8],cutaway:true); XCTAssertTrue(group.isEnabled)
    }
}

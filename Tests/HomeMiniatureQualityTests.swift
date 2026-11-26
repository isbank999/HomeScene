import XCTest
import ModelIO
import RealityKit

final class HomeMiniatureQualityTests:XCTestCase {
    func testBundledAssetsAreRecoloredPortableAndIndividuallyAddressed()throws {
        let t=ManualPlanBuilder.matrix(x:3,y:0,z:-2)
        let chair=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[0.7,1.1,0.8],transform:t)
        let recipe=SeatingAppearanceRecipe(kind:.chair,seatHex:"#B88258",backHex:"#A37665",chairStyle:.paddedBack)
        let model=try XCTUnwrap(HomeMiniatureLibrary.model(item:chair,name:"Chair0",baseTransform:t,baseHex:"#888888",seating:recipe))
        let text=try XCTUnwrap(String(data:model.entry.data,encoding:.utf8))
        XCTAssertFalse(text.contains("__"));XCTAssertFalse(text.contains("/Users/"))
        XCTAssertTrue(text.contains("UsdUVTexture"));XCTAssertTrue(text.contains("primvars:st"));XCTAssertTrue(text.contains("inputs:metallic=0.75"))
        XCTAssertTrue(model.fragment.contains(chair.id.uuidString))
        XCTAssertGreaterThan(model.entry.data.count,500_000)
        let directory=HomeFloorTestFixture.root();try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:directory)}
        let root="#usda 1.0\n(defaultPrim=\"Room\"\nmetersPerUnit=1\nupAxis=\"Y\")\ndef Xform \"Room\" {\n"+model.fragment+"\n}\n"
        let url=directory.appendingPathComponent("chair.usdz")
        let entries=[ScanStructureArchive.Entry(name:"room.usda",data:Data(root.utf8)),model.entry]+(try HomeMiniatureLibrary.textures())
        try ScanStructureArchive.pack(entries).write(to:url)
        let meshes=MDLAsset(url:url).childObjects(of:MDLMesh.self)
        XCTAssertGreaterThan(meshes.count,20,"Real authored chair parts, not one box or an image plane")
        XCTAssertEqual(Set(try ScanStructureArchive.read(Data(contentsOf:url)).map(\.name)),Set(entries.map(\.name)))
    }
    @MainActor func testStudioLightingIsDisplayOnlyAndHasShadowedKey()throws {
        let parent=Entity();HomeMiniatureStudio.install(to:parent)
        let group=try XCTUnwrap(parent.children.first)
        XCTAssertEqual(group.children.count,5);XCTAssertNil(group.components[CollisionComponent.self])
        let key=try XCTUnwrap(group.children.first{$0.name=="HomeScene-Studio-Key"} as? DirectionalLight)
        XCTAssertNotNil(key.shadow);XCTAssertGreaterThan(key.light.intensity,0)
        let fillIntensity=group.children.compactMap { $0 as? DirectionalLight }
            .filter { $0.name.hasPrefix("HomeScene-Studio-Fill") }
            .reduce(Float(0)) { $0+$1.light.intensity }
        XCTAssertLessThan(fillIntensity,key.light.intensity,"Fill must preserve the directional key")
        for fill in group.children where fill.name.hasPrefix("HomeScene-Studio-Fill") {
            XCTAssertNil(fill.components[DirectionalLightComponent.Shadow.self],fill.name)
        }
        XCTAssertTrue(group.children.allSatisfy{$0.components[CollisionComponent.self]==nil})
    }
    func testPuffyPillowsHaveSmoothFiniteNormalsAndExactEnvelope() {
        let dimensions=[0.7,0.12,0.35],mesh=HomeMiniatureDetails.pillow(dimensions)
        XCTAssertGreaterThan(mesh.indices.count,1000)
        for i in 0..<3 {
            XCTAssertEqual(mesh.points.map{$0[i]}.max()!,dimensions[i]/2,accuracy:1e-8)
            XCTAssertEqual(mesh.points.map{$0[i]}.min()!,-dimensions[i]/2,accuracy:1e-8)
        }
        XCTAssertTrue(mesh.normals.allSatisfy{n in n.allSatisfy(\.isFinite) && abs(sqrt(n.reduce(0){$0+$1*$1})-1)<1e-6})
    }
    func testWardrobeHasReadableDoorsAndBedRetainsFootprint() {
        let recipe=FurnitureCatalogRecipe(kind:.cabinet,palette:.coolNeutral,dimensions:[4,2.4,0.6])
        let parts=HomeMiniatureDetails.parts(recipe)
        XCTAssertEqual(parts.filter{$0.name.hasPrefix("WardrobeDoor")}.count,7)
        XCTAssertEqual(parts.filter{$0.name.hasPrefix("WardrobePull")}.count,7)
        let t=ManualPlanBuilder.matrix(x:0,y:0.3,z:0),bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[1.8,0.6,2.1],transform:t)
        let d=HomeMiniatureDetails.displayDimensions(bed)
        XCTAssertEqual(d[0],1.8);XCTAssertEqual(d[2],2.1);XCTAssertEqual(d[1]*0.53,0.6,accuracy:1e-8)
        XCTAssertEqual(bed.transform,t)
    }
    func testInitialViewAvoidsPartitionThatHidesBed()throws {
        let root=HomeFloorTestFixture.root();defer{try? FileManager.default.removeItem(at:root)}
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        var layout=try storage.confirm(storage.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let old=layout.rooms[0],bed=SceneObject(id:UUID(),kind:.furniture,category:"bed",dimensions:[1.5,0.8,1.8],transform:ManualPlanBuilder.matrix(x:0,y:0.4,z:-0.5))
        let partition=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[3,2.8,0.1],transform:ManualPlanBuilder.matrix(x:0,y:1.4,z:1))
        layout.rooms[0] = .init(id:old.id,name:old.name,plan:old.plan,height:old.height,sourceObjects:old.sourceObjects.filter{$0.kind != .furniture}+[bed,partition])
        XCTAssertTrue(layout.rooms[0].internalWalls.contains{$0.id==partition.id})
        let output=try HomeLocalMiniature.render(layout:layout),pose=ViewerCameraPose(center:[0,1,0],distance:8,yaw:0,pitch:0.55)
        let yaw=HomeMiniaturePresentation.preferredYaw(layout:layout,displayCatalog:output.displayCatalog,pose:pose)
        XCTAssertTrue(yaw.isFinite)
        let box=try XCTUnwrap(ScanPhotoProjection.Box(partition)),target=SIMD3<Double>(0,0.8,-0.5)
        let distance=pose.distance,angle=pose.pitch
        let chosen=SIMD3(sin(yaw)*cos(angle)*distance,1+sin(angle)*distance,cos(yaw)*cos(angle)*distance)
        XCTAssertTrue(ScanPhotoProjection.occluded(from:[0,1+sin(angle)*distance,cos(angle)*distance],to:target,target:bed.id,boxes:[box],openings:[]))
        XCTAssertFalse(ScanPhotoProjection.occluded(from:chosen,to:target,target:bed.id,boxes:[box],openings:[]),"Chosen view must have a clear ray past the partition")
    }
}

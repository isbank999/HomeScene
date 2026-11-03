import XCTest
import ModelIO
import RealityKit

final class HomeLocalMiniatureTests:XCTestCase {
    func fixture()throws->(HomeStructureDraftFiles,HomeStructureDraft,HomeFloorPlan) {
        let root=HomeFloorTestFixture.root()
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()])
        let storage=HomeFloorPlanFiles(capture:files),layout=try storage.load(draft:draft).plan
        return (files,draft,try storage.confirm(layout,draft:draft,expectedDigest:nil).plan)
    }
    func testOfflineNoPhotoBuildKeepsSourceBytesAndFurniturePose()throws {
        let (files,draft,layout)=try fixture();defer{try? FileManager.default.removeItem(at:files.root)}
        let before=try snapshot(files.root),result=try HomeLocalMiniature.prepare(files:files,draft:draft,layout:layout)
        defer{try? FileManager.default.removeItem(at:result.directory)}
        XCTAssertEqual(result.report.catalogFurniture,1);XCTAssertEqual(result.report.alignedPhotos,0)
        XCTAssertEqual(result.report.photographedSurfaces,0)
        XCTAssertEqual(result.report.records[0].colorSource,"neutral-fallback")
        let original=layout.rooms[0].furniture[0],record=result.report.records[0]
        XCTAssertEqual(record.sourceTransform,original.transform)
        XCTAssertEqual(record.modelTransform[12],original.transform[12],accuracy:1e-8)
        XCTAssertEqual(record.modelTransform[13]+original.dimensions[1]/2,original.transform[13],accuracy:1e-8)
        XCTAssertEqual(try snapshot(files.root),before)
        let asset=MDLAsset(url:result.url)
        XCTAssertGreaterThan(asset.childObjects(of:MDLMesh.self).count,4,"Generated USDZ must import as actual meshes")
    }
    @MainActor func testActualModelCutawayHidesNearWallAndRestoresWithoutEditingFile()throws {
        let (files,draft,layout)=try fixture();defer{try? FileManager.default.removeItem(at:files.root)}
        let result=try HomeLocalMiniature.prepare(files:files,draft:draft,layout:layout)
        defer{try? FileManager.default.removeItem(at:result.directory)}
        let original=try Data(contentsOf:result.url),entity=try Entity.load(contentsOf:result.url)
        var models=[Entity]()
        func visit(_ node:Entity) { if node.components[ModelComponent.self] != nil { models.append(node) };for child in node.children { visit(child) } }
        visit(entity)
        let walls=models.filter{$0.name.hasPrefix("Wall")}
        XCTAssertEqual(walls.count,layout.rooms[0].plan.vertices.count)
        let visibility=SceneWallVisibilityRenderer();visibility.capture(entity)
        let bounds=entity.visualBounds(relativeTo:entity),cx=Double(bounds.center.x),cz=Double(bounds.center.z)
        visibility.apply(catalog:result.displayCatalog,camera:[cx,5,cz+20],cutaway:true)
        XCTAssertGreaterThan(visibility.hiddenCount,0)
        let hidden=Set(walls.filter{!$0.isEnabled}.map(\.name))
        visibility.apply(catalog:result.displayCatalog,camera:[cx,5,cz-20],cutaway:true)
        XCTAssertNotEqual(Set(walls.filter{!$0.isEnabled}.map(\.name)),hidden)
        visibility.restore();XCTAssertTrue(models.allSatisfy(\.isEnabled))
        XCTAssertEqual(try Data(contentsOf:result.url),original)
        XCTAssertEqual(try HomeFloorPlanFiles(capture:files).load(draft:draft).plan,layout)
    }
    func testPhotoSupportedBedEndChangesOnlySemanticOrientationInsideSameFootprint()throws {
        let (files,_,original)=try fixture();defer{try? FileManager.default.removeItem(at:files.root)}
        let room=original.rooms[0],chair=room.furniture[0]
        let bed=SceneObject(id:chair.id,kind:.furniture,category:"bed",dimensions:[1.8,0.8,2.1],transform:chair.transform)
        var layout=original
        layout.rooms[0] = .init(id:room.id,name:room.name,plan:room.plan,height:room.height,sourceObjects:room.sourceObjects.map{$0.id==bed.id ? bed:$0})
        let ids=[UUID(),UUID()]
        func evidence(headFrames:[UUID])->BedPhotoEvidence {
            .init(objectID:bed.id,sourceScanDigest:layout.sourceDigest,headboardHex:"#563221",beddingHex:"#D6C2B1",frameHex:nil,topProfile:nil,frameIDs:ids,confidence:0.9,headboardEnd:1,headboardFrameIDs:headFrames,beddingFrameIDs:ids,headboardConfidence:0.9,beddingConfidence:0.9,visibleBoundary:[],samples:[])
        }
        let baseline=try HomeLocalMiniature.render(layout:layout)
        let observed=try HomeLocalMiniature.render(layout:layout,beds:[room.id:[evidence(headFrames:ids)]])
        let a=baseline.report.records[0].modelTransform,b=observed.report.records[0].modelTransform
        XCTAssertEqual(Array(a[12...14]),Array(b[12...14]))
        for axis in [0,2] { for row in 0..<3 { XCTAssertEqual(b[axis*4+row],-a[axis*4+row]) } }
        XCTAssertEqual(observed.report.furnitureAppearance[0].observedHeadboardEnd,1)
        XCTAssertTrue(observed.usda.contains("bedHeadboard"));XCTAssertTrue(observed.usda.contains("bedBedding"))
        let unknown=try HomeLocalMiniature.render(layout:layout,beds:[room.id:[evidence(headFrames:[ids[0],ids[0]])]])
        XCTAssertEqual(unknown.report.records[0].modelTransform,a,"One duplicated frame must never establish bed direction")
        XCTAssertNil(unknown.report.furnitureAppearance[0].observedHeadboardEnd)
        XCTAssertNil(unknown.report.furnitureAppearance[0].bed?.headboardHex)
    }
    func testStaleLayoutCannotBuild()throws {
        let (files,draft,layout)=try fixture();defer{try? FileManager.default.removeItem(at:files.root)}
        var old=layout;old.revision += 1
        XCTAssertThrowsError(try HomeLocalMiniature.prepare(files:files,draft:draft,layout:old))
        old=layout;old.acceptedAt=nil
        XCTAssertThrowsError(try HomeLocalMiniature.render(layout:old))
    }
    func testOpeningIsActualHoleAndWallWithoutOpeningIsSolid()throws {
        var meshes=[ManualPlanMesh](),materials=[String:String]()
        let t=ManualPlanBuilder.matrix(x:0,y:0,z:0)
        try HomeLocalMiniature.wall(name:"Door",transform:t,width:4,height:3,thickness:0.1,holes:[.init(minX:-0.5,minY:0,maxX:0.5,maxY:2)],color:"#FFFFFF",meshes:&meshes,materials:&materials)
        // Every authored face centroid must stay outside the removed door interior.
        for i in stride(from:0,to:meshes[0].points.count,by:3) {
            let center=(meshes[0].points[i]+meshes[0].points[i+1]+meshes[0].points[i+2])/3
            XCTAssertFalse(abs(center.x)<0.499 && center.y>0.001 && center.y<1.999)
        }
        try HomeLocalMiniature.wall(name:"Solid",transform:t,width:4,height:3,thickness:0.1,holes:[],color:"#FFFFFF",meshes:&meshes,materials:&materials)
        XCTAssertEqual(meshes[1].points.count,36)
    }
    func testRealRetainedRoomOfflineArtifact()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root=workspace.appendingPathComponent("work/interior-structure-20261029/confirmed-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:root.path) else { throw XCTSkip("Retained phone capture absent") }
        let files=HomeStructureDraftFiles(root:root),id=UUID(uuidString:"59D34D97-B7AC-4B83-8555-B1CE9FB7FEC3")!
        let draft=try files.load(id),layout=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        let before=try snapshot(root),result=try HomeLocalMiniature.prepare(files:files,draft:draft,layout:layout)
        defer{try? FileManager.default.removeItem(at:result.directory)}
        XCTAssertEqual(result.report.records.count,layout.rooms.flatMap(\.furniture).count)
        XCTAssertGreaterThan(result.report.alignedPhotos,0)
        XCTAssertEqual(result.report.wallDecor.count,2,"Retain both observed paintings without asking for new photos")
        XCTAssertTrue(result.report.wallDecor.allSatisfy{$0.wallID.uuidString=="C15A36EC-37F9-620A-453A-DEBEA416B437"})
        XCTAssertTrue(result.report.floorZones.contains{$0.woodGrain})
        XCTAssertTrue(result.report.floorZones.contains{!$0.woodGrain},"A bathroom without material evidence must not inherit bedroom wood")
        let mainWindow=try XCTUnwrap(result.report.windowDetails.first{$0.openingID.uuidString=="72E8A896-3730-4967-9D31-71F545BE48DC"})
        XCTAssertGreaterThanOrEqual(mainWindow.curtain?.frameIDs.count ?? 0,2,"Retained partial views must not be discarded as incomplete windows")
        XCTAssertGreaterThan(mainWindow.evaluatedFrames,1)
        XCTAssertNil(result.report.windowDetails.first{$0.openingID.uuidString=="43F6B16B-9D61-41A3-A096-39FB5CE616A7"}?.curtain,"No drapery evidence at the small bathroom window")
        XCTAssertEqual(try snapshot(root),before)
        XCTAssertGreaterThan(MDLAsset(url:result.url).childObjects(of:MDLMesh.self).count,20)
        let output=workspace.appendingPathComponent("work/local-miniature-20261031/actual-room")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        for name in ["miniature.usdz","provenance.json","display-catalog.json"] { try Data(contentsOf:result.directory.appendingPathComponent(name)).write(to:output.appendingPathComponent(name),options:.atomic) }
    }
    func snapshot(_ root:URL)throws->[String:String] {
        let enumerator=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey])!
        var values=[String:String]()
        for case let path as URL in enumerator where try path.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true { values[path.path]=HomeStructureDraft.digest(try Data(contentsOf:path)) }
        return values
    }
}

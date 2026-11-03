import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum HomeFloorTestFixture {
    static func json(_ plan:ManualRoomPlan,furniture:Bool=false)throws->Data {
        func object(_ id:UUID,_ kind:String,_ dimensions:[Double],_ t:[Double])->[String:Any] { ["identifier":id.uuidString,"category":[kind:[:]],"dimensions":dimensions,"transform":t] }
        func transform(_ x:Double,_ z:Double,_ dx:Double=1,_ dz:Double=0,_ y:Double=1.4)->[Double] { [dx,0,dz,0,0,1,0,0,-dz,0,dx,0,x,y,z,1] }
        let walls=plan.vertices.map { a -> [String:Any] in let (_,b)=plan.edge(a.id)!,l=plan.length(a.id);return object(a.id,"wall",[l,2.8,0.1],transform((a.x+b.x)/2,(a.z+b.z)/2,(b.x-a.x)/l,(b.z-a.z)/l)) }
        var floor=object(plan.floorID,"floor",[plan.width,0,plan.depth],transform(0,0,1,0,0));floor["polygonCorners"]=plan.vertices.map { [$0.x,0,$0.z] }
        let openings=plan.openings.map { o -> [String:Any] in let (a,b)=plan.edge(o.wallID)!,l=plan.length(o.wallID);return object(o.id,o.kind.rawValue,[o.width,o.height,0.1],transform(a.x+(b.x-a.x)*o.position,a.z+(b.z-a.z)*o.position,(b.x-a.x)/l,(b.z-a.z)/l,o.sill+o.height/2)) }
        var raw:[String:Any]=["walls":walls,"floors":[floor],"doors":[],"windows":[],"openings":[],"objects":[]]
        for kind in ManualOpeningKind.allCases { raw[kind == .window ? "windows":kind == .door ? "doors":"openings"]=zip(plan.openings,openings).filter { $0.0.kind==kind }.map(\.1) }
        if furniture,let point=plan.interiorPoint { raw["objects"]=[object(UUID(),"chair",[0.6,0.9,0.65],transform(point.x,point.z))] }
        return try JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys])
    }
    static func capture(_ root:URL,plans:[ManualRoomPlan])throws->(HomeStructureDraftFiles,HomeStructureDraft) {
        let files=HomeStructureDraftFiles(root:root),id=UUID(),session=UUID();var value:HomeStructureDraft?
        for (i,p) in plans.enumerated() { value=try files.append(data:json(p,furniture:true),to:value,id:id,sessionID:session,name:"房间 \(i+1)") }
        return (files,value!)
    }
    static func jpeg()->Data {
        let space=CGColorSpaceCreateDeviceRGB(),context=CGContext(data:nil,width:64,height:48,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red:0.5,green:0.3,blue:0.2,alpha:1));context.fill(CGRect(x:0,y:0,width:64,height:48))
        let data=NSMutableData(),destination=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,context.makeImage()!,nil);precondition(CGImageDestinationFinalize(destination));return data as Data
    }
    static func root()->URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString) }
}
final class HomeFloorPlanTests:XCTestCase {
    func testFreshScanRetainsInteriorWallsDoorAndProposesReadOnlyRepairOfConfirmedLayout()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source=workspace.appendingPathComponent("work/automatic-photo-metadata-20261029/ios-deployment/after-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:source.path) else { throw XCTSkip("Retained fresh phone scan not present") }
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.copyItem(at:source,to:root)
        let files=HomeStructureDraftFiles(root:root),draft=try XCTUnwrap(files.recent().first),storage=HomeFloorPlanFiles(capture:files),folder=files.directory(draft.id)
        let oldBytes=try Data(contentsOf:folder.appendingPathComponent("layout.json")),old=try JSONDecoder().decode(HomeFloorPlan.self,from:oldBytes)
        let oldReferences=try Data(contentsOf:folder.appendingPathComponent("references.json")),loaded=try storage.load(draft:draft),room=try XCTUnwrap(loaded.plan.rooms.first)
        XCTAssertTrue(loaded.reviewingInteriorRepair);XCTAssertNil(loaded.plan.acceptedAt)
        XCTAssertFalse(try storage.hasConfirmedCurrentLayout(draft:draft))
        XCTAssertEqual(room.sourceObjects.filter { $0.kind == .wall }.count,11)
        XCTAssertEqual(room.sourceObjects.filter { $0.kind == .door }.count,2)
        XCTAssertEqual(room.internalWalls.count,3);XCTAssertEqual(room.internalPassages.filter { $0.kind == .door }.count,1)
        let door=try XCTUnwrap(room.internalPassages.first { $0.kind == .door })
        XCTAssertEqual(room.internalOpeningWalls?.first { $0.openingID==door.id }?.wallID,UUID(uuidString:"F9A9BE72-3ABC-458D-AD3B-AD85FABEDF3F"))
        XCTAssertEqual(room.plan,old.rooms[0].plan);XCTAssertEqual(room.furniture,old.rooms[0].furniture)
        XCTAssertNoThrow(try loaded.plan.validated())
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("layout.json")),oldBytes)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("references.json")),oldReferences)
        let export=workspace.appendingPathComponent("work/interior-structure-20261029/proposed-layout.json")
        try JSONEncoder().encode(loaded.plan).write(to:export,options:.atomic)
        let accepted=try storage.confirm(loaded.plan,draft:draft,expectedDigest:loaded.savedDigest)
        XCTAssertTrue(try storage.hasConfirmedCurrentLayout(draft:draft));XCTAssertFalse(try storage.load(draft:draft).reviewingInteriorRepair)
        XCTAssertNotEqual(accepted.plan.id,old.id)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("layouts/"+old.id.uuidString+".json")),oldBytes)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("references.json")),oldReferences)
    }
    func testConfirmedInteriorRepairReusesAllAutomaticPhotosWithCurrentPoseAlignment()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root=workspace.appendingPathComponent("work/interior-structure-20261029/confirmed-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:root.path) else { throw XCTSkip("Confirmed phone repair fixture not present") }
        let files=HomeStructureDraftFiles(root:root),draft=try XCTUnwrap(files.recent().first),floor=HomeFloorPlanFiles(capture:files)
        let loaded=try floor.load(draft:draft);XCTAssertFalse(loaded.reviewingInteriorRepair);XCTAssertNotNil(loaded.plan.acceptedAt)
        let snapshot=try HomeDesignSubmission.make(files:files,draft:draft,layout:loaded.plan)
        XCTAssertEqual(snapshot.photos.count,24);XCTAssertEqual(snapshot.layout.rooms[0].internalWalls.count,3)
        XCTAssertTrue(snapshot.photos.allSatisfy { $0.layoutID==loaded.plan.id && $0.pose != nil && $0.poseAlignmentStatus=="matched-source-objects" })
        let output=workspace.appendingPathComponent("work/room-appearance-20261029")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let packet:[String:Any]=["layout":try JSONSerialization.jsonObject(with:snapshot.layoutData),"photos":try JSONSerialization.jsonObject(with:snapshot.photosData),"inputDigest":snapshot.inputs.digest]
        try JSONSerialization.data(withJSONObject:packet,options:.sortedKeys).write(to:output.appendingPathComponent("source.json"),options:.atomic)
        let paths=Dictionary(uniqueKeysWithValues:snapshot.paths.map { ($0.key.uuidString,$0.value.path) })
        try JSONEncoder().encode(paths).write(to:output.appendingPathComponent("photo-paths.json"),options:.atomic)
    }
    private func mergedSingleRoom(_ files:HomeStructureDraftFiles,_ draft:HomeStructureDraft)throws->Data {
        let room=try JSONSerialization.jsonObject(with:Data(contentsOf:files.directory(draft.id).appendingPathComponent(draft.rooms[0].filename))) as! [String:Any]
        var structure=room;structure["rooms"]=[room]
        return try JSONSerialization.data(withJSONObject:structure,options:[.sortedKeys])
    }
    func testPreviewAndFloorReviewReopenTheExactSameMergedSnapshot()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.bay()]),floor=HomeFloorPlanFiles(capture:files)
        let geometry=try mergedSingleRoom(files,draft),model=Data("same-merge-model".utf8)
        let saved=try files.saveModel(model,draft:draft,mergedStructure:geometry)
        XCTAssertEqual(try files.load(draft.id),saved)
        XCTAssertEqual(try floor.geometry(draft:saved),geometry)
        let reviewed=try floor.load(draft:saved).plan
        XCTAssertNoThrow(try reviewed.validated());XCTAssertEqual(reviewed.rooms[0].plan.vertices.count,8)
        XCTAssertEqual(reviewed.rooms,try floor.load(draft:files.load(draft.id)).plan.rooms)
        let confirmed=try floor.confirm(reviewed,draft:saved,expectedDigest:nil)
        XCTAssertNotNil(confirmed.plan.acceptedAt)
        let next=try files.append(data:HomeFloorTestFixture.json(.rectangle()),to:saved,id:saved.id,sessionID:saved.coordinateSessionID,name:"下一间")
        XCTAssertNil(try floor.geometry(draft:next),"Adding a room must invalidate this merge without deleting its history")
        XCTAssertTrue(FileManager.default.fileExists(atPath:files.directory(draft.id).appendingPathComponent("floor-geometry.json").path))
    }
    func testInvalidPreviewOrGeometryWriteFailurePreservesPreviousDraft()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),floor=HomeFloorPlanFiles(capture:files)
        let geometry=try mergedSingleRoom(files,draft),model=Data("original-model".utf8)
        let saved=try files.saveModel(model,draft:draft,mergedStructure:geometry),folder=files.directory(draft.id)
        let snapshot=try Data(contentsOf:folder.appendingPathComponent("floor-geometry.json"))
        XCTAssertThrowsError(try files.saveModel(Data("bad-model".utf8),draft:saved,mergedStructure:Data("{}".utf8)))
        XCTAssertEqual(try files.load(draft.id),saved);XCTAssertEqual(try floor.geometry(draft:saved),geometry)
        let history=folder.appendingPathComponent("floor-geometries"),retained=folder.appendingPathComponent("retained-geometries")
        try FileManager.default.moveItem(at:history,to:retained)
        try FileManager.default.createSymbolicLink(at:history,withDestinationURL:retained)
        XCTAssertThrowsError(try files.saveModel(Data("new-model".utf8),draft:saved,mergedStructure:geometry))
        XCTAssertEqual(try files.load(draft.id),saved)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("structure.usdz")),model)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("floor-geometry.json")),snapshot)
    }
    func testOpeningThatNeedsCorrectionStillReachesFloorReview()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        var plan=ManualRoomPlan.rectangle()
        plan.openings=[.init(wallID:plan.vertices[0].id,kind:.door,position:0.98,width:0.9)]
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[plan]),floor=HomeFloorPlanFiles(capture:files)
        let geometry=try mergedSingleRoom(files,draft)
        let saved=try files.saveModel(Data("reviewable-model".utf8),draft:draft,mergedStructure:geometry)
        let loaded=try floor.load(draft:saved)
        XCTAssertThrowsError(try loaded.plan.validated())
        XCTAssertThrowsError(try floor.confirm(loaded.plan,draft:saved,expectedDigest:nil))
        XCTAssertFalse(loaded.plan.rooms[0].unplacedOpenings.isEmpty)
        var corrected=loaded.plan
        let room=corrected.rooms[0],opening=try XCTUnwrap(room.unplacedOpenings.first)
        corrected.moveOpening(roomID:room.id,openingID:opening.id,wallID:room.plan.vertices[0].id,position:0.5)
        XCTAssertNoThrow(try floor.confirm(corrected,draft:saved,expectedDigest:nil))
    }
    func testLinkingNearbyWallsDoesNotMoveImportedCorners()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        var adjacent=ManualRoomPlan.rectangle();for i in adjacent.vertices.indices { adjacent.vertices[i].x += 4.1 }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle(),adjacent])
        let loaded=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        XCTAssertTrue(loaded.shared.isEmpty)
        XCTAssertEqual(loaded.rooms[0].plan.vertices.map(\.x),ManualRoomPlan.rectangle().vertices.map(\.x))
        XCTAssertEqual(loaded.rooms[1].plan.vertices.map(\.x),adjacent.vertices.map(\.x))
        XCTAssertNoThrow(try loaded.validated())
    }
    func testSharedBoundaryFloatingPointNoiseIsNotRoomOverlapButCentimetresAre()throws {
        let p=ManualRoomPlan.rectangle(),r=HomeFloorRoom(id:UUID(),name:"左",plan:p,height:2.8,sourceObjects:[])
        var q=p;for i in q.vertices.indices { q.vertices[i].x += 4 }
        q.vertices[0].x -= 0.0000002
        var value=HomeFloorPlan(draftID:UUID(),coordinateSessionID:UUID(),sourceDigest:String(repeating:"a",count:64),rooms:[r,.init(id:UUID(),name:"右",plan:q,height:2.8,sourceObjects:[])])
        XCTAssertNoThrow(try value.validated())
        for i in value.rooms[1].plan.vertices.indices { value.rooms[1].plan.vertices[i].x -= 0.02 }
        XCTAssertThrowsError(try value.validated())
    }
    func testRealTwoRoomMergeMatchesPreviewWithoutOverlapAndAllowsPhotos()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture=workspace.appendingPathComponent("work/layout-drift/phone-support/HomeScene/CreationDrafts/3536FC74-8875-4FE3-B649-4556943D6CD4")
        let structureFile=workspace.appendingPathComponent("work/layout-drift/geometry-probe/structure.json")
        guard FileManager.default.fileExists(atPath:structureFile.path) else { throw XCTSkip("Local two-room diagnostic fixture is not present") }
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let id=UUID(uuidString:fixture.lastPathComponent)!,folder=root.appendingPathComponent(id.uuidString)
        try FileManager.default.copyItem(at:fixture,to:folder)
        let capture=HomeStructureDraftFiles(root:root),draft=try capture.load(id),files=HomeFloorPlanFiles(capture:capture)
        let raw=try Dictionary(uniqueKeysWithValues:draft.rooms.map { ($0.id,try Data(contentsOf:folder.appendingPathComponent($0.filename))) })
        let originalDraft=try Data(contentsOf:folder.appendingPathComponent("draft.json")),originalModel=try Data(contentsOf:folder.appendingPathComponent("structure.usdz"))
        XCTAssertThrowsError(try files.load(draft:draft).plan.validated(),"Regression fixture must reproduce the blocked raw conversion")
        let structure=try Data(contentsOf:structureFile)
        let diagnostic=try HomeFloorPlanReader.make(draft:draft,data:raw,structureData:structure)
        try JSONEncoder().encode(diagnostic).write(to:workspace.appendingPathComponent("work/layout-drift/regression-plan.json"),options:.atomic)
        try files.saveGeometry(structure,draft:draft)
        let loaded=try files.load(draft:draft)
        XCTAssertNoThrow(try loaded.plan.validated())
        XCTAssertEqual(loaded.plan.rooms.count,2)
        XCTAssertEqual(loaded.plan.rooms.map { $0.furniture.count },[7,4])
        XCTAssertEqual(loaded.plan.rooms.reduce(0) { $0+abs($1.plan.signedArea) },17.404447,accuracy:0.001)
        XCTAssertTrue(loaded.plan.rooms.allSatisfy { $0.unplacedOpenings.isEmpty })
        XCTAssertEqual(loaded.plan.rooms.map { $0.plan.vertices.count },[6,7])
        let global=try JSONSerialization.jsonObject(with:structure) as! [String:Any]
        let objects=global["objects"] as! [[String:Any]]
        let furniture=loaded.plan.rooms.flatMap(\.furniture)
        XCTAssertEqual(Set(furniture.map(\.id)).count,objects.count)
        for object in objects {
            let actual=try XCTUnwrap(furniture.first { $0.id.uuidString==(object["identifier"] as? String) })
            for (a,b) in zip(actual.transform,object["transform"] as! [Double]) { XCTAssertEqual(a,b,accuracy:1e-12,"Furniture must retain merged 3D coordinates") }
        }
        let reopened=try files.load(draft:draft).plan
        XCTAssertEqual(reopened.rooms,loaded.plan.rooms,"Derived vertex IDs and ordering must be stable")
        let confirmed=try files.confirm(loaded.plan,draft:draft,expectedDigest:nil)
        let photos=try HomeRoomPhotoFiles(capture:capture).add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:confirmed.plan.rooms[0].id,layout:confirmed.plan,draft:draft,expectedRevision:0)
        XCTAssertEqual(photos.photos.count,1)
        XCTAssertEqual(try files.load(draft:draft).plan,confirmed.plan)
        for record in draft.rooms { XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent(record.filename)),raw[record.id]) }
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("draft.json")),originalDraft)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("structure.usdz")),originalModel)
    }
    func testAddingRecoveredRoomKeepsPriorCorrectionsPhotosAndApprovalHistoryButNeedsNewLayoutConfirmation()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        var plan=try storage.load(draft:draft).plan
        plan.moveWall(roomID:plan.rooms[0].id,wallID:plan.rooms[0].plan.vertices[0].id,dx:0,dz:-0.1)
        let old=try storage.confirm(plan,draft:draft,expectedDigest:nil)
        let photoFiles=HomeRoomPhotoFiles(capture:files)
        let photos=try photoFiles.add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:old.plan.rooms[0].id,layout:old.plan,draft:draft,expectedRevision:0)
        let folder=files.directory(draft.id),approval=Data("old-approved-generation-must-be-retained".utf8)
        try approval.write(to:folder.appendingPathComponent("generation.json"))
        var adjacent=ManualRoomPlan.rectangle();for i in adjacent.vertices.indices { adjacent.vertices[i].x += 4 }
        let next=try files.append(data:HomeFloorTestFixture.json(adjacent),to:draft,id:draft.id,sessionID:draft.coordinateSessionID,name:"下一间")
        let expanded=try storage.load(draft:next)
        XCTAssertNil(expanded.plan.acceptedAt);XCTAssertEqual(expanded.plan.rooms.count,2)
        XCTAssertEqual(expanded.plan.rooms[0].plan.vertices[0].z,old.plan.rooms[0].plan.vertices[0].z,accuracy:0.001)
        XCTAssertNotEqual(expanded.plan.sourceDigest,old.plan.sourceDigest)
        let confirmed=try storage.confirm(expanded.plan,draft:next,expectedDigest:expanded.savedDigest)
        XCTAssertNotEqual(confirmed.plan.id,old.plan.id);XCTAssertEqual(confirmed.plan.revision,old.plan.revision+1)
        XCTAssertEqual(try photoFiles.load(draft:next),photos)
        XCTAssertEqual(photos.photos[0].layoutID,old.plan.id)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent("generation.json")),approval)
        XCTAssertTrue(FileManager.default.fileExists(atPath:folder.appendingPathComponent("layouts/"+old.plan.id.uuidString+".json").path))
        XCTAssertThrowsError(try storage.confirm(old.plan,draft:draft,expectedDigest:old.savedDigest))
    }
    func testBayShapeAndOpeningsArePreservedWithoutRectangleApproximation()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        var bay=ManualRoomPlan.bay();bay.openings=[.init(wallID:bay.vertices[3].id,kind:.window,position:0.5,width:0.4,height:1.2,sill:0.8)]
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[bay]),loaded=try HomeFloorPlanFiles(capture:files).load(draft:draft)
        let room=loaded.plan.rooms[0]
        XCTAssertEqual(room.plan.vertices.map(\.x),bay.vertices.map(\.x));XCTAssertEqual(room.plan.vertices.map(\.z),bay.vertices.map(\.z))
        XCTAssertEqual(room.plan.openings.count,1);XCTAssertEqual(room.furniture.count,1);XCTAssertNoThrow(try loaded.plan.validated())
        XCTAssertNil(loaded.savedDigest);XCTAssertFalse(FileManager.default.fileExists(atPath:files.directory(draft.id).appendingPathComponent("layout.json").path))
    }
    func testSharedWallDragUpdatesBothRoomsAndKeepsSourceObjectsUnchanged()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        var adjacent=ManualRoomPlan.rectangle();for i in adjacent.vertices.indices { adjacent.vertices[i].x += 4 }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle(),adjacent]);var plan=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        XCTAssertEqual(plan.shared.count,1);let link=try XCTUnwrap(plan.shared.first),before=plan.rooms.map(\.sourceObjects)
        plan.moveWall(roomID:link.aRoom,wallID:link.aWall,dx:0.2,dz:0)
        XCTAssertNoThrow(try plan.validated());XCTAssertEqual(plan.rooms.map(\.sourceObjects),before)
        let a=plan.rooms[0].plan.edge(link.aWall)!,b=plan.rooms[1].plan.edge(link.bWall)!
        XCTAssertEqual(a.0.x,2.2,accuracy:0.0001);XCTAssertEqual(a.0.x,link.reversed ? b.1.x:b.0.x)
        XCTAssertTrue(plan.manuallyAdjusted)
    }
    func testInvalidCrossingAndOverlapCannotBeConfirmed()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        var plan=try storage.load(draft:draft).plan
        plan.moveCorner(roomID:plan.rooms[0].id,cornerID:plan.rooms[0].plan.vertices[0].id,x:3,z:0)
        XCTAssertThrowsError(try storage.confirm(plan,draft:draft,expectedDigest:nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath:files.directory(draft.id).appendingPathComponent("layout.json").path))
        var duplicate=try storage.load(draft:draft).plan;let r=duplicate.rooms[0]
        duplicate.rooms.append(.init(id:UUID(),name:"重叠房间",plan:r.plan,height:r.height,sourceObjects:r.sourceObjects))
        XCTAssertThrowsError(try duplicate.validated())
    }
    func testOpeningOutOfBoundsBlocksConfirmationAndCanBeFixedByDragging()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        var p=ManualRoomPlan.rectangle();p.openings=[.init(wallID:p.vertices[0].id,kind:.door,width:0.9)]
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[p]);var plan=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        let room=plan.rooms[0],opening=room.plan.openings[0]
        plan.moveOpening(roomID:room.id,openingID:opening.id,wallID:opening.wallID,position:0.98)
        XCTAssertThrowsError(try plan.validated())
        plan.moveOpening(roomID:room.id,openingID:opening.id,wallID:opening.wallID,position:0.5)
        XCTAssertNoThrow(try plan.validated())
    }
    func testConfirmVersionsAndStaleEditorsPreserveOriginalCapture()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        let folder=files.directory(draft.id),raw=try Data(contentsOf:folder.appendingPathComponent(draft.rooms[0].filename))
        let initial=try storage.load(draft:draft),saved=try storage.confirm(initial.plan,draft:draft,expectedDigest:nil)
        XCTAssertNotNil(saved.plan.acceptedAt);XCTAssertEqual(try storage.load(draft:draft).plan,saved.plan)
        var edit=HomeFloorPlanEdit(saved.plan),next=saved.plan
        next.moveWall(roomID:next.rooms[0].id,wallID:next.rooms[0].plan.vertices[0].id,dx:0,dz:-0.1)
        edit.set(next);edit.undo();XCTAssertEqual(edit.value,saved.plan);edit.redo();XCTAssertEqual(edit.value,next)
        let updated=try storage.confirm(next,draft:draft,expectedDigest:saved.savedDigest)
        XCTAssertNotEqual(updated.plan.id,saved.plan.id);XCTAssertEqual(updated.plan.revision,2)
        XCTAssertThrowsError(try storage.confirm(next,draft:draft,expectedDigest:saved.savedDigest))
        XCTAssertEqual(try storage.load(draft:draft).plan,updated.plan)
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent(draft.rooms[0].filename)),raw)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:folder.appendingPathComponent("layouts").path).count,2)
    }
    func testAddingRoomInvalidatesOldConfirmedLayoutWithoutDeletingIt()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        let saved=try storage.confirm(storage.load(draft:draft).plan,draft:draft,expectedDigest:nil),file=files.directory(draft.id).appendingPathComponent("layout.json"),before=try Data(contentsOf:file)
        let changed=try files.append(data:HomeFloorTestFixture.json(.bay()),to:draft,id:draft.id,sessionID:draft.coordinateSessionID,name:"新房间")
        let proposal=try storage.load(draft:changed).plan
        XCTAssertNil(proposal.acceptedAt);XCTAssertNotEqual(proposal.sourceDigest,saved.plan.sourceDigest)
        XCTAssertThrowsError(try proposal.validated(),"Overlapping new rooms still need correction before confirmation")
        XCTAssertEqual(try Data(contentsOf:file),before);XCTAssertNotNil(saved.plan.acceptedAt)
    }
    func testRetainedPhoneFloorPolygonKeepsItsBayAndWorldCoordinates()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture=workspace.appendingPathComponent("work/home-layout-review/real-room.json")
        guard FileManager.default.fileExists(atPath:fixture.path) else { throw XCTSkip("Local retained scan fixture is not present") }
        let data=try Data(contentsOf:fixture),record=HomeStructureDraft.Room(id:UUID(),name:"实扫副本",digest:HomeStructureDraft.digest(data))
        let room=try HomeFloorPlanReader.room(data:data,record:record)
        XCTAssertEqual(room.plan.vertices.count,9);XCTAssertGreaterThan(room.plan.depth,3)
        XCTAssertEqual(room.plan.openings.count+room.unplacedOpenings.count+room.internalPassages.count,5)
        XCTAssertEqual(room.internalPassages.count,1);XCTAssertTrue(room.unplacedOpenings.isEmpty)
        let plan=HomeFloorPlan(draftID:UUID(),coordinateSessionID:UUID(),sourceDigest:record.digest,rooms:[room])
        XCTAssertNoThrow(try plan.validated())
    }
}
final class HomeRoomPhotoTests:XCTestCase {
    func testFullDepthAutomaticRoomRemainsReadableForDesignWithoutRetakingPhotos()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files)
        var frames=[ScanReferenceFrame]()
        for i in 0..<24 {
            var frame=automaticFrame(Double(i)*0.05,timestamp:Double(i)+1)
            frame.depth=ScanReferenceDepth(width:256,height:192,millimeters:Data(repeating:8,count:256*192*2))
            frames.append(frame)
        }
        try HomeAutomaticPhotoFiles(capture:files).save(frames,room:draft.rooms[0],draft:draft)
        let accepted=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let storage=HomeRoomPhotoFiles(capture:files),saved=try storage.attachAutomatic(draft:draft,layout:accepted)
        let metadata=try Data(contentsOf:files.directory(draft.id).appendingPathComponent("references.json"))
        XCTAssertGreaterThan(metadata.count,2_000_000,"One normal room already exceeds the old metadata read cap")
        XCTAssertEqual(try storage.load(draft:draft),saved)
        let request=try HomeDesignSubmission.make(files:files,draft:draft,layout:accepted)
        XCTAssertEqual(request.photos.count,24);XCTAssertTrue(request.photos.allSatisfy { $0.depthDigest != nil })
        let supplemented=try storage.add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:accepted.rooms[0].id,layout:accepted,draft:draft,expectedRevision:saved.revision)
        XCTAssertEqual(try storage.load(draft:draft),supplemented)
        XCTAssertEqual(supplemented.photos.prefix(24).map(\.pose),saved.photos.map(\.pose))
    }
    func testFreshPhoneRoomWith24DepthFramesCanPrepareDesignFromItsSavedScan()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source=workspace.appendingPathComponent("work/scan-live-ui-20261029/ios-deployment/after-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:source.path) else { throw XCTSkip("Fresh local phone scan fixture is not present") }
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.copyItem(at:source,to:root)
        let files=HomeStructureDraftFiles(root:root),draft=try XCTUnwrap(files.recent().first),layouts=HomeFloorPlanFiles(capture:files)
        let layout=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let photos=HomeRoomPhotoFiles(capture:files),document=try photos.attachAutomatic(draft:draft,layout:layout)
        XCTAssertEqual(document.photos.count,24);XCTAssertEqual(try photos.load(draft:draft),document)
        let request=try HomeDesignSubmission.make(files:files,draft:draft,layout:layout)
        XCTAssertEqual(request.photos.count,24)
        XCTAssertTrue(request.photos.allSatisfy { $0.poseAlignmentStatus=="matched-source-objects" && $0.depthDigest != nil })
        XCTAssertEqual(try files.load(draft.id),draft)
    }
    func testCoverageNeedsMeasuredDepthAndAnUnoccludedRetainedPhoto() {
        var bytes=Data();for _ in 0..<12 { bytes.append(contentsOf:[0xd0,0x07]) }
        let depth=ScanReferenceDepth(width:4,height:3,millimeters:bytes)
        var photo=automaticFrame();photo.depth=depth
        func coverage(_ surface:ScanReferenceDepth,_ photos:[ScanReferenceFrame])->[HomeScanCoverageTile] {
            HomeScanPhotoCoverage.tiles(depth:surface,transform:photo.cameraTransform,intrinsics:photo.intrinsics,nativeWidth:64,nativeHeight:48,displayToImage:.identity,columns:1,rows:1,photos:photos)
        }
        XCTAssertEqual(coverage(depth,[]).first?.state,1,"A measured shape alone is not photo coverage")
        XCTAssertEqual(coverage(depth,[photo]).first?.state,2)
        var blocked=photo;var near=Data();for _ in 0..<12 { near.append(contentsOf:[0xe8,0x03]) }
        blocked.depth=ScanReferenceDepth(width:4,height:3,millimeters:near)
        XCTAssertEqual(coverage(depth,[blocked]).first?.state,1,"A foreground occluder must not mark the surface as photographed")
        let unknown=ScanReferenceDepth(width:4,height:3,millimeters:Data(repeating:0,count:24))
        XCTAssertEqual(coverage(unknown,[photo]).first?.state,0,"Unknown depth cannot turn green from a photo alone")
    }
    func testPhotoPoseFollowsMeasuredMergeWithoutChangingStoredCapture()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()])
        let room=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan.rooms[0]
        let raw=room.sourceObjects,angle=0.4,c=cos(angle),s=sin(angle)
        let transform=[c,0,s,0,0,1,0,0,-s,0,c,0,0.8,0.1,-0.6,1]
        let moved=raw.map { SceneObject(id:$0.id,kind:$0.kind,category:$0.category,dimensions:$0.dimensions,transform:HomePhotoLayoutAlignment.multiply(transform,$0.transform)) }
        let target=HomeFloorRoom(id:room.id,name:room.name,plan:room.plan,height:room.height,sourceObjects:moved)
        let layout=HomeFloorPlan(draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,sourceDigest:try HomeFloorPlan.sourceDigest(draft),rooms:[target])
        let camera=HomePhotoPose(coordinateSessionID:draft.coordinateSessionID,timestamp:1,transform:automaticFrame().cameraTransform,intrinsics:automaticFrame().intrinsics,displayRotation:90)
        let evidence=try XCTUnwrap(HomePhotoLayoutAlignment.infer(raw:raw,room:target,layout:layout,roomDigest:draft.rooms[0].digest,camera:camera))
        let mapped=try XCTUnwrap(evidence.mapped(camera)),expected=HomePhotoLayoutAlignment.multiply(transform,camera.transform)
        for i in 0..<16 { XCTAssertEqual(mapped.transform[i],expected[i],accuracy:1e-8) }
        XCTAssertEqual(camera.transform,automaticFrame().cameraTransform);XCTAssertLessThan(evidence.rmsResidual,1e-8)
        let mirrored=moved.map { item -> SceneObject in var t=item.transform;t[12] = -t[12];return .init(id:item.id,kind:item.kind,category:item.category,dimensions:item.dimensions,transform:t) }
        let reflected=HomeFloorRoom(id:room.id,name:room.name,plan:room.plan,height:room.height,sourceObjects:mirrored)
        XCTAssertNil(HomePhotoLayoutAlignment.infer(raw:raw,room:reflected,layout:layout,roomDigest:draft.rooms[0].digest,camera:camera))
    }
    func testRetainedPhoneMergeHasMeasuredNonzeroCameraCorrection()throws {
        let workspace=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root=workspace.appendingPathComponent("work/home-resume-20261029/ios-deployment-final-recovered/after-support/HomeScene/CreationDrafts")
        guard FileManager.default.fileExists(atPath:root.path) else { throw XCTSkip("Local retained scan fixture not present") }
        let files=HomeStructureDraftFiles(root:root),draft=try XCTUnwrap(files.recent().first)
        let layout=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        var found=false
        for room in layout.rooms {
            let record=try XCTUnwrap(draft.rooms.first { $0.id==room.id })
            let data=try files.read(files.directory(draft.id).appendingPathComponent(record.filename),limit:20_000_000)
            let raw=try SceneObjectCatalog.read(data,sceneID:record.id,assets:.init(model:record.digest,scan:record.digest)).objects
            let camera=HomePhotoPose(coordinateSessionID:draft.coordinateSessionID,timestamp:1,transform:automaticFrame().cameraTransform,intrinsics:automaticFrame().intrinsics,displayRotation:90)
            let evidence=try XCTUnwrap(HomePhotoLayoutAlignment.infer(raw:raw,room:room,layout:layout,roomDigest:record.digest,camera:camera))
            XCTAssertLessThan(evidence.rmsResidual,0.12)
            if hypot(evidence.captureToLayout[12],evidence.captureToLayout[14])>0.5 { found=true }
        }
        XCTAssertTrue(found,"The real bedroom merge moved by about one metre; identity would be incorrect")
    }
    private func automaticFrame(_ x:Double=0,timestamp:Double=1)->ScanReferenceFrame {
        let jpeg=HomeFloorTestFixture.jpeg()
        return .init(id:UUID(),timestamp:timestamp,capturedAt:Date(),cameraTransform:[1,0,0,0,0,1,0,0,0,0,1,0,x,1.4,0,1],intrinsics:[50,0,0,0,50,0,32,24,1],width:64,height:48,nativeWidth:64,nativeHeight:48,displayRotation:90,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg),textureKeyframe:true)
    }
    func testAutomaticScanViewsAttachToTheirRoomOnceAndKeepManualPhotos()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files)
        let frames=[automaticFrame(),automaticFrame(0.4,timestamp:3)]
        try HomeAutomaticPhotoFiles(capture:files).save(frames,room:draft.rooms[0],draft:draft)
        let accepted=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil)
        let storage=HomeRoomPhotoFiles(capture:files)
        let manual=try storage.add(HomeFloorTestFixture.jpeg(),pose:nil,roomID:accepted.plan.rooms[0].id,layout:accepted.plan,draft:draft,expectedRevision:0)
        let document=try storage.attachAutomatic(draft:draft,layout:accepted.plan)
        XCTAssertEqual(document.photos.count,3);XCTAssertEqual(document.photos[0],manual.photos[0])
        XCTAssertEqual(Set(document.photos.compactMap(\.automaticFrameID)),Set(frames.map(\.id)))
        XCTAssertEqual(document.photos.last?.pose?.coordinateSessionID,draft.coordinateSessionID)
        XCTAssertEqual(document.photos.last?.pose?.transform,frames.last?.cameraTransform)
        XCTAssertEqual(try storage.attachAutomatic(draft:draft,layout:accepted.plan),document)
        let request=try HomeDesignSubmission.make(files:files,draft:draft,layout:accepted.plan)
        XCTAssertEqual(request.photos.count,3);XCTAssertEqual(try files.load(draft.id),draft)
        let aligned=try XCTUnwrap(request.photos.first { $0.id==document.photos[1].id })
        XCTAssertEqual(aligned.poseAlignmentStatus,"matched-source-objects");XCTAssertNotNil(aligned.poseAlignment)
        XCTAssertEqual(try storage.load(draft:draft),document,"Preparing aligned coordinates must not rewrite original camera evidence")
        var adjusted=accepted.plan;adjusted.moveWall(roomID:adjusted.rooms[0].id,wallID:adjusted.rooms[0].plan.vertices[0].id,dx:0,dz:-0.1)
        let next=try layouts.confirm(adjusted,draft:draft,expectedDigest:accepted.savedDigest)
        let rebound=try storage.attachAutomatic(draft:draft,layout:next.plan)
        XCTAssertEqual(rebound.photos.count,5);XCTAssertEqual(Array(rebound.photos.prefix(3)),document.photos)
        XCTAssertEqual(rebound.photos.filter { $0.layoutID==next.plan.id }.count,2)
    }
    func testAutomaticArchiveRejectsWrongRoomAndChangedCoordinateSession()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]);let archive=HomeAutomaticPhotoFiles(capture:files)
        var foreign=draft;foreign=HomeStructureDraft(id:draft.id,coordinateSessionID:UUID(),createdAt:draft.createdAt,rooms:draft.rooms)
        XCTAssertThrowsError(try archive.save([automaticFrame()],room:draft.rooms[0],draft:foreign))
        let wrong=HomeStructureDraft.Room(id:UUID(),name:"Other",digest:draft.rooms[0].digest)
        XCTAssertThrowsError(try archive.save([automaticFrame()],room:wrong,draft:draft))
        XCTAssertTrue(try archive.load(draft:draft).isEmpty)
    }
    func testAutomaticSamplerNeedsNewViewAndBoundsMemoryWithoutDroppingEndpoints() {
        var buffer=HomeAutomaticPhotoBuffer();let first=automaticFrame();buffer.append(first)
        XCTAssertFalse(buffer.shouldSample(timestamp:20,transform:first.cameraTransform),"Waiting in one spot must not collect duplicates")
        let moved=automaticFrame(0.3,timestamp:3);XCTAssertTrue(buffer.shouldSample(timestamp:3,transform:moved.cameraTransform))
        for index in 1...30 { buffer.append(automaticFrame(Double(index)*0.3,timestamp:Double(index)*2+1)) }
        XCTAssertEqual(buffer.frames.count,24);XCTAssertEqual(buffer.frames.first?.id,first.id)
        XCTAssertEqual(buffer.frames.last?.cameraTransform[12],9)
    }
    func testPausedFirstFrameCannotBeMistakenForLiveCamera() {
        var clock=HomePhotoFrameClock()
        XCTAssertFalse(clock.sample(timestamp:1,now:100));XCTAssertFalse(clock.sample(timestamp:1,now:100.2))
        XCTAssertTrue(clock.sample(timestamp:1.1,now:100.4));XCTAssertFalse(clock.sample(timestamp:1.1,now:101.1))
        XCTAssertTrue(clock.sample(timestamp:1.2,now:101.2))
    }
    func testInvalidOrBackwardFrameClocksNeverStayReady() {
        var clock=HomePhotoFrameClock()
        XCTAssertFalse(clock.sample(timestamp:2,now:100));XCTAssertTrue(clock.sample(timestamp:3,now:100.1))
        XCTAssertFalse(clock.sample(timestamp:1,now:100.2));XCTAssertFalse(clock.sample(timestamp:1,now:100.3))
        XCTAssertFalse(clock.sample(timestamp:.nan,now:100.4));XCTAssertFalse(clock.sample(timestamp:2,now:.infinity))
    }
    func testPositionedPhotoKeepsSameFrameMetadataOnReopen()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files),photos=HomeRoomPhotoFiles(capture:files)
        let layout=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan
        let pose=HomePhotoPose(coordinateSessionID:draft.coordinateSessionID,timestamp:12.345,transform:[1,0,0,0,0,1,0,0,0,0,1,0,1,1.3,2,1],intrinsics:[50,0,0,0,50,0,32,24,1],displayRotation:90)
        let saved=try photos.add(HomeFloorTestFixture.jpeg(),pose:pose,roomID:layout.rooms[0].id,layout:layout,draft:draft,expectedRevision:0)
        XCTAssertEqual(try photos.load(draft:draft).photos[0].pose,pose);XCTAssertEqual(saved.photos[0].width,64);XCTAssertEqual(saved.photos[0].height,48)
    }
    func testConcurrentSavesCannotLoseAnAcceptedPhoto()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files),photos=HomeRoomPhotoFiles(capture:files)
        let layout=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan,image=HomeFloorTestFixture.jpeg()
        let lock=NSLock();var successes=0
        DispatchQueue.concurrentPerform(iterations:2) { _ in
            if (try? photos.add(image,pose:nil,roomID:layout.rooms[0].id,layout:layout,draft:draft,expectedRevision:0)) != nil { lock.lock();successes += 1;lock.unlock() }
        }
        XCTAssertEqual(successes,1);XCTAssertEqual(try photos.load(draft:draft).photos.count,1)
    }
    func testPhotosAreBoundToConfirmedLayoutAndKeepOldVersionAfterAdjustment()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layoutFiles=HomeFloorPlanFiles(capture:files),photos=HomeRoomPhotoFiles(capture:files)
        let first=try layoutFiles.load(draft:draft),image=HomeFloorTestFixture.jpeg()
        XCTAssertThrowsError(try photos.add(image,pose:nil,roomID:first.plan.rooms[0].id,layout:first.plan,draft:draft,expectedRevision:0))
        let accepted=try layoutFiles.confirm(first.plan,draft:draft,expectedDigest:nil)
        let saved=try photos.add(image,pose:nil,roomID:accepted.plan.rooms[0].id,layout:accepted.plan,draft:draft,expectedRevision:0)
        XCTAssertEqual(try photos.load(draft:draft),saved);XCTAssertNil(saved.photos[0].pose)
        var next=accepted.plan;next.moveWall(roomID:next.rooms[0].id,wallID:next.rooms[0].plan.vertices[0].id,dx:0,dz:-0.1)
        let updated=try layoutFiles.confirm(next,draft:draft,expectedDigest:accepted.savedDigest)
        XCTAssertNotEqual(updated.plan.id,saved.photos[0].layoutID);XCTAssertEqual(try photos.load(draft:draft),saved)
        XCTAssertThrowsError(try photos.add(image,pose:nil,roomID:accepted.plan.rooms[0].id,layout:accepted.plan,draft:draft,expectedRevision:1))
    }
    func testForeignPoseAndStaleRevisionDoNotSaveOrRelabelPhoto()throws {
        let root=HomeFloorTestFixture.root();defer { try? FileManager.default.removeItem(at:root) }
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),layouts=HomeFloorPlanFiles(capture:files),photos=HomeRoomPhotoFiles(capture:files)
        let layout=try layouts.confirm(layouts.load(draft:draft).plan,draft:draft,expectedDigest:nil).plan,image=HomeFloorTestFixture.jpeg()
        let pose=HomePhotoPose(coordinateSessionID:UUID(),timestamp:1,transform:[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],intrinsics:[50,0,0,0,50,0,32,24,1],displayRotation:90)
        XCTAssertThrowsError(try photos.add(image,pose:pose,roomID:layout.rooms[0].id,layout:layout,draft:draft,expectedRevision:0))
        let saved=try photos.add(image,pose:nil,roomID:layout.rooms[0].id,layout:layout,draft:draft,expectedRevision:0)
        XCTAssertThrowsError(try photos.add(image,pose:nil,roomID:layout.rooms[0].id,layout:layout,draft:draft,expectedRevision:0))
        XCTAssertEqual(try photos.load(draft:draft),saved)
        try Data([0xff,0xd8,0xff]).write(to:photos.imageURL(saved.photos[0],draftID:draft.id))
        XCTAssertThrowsError(try photos.load(draft:draft))
    }
}

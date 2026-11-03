import XCTest
import ImageIO
import UniformTypeIdentifiers

final class ScanRoomStructureTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("ScanEdit-"+UUID().uuidString) }
    private func files(_ root:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for n in try FileManager.default.subpathsOfDirectory(atPath:root.path) { let p=root.appendingPathComponent(n);if (try p.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true { result[n]=try SceneAssetDigests.hash(p) } }
        return result
    }
    private func jpeg()throws->Data {
        let c=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)),data=NSMutableData()
        let destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil));CGImageDestinationAddImage(destination,try XCTUnwrap(c.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
    }
    @MainActor private func fixture(_ root:URL,extraWall:Bool=false,gap:Bool=false)throws->(WholeHomeStore,UUID) {
        let directory=root.appendingPathComponent("scan"),plan=ManualRoomPlan.rectangle(),height=2.94,floorY = -1.5
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let value=try ManualPlanBuilder.geometry(plan:plan,height:height)
        var architectureObjects=value.objects,meshes=value.meshes
        if gap {
            let i=architectureObjects.firstIndex { $0.kind == .wall }!,wall=architectureObjects[i]
            var t=wall.transform;t[12] -= 0.25;var dimensions=wall.dimensions;dimensions[0] -= 0.5
            architectureObjects[i] = .init(id:wall.id,kind:wall.kind,category:wall.category,dimensions:dimensions,transform:t)
            let j=meshes.firstIndex { $0.name.hasPrefix("Wall") }!,m=meshes[j];var mt=m.transform;mt[12] -= 0.25
            meshes[j] = .init(name:m.name,transform:mt,points:m.points.map { [$0.x*0.875,$0.y,$0.z] },normals:m.normals,uv:m.uv,material:m.material)
        }
        if extraWall {
            let wall=value.objects.first { $0.kind == .wall }!,mesh=value.meshes.first { $0.name.hasPrefix("Wall") }!
            var t=wall.transform;t[14] += 1.5
            architectureObjects.append(.init(id:UUID(),kind:.wall,category:"wall",dimensions:wall.dimensions,transform:t))
            var mt=mesh.transform;mt[14] += 1.5
            meshes.append(.init(name:"Wall4",transform:mt,points:mesh.points,normals:mesh.normals,uv:mesh.uv,material:mesh.material))
        }
        var usd="#usda 1.0\n(defaultPrim = \"Room\"\nmetersPerUnit = 1\nupAxis = \"Y\")\ndef Xform \"Room\" {\ndef Xform \"Parametric_grp\" {\ndef Xform \"Arch_grp\" {\n"
        func text(_ mesh:ManualPlanMesh)->String { var t=mesh.transform;t[13] = mesh.name.hasPrefix("Floor") ? floorY:t[13]+floorY;return ManualPlanMesh(name:mesh.name,transform:t,points:mesh.points,normals:mesh.normals,uv:mesh.uv,material:mesh.material).usda }
        usd += meshes.filter { $0.name.hasPrefix("Wall") }.enumerated().map { i,mesh in "def Xform \"Wall_\(i)_grp\" {\n"+text(mesh)+"\n}" }.joined(separator:"\n")
        usd += "\n}\ndef Xform \"Floor_grp\" {\n"+value.meshes.filter { $0.name.hasPrefix("Floor") }.map(text).joined(separator:"\n")+"\n}\ndef Xform \"Object_grp\" {\ndef Cube \"Chair0\" {\ndouble size = 1\nmatrix4d xformOp:transform = ((0.9997092,0,0.02411511,0),(0,1,0,0),(-0.024115138,0,0.9997092,0),(0,-1,0,1))\nuniform token[] xformOpOrder = [\"xformOp:transform\"]\n}\n}\n}\n}\n"
        let entry=ScanStructureArchive.Entry(name:"room.usda",data:Data(usd.utf8)),model=directory.appendingPathComponent("room.usdz"),scan=directory.appendingPathComponent("room.usdz.json")
        try ScanStructureArchive.pack([entry]).write(to:model)
        let chair=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[1,1,1],transform:[0.9997092,0,0.02411511,0,0,1,0,0,-0.024115138,0,0.9997092,0,0,-1,0,1])
        var raw:[String:Any]=[:]
        for (key,kind) in [("walls",SceneObjectKind.wall),("floors",.floor),("doors",.door),("windows",.window),("openings",.opening),("objects",.furniture)] {
            let objects=kind == .furniture ? [chair]:architectureObjects.filter { $0.kind==kind }.map { o ->SceneObject in var t=o.transform;t[13] = o.kind == .floor ? floorY:t[13]+floorY;return .init(id:o.id,kind:o.kind,category:o.category,dimensions:o.dimensions,transform:t) }
            raw[key]=objects.map { ["identifier":$0.id.uuidString,"category":[$0.category:[:]],"dimensions":$0.dimensions,"transform":$0.transform] as [String:Any] }
        }
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        var doc=SceneDocument(modelFile:"room.usdz",geometry:.init(surfaces:value.surfaces),review:.init(structureChecked:true,acceptedAt:Date(),uniformHeight:2.79))
        doc.assets=assets;doc.catalog=try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:doc.id,assets:assets);doc.appearance = .init(sceneID:doc.id,scanDigest:assets.scan)
        doc.geometry = .init(surfaces:doc.catalog!.objects.filter { $0.kind == .wall }.map { v in
            .init(id:v.id,kind:.wall,startX:v.transform[12]-v.transform[0]*v.dimensions[0]/2,startZ:v.transform[14]-v.transform[2]*v.dimensions[0]/2,endX:v.transform[12]+v.transform[0]*v.dimensions[0]/2,endZ:v.transform[14]+v.transform[2]*v.dimensions[0]/2,width:v.dimensions[0],height:v.dimensions[1],confidence:"high",curved:false)
        })
        doc.appearance?.overrides=[.init(objectID:plan.vertices[0].id,tintHex:"#BBCCDD",material:.tile)]
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),context=UUID().uuidString
        doc.points=[.init(control:control,x:0,y:1,z:0,localControls:[context:control])]
        let image=try jpeg(),frame=ScanReferenceFrame(id:UUID(),timestamp:1,capturedAt:Date(),cameraTransform:ManualPlanBuilder.matrix(x:0,y:0,z:0),intrinsics:[100,0,0,0,100,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:0,ambientColorTemperature:nil,jpeg:image,digest:ScanReferenceFrame.hash(image))
        doc.scanCapture = .init(sessionID:UUID(),roomSceneID:doc.id,scanDigest:assets.scan,referenceOriginTransform:ManualPlanBuilder.matrix(x:0,y:0,z:0),frames:[frame])
        try JSONEncoder().encode(doc.validated()).write(to:directory.appendingPathComponent("scene.json"))
        let scene=SceneStore(directory:directory,createDirectory:false),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertNil(scene.error);XCTAssertTrue(project.collect(scene,name:"扫描房间"))
        let id=project.document.rooms[0].id
        let recipe=FurnitureCatalogRecipe(kind:.chair,palette:.naturalWood,dimensions:chair.dimensions)
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene.document,selections:[.init(objectID:chair.id,recipe:recipe)],stagingParent:root);defer { draft.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:project.document.revision))
        let addition=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.floorLamp,palette:.naturalWood,dimensions:FurnitureCatalogKind.floorLamp.defaultDimensions),title:"独立灯",position:[1,-1.5,0],heading:12,stagingParent:root);defer { addition.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(addition,roomID:id,expectedRevision:project.document.revision))
        var next=project.document;let lamp=next.rooms[0].furnitureModels!.last!
        next.rooms[0].lampBindings=[.init(objectID:lamp.objectID,sourceScanDigest:assets.scan,control:control,localControls:[context:control],circuitApprovals:[context:control])]
        next.rooms[0].scanReferences=[.init(objectID:chair.id,frameID:frame.id,scanDigest:assets.scan),.init(objectID:plan.vertices[0].id,frameID:frame.id,scanDigest:assets.scan)]
        next.layout = .init(poses:[.init(roomID:id,sourceScanDigest:assets.scan,x:2,z:3,heading:5)])
        XCTAssertTrue(project.commit(next));XCTAssertTrue(project.addPhoto(image,roomID:id,objectID:chair.id,note:"原实物"))
        return (project,id)
    }
    private func definition(_ source:ManualRoomEditSource,height:Double=2.79)->ManualRoomDefinition { .init(name:source.room.name,width:source.plan.width,depth:source.plan.depth,height:height,plan:source.plan) }
    func testStoredArchiveRoundTripAndCRCReject()throws {
        let entries=[ScanStructureArchive.Entry(name:"room.usda",data:Data("#usda 1.0".utf8)),.init(name:"assets/a.usda",data:Data("asset".utf8))]
        let bytes=try ScanStructureArchive.pack(entries);XCTAssertEqual(try ScanStructureArchive.read(bytes),entries)
        var corrupt=bytes;corrupt[64] ^= 1;XCTAssertThrowsError(try ScanStructureArchive.read(corrupt))
        XCTAssertThrowsError(try ScanStructureArchive.pack([.init(name:"../escape.usda",data:Data([1]))]))
        XCTAssertThrowsError(try ScanStructureArchive.pack(entries+[entries[0]]))
    }
    func testTruncatedOrCompressedArchiveRejects()throws {
        let data=try ScanStructureArchive.pack([.init(name:"room.usda",data:Data("#usda 1.0".utf8))])
        for n in [0,4,22,30,63,data.count-1] { XCTAssertThrowsError(try ScanStructureArchive.read(Data(data.prefix(n)))) }
        var compressed=data;compressed[8]=8;XCTAssertThrowsError(try ScanStructureArchive.read(compressed))
        var descriptor=data;descriptor[6]=8;XCTAssertThrowsError(try ScanStructureArchive.read(descriptor))
    }
    @MainActor func testScanSourceRequiresExplicitModeAndUsesUniformHeight()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),before=try files(p.directory)
        XCTAssertThrowsError(try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory))
        let source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        XCTAssertNotNil(source.scanStructure);XCTAssertFalse(source.legacyRectangle);XCTAssertEqual(source.height,2.79);XCTAssertEqual(source.scanStructure?.record.floorY,-1.5);XCTAssertEqual(source.scanStructure?.retainedFurniture,1)
        XCTAssertEqual(Set(source.plan.vertices.map(\.id)),Set(source.scene.geometry!.walls.map(\.id)));XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testSeedAcceptsReversedUnorderedWallsWithoutGuessing()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        var doc=s.scene
        doc.geometry = .init(surfaces:doc.geometry!.surfaces.reversed().map { v in .init(id:v.id,kind:v.kind,startX:v.endX,startZ:v.endZ,endX:v.startX,endZ:v.startZ,width:v.width,height:v.height,confidence:v.confidence,curved:false) })
        let record=try ScanRoomStructureSource.seed(scene:doc,entry:"room.usda")
        XCTAssertEqual(abs(record.plan.signedArea),abs(s.plan.signedArea),accuracy:0.00001);XCTAssertEqual(Set(record.plan.vertices.map(\.id)),Set(s.plan.vertices.map(\.id)))
    }
    @MainActor func testDisconnectedCurvedAndMultiFloorRefuseSeed()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        for curved in [true,false] {
            var doc=s.scene;let walls=doc.geometry!.surfaces
            doc.geometry = .init(surfaces:walls.enumerated().map { i,v in .init(id:v.id,kind:v.kind,startX:v.startX+(i==0 && !curved ? 1:0),startZ:v.startZ,endX:v.endX,endZ:v.endZ,width:v.width,height:v.height,confidence:v.confidence,curved:i==0 && curved) })
            XCTAssertThrowsError(try ScanRoomStructureSource.seed(scene:doc,entry:"room.usda"))
        }
    }
    @MainActor func testPreviewKeepsScannedMeshLayersFramesCoordinatesAndBothModelKinds()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true),before=try files(p.directory)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        XCTAssertTrue(d.geometryChanged);XCTAssertNil(d.document.origin);XCTAssertEqual(d.document.id,s.scene.id)
        XCTAssertEqual(d.document.scanCapture?.frames.map(\.jpeg),s.scene.scanCapture?.frames.map(\.jpeg));XCTAssertEqual(d.document.scanCapture?.frames.map(\.cameraTransform),s.scene.scanCapture?.frames.map(\.cameraTransform))
        XCTAssertEqual(d.document.scanCapture?.referenceOriginTransform,s.scene.scanCapture?.referenceOriginTransform);XCTAssertEqual(d.document.scanCapture?.scanDigest,d.document.assets?.scan)
        XCTAssertEqual(d.room.furnitureModels?.map(\.id),s.room.furnitureModels?.map(\.id));XCTAssertTrue(d.room.furnitureModels!.allSatisfy { $0.sourceScanDigest==d.document.assets?.scan })
        XCTAssertEqual(d.room.furniturePlacements?.map(\.x),s.room.furniturePlacements?.map(\.x));XCTAssertEqual(d.room.lampBindings?.first?.localControls,s.room.lampBindings?.first?.localControls)
        XCTAssertEqual(try ManualRoomEditSource.fingerprint(d.room.photos),try ManualRoomEditSource.fingerprint(s.room.photos));XCTAssertEqual(d.document.appearance?.overrides,s.scene.appearance?.overrides);XCTAssertEqual(d.document.points[0].localControls,s.scene.points[0].localControls);XCTAssertEqual(d.document.points[0].positionNeedsReview,true)
        XCTAssertEqual(d.room.scanReferences?.map(\.objectID),s.room.scanReferences?.map(\.objectID));XCTAssertTrue(d.room.scanReferences!.allSatisfy { $0.scanDigest==d.document.assets?.scan })
        XCTAssertEqual(FurnitureRenderItem.items(room:d.room,document:d.document,directory:p.directory).count,2)
        let entries=try ScanStructureArchive.read(Data(contentsOf:d.directory.appendingPathComponent(d.document.modelFile)))
        XCTAssertEqual(Array(entries.dropFirst()),s.scanStructure!.entries)
        let raw=try Data(contentsOf:d.directory.appendingPathComponent(d.document.modelFile+".json")),original=try Data(contentsOf:p.roomDirectory(s.room).appendingPathComponent(s.scene.modelFile+".json"))
        XCTAssertEqual(try ScanStructureJSON.objects(in:raw),try ScanStructureJSON.objects(in:original))
        XCTAssertEqual(try files(p.directory),before)
    }
    @MainActor func testSaveReopenSecondEditAndBackupPreserveOriginalResources()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true),before=try files(p.directory)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:false));XCTAssertEqual(try files(p.directory),before)
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
        let source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        XCTAssertTrue(source.scanStructure!.alreadyEdited);XCTAssertEqual(source.height,2.79);XCTAssertEqual(source.scene.geometry!.walls.map(\.height),Array(repeating:2.79,count:4));XCTAssertNotNil(source.scene.review?.acceptedAt)
        for (name,digest) in before where name != "project.json" { XCTAssertEqual(try SceneAssetDigests.hash(p.directory.appendingPathComponent(name)),digest) }
        let pointer=try String(contentsOf:p.directory.appendingPathComponent(".saved-projects/latest.txt"));XCTAssertEqual(try Data(contentsOf:p.directory.appendingPathComponent(".saved-projects/"+pointer+".json")),s.projectData)
        let second=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source,height:2.85),stagingParent:r);defer { second.discard() }
        let entries=try ScanStructureArchive.read(Data(contentsOf:second.directory.appendingPathComponent(second.document.modelFile)))
        XCTAssertEqual(entries.count,s.scanStructure!.entries.count+1);XCTAssertEqual(Array(entries.dropFirst()),s.scanStructure!.entries)
        XCTAssertEqual(second.document.scanCapture?.frames.map(\.digest),s.scene.scanCapture?.frames.map(\.digest))
        XCTAssertEqual(p.document.layout,s.project.layout)
    }
    @MainActor func testStyledOpeningsKeepRawScanFramesBindingsAndSaveReopen()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) }
        let (project,id)=try fixture(r),source=try ManualRoomEditSource(project:project.document,roomID:id,directory:project.directory,allowScan:true)
        var plan=source.plan
        var door=try XCTUnwrap(plan.newOpening(kind:.door,wallID:plan.vertices[0].id,height:source.height))
        door.fixture = .init(style:.doorPanel,palette:.wood,doorAngle:40);plan.openings.append(door)
        var window=try XCTUnwrap(plan.newOpening(kind:.window,wallID:plan.vertices[1].id,height:source.height))
        window.fixture = .init(style:.windowSill,palette:.dark,projection:0.45);plan.openings.append(window)
        var def=definition(source);def.plan=plan
        let draft=try ManualRoomStructureDraft.prepare(source:source,definition:def,stagingParent:r);defer { draft.discard() }
        let entries=try ScanStructureArchive.read(Data(contentsOf:draft.directory.appendingPathComponent(draft.document.modelFile)))
        XCTAssertEqual(Array(entries.dropFirst()),source.scanStructure!.entries)
        XCTAssertEqual(draft.document.scanCapture?.frames.map(\.jpeg),source.scene.scanCapture?.frames.map(\.jpeg))
        XCTAssertEqual(draft.room.furnitureModels?.map(\.digest),source.room.furnitureModels?.map(\.digest))
        XCTAssertEqual(draft.room.furniturePlacements?.map(\.x),source.room.furniturePlacements?.map(\.x))
        XCTAssertEqual(draft.room.lampBindings?.first?.localControls,source.room.lampBindings?.first?.localControls)
        XCTAssertEqual(draft.document.points.first?.localControls,source.scene.points.first?.localControls)
        XCTAssertTrue(project.saveManualRoomStructure(draft,confirmed:true),project.error ?? "")
        let reopened=WholeHomeStore(directory:project.directory)
        let changed=try ManualRoomEditSource(project:reopened.document,roomID:id,directory:project.directory,allowScan:true)
        XCTAssertEqual(changed.scanStructure?.record.version,4);XCTAssertEqual(changed.plan,plan)
        let obstacles=try XCTUnwrap(FurnitureSafetyScene.fixtureObstacles(scene:changed.scene,directory:project.roomDirectory(changed.room)))
        XCTAssertTrue(obstacles.contains { $0.id==window.id && $0.minY<source.scanStructure!.record.floorY+window.sill })
        XCTAssertTrue(obstacles.contains { $0.id==door.id })
        var clear=changed.plan;for i in clear.openings.indices { clear.openings[i].fixture=nil }
        var clearDef=definition(changed);clearDef.plan=clear
        let cleared=try ManualRoomStructureDraft.prepare(source:changed,definition:clearDef,stagingParent:r);defer { cleared.discard() }
        XCTAssertTrue(reopened.saveManualRoomStructure(cleared,confirmed:true),reopened.error ?? "")
        let final=try ManualRoomEditSource(project:reopened.document,roomID:id,directory:project.directory,allowScan:true)
        XCTAssertFalse(final.plan.hasOpeningFixtures);XCTAssertEqual(final.scanStructure?.record.version,1)
    }
    @MainActor func testAdjustedWindowIsRealHoleAndReopensAsEditablePlan()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        var plan=s.plan;let window=try XCTUnwrap(plan.newOpening(kind:.window,wallID:plan.vertices[0].id,height:2.79));plan.openings.append(window)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:.init(name:s.room.name,width:plan.width,depth:plan.depth,height:2.79,plan:plan),stagingParent:r);defer { d.discard() }
        XCTAssertEqual(d.document.catalog?.objects.filter { $0.kind == .window }.count,1)
        XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
        let reopened=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true);XCTAssertEqual(reopened.plan.openings,[window])
    }
    @MainActor func testChangedSourceAndInvalidPlanRejectWithoutWrites()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        var invalid=s.plan;invalid.vertices[0].x = .nan
        let before=try files(p.directory);XCTAssertThrowsError(try ManualRoomStructureDraft.prepare(source:s,definition:.init(name:s.room.name,width:invalid.width,depth:invalid.depth,height:2.79,plan:invalid),stagingParent:r));XCTAssertEqual(try files(p.directory),before)
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { d.discard() }
        let other=WholeHomeStore(directory:p.directory);var next=other.document;next.rooms[0].name="其他窗口";XCTAssertTrue(other.commit(next));let changed=try files(p.directory)
        XCTAssertFalse(p.saveManualRoomStructure(d,confirmed:true));XCTAssertEqual(try files(p.directory),changed)
    }
    @MainActor func testAlreadyCorrectedNameOnlyRetainsMeasurementsAndCoordinates()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        let first=try ManualRoomStructureDraft.prepare(source:s,definition:definition(s),stagingParent:r);defer { first.discard() };XCTAssertTrue(p.saveManualRoomStructure(first,confirmed:true),p.error ?? "")
        let room=p.room(id)!,scene=SceneStore(directory:p.roomDirectory(room),createDirectory:false);var doc=scene.document
        doc.points[0].positionNeedsReview=nil;doc.review?.uniformHeight=2.79;XCTAssertTrue(scene.commit(doc))
        let source=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        let draft=try ManualRoomStructureDraft.prepare(source:source,definition:.init(name:"改名",width:source.plan.width,depth:source.plan.depth,height:source.height,plan:source.plan),stagingParent:r);defer { draft.discard() }
        XCTAssertFalse(draft.geometryChanged);XCTAssertEqual(draft.document.assets?.scan,source.scene.assets?.scan);XCTAssertNil(draft.document.points[0].positionNeedsReview);XCTAssertEqual(draft.document.review?.uniformHeight,2.79)
        XCTAssertThrowsError(try ManualRoomStructureDraft.prepare(source:source,definition:definition(source),stagingParent:r))
    }
    @MainActor func testGeometryManifestDriftAndInvalidProvenanceRefuseSource()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),room=p.room(id)!,scene=SceneStore(directory:p.roomDirectory(room),createDirectory:false)
        var doc=scene.document;let surfaces=doc.geometry!.surfaces
        doc.geometry = .init(surfaces:surfaces.enumerated().map { i,v in .init(id:v.id,kind:v.kind,startX:v.startX+(i==0 ? 0.1:0),startZ:v.startZ,endX:v.endX,endZ:v.endZ,width:v.width,height:v.height,confidence:v.confidence,curved:v.curved) })
        XCTAssertTrue(scene.commit(doc));let before=try files(p.directory)
        XCTAssertThrowsError(try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true));XCTAssertEqual(try files(p.directory),before)
        var bad=ScanStructurePlan(originalAssets:doc.assets!,originalEntry:"../escape.usda",floorY:0,height:2.79,plan:.rectangle());XCTAssertFalse(bad.isValid)
        bad = .init(version:9,originalAssets:doc.assets!,originalEntry:"room.usda",floorY:0,height:2.79,plan:.rectangle());XCTAssertFalse(bad.isValid)
    }
    func testConcaveAndBayOutlinesSeedWithoutConvexHull()throws {
        for plan in [ManualRoomPlan.lShape(),.bay()] {
            let geometry=try ManualPlanBuilder.geometry(plan:plan,height:2.8),assets=try JSONDecoder().decode(SceneAssetDigests.self,from:Data("{\"model\":\"\(String(repeating:"a",count:64))\",\"scan\":\"\(String(repeating:"b",count:64))\"}".utf8))
            var scene=SceneDocument(geometry:.init(surfaces:geometry.surfaces));scene.assets=assets;scene.catalog = .init(sceneID:scene.id,modelDigest:assets.model,scanDigest:assets.scan,objects:geometry.objects)
            let record=try ScanRoomStructureSource.seed(scene:scene,entry:"room.usda");XCTAssertEqual(record.plan.vertices.count,plan.vertices.count);XCTAssertEqual(abs(record.plan.signedArea),abs(plan.signedArea),accuracy:0.00001)
        }
    }
    func testExternalLayerReferencesAreRejected()throws {
        let text="#usda 1.0\ndef Xform \"Parametric_grp\" {}\ndef Xform \"Arch_grp\" {}\ndef Xform \"Floor_grp\" {}\ndef Xform \"Object_grp\" {}\ndef Xform \"Remote\" (references = @https://example.com/model.usda@) {}"
        XCTAssertThrowsError(try ScanStructureArchive.validateLayers([.init(name:"room.usda",data:Data(text.utf8))],originalEntry:"room.usda"))
        XCTAssertThrowsError(try ScanStructureArchive.validateLayers([.init(name:"room.usda",data:Data("#usda 1.0".utf8))],originalEntry:"room.usda"))
    }
    func testCyclicLayerDependenciesAreRejected()throws {
        let root="#usda 1.0\ndef Xform \"Parametric_grp\" {}\ndef Xform \"Arch_grp\" {}\ndef Xform \"Floor_grp\" {}\ndef Xform \"Object_grp\" {}\ndef Xform \"Other\" (references = @child.usda@) {}"
        let child="#usda 1.0\ndef Xform \"Cycle\" (references = @room.usda@) {}"
        XCTAssertThrowsError(try ScanStructureArchive.validateLayers([.init(name:"room.usda",data:Data(root.utf8)),.init(name:"child.usda",data:Data(child.utf8))],originalEntry:"room.usda"))
    }
    func testRoomPlanAssetIdentityIsNotACompositionCycle()throws {
        let root="#usda 1.0\ndef Xform \"Parametric_grp\" {}\ndef Xform \"Arch_grp\" {}\ndef Xform \"Floor_grp\" {}\ndef Xform \"Object_grp\" {}\ndef Xform \"Other\" (references = @./assets/Chair0.usda@) {}"
        let child="#usda 1.0\ndef Xform \"Chair0\" (assetInfo = { asset identifier = @./Chair0.usda@ }) {}"
        XCTAssertNoThrow(try ScanStructureArchive.validateLayers([.init(name:"room.usda",data:Data(root.utf8)),.init(name:"assets/Chair0.usda",data:Data(child.utf8))],originalEntry:"room.usda"))
    }
    func testOriginalObjectNumberTokensAndNestedStringsArePreserved()throws {
        let raw=Data(#"{"note":"quoted \"objects\": [1]","nested":{"objects":[2]},"objects": [ {"x":0.02411511,"text":"[{\"a\":1}]","a":[[],{}]} ],"other":true}"#.utf8)
        let array=try ScanStructureJSON.objects(in:raw)
        XCTAssertEqual(String(data:array,encoding:.utf8),#"[ {"x":0.02411511,"text":"[{\"a\":1}]","a":[[],{}]} ]"#)
        let encoded=try ScanStructureJSON.encode(["walls":[],"objects":[["x":0.024115110000000002]]],objects:array)
        XCTAssertEqual(try ScanStructureJSON.objects(in:encoded),array);XCTAssertNoThrow(try JSONSerialization.jsonObject(with:encoded))
        XCTAssertThrowsError(try ScanStructureJSON.objects(in:Data(#"{"objects":[],"objects":[]}"#.utf8)))
    }
    @MainActor func testRemovedWallReferenceStaysHistoricalAndFurnitureReferenceFollows()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        var plan=s.plan;let removed=plan.vertices.removeFirst().id
        let d=try ManualRoomStructureDraft.prepare(source:s,definition:.init(name:s.room.name,width:plan.width,depth:plan.depth,height:s.height,plan:plan),stagingParent:r);defer { d.discard() }
        let wall=try XCTUnwrap(d.room.scanReferences?.first { $0.objectID==removed }),chair=try XCTUnwrap(d.room.scanReferences?.first { $0.objectID != removed })
        XCTAssertEqual(wall.scanDigest,s.scene.assets?.scan);XCTAssertEqual(chair.scanDigest,d.document.assets?.scan);XCTAssertEqual(d.document.orphanedAppearance.map(\.objectID),[removed])
        XCTAssertEqual(d.document.scanCapture?.frames.map(\.jpeg),s.scene.scanCapture?.frames.map(\.jpeg))
    }
}


extension ScanRoomStructureTests {
    @MainActor private func repairFixture(extraWall:Bool=false)throws->(URL,WholeHomeStore,UUID,ScanOutlineRepairSource) {
        let r=root(),(p,id)=try fixture(r,extraWall:extraWall)
        let resources=try RoomStructureResources(project:p.document,roomID:id,directory:p.directory)
        return (r,p,id,try ScanOutlineRepairSource(resources:resources))
    }
    @MainActor func testRepairStartsEmptyAndRequiresExplicitOrderedWalls()throws {
        let (r,p,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) };let before=try files(p.directory)
        let empty=ScanWallSelection();XCTAssertTrue(empty.walls.isEmpty);XCTAssertThrowsError(try s.makePlan(empty.walls))
        XCTAssertThrowsError(try s.makePlan(s.walls.prefix(2).map { .init(id:$0.id) }))
        let choices=s.walls.map { ScanWallChoice(id:$0.id) },plan=try s.makePlan(choices)
        XCTAssertEqual(Set(plan.vertices.map(\.id)),Set(s.walls.map(\.id)));XCTAssertEqual(plan.floorID,s.floorID)
        XCTAssertEqual(try files(p.directory),before)
    }
    func testWallSelectionUndoRedoKeepsBridgeIdentityAndDirection() {
        var draft=ScanWallSelection();let a=ScanWallChoice(id:UUID()),b=ScanWallChoice(id:UUID())
        draft.set([a,b]);var next=draft.walls;next[0].reversed=true;next.swapAt(0,1);draft.set(next)
        draft.undo();XCTAssertEqual(draft.walls,[a,b]);draft.redo();XCTAssertEqual(draft.walls,next)
        XCTAssertEqual(draft.walls[1].bridgeID,a.bridgeID);draft.set([]);draft.undo();XCTAssertEqual(draft.walls,next)
    }
    @MainActor func testRepairRejectsDuplicateAndForeignWallOrBridgeIDs()throws {
        let (r,_,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) };let c=s.walls.map { ScanWallChoice(id:$0.id) }
        XCTAssertThrowsError(try s.makePlan([c[0],c[0],c[1]]))
        XCTAssertThrowsError(try s.makePlan([.init(id:UUID()),c[1],c[2]]))
        XCTAssertThrowsError(try s.makePlan([.init(id:c[0].id,bridgeID:c[1].id),c[1],c[2],c[3]]))
        XCTAssertThrowsError(try s.makePlan([.init(id:c[0].id,bridgeID:c[1].bridgeID),c[1],c[2],c[3]]))
    }
    @MainActor func testReversedTraversalBuildsSameArea()throws {
        let (r,_,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) }
        let a=try s.makePlan(s.walls.map { .init(id:$0.id) }),b=try s.makePlan(s.walls.reversed().map { .init(id:$0.id,reversed:true) })
        XCTAssertEqual(abs(a.signedArea),abs(b.signedArea),accuracy:0.00001)
    }
    @MainActor func testRepairKeepsUnselectedWallMeshAndReopensVersionTwo()throws {
        let (r,p,id,s)=try repairFixture(extraWall:true);defer { try? FileManager.default.removeItem(at:r) };let before=try files(p.directory)
        let choices=s.walls.prefix(4).map { ScanWallChoice(id:$0.id) },plan=try s.makePlan(choices),resolution=ScanOutlineResolution(choices:choices,plan:plan,removedOpenings:[])
        let source=try ManualRoomEditSource(resources:s.resources,allowScan:true,repair:resolution)
        XCTAssertEqual(source.scanStructure?.record.version,2);XCTAssertEqual(source.scanStructure?.record.retainedWalls?.count,1)
        let d=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source,height:3.1),stagingParent:r);defer { d.discard() }
        let inner=s.retained(choices)[0]
        XCTAssertTrue(ScanRoomStructureSource.sameObjects(inner.objects,d.document.catalog!.objects.filter { inner.objects.map(\.id).contains($0.id) }))
        XCTAssertTrue(ScanRoomStructureSource.sameSurfaces(inner.surfaces,d.document.geometry!.surfaces.filter { inner.surfaces.map(\.id).contains($0.id) }))
        XCTAssertEqual(try files(p.directory),before);XCTAssertTrue(p.saveManualRoomStructure(d,confirmed:true),p.error ?? "")
        let reopened=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        XCTAssertEqual(reopened.plan,plan);XCTAssertEqual(reopened.scanStructure?.record.retainedWalls?.first?.group,inner.group)
        let again=try ManualRoomStructureDraft.prepare(source:reopened,definition:definition(reopened,height:3.2),stagingParent:r);defer { again.discard() }
        XCTAssertEqual(again.document.geometry?.walls.count,5)
        XCTAssertEqual(try ScanStructureArchive.read(Data(contentsOf:again.directory.appendingPathComponent(again.document.modelFile))).count,source.scanStructure!.entries.count+1)
    }
    @MainActor func testRepairSourceStaleResourcesCannotContinue()throws {
        let (r,p,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) }
        let choices=s.walls.map { ScanWallChoice(id:$0.id) },plan=try s.makePlan(choices)
        var data=try Data(contentsOf:p.directory.appendingPathComponent("project.json"));data.append(32);try data.write(to:p.directory.appendingPathComponent("project.json"))
        XCTAssertThrowsError(try ManualRoomEditSource(resources:s.resources,allowScan:true,repair:.init(choices:choices,plan:plan,removedOpenings:[])))
    }
    @MainActor func testRepairRequiresExactRemovedOpeningAcknowledgment()throws {
        let (r,_,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) }
        let choices=s.walls.map { ScanWallChoice(id:$0.id) },plan=try s.makePlan(choices)
        XCTAssertThrowsError(try s.record(.init(choices:choices,plan:plan,removedOpenings:[UUID()])))
    }
    @MainActor func testRepairMetadataRejectsUnsafeGroupsAndRetainedIDCollision()throws {
        let (r,_,_,s)=try repairFixture(extraWall:true);defer { try? FileManager.default.removeItem(at:r) }
        let choices=s.walls.prefix(4).map { ScanWallChoice(id:$0.id) },plan=try s.makePlan(choices)
        let record=try s.record(.init(choices:choices,plan:plan,removedOpenings:[]))
        XCTAssertTrue(record.isValid)
        let unsafe=ScanStructurePlan(version:2,originalAssets:record.originalAssets,originalEntry:record.originalEntry,floorY:record.floorY,height:record.height,plan:plan,wallGroups:["../escape"],retainedWalls:record.retainedWalls)
        XCTAssertFalse(unsafe.isValid)
        let collision=ScanStructurePlan(version:2,originalAssets:record.originalAssets,originalEntry:record.originalEntry,floorY:record.floorY,height:record.height,plan:plan,wallGroups:record.wallGroups,retainedWalls:[s.groups.first { $0.wallID==choices[0].id }!])
        XCTAssertFalse(collision.isValid)
    }
}

extension ScanRoomStructureTests {
    @MainActor func testGappedRepairCreatesStableExplicitConnectingEdge()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r,gap:true)
        XCTAssertThrowsError(try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true))
        let resources=try RoomStructureResources(project:p.document,roomID:id,directory:p.directory),s=try ScanOutlineRepairSource(resources:resources)
        let choices=s.walls.map { ScanWallChoice(id:$0.id) },a=try s.makePlan(choices),b=try s.makePlan(choices)
        XCTAssertEqual(a,b);XCTAssertEqual(a.vertices.count,5);XCTAssertTrue(a.vertices.contains { $0.id==choices[0].bridgeID })
        let first=s.walls[0],next=s.walls[1],gap=hypot(first.endX-next.startX,first.endZ-next.startZ)
        XCTAssertEqual(a.length(choices[0].bridgeID),gap,accuracy:0.0001)
        let source=try ManualRoomEditSource(resources:resources,allowScan:true,repair:.init(choices:choices,plan:a,removedOpenings:[]))
        let draft=try ManualRoomStructureDraft.prepare(source:source,definition:definition(source),stagingParent:r);defer { draft.discard() }
        XCTAssertEqual(draft.document.geometry?.walls.count,5)
    }
    @MainActor func testWrongWallOrderRefusesCrossedOrFoldedOutline()throws {
        let (r,_,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) }
        XCTAssertThrowsError(try s.makePlan([0,2,1,3].map { .init(id:s.walls[$0].id) }))
    }
    @MainActor func testRepairRejectsReusingFurnitureIDAndChangingFloorID()throws {
        let (r,_,_,s)=try repairFixture();defer { try? FileManager.default.removeItem(at:r) }
        let choices=s.walls.map { ScanWallChoice(id:$0.id) };var plan=try s.makePlan(choices);plan.floorID=UUID()
        XCTAssertThrowsError(try s.record(.init(choices:choices,plan:plan,removedOpenings:[])))
        plan=try s.makePlan(choices);plan.vertices[0].id=s.resources.scene.catalog!.objects.first { $0.kind == .furniture }!.id
        XCTAssertThrowsError(try s.record(.init(choices:choices,plan:plan,removedOpenings:[])))
    }
}

extension ScanRoomStructureTests {
    @MainActor func testInteriorConversionSaveReopenDeleteAndRestoreOriginalScan()throws {
        let (r,p,id,repair)=try repairFixture(extraWall:true);defer { try? FileManager.default.removeItem(at:r) }
        let choices=repair.walls.prefix(4).map { ScanWallChoice(id:$0.id) },outline=try repair.makePlan(choices)
        let source=try ManualRoomEditSource(resources:repair.resources,allowScan:true,repair:.init(choices:choices,plan:outline,removedOpenings:[])),group=try XCTUnwrap(source.scanStructure?.record.retainedWalls?.first)
        let before=try files(p.directory);var plan=source.plan;try plan.convertScanWall(group,floorY:repair.floorY)
        let oldWall=try XCTUnwrap(plan.partitions?.first)
        // The synthetic retained wall includes the old exterior corner extension. Trim 5 cm explicitly.
        let dx=(oldWall.endX-oldWall.startX)/oldWall.length*0.05,dz=(oldWall.endZ-oldWall.startZ)/oldWall.length*0.05
        plan.partitions![0].startX += dx;plan.partitions![0].startZ += dz;plan.partitions![0].endX -= dx;plan.partitions![0].endZ -= dz
        plan.partitions![0].height=2.5;plan.partitions![0].openings=[try XCTUnwrap(plan.partitions![0].newOpening(.door))]
        _=try plan.validated(height:source.height)
        let draft=try ManualRoomStructureDraft.prepare(source:source,definition:.init(name:source.room.name,width:plan.width,depth:plan.depth,height:source.height,plan:plan),stagingParent:r);defer { draft.discard() }
        XCTAssertEqual(try files(p.directory),before);XCTAssertEqual(draft.document.catalog?.objects.filter { $0.id==oldWall.id }.count,1)
        XCTAssertEqual(draft.document.scanCapture?.frames.map(\.jpeg),source.scene.scanCapture?.frames.map(\.jpeg));XCTAssertEqual(draft.document.points.map(\.control),source.scene.points.map(\.control))
        XCTAssertEqual(draft.document.catalog?.objects.filter { $0.kind == .furniture },source.scene.catalog?.objects.filter { $0.kind == .furniture })
        XCTAssertFalse(p.saveManualRoomStructure(draft,confirmed:false));XCTAssertEqual(try files(p.directory),before)
        XCTAssertTrue(p.saveManualRoomStructure(draft,confirmed:true),p.error ?? "")
        let reopened=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        XCTAssertEqual(reopened.scanStructure?.record.version,3);XCTAssertEqual(reopened.scanStructure?.record.activeRetainedWalls.count,0);XCTAssertEqual(reopened.plan,plan)
        var removed=plan;removed.removePartition(oldWall.id)
        let deletion=try ManualRoomStructureDraft.prepare(source:reopened,definition:.init(name:source.room.name,width:removed.width,depth:removed.depth,height:source.height,plan:removed),stagingParent:r);defer { deletion.discard() }
        XCTAssertFalse(deletion.document.catalog!.objects.contains { $0.id==oldWall.id });XCTAssertTrue(p.saveManualRoomStructure(deletion,confirmed:true),p.error ?? "")
        let deleted=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true);var restored=deleted.plan;restored.restoreScanWall(oldWall.id)
        let restoration=try ManualRoomStructureDraft.prepare(source:deleted,definition:.init(name:source.room.name,width:restored.width,depth:restored.depth,height:source.height,plan:restored),stagingParent:r);defer { restoration.discard() }
        XCTAssertTrue(ScanRoomStructureSource.sameObjects(group.objects,restoration.document.catalog!.objects.filter { group.objects.map(\.id).contains($0.id) }))
        XCTAssertTrue(p.saveManualRoomStructure(restoration,confirmed:true),p.error ?? "");XCTAssertEqual(try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true).scanStructure?.record.activeRetainedWalls.count,1)
    }
    @MainActor func testScanV3RejectsForgedSuppressionAndOldVersionInteriorMetadata()throws {
        let (r,_,_,repair)=try repairFixture(extraWall:true);defer { try? FileManager.default.removeItem(at:r) }
        let choices=repair.walls.prefix(4).map { ScanWallChoice(id:$0.id) },outline=try repair.makePlan(choices)
        let base=try repair.record(.init(choices:choices,plan:outline,removedOpenings:[]));var record=base
        record.version=3;var forged=record.plan;forged.suppressedScanWalls=[UUID()];record=ScanStructurePlan(version:3,originalAssets:base.originalAssets,originalEntry:base.originalEntry,floorY:base.floorY,height:base.height,plan:forged,wallGroups:base.wallGroups,retainedWalls:base.retainedWalls);XCTAssertFalse(record.isValid)
        forged=outline;forged.partitions=[try XCTUnwrap(outline.suggestedPartition(height:repair.height))];record=ScanStructurePlan(version:2,originalAssets:base.originalAssets,originalEntry:base.originalEntry,floorY:base.floorY,height:base.height,plan:forged,wallGroups:base.wallGroups,retainedWalls:base.retainedWalls);XCTAssertFalse(record.isValid)
        record.version=3;XCTAssertTrue(record.isValid)
        var w=record.plan.partitions![0];w.openings=[.init(id:base.retainedWalls![0].objects[0].id,wallID:w.id,kind:.door)];forged.partitions=[w];record=ScanStructurePlan(version:3,originalAssets:base.originalAssets,originalEntry:base.originalEntry,floorY:base.floorY,height:base.height,plan:forged,wallGroups:base.wallGroups,retainedWalls:base.retainedWalls);XCTAssertFalse(record.isValid)
    }
    @MainActor func testInteriorNewWallInSimpleScanRoundTrip()throws {
        let r=root();defer { try? FileManager.default.removeItem(at:r) };let (p,id)=try fixture(r),s=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true)
        var plan=s.plan;plan.partitions=[try XCTUnwrap(plan.suggestedPartition(height:s.height))]
        let draft=try ManualRoomStructureDraft.prepare(source:s,definition:.init(name:s.room.name,width:plan.width,depth:plan.depth,height:s.height,plan:plan),stagingParent:r);defer { draft.discard() }
        XCTAssertTrue(p.saveManualRoomStructure(draft,confirmed:true),p.error ?? "")
        let next=try ManualRoomEditSource(project:p.document,roomID:id,directory:p.directory,allowScan:true);XCTAssertEqual(next.plan,plan);XCTAssertEqual(next.scanStructure?.record.version,3)
    }
}

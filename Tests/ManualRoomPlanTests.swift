import XCTest
import CryptoKit
import simd
import RealityKit

final class ManualRoomPlanTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("ManualPlanTest-"+UUID().uuidString) }
    private func withOpenings(_ input:ManualRoomPlan = .rectangle())throws->ManualRoomPlan {
        var plan=input
        for (i,kind) in [ManualOpeningKind.door,.window,.opening].enumerated() { plan.openings.append(try XCTUnwrap(plan.newOpening(kind:kind,wallID:plan.vertices[i].id,height:2.8))) };return plan
    }
    private func definition(_ plan:ManualRoomPlan)->ManualRoomDefinition { .init(name:"轮廓房间",width:plan.width,depth:plan.depth,height:2.8,plan:plan) }
    func testPresetsValidateInBothWindingsAndTriangulateExactArea()throws {
        for original in [ManualRoomPlan.rectangle(),.lShape(),.bay()] { for reversed in [false,true] {
            var plan=original;if reversed { plan.vertices.reverse() };_=try plan.validated(height:2.8)
            let triangles=try plan.triangles();var total=0.0
            for i in stride(from:0,to:triangles.count,by:3) {
                let a=plan.vertices[triangles[i]],b=plan.vertices[triangles[i+1]],c=plan.vertices[triangles[i+2]]
                total += abs(ManualRoomPlan.orient(a,b,c))/2;XCTAssertTrue(plan.contains(x:(a.x+b.x+c.x)/3,z:(a.z+b.z+c.z)/3))
            };XCTAssertEqual(total,abs(plan.signedArea),accuracy:1e-9)
            let p=try XCTUnwrap(plan.interiorPoint);XCTAssertTrue(plan.contains(x:p.x,z:p.z))
        } }
    }
    func testCrossingTouchingBacktrackingAndTooShortEdgesReject()throws {
        var plan=ManualRoomPlan.rectangle();plan.vertices.swapAt(1,2);XCTAssertThrowsError(try plan.validated(height:2.8))
        plan = .rectangle();plan.vertices.insert(.init(x:-1.9,z:-1.5),at:1);XCTAssertThrowsError(try plan.validated(height:2.8))
        plan = .rectangle();plan.vertices.insert(.init(x:-3,z:-1.5),at:1);XCTAssertThrowsError(try plan.validated(height:2.8))
        plan = .lShape();plan.vertices[3].x=2;XCTAssertThrowsError(try plan.validated(height:2.8))
    }
    func testInvalidFiniteBoundsIdentityAreaAndThicknessReject()throws {
        for value in [Double.nan,.infinity,51] { var p=ManualRoomPlan.rectangle();p.vertices[0].x=value;XCTAssertThrowsError(try p.validated(height:2.8)) }
        var p=ManualRoomPlan.rectangle();p.thickness=0.01;XCTAssertThrowsError(try p.validated(height:2.8))
        p = .rectangle();p.vertices[1].id=p.vertices[0].id;XCTAssertThrowsError(try p.validated(height:2.8))
        p = .rectangle();p.floorID=p.vertices[0].id;XCTAssertThrowsError(try p.validated(height:2.8))
        for height in [Double.nan,0,6.1] { XCTAssertThrowsError(try ManualRoomPlan.rectangle().validated(height:height)) }
    }
    func testCollinearCornerIsRetainedForWallsButNotDegenerateFloorFaces()throws {
        var p=ManualRoomPlan.rectangle();p.vertices.insert(.init(x:0,z:-1.5),at:1);_=try p.validated(height:2.8)
        XCTAssertEqual(try p.triangles().count,6);XCTAssertEqual(try ManualPlanBuilder.geometry(plan:p,height:2.8).objects.filter { $0.kind == .wall }.count,5)
    }
    func testOpeningsFitGapOverlapAndUnknownWallReject()throws {
        let p=try withOpenings();_=try p.validated(height:2.8)
        var bad=p;bad.openings.append(p.openings[0]);XCTAssertThrowsError(try bad.validated(height:2.8))
        bad=p;bad.openings[0].position=0;XCTAssertThrowsError(try bad.validated(height:2.8))
        bad=p;bad.openings[0].height=2.8;XCTAssertThrowsError(try bad.validated(height:2.8))
        bad=p;bad.openings[0].sill=0.1;XCTAssertThrowsError(try bad.validated(height:2.8))
        bad=p;bad.openings[0].wallID=UUID();XCTAssertThrowsError(try bad.validated(height:2.8))
        bad=p;var second=p.openings[0];second.id=UUID();second.position += 0.1;bad.openings.append(second);XCTAssertThrowsError(try bad.validated(height:2.8))
    }
    func testNewOpeningChoosesAvailableSpaceAndRefusesFullOrInvalidWall()throws {
        var p=ManualRoomPlan.rectangle();let wall=p.vertices[0].id
        for _ in 0..<3 { p.openings.append(try XCTUnwrap(p.newOpening(kind:.door,wallID:wall,height:2.8))) }
        XCTAssertNil(p.newOpening(kind:.window,wallID:wall,height:2.8));XCTAssertNil(p.newOpening(kind:.door,wallID:UUID(),height:2.8));XCTAssertNil(p.newOpening(kind:.door,wallID:wall,height:.nan))
        _=try p.validated(height:2.8)
    }
    func testResizePreservesIDsAndOpeningDimensionsAndChecksAgainAtGeneration()throws {
        let p=try withOpenings(),next=try p.resized(width:8,depth:6)
        XCTAssertEqual(next.width,8);XCTAssertEqual(next.depth,6);XCTAssertEqual(next.openings,p.openings);XCTAssertEqual(next.vertices.map(\.id),p.vertices.map(\.id));XCTAssertEqual(next.floorID,p.floorID)
        _=try next.validated(height:2.8)
        let small=try p.resized(width:1,depth:1);XCTAssertThrowsError(try small.validated(height:2.8))
    }
    func testDraftUndoRedoIncludesOutlineAndDoorEditsWithoutTouchingOriginal()throws {
        let initial=ManualRoomPlan.rectangle();var draft=ManualRoomDesignDraft(initial),changed=try withOpenings(initial)
        draft.set(changed);changed.vertices[0].x -= 0.2;draft.set(changed)
        draft.undo();XCTAssertEqual(draft.plan.openings.count,3);draft.undo();XCTAssertFalse(draft.hasChanges);draft.redo();XCTAssertEqual(draft.plan.openings.count,3)
        draft.set(.bay());XCTAssertFalse(draft.canRedo);XCTAssertEqual(draft.original,initial)
        for i in 0..<120 { changed.vertices[0].x = -2-Double(i)/100;draft.set(changed) };for _ in 0..<110 { draft.undo() };XCTAssertFalse(draft.canUndo)
    }
    func testMiterPreservesNetBoundaryWithoutGapsForBothWindings()throws {
        for original in [ManualRoomPlan.rectangle(),.lShape(),.bay()] { for reversed in [false,true] {
            var p=original;if reversed { p.vertices.reverse() };let outer=try p.outerVertices()
            for i in p.vertices.indices {
                let a=p.vertices[i],b=p.vertices[(i+1)%p.vertices.count],t=SIMD2(b.x-a.x,b.z-a.z)/p.length(a.id)
                for point in [outer[i],outer[(i+1)%outer.count]] { let d=SIMD2(point.x-a.x,point.z-a.z);XCTAssertEqual(abs(t.x*d.y-t.y*d.x),p.thickness,accuracy:1e-9) }
            }
        } }
    }
    func testBakedHolesRemoveExactInnerWallAreaAndKeepWindowSill()throws {
        for original in [ManualRoomPlan.rectangle(),.lShape(),.bay()] {
            let p=try withOpenings(original),g=try ManualPlanBuilder.geometry(plan:p,height:2.8)
            for (index,vertex) in p.vertices.enumerated() {
                let mesh=try XCTUnwrap(g.meshes.first { $0.name=="Wall\(index)" });var area=0.0
                let tx=mesh.transform[0],tz=mesh.transform[2],dx=vertex.x-mesh.transform[12],dz=vertex.z-mesh.transform[14],z = -dx*tz+dz*tx
                for i in stride(from:0,to:mesh.points.count,by:3) {
                    let a=mesh.points[i],b=mesh.points[i+1],c=mesh.points[i+2]
                    if [a.z,b.z,c.z].allSatisfy({ abs($0-z)<1e-8 }) { area += simd_length(simd_cross(b-a,c-a))/2 }
                }
                let holes=p.openings.filter { $0.wallID==vertex.id }.reduce(0) { $0+$1.width*$1.height }
                XCTAssertEqual(area,p.length(vertex.id)*2.8-holes,accuracy:1e-8)
                XCTAssertTrue(mesh.normals.allSatisfy { abs(simd_length($0)-1)<1e-8 })
            }
            XCTAssertNil(g.meshes.first { $0.name.hasPrefix("Door") || $0.name.hasPrefix("Opening") })
            XCTAssertEqual(g.meshes.filter { $0.name.hasPrefix("Window") }.count,2)
        }
    }
    func testConcaveFloorAreaNormalsAndTopHeightAreCorrect()throws {
        var p=ManualRoomPlan.lShape();p.vertices.reverse()
        let mesh=try XCTUnwrap(ManualPlanBuilder.geometry(plan:p,height:2.8).meshes.first { $0.name=="Floor0" });var area=0.0
        for i in stride(from:0,to:mesh.points.count,by:3) where mesh.normals[i].y>0.9 {
            let a=mesh.points[i],b=mesh.points[i+1],c=mesh.points[i+2];area += simd_length(simd_cross(b-a,c-a))/2
            XCTAssertEqual(a.y+mesh.transform[13],0,accuracy:1e-9)
            XCTAssertTrue(p.contains(x:(a.x+b.x+c.x)/3+mesh.transform[12],z:(a.z+b.z+c.z)/3+mesh.transform[14]))
        };XCTAssertEqual(area,abs(p.signedArea),accuracy:1e-8)
    }
    @MainActor func testGeneratedDraftCatalogAndActualUSDZLoadWithoutBindings()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let p=try withOpenings(.bay()),d=try definition(p).buildDraft(in:root)
        XCTAssertEqual(d.schemaVersion,3);XCTAssertEqual(d.origin?.kind,"manualOutline");XCTAssertEqual(d.origin?.plan,p);XCTAssertTrue(d.points.isEmpty);XCTAssertNil(d.review?.acceptedAt)
        let entity=try Entity.load(contentsOf:root.appendingPathComponent(d.modelFile)),bounds=entity.visualBounds(relativeTo:nil)
        XCTAssertGreaterThan(bounds.extents.x,Float(p.width));XCTAssertGreaterThan(bounds.extents.z,Float(p.depth));XCTAssertEqual(bounds.max.y,2.8,accuracy:0.0001)
        let assets=try SceneAssetDigests(modelURL:root.appendingPathComponent(d.modelFile),scanURL:root.appendingPathComponent(d.modelFile+".json"))
        XCTAssertEqual(try SceneObjectCatalog.read(Data(contentsOf:root.appendingPathComponent(d.modelFile+".json")),sceneID:d.id,assets:assets).objects,d.catalog?.objects)
    }
    func testSchema3RejectsDisguisedVersionAndMismatchedMetadata()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let p=try withOpenings(),doc=try definition(p).buildDraft(in:root)
        for version in [1,2,99] { var d=doc;d.schemaVersion=version;XCTAssertThrowsError(try d.validated()) }
        var d=doc;d.origin?.plan?.vertices[0].x -= 0.1;XCTAssertThrowsError(try d.validated())
        d=doc;d.origin?.plan?.openings[0].position += 0.01;XCTAssertThrowsError(try d.validated())
        d=doc;d.geometry=nil;XCTAssertThrowsError(try d.validated());d=doc;d.catalog=nil;XCTAssertThrowsError(try d.validated())
        XCTAssertEqual(doc.normalizedSchemaVersion().schemaVersion,3)
    }
    @MainActor func testFloorAssistRefusesLNotchAndInitialFurnitureIsInside()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let p=ManualRoomPlan.lShape(),d=try definition(p).buildDraft(in:root)
        XCTAssertNil(FurnitureLayoutAssist.floorHeight(scene:d,at:[1.5,1.2]));XCTAssertEqual(FurnitureLayoutAssist.floorHeight(scene:d,at:[-1,1]),0)
        let position=FurnitureAdditionDraft.suggestedPosition(scene:d,kind:.chair,dimensions:[0.5,1,0.5]);XCTAssertTrue(p.contains(x:position[0],z:position[2]));XCTAssertEqual(position[1],0)
    }
    @MainActor func testSourceSnapshotRefusesExternalDocumentAssetAndMissingChanges()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };_=try ManualRoomDefinition().buildDraft(in:root)
        let store=SceneStore(directory:root),snapshot=try ManualRoomSourceSnapshot(document:store.document,directory:root)
        try snapshot.validate(document:store.document,directory:root)
        var d=store.document;d.points=[.init(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0)]
        XCTAssertThrowsError(try snapshot.validate(document:d,directory:root))
        try Data("changed".utf8).write(to:root.appendingPathComponent(store.document.modelFile));XCTAssertThrowsError(try snapshot.validate(document:store.document,directory:root))
        let empty=root.appendingPathComponent("empty"),initial=SceneDocument(),emptySnapshot=try ManualRoomSourceSnapshot(document:initial,directory:empty)
        try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:true);try Data().write(to:empty.appendingPathComponent("scene.json"));XCTAssertThrowsError(try emptySnapshot.validate(document:initial,directory:empty))
    }
    func testMultipleWindowRowsMayShareWallWhenSeparatedVertically()throws {
        var p=ManualRoomPlan.rectangle();let wall=p.vertices[0].id
        p.openings=[.init(wallID:wall,kind:.window,width:1,height:0.5,sill:0.5),.init(wallID:wall,kind:.window,width:1,height:0.5,sill:1.1)]
        _=try p.validated(height:2.8);p.openings[1].sill=1.04;XCTAssertThrowsError(try p.validated(height:2.8))
    }
    @MainActor func testAllPresetWindingsReopenAndRetainTexturesAtSchema3()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for (index,original) in [ManualRoomPlan.rectangle(),.lShape(),.bay()].enumerated() { for reverse in [false,true] {
            var p=original;if reverse { p.vertices.reverse() };p=try withOpenings(p)
            let folder=root.appendingPathComponent("\(index)-\(reverse)");_=try definition(p).buildDraft(in:folder)
            let store=SceneStore(directory:folder);XCTAssertNil(store.error);XCTAssertEqual(store.document.origin?.plan,p)
            let floor=try XCTUnwrap(store.document.catalog?.objects.first { $0.kind == .floor })
            XCTAssertTrue(store.saveAppearance(.init(objectID:floor.id,tintHex:"#BB9977",material:.oak,texture:.init(pattern:.woodPlanks,repeatMeters:0.3,rotationDegrees:35))))
            XCTAssertEqual(store.document.schemaVersion,3);XCTAssertTrue(store.resetAppearance(floor.id));XCTAssertEqual(store.document.schemaVersion,3)
        } }
    }
    private func header(_ file:URL,project:Bool)throws->(Int,URL) {
        let data=try Data(contentsOf:file),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },offset=project ? 44:12
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:data[offset..<(offset+length)]) as? [String:Any]);let version=try XCTUnwrap(json["version"] as? Int);json["version"]=project ? 13:2
        let bytes=try JSONSerialization.data(withJSONObject:json);var result=Data(data.prefix(8));result.append(contentsOf:(0..<4).map { UInt8((bytes.count >> ($0*8)) & 255) });if project { result.append(Data(SHA256.hash(data:bytes))) };result.append(bytes);result.append(data[(offset+length)...])
        let out=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".homescene");try result.write(to:out);return (version,out)
    }
    @MainActor func testSingleV3PackageThreeFileImportCancelAndBackupRestore()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) };let p=try withOpenings(.lShape()),d=try definition(p).buildDraft(in:root.appendingPathComponent("draft")),file=root.appendingPathComponent("room.homescene")
        try ScenePackage.create(document:d,directory:root.appendingPathComponent("draft"),output:file);let (version,forged)=try header(file,project:false);XCTAssertEqual(version,3);XCTAssertThrowsError(try ScenePackage.manifest(in:forged))
        let files=try ScenePackage.extract(file,to:root.appendingPathComponent("extract"));_=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("current"))
        let current=SceneStore(directory:root.appendingPathComponent("current"));current.setStructureChecked(true);XCTAssertTrue(current.acceptScan());current.bind(.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:1,z:1)
        let before=try ManualRoomSourceSnapshot.fingerprint(current.document)
        current.prepareImport(files);XCTAssertNotNil(current.pendingImport);current.discardImport();XCTAssertEqual(try ManualRoomSourceSnapshot.fingerprint(current.document),before)
        current.prepareImport(files);XCTAssertTrue(current.finishImport(try XCTUnwrap(current.pendingImport)),current.error ?? "");XCTAssertEqual(current.document.origin?.plan,p);XCTAssertTrue(current.document.points.isEmpty)
        XCTAssertEqual(SceneStore(directory:current.directory).document.origin?.plan,p)
        current.preparePreviousScene();XCTAssertTrue(current.finishImport(try XCTUnwrap(current.pendingImport)))
        // Local import changes only the referenced asset filename.
        var restored=current.document;let original=try JSONDecoder().decode(SceneDocument.self,from:before);restored.modelFile=original.modelFile
        XCTAssertEqual(try ManualRoomSourceSnapshot.fingerprint(restored),before)
    }
    @MainActor func testWholeHomeV14RoundTripAndForgedV13RejectedWhileLegacyStaysV1()throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        _=try definition(withOpenings(.bay())).buildDraft(in:root.appendingPathComponent("new"));_=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("old"))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(SceneStore(directory:root.appendingPathComponent("old")),name:"旧房间"),project.error ?? "")
        let legacy=root.appendingPathComponent("legacy.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:legacy);XCTAssertEqual(try header(legacy,project:true).0,1)
        XCTAssertTrue(project.collect(SceneStore(directory:root.appendingPathComponent("new")),name:"轮廓房间"),project.error ?? "")
        let file=root.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
        let (version,forged)=try header(file,project:true);XCTAssertEqual(version,14)
        let destination=root.appendingPathComponent("extract");let document=try WholeHomePackage.extract(file,to:destination).project;XCTAssertEqual(document.rooms.count,2)
        let new=try XCTUnwrap(document.rooms.last);let scene=try ScenePackage.manifest(in:destination.appendingPathComponent("room-"+new.id.uuidString));XCTAssertNotNil(scene.origin?.plan)
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:root.appendingPathComponent("forged")));XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("forged").path))
    }
}

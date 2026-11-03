import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class FurnitureQuickModelingTests:XCTestCase {
    private func temporaryRoot()->URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func transform(x:Double,y:Double,z:Double,heading:Double)->[Double] {
        let a=heading*Double.pi/180,c=cos(a),s=sin(a)
        return [c,0,s,0,0,1,0,0,-s,0,c,0,x,y,z,1]
    }
    private func jpeg()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.4,green:0.6,blue:0.2,alpha:1));context.fill(CGRect(x:0,y:0,width:4,height:4))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return bytes as Data
    }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument,[SceneObject]) {
        let roomRoot=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"客厅").buildDraft(in:roomRoot)
        let scene=SceneStore(directory:roomRoot),scan=roomRoot.appendingPathComponent(scene.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        raw["objects"]=[
            ["identifier":UUID().uuidString,"category":["chair":[:]],"dimensions":[0.65,0.9,0.7],"transform":transform(x:1,y:0.55,z:0.7,heading:13.7)],
            ["identifier":UUID().uuidString,"category":["table":[:]],"dimensions":[1.4,0.75,0.8],"transform":transform(x:-0.8,y:0.425,z:-0.6,heading:-37.2)]
        ]
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
        var document=scene.document
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        document.points=[BindingPoint(control:control,x:1,y:1.5,z:0.2,localControls:[UUID().uuidString:control])]
        XCTAssertTrue(scene.commit(document))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"客厅"))
        let objects=try XCTUnwrap(scene.document.catalog).objects.filter { $0.kind == .furniture }
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:project.document.rooms[0].id,objectID:objects[0].id,note:"原实物颜色"))
        var next=project.document
        next.renderStyle = .toonOutlined
        next.layout=WholeHomeLayout(poses:[HomeRoomPose(roomID:next.rooms[0].id,sourceScanDigest:try XCTUnwrap(document.assets).scan,x:0.4,y:0,z:0.6,heading:11.3)])
        XCTAssertTrue(project.commit(next))
        return (project,scene.document,objects)
    }
    private func selections(_ objects:[SceneObject])->[FurnitureQuickModelSelection] {
        objects.map { object in .init(objectID:object.id,recipe:.init(kind:object.category == "table" ? .table : .chair,palette:.warmNeutral,dimensions:object.dimensions)) }
    }
    private func furnitureFiles(_ projectRoot:URL)->[String] {
        ((try? FileManager.default.contentsOfDirectory(atPath:projectRoot.appendingPathComponent("furniture").path)) ?? []).sorted()
    }

    @MainActor func testPrepareFitsExactScanPoseAndDiscardsOnlyItsOwnStagingDirectory() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),manifest=project.directory.appendingPathComponent("project.json")
        let before=try Data(contentsOf:manifest),staging=root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:true)
        let sentinel=staging.appendingPathComponent("keep.txt");try Data("keep".utf8).write(to:sentinel)
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:staging)
        let other=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections([objects[0]]),stagingParent:staging)
        defer { other.discard() }
        XCTAssertEqual(draft.entries.count,2)
        for (entry,object) in zip(draft.entries,objects) {
            XCTAssertEqual(entry.record.objectID,object.id);XCTAssertEqual(entry.record.sourceDimensions,object.dimensions)
            XCTAssertEqual(entry.record.imageCount,0);XCTAssertEqual(entry.record.imported,true)
            XCTAssertTrue(entry.record.title.contains("示意"))
            XCTAssertEqual(entry.placement.x,object.transform[12]);XCTAssertEqual(entry.placement.z,object.transform[14])
            XCTAssertEqual(entry.placement.y,object.transform[13]-object.dimensions[1]/2,accuracy:1e-9)
            XCTAssertEqual(entry.placement.heading,atan2(object.transform[2],object.transform[0])*180/Double.pi,accuracy:1e-8)
            XCTAssertEqual(entry.placement.scale,1,accuracy:1e-9)
            XCTAssertEqual(try SceneAssetDigests.hash(entry.url),entry.record.digest)
        }
        let merged=draft.overriding(existing:other.renderItems)
        XCTAssertEqual(merged.count,2);XCTAssertEqual(merged.map(\.record.id),draft.entries.map(\.record.id))
        XCTAssertEqual(try Data(contentsOf:manifest),before);XCTAssertTrue(furnitureFiles(project.directory).isEmpty)
        draft.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:draft.entries[0].url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:other.entries[0].url.path))
        XCTAssertEqual(try String(contentsOf:sentinel),"keep")
    }

    @MainActor func testInvalidSelectionsNeverLeaveGeneratedAssets() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene,objects)=try fixture(root),staging=root.appendingPathComponent("staging")
        let valid=selections([objects[0]])[0]
        for invalid in [[],[valid,valid],[FurnitureQuickModelSelection(objectID:UUID(),recipe:valid.recipe)],
                        [FurnitureQuickModelSelection(objectID:objects[0].id,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:[1,1,1]))]] {
            XCTAssertThrowsError(try FurnitureQuickModelDraft.prepare(scene:scene,selections:invalid,stagingParent:staging))
        }
        XCTAssertThrowsError(try FurnitureQuickModelDraft.prepare(scene:scene,selections:[valid],stagingParent:staging,allowReplacing:[UUID()]))
        XCTAssertFalse(FileManager.default.fileExists(atPath:staging.path))
    }

    @MainActor func testSingleCommitSaveReopenAndV9PackagePreserveOriginalRoomBindingsPhotosAndLayout() async throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),room=project.document.rooms[0],roomRoot=project.roomDirectory(room)
        let sceneBytes=try Data(contentsOf:roomRoot.appendingPathComponent("scene.json"))
        let rawScan=try Data(contentsOf:roomRoot.appendingPathComponent(scene.modelFile+".json"))
        let sourceModel=try Data(contentsOf:roomRoot.appendingPathComponent(scene.modelFile))
        let photo=try XCTUnwrap(room.photos.first),photoBytes=try Data(contentsOf:project.photoURL(photo)),layout=project.document.layout
        let revision=project.document.revision,draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
        defer { draft.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision),project.error ?? "")
        XCTAssertEqual(project.document.revision,revision+1);XCTAssertEqual(project.document.furnitureModels.count,2)
        XCTAssertEqual(project.document.rooms[0].furniturePlacements,draft.entries.map(\.placement))
        let reopened=WholeHomeStore(directory:project.directory)
        XCTAssertEqual(reopened.document.furnitureModels,draft.entries.map(\.record))
        XCTAssertEqual(reopened.document.renderStyle,.toonOutlined);XCTAssertEqual(reopened.document.layout,layout)
        XCTAssertEqual(try Data(contentsOf:roomRoot.appendingPathComponent("scene.json")),sceneBytes)
        XCTAssertEqual(try Data(contentsOf:roomRoot.appendingPathComponent(scene.modelFile+".json")),rawScan)
        XCTAssertEqual(try Data(contentsOf:roomRoot.appendingPathComponent(scene.modelFile)),sourceModel)
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision+1))
        XCTAssertEqual(project.document.revision,revision+1)
        let package=root.appendingPathComponent("quick.homescene")
        try WholeHomePackage.create(document:reopened.document,directory:project.directory,output:package)
        XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent("extract")).version,9)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(package)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let imported=WholeHomeStore(directory:target.directory),importedRoom=imported.document.rooms[0]
        XCTAssertEqual(imported.document.furnitureModels,reopened.document.furnitureModels)
        XCTAssertEqual(importedRoom.furniturePlacements,reopened.document.rooms[0].furniturePlacements)
        XCTAssertEqual(imported.document.layout,layout);XCTAssertEqual(imported.document.renderStyle,.toonOutlined)
        XCTAssertEqual(try Data(contentsOf:imported.photoURL(photo)),photoBytes)
        let importedScene=SceneStore(directory:imported.roomDirectory(importedRoom)).document
        XCTAssertEqual(importedScene.points.map(\.id),scene.points.map(\.id))
        XCTAssertEqual(importedScene.points.map(\.control),scene.points.map(\.control))
        XCTAssertEqual(importedScene.points[0].localControls,scene.points[0].localControls)
        for record in imported.document.furnitureModels { XCTAssertNotNil(imported.verifiedFurnitureURL(record)) }
    }

    @MainActor func testChangedRevisionSceneScanAndModelRejectWholeBatchBeforePublishing() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<4 {
            let (project,scene,objects)=try fixture(root.appendingPathComponent("case\(mutation)")),room=project.document.rooms[0]
            let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
            defer { draft.discard() }
            let revision=project.document.revision,roomRoot=project.roomDirectory(room)
            switch mutation {
            case 0:XCTAssertTrue(project.saveRenderStyle(.softCartoon,expectedRevision:revision))
            case 1:
                let live=SceneStore(directory:roomRoot);var changed=live.document;changed.points[0].x += 1
                XCTAssertTrue(live.commit(changed))
            case 2:
                let url=roomRoot.appendingPathComponent(scene.modelFile+".json")
                var bytes=try Data(contentsOf:url);bytes.append(0x20);try bytes.write(to:url)
            default:
                let url=roomRoot.appendingPathComponent(scene.modelFile)
                var bytes=try Data(contentsOf:url);bytes.append(0);try bytes.write(to:url)
            }
            let manifest=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
            XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision))
            XCTAssertTrue(project.document.furnitureModels.isEmpty);XCTAssertTrue(furnitureFiles(project.directory).isEmpty)
            XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),manifest)
        }
    }

    @MainActor func testCorruptedDraftAndExistingDestinationKeepAllExistingFiles() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),room=project.document.rooms[0]
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
        defer { draft.discard() }
        let target=project.furnitureURL(draft.entries[0].record)
        try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        let keep=Data("existing unrelated bytes".utf8);try keep.write(to:target)
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertEqual(try Data(contentsOf:target),keep)
        try FileManager.default.removeItem(at:target)
        var corrupted=try Data(contentsOf:draft.entries[1].url);corrupted.append(0);try corrupted.write(to:draft.entries[1].url)
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(furnitureFiles(project.directory).isEmpty);XCTAssertTrue(project.document.furnitureModels.isEmpty)
    }

    @MainActor func testConcurrentProjectCommitRollsBackOnlyThisAttemptsCopiedModels() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),room=project.document.rooms[0]
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
        defer { draft.discard() }
        let folder=project.directory.appendingPathComponent("furniture"),sentinel=folder.appendingPathComponent("keep.usdz")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try Data("keep".utf8).write(to:sentinel)
        let concurrent=WholeHomeStore(directory:project.directory)
        XCTAssertTrue(concurrent.saveRenderStyle(.softCartoon,expectedRevision:concurrent.document.revision))
        let disk=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(project.document.furnitureModels.isEmpty)
        XCTAssertEqual(furnitureFiles(project.directory),["keep.usdz"])
        XCTAssertEqual(try String(contentsOf:sentinel),"keep")
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),disk)
        XCTAssertEqual(WholeHomeStore(directory:project.directory).document.renderStyle,.softCartoon)
    }

    @MainActor func testReplacingRequiresExplicitApprovalRetainsOldModelsAndUnselectedFurniture() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),room=project.document.rooms[0]
        let first=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
        defer { first.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(first,roomID:room.id,expectedRevision:project.document.revision))
        let denied=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections([objects[0]]),stagingParent:root)
        defer { denied.discard() }
        XCTAssertFalse(project.saveQuickFurnitureDraft(denied,roomID:room.id,expectedRevision:project.document.revision))
        let revision=project.document.revision,unchanged=try XCTUnwrap(project.document.rooms[0].furniturePlacements?.first { $0.objectID == objects[1].id })
        let approved=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections([objects[0]]),stagingParent:root,allowReplacing:[objects[0].id])
        defer { approved.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(approved,roomID:room.id,expectedRevision:revision))
        XCTAssertEqual(project.document.revision,revision+1);XCTAssertEqual(project.document.furnitureModels.count,3)
        XCTAssertEqual(project.document.rooms[0].furniturePlacements?.first { $0.objectID == objects[0].id }?.modelID,approved.entries[0].record.id)
        XCTAssertEqual(project.document.rooms[0].furniturePlacements?.first { $0.objectID == objects[1].id },unchanged)
        for record in first.entries.map(\.record) { XCTAssertNotNil(project.verifiedFurnitureURL(record)) }
    }

    @MainActor func testModelLimitRejectsWithoutRemovingPriorAssets() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),room=project.document.rooms[0]
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections([objects[0]]),stagingParent:root)
        defer { draft.discard() }
        var full=project.document
        full.rooms[0].furnitureModels=(0..<100).map { _ in FurnitureModelRecord(id:UUID(),objectID:objects[0].id,sourceScanDigest:draft.sourceScanDigest,title:"已保留模型",issue:.shape,digest:draft.entries[0].record.digest,sourceDimensions:objects[0].dimensions,imageCount:0,createdAt:Date(),imported:true) }
        XCTAssertTrue(project.commit(full))
        let before=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(furnitureFiles(project.directory).isEmpty)
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),before)
    }

    @MainActor func testStyleReplacementPreservesMovedPoseTintOldAssetsAndUnselectedRoomData() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),id=project.document.rooms[0].id
        let first=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
        defer { first.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(first,roomID:id,expectedRevision:project.document.revision))
        var moved=first.entries[0].placement;moved.x += 0.73;moved.y += 0.21;moved.z -= 0.49;moved.heading = -64.8;moved.scale=1.2
        moved.surfaceColor = .init(hex:"#224466");moved.shapeCorrection = .init(tiltX:8,width:1.3)
        moved.meshCleanup = .init(upper:[0.8,1,1])
        moved.partColors=[.init(nodePath:[0],materialIndex:0,signature:String(repeating:"a",count:64),color:.init(hex:"#993300"))]
        XCTAssertTrue(project.saveFurniturePlacement(moved,objectID:objects[0].id,roomID:id,expectedRevision:project.document.revision))
        let room=try XCTUnwrap(project.room(id)),before=project.document,manifest=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        let choice=FurnitureQuickModelSelection(objectID:objects[0].id,recipe:.init(kind:.chair,palette:.naturalWood,dimensions:objects[0].dimensions,silhouette:.soft))
        XCTAssertThrowsError(try FurnitureQuickModelDraft.prepare(scene:scene,selections:[choice],stagingParent:root,room:room))
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:[choice],stagingParent:root,allowReplacing:[objects[0].id],room:room)
        defer { draft.discard() }
        let value=draft.entries[0].placement
        XCTAssertEqual(value.x,moved.x);XCTAssertEqual(value.y,moved.y);XCTAssertEqual(value.z,moved.z);XCTAssertEqual(value.heading,moved.heading)
        XCTAssertEqual(value.scale,1);XCTAssertEqual(value.surfaceColor,moved.surfaceColor)
        XCTAssertNil(value.shapeCorrection);XCTAssertNil(value.meshCleanup);XCTAssertNil(value.partColors)
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),manifest)
        let preview=draft.overriding(existing:project.furnitureItems(for:scene))
        XCTAssertEqual(preview.count,2);XCTAssertTrue(preview.contains { $0.placement==first.entries[1].placement })
        XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:before.revision),project.error ?? "")
        XCTAssertEqual(project.document.revision,before.revision+1)
        var expected=room;expected.furnitureModels=(room.furnitureModels ?? [])+draft.entries.map(\.record)
        expected.furniturePlacements=(room.furniturePlacements ?? []).filter { $0.objectID != objects[0].id }+[value]
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(project.document.rooms[0]),try encoder.encode(expected))
        XCTAssertEqual(project.document.layout,before.layout);XCTAssertEqual(project.document.renderStyle,before.renderStyle)
        for record in first.entries.map(\.record) { XCTAssertNotNil(project.verifiedFurnitureURL(record)) }
        XCTAssertEqual(WholeHomeStore(directory:project.directory).document.rooms[0].furniturePlacements,expected.furniturePlacements)
    }
    @MainActor func testStyleReplacementReferenceTintAndBasePaletteAreExplicit() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,objects)=try fixture(root),id=project.document.rooms[0].id
        let first=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections([objects[0]]),stagingParent:root)
        defer { first.discard() }
        XCTAssertTrue(project.saveQuickFurnitureDraft(first,roomID:id,expectedRevision:project.document.revision))
        var pose=first.entries[0].placement;pose.surfaceColor = .init(hex:"#113355")
        XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:pose.objectID,roomID:id,expectedRevision:project.document.revision))
        let room=try XCTUnwrap(project.room(id)),plain=selections([objects[0]])
        let base=try FurnitureQuickModelDraft.prepare(scene:scene,selections:plain,stagingParent:root,allowReplacing:[pose.objectID],room:room,preserveExistingColors:false)
        defer { base.discard() };XCTAssertNil(base.entries[0].placement.surfaceColor)
        let colored=FurnitureQuickModelSelection(objectID:pose.objectID,recipe:plain[0].recipe,surfaceColor:.init(hex:"#AABBCC"))
        let tint=try FurnitureQuickModelDraft.prepare(scene:scene,selections:[colored],stagingParent:root,allowReplacing:[pose.objectID],room:room)
        defer { tint.discard() };XCTAssertEqual(tint.entries[0].placement.surfaceColor?.hex,"#AABBCC")
        let bad=FurnitureQuickModelSelection(objectID:pose.objectID,recipe:plain[0].recipe,surfaceColor:.init(hex:"invalid"))
        XCTAssertThrowsError(try FurnitureQuickModelDraft.prepare(scene:scene,selections:[bad],stagingParent:root,allowReplacing:[pose.objectID],room:room))
    }
    @MainActor func testStyleSnapshotAndPriorModelMutationRejectBatchWithoutPublishing() throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<3 {
            let (project,scene,objects)=try fixture(root.appendingPathComponent("case\(mutation)")),id=project.document.rooms[0].id
            let first=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root)
            defer { first.discard() };XCTAssertTrue(project.saveQuickFurnitureDraft(first,roomID:id,expectedRevision:project.document.revision))
            let room=try XCTUnwrap(project.room(id)),draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(objects),stagingParent:root,allowReplacing:Set(objects.map(\.id)),room:room)
            defer { draft.discard() }
            switch mutation {
            case 0:
                var next=project.document;next.rooms[0].name="其他名称";XCTAssertTrue(project.commit(next))
            case 1:
                let url=project.furnitureURL(first.entries[0].record);var bytes=try Data(contentsOf:url);bytes.append(0);try bytes.write(to:url)
            default:
                let live=SceneStore(directory:project.roomDirectory(room));var next=live.document;next.points[0].x += 0.1;XCTAssertTrue(live.commit(next))
            }
            let manifest=try Data(contentsOf:project.directory.appendingPathComponent("project.json")),files=furnitureFiles(project.directory)
            // Passing the current revision still must not accept the older room snapshot.
            XCTAssertFalse(project.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:project.document.revision))
            XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),manifest)
            XCTAssertEqual(furnitureFiles(project.directory),files);XCTAssertEqual(project.document.furnitureModels.count,2)
        }
    }
    @MainActor func testAddedFurnitureStyleReplacesSameObjectAndV11RoundTrips() async throws {
        let root=temporaryRoot();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,_)=try fixture(root),id=project.document.rooms[0].id
        let added=try FurnitureAdditionDraft.prepare(scene:scene,recipe:.init(kind:.floorLamp,palette:.warmNeutral,dimensions: FurnitureCatalogKind.floorLamp.defaultDimensions),title:"落地灯",position:[1.1,0.2,-0.6],heading:21.4,stagingParent:root)
        defer { added.discard() };XCTAssertTrue(project.saveFurnitureAddition(added,roomID:id,expectedRevision:project.document.revision))
        let room=try XCTUnwrap(project.room(id)),choice=FurnitureQuickModelSelection(objectID:added.addedObject.id,recipe:.init(kind:.floorLamp,palette:.coolNeutral,dimensions:added.addedObject.object.dimensions,silhouette:.slender))
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:[choice],stagingParent:root,allowReplacing:[added.addedObject.id],room:room)
        defer { draft.discard() };XCTAssertEqual(draft.renderItems[0].addedObject,added.addedObject.object)
        XCTAssertEqual(draft.entries[0].placement.x,added.placement.x);XCTAssertEqual(draft.entries[0].placement.heading,added.placement.heading)
        XCTAssertTrue(project.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:project.document.revision),project.error ?? "")
        XCTAssertEqual(project.document.rooms[0].addedObjects,room.addedObjects);XCTAssertEqual(project.document.furnitureModels.count,2)
        let package=root.appendingPathComponent("styled.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
        XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent("extract")).version,11)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(package)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        XCTAssertEqual(target.document.rooms[0].furniturePlacements,project.document.rooms[0].furniturePlacements)
        XCTAssertEqual(target.document.rooms[0].addedObjects,room.addedObjects)
        XCTAssertEqual(try SceneAssetDigests.hash(target.furnitureURL(draft.entries[0].record)),draft.entries[0].record.digest)
    }

}

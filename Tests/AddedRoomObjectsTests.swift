import XCTest
import RealityKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class AddedRoomObjectsTests:XCTestCase {
    private let recipe=FurnitureCatalogRecipe(kind:.table,palette:.naturalWood,dimensions:[1.2,0.75,0.7])
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument) {
        let source=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"空房间").buildDraft(in:source)
        let scene=SceneStore(directory:source)
        var next=scene.document
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        next.points=[BindingPoint(control:control,x:0.4,y:1.2,z:0.6,localControls:[UUID().uuidString:control])]
        XCTAssertTrue(scene.commit(next))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"空房间"))
        var document=project.document
        document.layout=WholeHomeLayout(poses:[HomeRoomPose(roomID:document.rooms[0].id,sourceScanDigest:try XCTUnwrap(next.assets?.scan),x:0.3,y:0,z:0.7,heading:8.9)])
        document.renderStyle = .toonOutlined
        XCTAssertTrue(project.commit(document))
        return (project,scene.document)
    }
    private func draft(_ scene:SceneDocument,root:URL)throws->FurnitureAdditionDraft {
        try FurnitureAdditionDraft.prepare(scene:scene,recipe:recipe,title:"书桌（标准示意）",position:[0.8,0.1,-0.4],heading:17.3,stagingParent:root)
    }
    private func jpeg()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.2,green:0.4,blue:0.6,alpha:1));context.fill(CGRect(x:0,y:0,width:4,height:4))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return bytes as Data
    }
    @MainActor private func files(_ project:WholeHomeStore)->[String] {
        ((try? FileManager.default.contentsOfDirectory(atPath:project.directory.appendingPathComponent("furniture").path)) ?? []).sorted()
    }

    @MainActor func testSuggestedFloorPositionUsesManualAndRotatedRoomPlanFloorThinAxes() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene)=try fixture(root)
        XCTAssertEqual(FurnitureAdditionDraft.suggestedPosition(scene:scene,kind:.table,dimensions:recipe.dimensions),[0,0,0])
        let floor=SceneObject(id:UUID(),kind:.floor,category:"floor",dimensions:[4,3,0.04],transform:[1,0,0,0,0,0,-1,0,0,1,0,0,3,2,4,1])
        var rotated=scene
        rotated.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:(scene.catalog!.objects.filter { $0.kind != .floor })+[floor])
        let position=FurnitureAdditionDraft.suggestedPosition(scene:rotated,kind:.chair,dimensions:[0.5,1,0.5])
        XCTAssertEqual(position[0],3);XCTAssertEqual(position[1],2.02,accuracy:1e-9);XCTAssertEqual(position[2],4)
        var fallback=scene
        let walls=scene.catalog!.objects.filter { $0.kind == .wall }.map { object->SceneObject in
            var transform=object.transform;transform[13] += 1.4
            return SceneObject(id:object.id,kind:object.kind,category:object.category,dimensions:object.dimensions,transform:transform)
        }
        fallback.catalog=SceneObjectCatalog(sceneID:scene.id,modelDigest:scene.assets!.model,scanDigest:scene.assets!.scan,objects:walls)
        XCTAssertEqual(FurnitureAdditionDraft.suggestedPosition(scene:fallback,kind:.table,dimensions:recipe.dimensions)[1],1.4,accuracy:1e-9)
    }

    @MainActor func testDraftAllowsIndependentPlacementWhileCancelPreservesProjectAndOtherDrafts() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),manifest=project.directory.appendingPathComponent("project.json"),before=try Data(contentsOf:manifest)
        var first=try draft(scene,root:root),second=try draft(scene,root:root)
        defer { second.discard() }
        let original=first.addedObject.object
        first.placement.x=1.7;first.placement.y=0.2;first.placement.heading = -41.5
        XCTAssertEqual(first.renderItem.placement,first.placement);XCTAssertEqual(first.renderItem.addedObject,original)
        XCTAssertEqual(original.transform[12],0.8);XCTAssertEqual(original.transform[13],0.475,accuracy:1e-9)
        XCTAssertEqual(first.record.sourceDimensions,recipe.dimensions);XCTAssertEqual(first.record.imported,true)
        XCTAssertTrue(first.addedObject.isValid);XCTAssertEqual(first.record.imageCount,0)
        XCTAssertEqual(try Data(contentsOf:manifest),before)
        first.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:first.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:second.url.path))
        XCTAssertTrue(project.document.furnitureModels.isEmpty);XCTAssertTrue(files(project).isEmpty)
        XCTAssertThrowsError(try FurnitureAdditionDraft.prepare(scene:scene,recipe:recipe,title:"",position:[0,0,0],heading:0,stagingParent:root))
        XCTAssertThrowsError(try FurnitureAdditionDraft.prepare(scene:scene,recipe:recipe,title:"桌",position:[0,.nan,0],heading:0,stagingParent:root))
    }

    @MainActor func testAtomicSaveReopenMoveHideRestoreKeepsRawSceneBindingsAndLayout() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],roomRoot=project.roomDirectory(room),layout=project.document.layout
        let rawURLs=[roomRoot.appendingPathComponent("scene.json"),roomRoot.appendingPathComponent(scene.modelFile),roomRoot.appendingPathComponent(scene.modelFile+".json")]
        let rawBytes=try rawURLs.map { try Data(contentsOf:$0) }
        var addition=try draft(scene,root:root);defer { addition.discard() }
        addition.placement.x=1.1;addition.placement.heading = -22.4
        let revision=project.document.revision
        XCTAssertTrue(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:revision),project.error ?? "")
        XCTAssertEqual(project.document.revision,revision+1)
        let reopened=WholeHomeStore(directory:project.directory),savedRoom=try XCTUnwrap(reopened.room(room.id))
        XCTAssertEqual(savedRoom.addedObjects,[addition.addedObject]);XCTAssertTrue(savedRoom.validAddedObjects(in:scene))
        XCTAssertEqual(savedRoom.object(id:addition.addedObject.id,in:scene),addition.addedObject.object)
        XCTAssertTrue(savedRoom.matches(model:addition.record,in:scene));XCTAssertFalse(addition.record.matches(scene))
        XCTAssertEqual(reopened.furnitureItems(for:scene).first?.addedObject,addition.addedObject.object)
        XCTAssertEqual(reopened.furnitureItems(for:scene).first?.placement,addition.placement)
        XCTAssertEqual(reopened.document.layout,layout);XCTAssertEqual(reopened.document.renderStyle,.toonOutlined)
        var moved=addition.placement;moved.x += 0.3;moved.heading += 12
        XCTAssertTrue(reopened.saveFurniturePlacement(moved,objectID:moved.objectID,roomID:room.id,expectedRevision:reopened.document.revision))
        XCTAssertEqual(reopened.furnitureItems(for:scene).first?.placement,moved)
        XCTAssertTrue(reopened.saveFurniturePlacement(nil,objectID:moved.objectID,roomID:room.id,expectedRevision:reopened.document.revision))
        XCTAssertTrue(reopened.furnitureItems(for:scene).isEmpty);XCTAssertEqual(reopened.document.furnitureModels.count,1)
        XCTAssertEqual(reopened.room(room.id)?.addedObjects,[addition.addedObject])
        XCTAssertTrue(reopened.saveFurniturePlacement(moved,objectID:moved.objectID,roomID:room.id,expectedRevision:reopened.document.revision))
        XCTAssertEqual(reopened.furnitureItems(for:scene).first?.placement,moved)
        for (url,bytes) in zip(rawURLs,rawBytes) { XCTAssertEqual(try Data(contentsOf:url),bytes) }
        let diskScene=SceneStore(directory:roomRoot).document
        XCTAssertEqual(diskScene.points.map(\.control),scene.points.map(\.control))
        XCTAssertEqual(diskScene.points[0].localControls,scene.points[0].localControls)
        XCTAssertFalse(reopened.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:reopened.document.revision))
        XCTAssertEqual(reopened.document.furnitureModels.count,1)
    }

    @MainActor func testChangedRevisionSceneOrActualAssetsRejectWithoutPublishing() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for change in 0..<4 {
            let (project,scene)=try fixture(root.appendingPathComponent("case\(change)")),room=project.document.rooms[0],addition=try draft(scene,root:root)
            defer { addition.discard() }
            let revision=project.document.revision,roomRoot=project.roomDirectory(room)
            switch change {
            case 0:XCTAssertTrue(project.saveRenderStyle(.softCartoon,expectedRevision:revision))
            case 1:
                let live=SceneStore(directory:roomRoot);var next=live.document;next.points[0].x += 0.1;XCTAssertTrue(live.commit(next))
            default:
                let file=roomRoot.appendingPathComponent(scene.modelFile+(change == 2 ? ".json" : ""))
                var bytes=try Data(contentsOf:file);bytes.append(change == 2 ? 0x20 : 0);try bytes.write(to:file)
            }
            let before=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
            XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:revision))
            XCTAssertNil(project.document.rooms[0].addedObjects);XCTAssertTrue(project.document.furnitureModels.isEmpty);XCTAssertTrue(files(project).isEmpty)
            XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),before)
        }
    }

    @MainActor func testLateCommitConflictRollsBackOnlyNewFileAndKeepsConcurrentManifest() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],addition=try draft(scene,root:root)
        defer { addition.discard() }
        let folder=project.directory.appendingPathComponent("furniture"),keep=folder.appendingPathComponent("keep.usdz")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try Data("keep".utf8).write(to:keep)
        let concurrent=WholeHomeStore(directory:project.directory)
        XCTAssertTrue(concurrent.saveRenderStyle(.softCartoon,expectedRevision:concurrent.document.revision))
        let manifest=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertEqual(files(project),["keep.usdz"]);XCTAssertEqual(try String(contentsOf:keep),"keep")
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),manifest)
        XCTAssertNil(project.document.rooms[0].addedObjects);XCTAssertTrue(project.document.furnitureModels.isEmpty)
    }

    @MainActor func testInvalidPlacementDigestOrExistingDestinationNeverOverwritesAssets() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0]
        var addition=try draft(scene,root:root);defer { addition.discard() }
        let valid=addition.placement;addition.placement.x = .nan
        XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
        addition.placement=valid
        let target=project.furnitureURL(addition.record)
        try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("keep".utf8).write(to:target)
        XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertEqual(try String(contentsOf:target),"keep");try FileManager.default.removeItem(at:target)
        var bytes=try Data(contentsOf:addition.url);bytes.append(0);try bytes.write(to:addition.url)
        XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(files(project).isEmpty);XCTAssertNil(project.document.rooms[0].addedObjects)
    }

    @MainActor func testSourceAndFurnitureDirectorySymlinksAreRejected() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for sourceLink in [true,false] {
            let caseRoot=root.appendingPathComponent(sourceLink ? "source-link" : "furniture-link")
            let (project,scene)=try fixture(caseRoot),room=project.document.rooms[0],addition=try draft(scene,root:root)
            defer { addition.discard() }
            let outside=caseRoot.appendingPathComponent("outside")
            try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true)
            if sourceLink {
                let model=project.roomDirectory(room).appendingPathComponent(scene.modelFile),copy=outside.appendingPathComponent("model.usdz")
                try FileManager.default.copyItem(at:model,to:copy);try FileManager.default.removeItem(at:model)
                try FileManager.default.createSymbolicLink(at:model,withDestinationURL:copy)
            } else { try FileManager.default.createSymbolicLink(at:project.directory.appendingPathComponent("furniture"),withDestinationURL:outside) }
            XCTAssertFalse(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
            XCTAssertNil(project.document.rooms[0].addedObjects)
            XCTAssertFalse(FileManager.default.fileExists(atPath:outside.appendingPathComponent(addition.record.filename).path))
        }
    }

    @MainActor func testRemoveOnlyAddedObjectDetachesItsReferencesAndKeepsModelAndPhotoFiles() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],first=try draft(scene,root:root),second=try draft(scene,root:root)
        defer { first.discard();second.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(first,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(project.saveFurnitureAddition(second,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:first.addedObject.id,note:"桌子参考"))
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:second.addedObject.id,note:"另一桌子"))
        var next=project.document
        next.rooms[0].scanReferences=[ObjectScanReference(objectID:first.addedObject.id,frameID:UUID(),scanDigest:first.record.sourceScanDigest),ObjectScanReference(objectID:second.addedObject.id,frameID:UUID(),scanDigest:second.record.sourceScanDigest)]
        XCTAssertTrue(project.commit(next))
        let file=project.furnitureURL(first.record),modelBytes=try Data(contentsOf:file),photos=project.document.rooms[0].photos,photoBytes=try photos.map { try Data(contentsOf:project.photoURL($0)) }
        let revision=project.document.revision
        XCTAssertFalse(project.removeAddedObject(objectID:first.addedObject.id,roomID:room.id,expectedRevision:revision-1))
        XCTAssertTrue(project.removeAddedObject(objectID:first.addedObject.id,roomID:room.id,expectedRevision:revision))
        let reopened=WholeHomeStore(directory:project.directory),remaining=try XCTUnwrap(reopened.room(room.id))
        XCTAssertEqual(remaining.addedObjects,[second.addedObject]);XCTAssertEqual(remaining.furnitureModels,[second.record]);XCTAssertEqual(remaining.furniturePlacements,[second.placement])
        XCTAssertEqual(remaining.scanReferences?.map(\.objectID),[second.addedObject.id])
        XCTAssertNil(remaining.photos[0].objectID);XCTAssertEqual(remaining.photos[1].objectID,second.addedObject.id)
        XCTAssertEqual(try Data(contentsOf:file),modelBytes)
        for (photo,bytes) in zip(photos,photoBytes) { XCTAssertEqual(try Data(contentsOf:reopened.photoURL(photo)),bytes) }
        XCTAssertFalse(reopened.removeAddedObject(objectID:scene.catalog!.objects[0].id,roomID:room.id,expectedRevision:reopened.document.revision))
        XCTAssertEqual(reopened.furnitureItems(for:scene).map(\.record.id),[second.record.id])
    }

    @MainActor func testOldScanMetadataIsRetainedButNeverResolvedOrRenderedAfterRescan() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],addition=try draft(scene,root:root)
        defer { addition.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(addition,roomID:room.id,expectedRevision:project.document.revision))
        var newer=scene
        let assets=try XCTUnwrap(newer.assets),replacement=String(repeating:"b",count:64)
        // The helpers must use scan identity even when scene/object UUIDs remain stable.
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(assets)) as? [String:Any]);raw["scan"]=replacement
        newer.assets=try JSONDecoder().decode(SceneAssetDigests.self,from:JSONSerialization.data(withJSONObject:raw))
        newer.catalog=SceneObjectCatalog(sceneID:newer.id,modelDigest:assets.model,scanDigest:replacement,objects:scene.catalog!.objects)
        let savedRoom=try XCTUnwrap(project.room(room.id))
        XCTAssertTrue(savedRoom.validAddedObjects(in:newer));XCTAssertNil(savedRoom.object(id:addition.addedObject.id,in:newer))
        XCTAssertFalse(savedRoom.matches(model:addition.record,in:newer));XCTAssertTrue(project.furnitureItems(for:newer).isEmpty)
        XCTAssertEqual(savedRoom.addedObjects,[addition.addedObject])
        var conflict=savedRoom
        conflict.addedObjects=[AddedRoomObject(object:SceneObject(id:scene.catalog!.objects[0].id,kind:.furniture,category:"table",dimensions:recipe.dimensions,transform:addition.addedObject.object.transform),sourceScanDigest:addition.record.sourceScanDigest)]
        XCTAssertFalse(conflict.validAddedObjects(in:scene));XCTAssertNil(conflict.object(id:scene.catalog!.objects[0].id,in:scene))
    }

    @MainActor func testRendererInstallsWithoutScanFurnitureAndNeverHidesCoincidentNodes() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene)=try fixture(root),addition=try draft(scene,root:root);defer { addition.discard() }
        let room=Entity(),coincident=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]),marker=ModelEntity(mesh:.generateSphere(radius:0.05),materials:[SimpleMaterial()])
        coincident.name="Table0";marker.name="LightMarker";room.addChild(coincident);room.addChild(marker)
        let matrix=addition.addedObject.object.transform.map(Float.init)
        coincident.transform.matrix=simd_float4x4(columns:(SIMD4(matrix[0...3]),SIMD4(matrix[4...7]),SIMD4(matrix[8...11]),SIMD4(matrix[12...15])))
        let template=ModelEntity(mesh:.generateBox(size:SIMD3<Float>(1.2,0.75,0.7)),materials:[SimpleMaterial()]),before=template.transform
        var states:[Bool]=[],message:String?
        let renderer=FurnitureSceneRenderer { _,completion in completion(.success(template)) };renderer.capture(room)
        renderer.apply([addition.renderItem],catalog:scene.catalog,to:room) { busy,error in states.append(busy);message=error }
        XCTAssertEqual(states,[true,false]);XCTAssertNil(message);XCTAssertEqual(renderer.activeCount,1)
        XCTAssertTrue(coincident.isEnabled);XCTAssertTrue(marker.isEnabled);XCTAssertEqual(template.transform,before)
        let wrapper=try XCTUnwrap(room.findEntity(named:"HomeSceneFurniture-"+addition.record.id.uuidString)),bounds=wrapper.visualBounds(relativeTo:room)
        XCTAssertEqual(bounds.min.y,Float(addition.placement.y),accuracy:1e-5)
        XCTAssertNotNil(renderer.visibleGeometry[addition.record.id]);XCTAssertNotNil(renderer.cropFrames[addition.record.id])
        renderer.clear();XCTAssertEqual(renderer.activeCount,0);XCTAssertTrue(coincident.isEnabled);XCTAssertTrue(marker.isEnabled)
        XCTAssertEqual(room.children.count,2)
    }

    @MainActor func testRendererRejectsMissingMetadataConflictingIDsNonfiniteTransformAndDuplicateItems() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene)=try fixture(root),addition=try draft(scene,root:root);defer { addition.discard() }
        let room=Entity(),raw=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]);room.addChild(raw)
        var calls=0,message:String?
        let renderer=FurnitureSceneRenderer { _,completion in calls += 1;completion(.success(ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]))) };renderer.capture(room)
        var missing=addition.renderItem;missing.addedObject=nil
        renderer.apply([missing],catalog:scene.catalog,to:room) { _,error in message=error }
        XCTAssertNotNil(message);XCTAssertEqual(calls,0)
        var transform=addition.addedObject.object.transform;transform[0] = .nan
        var invalid=addition.renderItem
        invalid.addedObject=SceneObject(id:addition.addedObject.id,kind:.furniture,category:"table",dimensions:recipe.dimensions,transform:transform)
        renderer.apply([invalid],catalog:scene.catalog,to:room) { _,error in message=error }
        XCTAssertNotNil(message);XCTAssertEqual(calls,0)
        var catalog=try XCTUnwrap(scene.catalog)
        catalog=SceneObjectCatalog(sceneID:catalog.sceneID,modelDigest:catalog.modelDigest,scanDigest:catalog.scanDigest,objects:catalog.objects+[addition.addedObject.object])
        renderer.apply([addition.renderItem],catalog:catalog,to:room) { _,error in message=error }
        XCTAssertNotNil(message);XCTAssertEqual(calls,0)
        renderer.apply([addition.renderItem,addition.renderItem],catalog:scene.catalog,to:room) { _,error in message=error }
        XCTAssertNotNil(message);XCTAssertEqual(calls,0);XCTAssertTrue(raw.isEnabled);XCTAssertEqual(renderer.activeCount,0)
    }
}

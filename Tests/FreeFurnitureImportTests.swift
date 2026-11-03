import XCTest
import RealityKit
import CryptoKit

final class FreeFurnitureImportTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func file(_ name:String="FreeImport-Upright")throws->URL { try XCTUnwrap(Bundle(for:Self.self).url(forResource:name,withExtension:"usdz")) }
    private func canonical<T:Encodable>(_ value:T)throws->Data { let e=JSONEncoder();e.outputFormatting = .sortedKeys;return try e.encode(value) }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneStore) {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"手建空房",height:2.79).buildDraft(in:source)
        let scene=SceneStore(directory:source);var doc=scene.document
        let control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        doc.points=[BindingPoint(control:control,x:1,y:1.5,z:1,localControls:[UUID().uuidString:control])]
        XCTAssertTrue(scene.commit(doc))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"手建空房"))
        let rooms=try HomeLayoutRoom.load(project:project.document,directory:project.directory);XCTAssertTrue(project.saveLayout(.init(project:project.document,rooms:rooms)))
        return (project,scene)
    }
    @MainActor private func imported(_ scene:SceneStore,asset:FurnitureImportAsset,inspection:FurnitureImportInspection,orientation:FurnitureImportOrientation = .asLoaded,scale:Double=1,root:URL)throws->FurnitureAdditionDraft {
        try FurnitureAdditionDraft.prepareImported(scene:scene.document,asset:asset,inspection:inspection,orientation:orientation,scale:scale,title:"外部家具",kind:nil,position:[1.1,0.2,-0.7],heading:23.7,stagingParent:root)
    }
    func testStagingIsOwnedImmutableCopyAndDiscardPreservesSourceAndOtherFiles() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let source=root.appendingPathComponent("source.usdz");try FileManager.default.copyItem(at:file(),to:source)
        let original=try Data(contentsOf:source),sentinel=root.appendingPathComponent("keep.txt");try Data("keep".utf8).write(to:sentinel)
        let first=try FurnitureImportAsset.stage(source,parent:root),second=try FurnitureImportAsset.stage(source,parent:root);defer { second.discard() }
        XCTAssertEqual(try Data(contentsOf:first.url),original);XCTAssertEqual(first.digest,try SceneAssetDigests.hash(source))
        var changed=original;changed.append(0);try changed.write(to:source)
        XCTAssertEqual(try Data(contentsOf:first.url),original)
        first.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:first.url.path));XCTAssertTrue(FileManager.default.fileExists(atPath:second.url.path))
        XCTAssertEqual(try Data(contentsOf:source),changed);XCTAssertEqual(try String(contentsOf:sentinel),"keep")
    }
    func testInvalidAndSymlinkSourcesDoNotCreateStagingFolders() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let bad=root.appendingPathComponent("bad.usdz"),link=root.appendingPathComponent("link.usdz"),parent=root.appendingPathComponent("staging")
        try Data("not a model".utf8).write(to:bad);try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file())
        XCTAssertThrowsError(try FurnitureImportAsset.stage(bad,parent:parent));XCTAssertThrowsError(try FurnitureImportAsset.stage(link,parent:parent))
        XCTAssertFalse(FileManager.default.fileExists(atPath:parent.path))
    }
    @MainActor func testExternalTexturedAssetsLoadAndInspectWithOffsetAndCentimeterDimensions() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for name in ["FreeImport-Upright","FreeImport-CentimeterLying"] {
            let asset=try FurnitureImportAsset.stage(file(name),parent:root);defer { asset.discard() }
            let measured=try await asset.inspect();XCTAssertGreaterThan(measured.parts,0);XCTAssertGreaterThan(measured.vertices,0);XCTAssertGreaterThan(measured.triangles,0)
            if name.hasSuffix("Lying") {
                XCTAssertNil(measured.dimensions(orientation:.asLoaded,scale:1))
                let dims=try XCTUnwrap(measured.dimensions(orientation:.zUp,scale:0.01));XCTAssertEqual(dims[0],0.8,accuracy:0.0001)
                XCTAssertEqual(dims[1],1.32,accuracy:0.0001);XCTAssertEqual(dims[2],0.4,accuracy:0.0001)
            } else {
                XCTAssertGreaterThan(measured.nativeBounds.min[0],3);XCTAssertLessThan(measured.nativeBounds.max[1],0)
                let dims=try XCTUnwrap(measured.dimensions(orientation:.asLoaded,scale:1));XCTAssertEqual(dims[0],0.8,accuracy:0.0001);XCTAssertEqual(dims[1],1.2,accuracy:0.0001)
            }
        }
    }
    func testOrientationSizingRejectsInvalidScalesAndKeepsProportions() throws {
        let bounds=FurnitureModelBounds(min:[10,-40,300],max:[90,0,432]),value=FurnitureImportInspection(nativeBounds:bounds,parts:1,vertices:24,triangles:12)
        let expected:[FurnitureImportOrientation:[Double]]=[.asLoaded:[0.8,0.4,1.32],.zUp:[0.8,1.32,0.4],.minusZUp:[0.8,1.32,0.4],.xUp:[0.4,0.8,1.32]]
        for (direction,dimensions) in expected {
            let actual=try XCTUnwrap(value.dimensions(orientation:direction,scale:0.01))
            for axis in 0..<3 { XCTAssertEqual(actual[axis],dimensions[axis],accuracy:1e-9) }
            XCTAssertEqual(try JSONDecoder().decode(FurnitureImportOrientation.self,from:JSONEncoder().encode(direction)),direction)
        }
        for scale in [0,-1,.nan,.infinity,0.00001,1001,1] { XCTAssertNil(value.dimensions(orientation:.asLoaded,scale:scale)) }
    }
    @MainActor func testInspectionRejectsEmptyCameraLightAndDynamicPhysicsWithoutChangingTemplate() throws {
        XCTAssertThrowsError(try FurnitureImportInspection.inspect(Entity()))
        for extra in [PointLight() as Entity,SpotLight(),DirectionalLight(),PerspectiveCamera()] {
            let model=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]);model.addChild(extra)
            XCTAssertThrowsError(try FurnitureImportInspection.inspect(model));XCTAssertEqual(model.children.count,1)
        }
        let dynamic=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()]);dynamic.components.set(PhysicsBodyComponent(mode:.dynamic))
        XCTAssertThrowsError(try FurnitureImportInspection.inspect(dynamic));XCTAssertNotNil(dynamic.components[PhysicsBodyComponent.self])
    }
    @MainActor func testInspectionBudgetsPartsAndHierarchyDepth() throws {
        let root=Entity(),mesh=MeshResource.generateBox(size:1)
        for _ in 0..<257 { root.addChild(ModelEntity(mesh:mesh,materials:[SimpleMaterial()])) }
        XCTAssertThrowsError(try FurnitureImportInspection.inspect(root))
        let deep=Entity();var parent=deep
        for _ in 0..<66 { let child=Entity();parent.addChild(child);parent=child }
        XCTAssertThrowsError(try FurnitureImportInspection.inspect(deep))
    }
    @MainActor func testImportedDraftPreviewsWithoutWritesAndDiscardsOnlyOwnedCopy() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),manifest=project.directory.appendingPathComponent("project.json"),bytes=try Data(contentsOf:manifest)
        let asset=try FurnitureImportAsset.stage(file(),parent:root);defer { asset.discard() }
        let measured=try await asset.inspect(),draft=try imported(scene,asset:asset,inspection:measured,root:root)
        XCTAssertEqual(try Data(contentsOf:manifest),bytes);XCTAssertTrue(project.document.furnitureModels.isEmpty)
        XCTAssertEqual(draft.addedObject.object.category,"importedFurniture");XCTAssertFalse(scene.document.catalog!.objects.contains { $0.id==draft.addedObject.id })
        XCTAssertEqual(try Data(contentsOf:draft.url),try Data(contentsOf:asset.url));XCTAssertEqual(draft.renderItem.addedObject,draft.addedObject.object)
        draft.discard();XCTAssertFalse(FileManager.default.fileExists(atPath:draft.url.path));XCTAssertTrue(FileManager.default.fileExists(atPath:asset.url.path))
    }
    @MainActor func testSaveReopenPreservesBytesEmptyRoomBindingsAndIndependentStagingLifetime() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],original=try canonical(room),layout=project.document.layout
        let roomBytes=try Data(contentsOf:project.roomDirectory(room).appendingPathComponent("scene.json")),source=try file("FreeImport-CentimeterLying")
        let raw=try Data(contentsOf:source),asset=try FurnitureImportAsset.stage(source,parent:root),measured=try await asset.inspect()
        let draft=try imported(scene,asset:asset,inspection:measured,orientation:.zUp,scale:0.01,root:root);defer { draft.discard() };asset.discard()
        let revision=project.document.revision;XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:revision),project.error ?? "")
        XCTAssertEqual(project.document.revision,revision+1);let reopened=WholeHomeStore(directory:project.directory)
        XCTAssertEqual(reopened.document.furnitureModels,[draft.record]);XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,[draft.placement])
        XCTAssertEqual(reopened.document.rooms[0].addedObjects,[draft.addedObject]);XCTAssertEqual(reopened.document.layout,layout)
        XCTAssertEqual(try Data(contentsOf:reopened.furnitureURL(draft.record)),raw)
        XCTAssertEqual(try Data(contentsOf:project.roomDirectory(room).appendingPathComponent("scene.json")),roomBytes)
        var normalized=reopened.document.rooms[0];normalized.addedObjects=nil;normalized.furnitureModels=nil;normalized.furniturePlacements=nil
        XCTAssertEqual(try canonical(normalized),original);XCTAssertTrue(scene.document.catalog!.objects.filter { $0.kind == .furniture }.isEmpty)
    }
    @MainActor func testHideRefitRetainsImportedAxisScaleAndInitialBottomCenter() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],asset=try FurnitureImportAsset.stage(file("FreeImport-CentimeterLying"),parent:root);defer { asset.discard() }
        let measured=try await asset.inspect(),draft=try imported(scene,asset:asset,inspection:measured,orientation:.zUp,scale:0.01,root:root);defer { draft.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertTrue(project.saveFurniturePlacement(nil,objectID:draft.addedObject.id,roomID:room.id,expectedRevision:project.document.revision))
        let restored=try XCTUnwrap(FurniturePlacement.fitted(record:draft.record,object:draft.addedObject.object,bounds:measured.nativeBounds))
        XCTAssertEqual(restored.scale,0.01,accuracy:1e-10);XCTAssertEqual(restored.shapeCorrection,.init(tiltX:-90))
        XCTAssertEqual(restored.x,draft.placement.x);XCTAssertEqual(restored.y,draft.placement.y,accuracy:1e-9);XCTAssertEqual(restored.z,draft.placement.z)
        XCTAssertTrue(project.saveFurniturePlacement(restored,objectID:restored.objectID,roomID:room.id,expectedRevision:project.document.revision))
        XCTAssertEqual(WholeHomeStore(directory:project.directory).document.rooms[0].furniturePlacements,[restored])
    }
    @MainActor func testRendererHasExpectedDimensionsAndStripsInteractionOnlyFromDisplayClone() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene)=try fixture(root),asset=try FurnitureImportAsset.stage(file("FreeImport-CentimeterLying"),parent:root);defer { asset.discard() }
        let measured=try await asset.inspect(),draft=try imported(scene,asset:asset,inspection:measured,orientation:.zUp,scale:0.01,root:root);defer { draft.discard() }
        let template:Entity=try await withCheckedThrowingContinuation { continuation in RoomModelCache.shared.load(asset.url) { continuation.resume(with:$0) } }
        template.components.set(PhysicsBodyComponent(mode:.static));template.components.set(CollisionComponent(shapes:[.generateBox(size:[1,1,1])]))
        if #available(macOS 15,*) { template.components.set(InputTargetComponent()) }
        let original=template.transform,display=Entity(),renderer=FurnitureSceneRenderer { _,done in done(.success(template)) };renderer.capture(display)
        renderer.apply([draft.renderItem],catalog:scene.document.catalog,to:display) { _,error in XCTAssertNil(error) }
        XCTAssertEqual(renderer.activeCount,1);let geometry=try XCTUnwrap(renderer.visibleGeometry[draft.record.id])
        for axis in 0..<3 { XCTAssertEqual(geometry.dimensions[axis],draft.record.sourceDimensions[axis],accuracy:0.0001) }
        XCTAssertEqual(geometry.placement,draft.placement)
        func verify(_ node:Entity) {
            XCTAssertNil(node.components[CollisionComponent.self]);XCTAssertNil(node.components[PhysicsBodyComponent.self])
            if #available(macOS 15,*) { XCTAssertNil(node.components[InputTargetComponent.self]) }
            for child in node.children { verify(child) }
        }
        for child in display.children { verify(child) }
        XCTAssertNotNil(template.components[PhysicsBodyComponent.self]);XCTAssertNotNil(template.components[CollisionComponent.self]);XCTAssertEqual(template.transform,original)
    }
    @MainActor func testInvalidPreparationAndChangedStagedAssetLeaveNoDrafts() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (_,scene)=try fixture(root),asset=try FurnitureImportAsset.stage(file(),parent:root);defer { asset.discard() }
        let measured=try await asset.inspect(),staging=root.appendingPathComponent("drafts")
        for scale in [0,-1,.nan,1000] {
            XCTAssertThrowsError(try imported(scene,asset:asset,inspection:measured,scale:scale,root:staging))
        }
        XCTAssertThrowsError(try FurnitureAdditionDraft.prepareImported(scene:scene.document,asset:asset,inspection:measured,orientation:.asLoaded,scale:1,title:"",kind:nil,position:[0,0,0],heading:0,stagingParent:staging))
        var bytes=try Data(contentsOf:asset.url);bytes.append(0);try bytes.write(to:asset.url)
        XCTAssertThrowsError(try imported(scene,asset:asset,inspection:measured,root:staging));XCTAssertFalse(FileManager.default.fileExists(atPath:staging.path))
    }
    @MainActor func testStaleAndCorruptedDraftSavesPreserveManifestAndExistingResources() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<3 {
            let (project,scene)=try fixture(root.appendingPathComponent("case\(mutation)")),room=project.document.rooms[0],asset=try FurnitureImportAsset.stage(file(),parent:root);defer { asset.discard() }
            let draft=try imported(scene,asset:asset,inspection:await asset.inspect(),root:root);defer { draft.discard() };let revision=project.document.revision
            switch mutation {
            case 0:XCTAssertTrue(project.savePresentation(style:.softCartoon,lighting:.night,expectedRevision:revision))
            case 1:var data=try Data(contentsOf:draft.url);data.append(0);try data.write(to:draft.url)
            default:
                let live=SceneStore(directory:project.roomDirectory(room));var doc=live.document;doc.points[0].x += 0.3;XCTAssertTrue(live.commit(doc))
            }
            let bytes=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
            XCTAssertFalse(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:revision))
            XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),bytes);XCTAssertTrue(project.document.furnitureModels.isEmpty)
        }
    }
    @MainActor func testAsLoadedV11AndOrientedV13RoundTripRetainAddedObjectPlacementAndRawTextureBytes() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for direction in [FurnitureImportOrientation.asLoaded,.zUp] {
            let (project,scene)=try fixture(root.appendingPathComponent(direction.rawValue)),room=project.document.rooms[0]
            let source=try file(direction == .asLoaded ? "FreeImport-Upright":"FreeImport-CentimeterLying"),asset=try FurnitureImportAsset.stage(source,parent:root);defer { asset.discard() }
            let draft=try imported(scene,asset:asset,inspection:await asset.inspect(),orientation:direction,scale:direction == .asLoaded ? 1:0.01,root:root);defer { draft.discard() }
            XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:project.document.revision))
            let file=root.appendingPathComponent(direction.rawValue+".homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
            XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent(direction.rawValue+"-extract")).version,direction == .asLoaded ? 11:13)
            let target=WholeHomeStore(directory:root.appendingPathComponent(direction.rawValue+"-target"));await target.prepareProjectPackage(file)
            XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)),target.error ?? "")
            XCTAssertEqual(target.document.furnitureModels,[draft.record]);XCTAssertEqual(target.document.rooms[0].addedObjects,[draft.addedObject]);XCTAssertEqual(target.document.rooms[0].furniturePlacements,[draft.placement])
            XCTAssertEqual(target.document.layout,project.document.layout);XCTAssertEqual(try Data(contentsOf:target.furnitureURL(draft.record)),try Data(contentsOf:source))
        }
    }
    @MainActor func testForgedOldHeaderRejectsOrientationAndLegacyRecordOmitsIt() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],asset=try FurnitureImportAsset.stage(file("FreeImport-CentimeterLying"),parent:root);defer { asset.discard() }
        let draft=try imported(scene,asset:asset,inspection:await asset.inspect(),orientation:.zUp,scale:0.01,root:root);defer { draft.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:room.id,expectedRevision:project.document.revision))
        let package=root.appendingPathComponent("oriented.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:package)
        let bytes=try Data(contentsOf:package),length=(0..<4).reduce(0) { $0 | Int(bytes[8+$1]) << (8*$1) }
        var header=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+length)]) as? [String:Any]);header["version"]=12
        let raw=try JSONSerialization.data(withJSONObject:header),count=raw.count;var forged=WholeHomePackage.magic
        forged.append(contentsOf:(0..<4).map { UInt8((count >> ($0*8)) & 255) });forged.append(Data(SHA256.hash(data:raw)));forged.append(raw);forged.append(bytes[(44+length)...])
        let bad=root.appendingPathComponent("bad.homescene");try forged.write(to:bad)
        XCTAssertThrowsError(try WholeHomePackage.extract(bad,to:root.appendingPathComponent("rejected")))
        var record=draft.record;record.importOrientation=nil
        let data=try JSONEncoder().encode(record),object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertNil(object["importOrientation"]);XCTAssertNil(try JSONDecoder().decode(FurnitureModelRecord.self,from:data).importOrientation)
    }
}

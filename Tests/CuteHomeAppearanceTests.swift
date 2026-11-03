import XCTest
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class CuteHomeAppearanceTests:XCTestCase {
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("CuteAppearance-"+UUID().uuidString) }
    private func encode<T:Encodable>(_ value:T)throws->Data { let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys;return try encoder.encode(value) }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument,SceneObject) {
        let source=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"实景小屋").buildDraft(in:source)
        let scene=SceneStore(directory:source),scan=source.appendingPathComponent(scene.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        raw["objects"]=[
            ["identifier":UUID().uuidString,"category":["chair":[:]],"dimensions":[0.65,0.9,0.7],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,0.8,0.45,0.5,1]],
            ["identifier":UUID().uuidString,"category":["table":[:]],"dimensions":[1.2,0.7,0.6],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,-0.8,0.35,-0.5,1]]
        ]
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
        var document=scene.document
        let wall=try XCTUnwrap(document.catalog?.objects.first { $0.kind == .wall })
        document.appearance?.overrides=[.init(objectID:wall.id,tintHex:"#EEEEDD",material:.oak,roughness:0.7,metallic:0.2,texture:.init(pattern:.woodPlanks,repeatMeters:0.4,rotationDegrees:15))]
        document.points=[BindingPoint(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0.1,y:0.7,z:0.2)]
        XCTAssertTrue(scene.commit(document))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"实景小屋"))
        let context=try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertTrue(project.addPhoto(bytes as Data,roomID:project.document.rooms[0].id,objectID:nil,note:"保留实物参考"))
        return (project,scene.document,try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .furniture }))
    }
    private func appearance(_ scene:SceneDocument,hex:String="#D6C1A9")throws->SceneAppearanceLayer {
        .init(sceneID:scene.id,scanDigest:try XCTUnwrap(scene.assets?.scan),overrides:[.init(objectID:try XCTUnwrap(scene.catalog?.objects.first { $0.kind == .wall }).id,tintHex:hex)])
    }
    private func selections(_ object:SceneObject)->[FurnitureQuickModelSelection] {
        [.init(objectID:object.id,recipe:.init(kind:.chair,palette:.warmNeutral,dimensions:object.dimensions))]
    }
    @MainActor func testDisplayLayerMergesColorsAndPreservesUnderlyingMaterialTextureAndBindings() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,_)=try fixture(root)
        var room=store.document.rooms[0];room.cartoonAppearance=try appearance(scene)
        let result=try XCTUnwrap(room.displayAppearance(in:scene)),old=try XCTUnwrap(scene.appearance?.overrides.first),value=try XCTUnwrap(result.overrides.first)
        XCTAssertEqual(value.tintHex,"#D6C1A9");XCTAssertEqual(value.material,old.material);XCTAssertEqual(value.roughness,old.roughness)
        XCTAssertEqual(value.metallic,old.metallic);XCTAssertEqual(value.texture,old.texture)
        XCTAssertEqual(scene.appearance?.overrides.first?.tintHex,"#EEEEDD");XCTAssertEqual(scene.points.count,1)
        var wrong=room;wrong.cartoonAppearance = .init(sceneID:UUID(),scanDigest:try XCTUnwrap(scene.assets?.scan))
        XCTAssertEqual(try encode(wrong.displayAppearance(in:scene)),try encode(scene.appearance))
    }
    @MainActor func testStaleAutomaticAppearanceIsDormantAndUnknownCurrentObjectsAreRejected() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,_)=try fixture(root)
        var room=store.document.rooms[0]
        room.cartoonAppearance = .init(sceneID:scene.id,scanDigest:String(repeating:"a",count:64),overrides:[.init(objectID:UUID(),tintHex:"#102030")])
        XCTAssertTrue(room.validCartoonAppearance(in:scene));XCTAssertEqual(try encode(room.displayAppearance(in:scene)),try encode(scene.appearance))
        room.cartoonAppearance = .init(sceneID:scene.id,scanDigest:try XCTUnwrap(scene.assets?.scan),overrides:[.init(objectID:UUID(),tintHex:"#102030")])
        XCTAssertFalse(room.validCartoonAppearance(in:scene));XCTAssertEqual(try encode(room.displayAppearance(in:scene)),try encode(scene.appearance))
    }
    @MainActor func testAutomaticAppearanceStyleAndGeneratedModelSaveOnceAndOriginalAssetsStayExact() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,object)=try fixture(root),room=store.document.rooms[0],directory=store.roomDirectory(room)
        let originals=try ["scene.json",scene.modelFile,scene.modelFile+".json"].map { try Data(contentsOf:directory.appendingPathComponent($0)) }
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(object),stagingParent:root,room:room)
        defer { draft.discard() }
        let revision=store.document.revision,layer=try appearance(scene)
        XCTAssertTrue(store.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision,renderStyle:.toonOutlined,lighting:.day,appearance:layer),store.error ?? "")
        XCTAssertEqual(store.document.revision,revision+1);XCTAssertEqual(store.document.renderStyle,.toonOutlined);XCTAssertEqual(store.document.presentationLighting,.day)
        XCTAssertEqual(store.document.rooms[0].furniturePlacements,draft.entries.map(\.placement));XCTAssertEqual(store.document.rooms[0].photos.map(\.id),room.photos.map(\.id))
        XCTAssertEqual(try encode(store.document.rooms[0].cartoonAppearance),try encode(layer))
        XCTAssertEqual(try ["scene.json",scene.modelFile,scene.modelFile+".json"].map { try Data(contentsOf:directory.appendingPathComponent($0)) },originals)
        let reopened=WholeHomeStore(directory:store.directory)
        XCTAssertEqual(reopened.document.revision,revision+1);XCTAssertEqual(reopened.displayAppearance(for:scene)?.overrides.first?.tintHex,"#D6C1A9")
    }
    @MainActor func testExistingFurnitureColorsPreservePartColorsPoseCorrectionsAndPhotos() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,object)=try fixture(root),id=store.document.rooms[0].id
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(object),stagingParent:root)
        defer { draft.discard() };XCTAssertTrue(store.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:store.document.revision))
        var placement=try XCTUnwrap(store.document.rooms[0].furniturePlacements?.first)
        placement.x += 0.4;placement.heading=13.4;placement.scale=1.2;placement.surfaceColor = .init(hex:"#112233")
        placement.shapeCorrection = .init(tiltX:3,width:1.1)
        placement.partColors=[.init(nodePath:[0],materialIndex:0,signature:String(repeating:"c",count:64),color:.init(hex:"#454545"))]
        XCTAssertTrue(store.saveFurniturePlacement(placement,objectID:object.id,roomID:id,expectedRevision:store.document.revision))
        let before=store.document,revision=before.revision
        XCTAssertTrue(store.saveCuteHomeAppearance(scene:scene,roomID:id,expectedRevision:revision,appearance:try appearance(scene),furnitureColors:[object.id:"#A4B5C6"],style:.toonOutlined,lighting:.day),store.error ?? "")
        placement.surfaceColor = .init(hex:"#A4B5C6")
        XCTAssertEqual(store.document.rooms[0].furniturePlacements,[placement]);XCTAssertEqual(store.document.rooms[0].furnitureModels,before.rooms[0].furnitureModels)
        XCTAssertEqual(store.document.rooms[0].photos.map(\.id),before.rooms[0].photos.map(\.id));XCTAssertEqual(store.document.revision,revision+1)
        XCTAssertEqual(WholeHomeStore(directory:store.directory).document.rooms[0].furniturePlacements,[placement])
    }
    @MainActor func testInvalidAppearanceOrFurnitureColorRejectBeforeCopyAndRetainManifest() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,object)=try fixture(root),room=store.document.rooms[0]
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(object),stagingParent:root)
        defer { draft.discard() }
        let before=try Data(contentsOf:store.directory.appendingPathComponent("project.json")),revision=store.document.revision
        let invalid=SceneAppearanceLayer(sceneID:scene.id,scanDigest:try XCTUnwrap(scene.assets?.scan),overrides:[.init(objectID:UUID(),tintHex:"#AABBCC")])
        XCTAssertFalse(store.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision,appearance:invalid))
        XCTAssertFalse(store.saveQuickFurnitureDraft(draft,roomID:room.id,expectedRevision:revision,appearance:try appearance(scene),furnitureColors:[object.id:"#AABBCC"]))
        XCTAssertFalse(store.saveCuteHomeAppearance(scene:scene,roomID:room.id,expectedRevision:revision,appearance:try appearance(scene),furnitureColors:[UUID():"invalid"],style:.toonOutlined,lighting:.day))
        XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("project.json")),before);XCTAssertTrue(store.document.furnitureModels.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.furnitureURL(draft.entries[0].record).path))
    }
    @MainActor func testOneCommitGeneratesMissingFurnitureAndRecolorsExistingFurniture() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,object)=try fixture(root),roomID=store.document.rooms[0].id
        let first=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(object),stagingParent:root)
        defer { first.discard() };XCTAssertTrue(store.saveQuickFurnitureDraft(first,roomID:roomID,expectedRevision:store.document.revision))
        let second=try XCTUnwrap(scene.catalog?.objects.first { $0.kind == .furniture && $0.id != object.id })
        let room=try XCTUnwrap(store.room(roomID)),draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:[.init(objectID:second.id,recipe:.init(kind:.table,palette:.naturalWood,dimensions:second.dimensions))],stagingParent:root,room:room)
        defer { draft.discard() }
        let revision=store.document.revision
        XCTAssertTrue(store.saveQuickFurnitureDraft(draft,roomID:roomID,expectedRevision:revision,renderStyle:.toonOutlined,lighting:.day,appearance:try appearance(scene),furnitureColors:[object.id:"#617B97"]),store.error ?? "")
        XCTAssertEqual(store.document.revision,revision+1);XCTAssertEqual(store.document.rooms[0].furniturePlacements?.count,2)
        XCTAssertEqual(store.document.rooms[0].furniturePlacements?.first { $0.objectID == object.id }?.surfaceColor?.hex,"#617B97")
        XCTAssertEqual(store.document.rooms[0].furniturePlacements?.first { $0.objectID == second.id },draft.entries[0].placement)
        XCTAssertNotNil(store.document.rooms[0].cartoonAppearance);XCTAssertEqual(store.document.presentationLighting,.day)
    }
    @MainActor func testChangedSourceAndSameRevisionDiskEditsRefuseStyleOnlySave() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<5 {
            let (store,scene,_)=try fixture(root.appendingPathComponent("case\(mutation)")),room=store.document.rooms[0],roomRoot=store.roomDirectory(room)
            switch mutation {
            case 0:
                let live=SceneStore(directory:roomRoot);var value=live.document;value.points[0].x += 0.5;XCTAssertTrue(live.commit(value))
            case 1,2:
                let file=roomRoot.appendingPathComponent(scene.modelFile+(mutation == 1 ? ".json":""));var bytes=try Data(contentsOf:file);bytes.append(0x20);try bytes.write(to:file)
            case 3:
                var value=store.document;value.rooms[0].name="外部修改";try encode(value).write(to:store.directory.appendingPathComponent("project.json"),options:.atomic)
            default:XCTAssertTrue(store.saveRenderStyle(.softCartoon,expectedRevision:store.document.revision))
            }
            let before=try Data(contentsOf:store.directory.appendingPathComponent("project.json"))
            XCTAssertFalse(store.saveCuteHomeAppearance(scene:scene,roomID:room.id,expectedRevision:mutation == 4 ? store.document.revision-1:store.document.revision,appearance:try appearance(scene),furnitureColors:[:],style:.toonOutlined,lighting:.day))
            XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("project.json")),before);XCTAssertNil(store.document.rooms[0].cartoonAppearance)
        }
    }
    @MainActor func testDamagedActiveFurnitureRejectsRecolorWithoutPublishing() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,object)=try fixture(root),id=store.document.rooms[0].id
        let draft=try FurnitureQuickModelDraft.prepare(scene:scene,selections:selections(object),stagingParent:root)
        defer { draft.discard() };XCTAssertTrue(store.saveQuickFurnitureDraft(draft,roomID:id,expectedRevision:store.document.revision))
        let file=store.furnitureURL(draft.entries[0].record);var bytes=try Data(contentsOf:file);bytes.append(0);try bytes.write(to:file)
        let before=try Data(contentsOf:store.directory.appendingPathComponent("project.json"))
        XCTAssertFalse(store.saveCuteHomeAppearance(scene:scene,roomID:id,expectedRevision:store.document.revision,appearance:try appearance(scene),furnitureColors:[object.id:"#AABBCC"],style:.toonOutlined,lighting:.day))
        XCTAssertEqual(try Data(contentsOf:store.directory.appendingPathComponent("project.json")),before)
    }
    private func rewritten(_ file:URL,version:Int)throws->Data {
        let bytes=try Data(contentsOf:file),length=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element)<<($1.offset*8)) }
        let header=try JSONDecoder().decode(WholeHomePackage.Header.self,from:bytes.subdata(in:44..<44+length))
        let raw=try encode(WholeHomePackage.Header(version:version,project:header.project,entries:header.entries))
        return WholeHomePackage.magic+Data((0..<4).map { UInt8((raw.count>>($0*8))&255) })+Data(SHA256.hash(data:raw))+raw+bytes.subdata(in:44+length..<bytes.count)
    }
    @MainActor func testV19RoundTripAndOldHeaderRejectKeepOriginalPhotoAndBindings() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,_)=try fixture(root),room=store.document.rooms[0]
        XCTAssertTrue(store.saveCuteHomeAppearance(scene:scene,roomID:room.id,expectedRevision:store.document.revision,appearance:try appearance(scene),furnitureColors:[:],style:.toonOutlined,lighting:.day))
        let file=root.appendingPathComponent("cute.homescene")
        try WholeHomePackage.create(document:store.document,directory:store.directory,output:file)
        let header=try WholeHomePackage.extract(file,to:root.appendingPathComponent("extracted"))
        XCTAssertEqual(header.version,19);XCTAssertEqual(try encode(header.project.rooms[0].cartoonAppearance),try encode(store.document.rooms[0].cartoonAppearance))
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(file)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let imported=target.document.rooms[0],importedScene=SceneStore(directory:target.roomDirectory(imported)).document
        XCTAssertEqual(importedScene.points.map(\.id),scene.points.map(\.id));XCTAssertEqual(imported.photos.map(\.id),room.photos.map(\.id))
        XCTAssertNotNil(target.verifiedPhotoURL(try XCTUnwrap(imported.photos.first)));XCTAssertEqual(target.displayAppearance(for:importedScene)?.overrides.first?.tintHex,"#D6C1A9")
        let downgraded=root.appendingPathComponent("old.homescene");try rewritten(file,version:18).write(to:downgraded)
        let rejected=root.appendingPathComponent("rejected")
        XCTAssertThrowsError(try WholeHomePackage.extract(downgraded,to:rejected));XCTAssertFalse(FileManager.default.fileExists(atPath:rejected.path))
    }
    @MainActor func testNilLayerKeepsOldPackageVersionAndOldRoomDefaults() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,_)=try fixture(root),file=root.appendingPathComponent("plain.homescene")
        let raw=try encode(store.document.rooms[0]);XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains("cartoonAppearance"))
        XCTAssertNil(try JSONDecoder().decode(HomeRoomRecord.self,from:raw).cartoonAppearance)
        try WholeHomePackage.create(document:store.document,directory:store.directory,output:file)
        XCTAssertEqual(scene.schemaVersion,2)
        XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent("extracted")).version,10)
    }
    @MainActor func testPackageRejectsCurrentUnknownObjectsButCarriesDormantHistoricalLayer() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,_)=try fixture(root)
        var invalid=store.document
        invalid.rooms[0].cartoonAppearance = .init(sceneID:scene.id,scanDigest:try XCTUnwrap(scene.assets?.scan),overrides:[.init(objectID:UUID(),tintHex:"#AABBCC")])
        XCTAssertTrue(invalid.isValid)
        XCTAssertThrowsError(try WholeHomePackage.create(document:invalid,directory:store.directory,output:root.appendingPathComponent("invalid.homescene")))
        invalid.rooms[0].cartoonAppearance = .init(sceneID:scene.id,scanDigest:String(repeating:"b",count:64),overrides:[.init(objectID:UUID(),tintHex:"#AABBCC")])
        let historical=root.appendingPathComponent("historical.homescene")
        try WholeHomePackage.create(document:invalid,directory:store.directory,output:historical)
        let result=try WholeHomePackage.extract(historical,to:root.appendingPathComponent("extracted"))
        XCTAssertEqual(result.version,19);XCTAssertEqual(try encode(result.project.rooms[0].displayAppearance(in:scene)),try encode(scene.appearance))
    }
}

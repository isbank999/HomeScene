import XCTest
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class ReferenceTexturePackageTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private var texture:SceneSurfaceTexture { .init(pattern:.woodPlanks,repeatMeters:0.27,rotationDegrees:17) }
    private func headerVersion(_ file:URL,project:Bool=false)throws->Int {
        let data=try Data(contentsOf:file),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },offset=project ? 44 : 12
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:data[offset..<(offset+length)]) as? [String:Any])
        return try XCTUnwrap(json["version"] as? Int)
    }
    private func changeHeader(_ file:URL,to version:Int,project:Bool)throws->URL {
        let data=try Data(contentsOf:file),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },offset=project ? 44 : 12
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:data[offset..<(offset+length)]) as? [String:Any]);json["version"]=version
        let bytes=try JSONSerialization.data(withJSONObject:json)
        var result=Data(data.prefix(8));result.append(contentsOf:(0..<4).map { UInt8((bytes.count >> ($0*8)) & 255) })
        if project { result.append(Data(SHA256.hash(data:bytes))) }
        result.append(bytes);result.append(data[(offset+length)...])
        let output=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+"-forged.homescene")
        try result.write(to:output);return output
    }
    private func image()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.7,green:0.5,blue:0.3,alpha:1));context.fill(CGRect(x:0,y:0,width:8,height:8))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
    }
    @MainActor private func scene(_ root:URL,withFrame:Bool=false)throws->SceneStore {
        _=try ManualRoomDefinition().buildDraft(in:root)
        let store=SceneStore(directory:root)
        if withFrame {
            let scan=root.appendingPathComponent(store.document.modelFile+".json")
            var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
            var position=identity;position[13]=0.5
            raw["objects"]=[["identifier":UUID().uuidString,"dimensions":[0.6,1.0,0.6],"transform":position,"category":["chair":[:]]]]
            try JSONSerialization.data(withJSONObject:raw).write(to:scan)
            let jpeg=try image()
            let frame=ScanReferenceFrame(id:UUID(),timestamp:1,capturedAt:Date(),cameraTransform:identity,intrinsics:[8,0,0,0,8,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:90,ambientColorTemperature:5500,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
            try store.installScan(modelFile:store.document.modelFile,geometry:store.document.geometry,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:[frame]))
        }
        var document=store.document
        let context=UUID().uuidString,control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        document.points=[BindingPoint(control:control,x:0.2,y:1.1,z:0.4,localControls:[context:control])]
        XCTAssertTrue(store.commit(document));return store
    }
    @MainActor private func applyTexture(_ scene:SceneStore)throws->UUID {
        let wall=try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .wall })
        XCTAssertTrue(scene.saveAppearance(.init(objectID:wall.id,tintHex:"#B6936B",material:.oak,roughness:0.7,texture:texture)))
        return wall.id
    }
    @MainActor func testSchemaVersionAdvancesOnlyForCurrentOrPreviousTextureAndClearLowersIt() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store=try scene(root),wall=try applyTexture(store)
        XCTAssertEqual(store.document.schemaVersion,2)
        XCTAssertEqual(SceneStore(directory:root).document.appearanceForObject(wall)?.texture,texture)
        var forged=store.document;forged.schemaVersion=1
        XCTAssertThrowsError(try forged.validated())
        var previous=store.document;previous.previousScanAppearance=previous.appearance;previous.appearance?.overrides=[]
        XCTAssertTrue(store.commit(previous));XCTAssertEqual(store.document.schemaVersion,2)
        var cleared=store.document;cleared.previousScanAppearance=nil
        XCTAssertTrue(store.commit(cleared));XCTAssertEqual(store.document.schemaVersion,1)
        var unsupported=store.document;unsupported.schemaVersion=99
        XCTAssertFalse(store.commit(unsupported));XCTAssertEqual(store.document.schemaVersion,1)
    }
    @MainActor func testSinglePackageAndLegacyThreeFileImportPreserveTextureAndLocalMappings() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try scene(root.appendingPathComponent("source")),wall=try applyTexture(source),before=try Data(contentsOf:source.directory.appendingPathComponent("scene.json"))
        let file=root.appendingPathComponent("textured.homescene")
        try ScenePackage.create(document:source.document,directory:source.directory,output:file)
        XCTAssertEqual(try headerVersion(file),2)
        XCTAssertEqual(try ScenePackage.manifest(in:file).appearanceForObject(wall)?.texture,texture)
        let target=SceneStore(directory:root.appendingPathComponent("target"))
        await target.prepareSceneInput([file])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)))
        XCTAssertEqual(target.document.points,source.document.points)
        XCTAssertEqual(target.document.schemaVersion,2)
        XCTAssertEqual(target.document.appearanceForObject(wall)?.texture,texture)
        let point=try XCTUnwrap(target.document.points.first),context=UUID().uuidString,replacement=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        XCTAssertTrue(target.mapExistingPoint(point.id,to:replacement,contextID:context))
        target.prepareImport(source.exportFiles)
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport),localContextID:context))
        let reopened=SceneStore(directory:target.directory)
        XCTAssertEqual(reopened.document.points.first?.localControls?[context],replacement)
        XCTAssertEqual(reopened.document.appearanceForObject(wall)?.texture,texture)
        XCTAssertEqual(try Data(contentsOf:source.directory.appendingPathComponent("scene.json")),before)
        let forged=try changeHeader(file,to:1,project:false),stage=root.appendingPathComponent("rejected")
        XCTAssertThrowsError(try ScenePackage.extract(forged,to:stage))
        XCTAssertThrowsError(try ScenePackage.manifest(in:forged))
        XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        var disguised=source.document;disguised.schemaVersion=1
        XCTAssertThrowsError(try ScenePackage.create(document:disguised,directory:source.directory,output:root.appendingPathComponent("disguised")))
        XCTAssertTrue(source.resetAppearance(wall))
        let legacy=root.appendingPathComponent("legacy.homescene")
        try ScenePackage.create(document:source.document,directory:source.directory,output:legacy)
        XCTAssertEqual(try headerVersion(legacy),1)
        XCTAssertEqual(try ScenePackage.manifest(in:legacy).schemaVersion,1)
    }
    @MainActor func testRescanRetainsHistoricalTextureWithVersionTwoAndRawModelUnchanged() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try scene(root.appendingPathComponent("source")),wall=try applyTexture(source)
        let draft=try scene(root.appendingPathComponent("draft")),draftModel=try XCTUnwrap(draft.modelURL),modelBefore=try Data(contentsOf:draftModel)
        let id=source.document.id,points=source.document.points
        try source.replaceWithRescan(draft,expectedRevision:try XCTUnwrap(source.rescanRevision))
        XCTAssertEqual(source.document.id,id);XCTAssertEqual(source.document.schemaVersion,2)
        XCTAssertEqual(source.document.previousScanAppearance?.overrides.first { $0.objectID == wall }?.texture,texture)
        XCTAssertTrue(source.document.appearance?.overrides.isEmpty == true)
        XCTAssertEqual(source.document.points.map(\.id),points.map(\.id))
        XCTAssertEqual(source.document.points.first?.localControls,points.first?.localControls)
        XCTAssertTrue(source.document.points.allSatisfy { $0.positionNeedsReview == true })
        XCTAssertEqual(try Data(contentsOf:try XCTUnwrap(source.modelURL)),modelBefore)
        XCTAssertEqual(SceneStore(directory:source.directory).document.schemaVersion,2)
    }
    @MainActor private func richProject(_ root:URL)throws->WholeHomeStore {
        let room=try scene(root.appendingPathComponent("source"),withFrame:true)
        _=try applyTexture(room)
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(room,name:"客厅"))
        let record=project.document.rooms[0],object=try XCTUnwrap(room.document.catalog?.objects.first { $0.kind == .furniture }),model=try XCTUnwrap(room.modelURL)
        let jpeg=try image();XCTAssertTrue(project.addPhoto(jpeg,roomID:record.id,objectID:object.id,note:"实拍参考"))
        let furniture=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:try XCTUnwrap(room.document.assets?.scan),title:"椅子",issue:.color,digest:try SceneAssetDigests.hash(model),sourceDimensions:object.dimensions,imageCount:1,createdAt:Date())
        XCTAssertTrue(project.saveFurnitureModel(furniture,from:model,roomID:record.id))
        let part=FurniturePartColor(nodePath:[0],materialIndex:0,signature:String(repeating:"a",count:64),color:.init(hex:"#9D774F"))
        let placement=FurniturePlacement(objectID:object.id,modelID:furniture.id,sourceScanDigest:furniture.sourceScanDigest,x:1,y:0,z:2,heading:12.3,scale:0.8,partColors:[part])
        XCTAssertTrue(project.saveFurniturePlacement(placement,objectID:object.id,roomID:record.id,expectedRevision:project.document.revision))
        var next=project.document
        next.rooms[0].scanReferences=[ObjectScanReference(objectID:object.id,frameID:try XCTUnwrap(room.document.scanCapture?.frames.first?.id),scanDigest:furniture.sourceScanDigest)]
        next.renderStyle = .toonOutlined
        next.layout=WholeHomeLayout(poses:[HomeRoomPose(roomID:record.id,sourceScanDigest:furniture.sourceScanDigest,x:1.2,z:3.4,heading:17.6)])
        XCTAssertTrue(project.commit(next));return project
    }
    @MainActor func testWholeHomeV10RoundTripRetainsReferencesTexturesPhotosLayoutFurnitureAndBindings() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try richProject(root),room=source.document.rooms[0],sourceRoom=SceneStore(directory:source.roomDirectory(room))
        let before=try Data(contentsOf:sourceRoom.directory.appendingPathComponent("scene.json")),photo=try XCTUnwrap(room.photos.first),model=try XCTUnwrap(room.furnitureModels?.first)
        let file=root.appendingPathComponent("rich.homescene")
        try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
        XCTAssertEqual(try headerVersion(file,project:true),10)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        let pending=try XCTUnwrap(target.pendingProjectImport)
        XCTAssertTrue(target.finishProjectImport(pending))
        let reopened=WholeHomeStore(directory:target.directory),imported=reopened.document.rooms[0],importedRoom=SceneStore(directory:reopened.roomDirectory(imported))
        XCTAssertEqual(imported.scanReferences,room.scanReferences)
        XCTAssertEqual(importedRoom.document.appearance?.overrides,sourceRoom.document.appearance?.overrides)
        XCTAssertEqual(importedRoom.document.scanCapture?.frames.first?.jpeg,sourceRoom.document.scanCapture?.frames.first?.jpeg)
        XCTAssertEqual(importedRoom.document.points,sourceRoom.document.points)
        XCTAssertEqual(imported.furniturePlacements,room.furniturePlacements)
        XCTAssertEqual(imported.furnitureModels,room.furnitureModels)
        XCTAssertEqual(reopened.document.layout,source.document.layout)
        XCTAssertEqual(reopened.document.renderStyle,.toonOutlined)
        XCTAssertEqual(imported.photos.first?.objectID,photo.objectID)
        XCTAssertEqual(try Data(contentsOf:reopened.photoURL(photo)),try Data(contentsOf:source.photoURL(photo)))
        XCTAssertEqual(try Data(contentsOf:reopened.furnitureURL(model)),try Data(contentsOf:source.furnitureURL(model)))
        XCTAssertEqual(try Data(contentsOf:sourceRoom.directory.appendingPathComponent("scene.json")),before)
        let forged=try changeHeader(file,to:9,project:true),stage=root.appendingPathComponent("forged-rich")
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:stage))
        XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
    }
    @MainActor func testWholeHomeV10TextureAlonePreviousTextureAndReferenceOnlyClearToLegacyVersions() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try scene(root.appendingPathComponent("source")),wall=try applyTexture(source),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(source,name:"房间"))
        for historical in [false,true] {
            let room=SceneStore(directory:project.roomDirectory(project.document.rooms[0]))
            if historical { var next=room.document;next.previousScanAppearance=next.appearance;next.appearance?.overrides=[];XCTAssertTrue(room.commit(next)) }
            let file=root.appendingPathComponent("texture-\(historical).homescene")
            try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
            XCTAssertEqual(try headerVersion(file,project:true),10)
            let forged=try changeHeader(file,to:9,project:true),stage=root.appendingPathComponent("forged-\(historical)")
            XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:stage))
            XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        }
        let room=SceneStore(directory:project.roomDirectory(project.document.rooms[0]))
        var cleared=room.document;cleared.previousScanAppearance=nil;cleared.appearance?.overrides=[]
        XCTAssertTrue(room.commit(cleared));XCTAssertEqual(room.document.schemaVersion,1)
        var refs=project.document;refs.rooms[0].scanReferences=[.init(objectID:wall,frameID:UUID(),scanDigest:try XCTUnwrap(room.document.assets?.scan))]
        XCTAssertTrue(project.commit(refs))
        let referenceOnly=root.appendingPathComponent("reference-only.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:referenceOnly)
        XCTAssertEqual(try headerVersion(referenceOnly,project:true),10)
        let forged=try changeHeader(referenceOnly,to:9,project:true)
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:root.appendingPathComponent("forged-ref")))
        refs=project.document;refs.rooms[0].scanReferences=nil;XCTAssertTrue(project.commit(refs))
        let old=root.appendingPathComponent("legacy.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:old)
        XCTAssertEqual(try headerVersion(old,project:true),1)
        XCTAssertEqual(try WholeHomePackage.extract(old,to:root.appendingPathComponent("legacy-extracted")).version,1)
    }
    @MainActor func testKnownFurnitureTextureIsRejectedWhileOrphanAndHistoricalRecordsStayRecoverable() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store=try scene(root,withFrame:true),object=try XCTUnwrap(store.document.catalog?.objects.first { $0.kind == .furniture })
        var invalid=store.document;invalid.appearance?.overrides=[.init(objectID:object.id,texture:texture)]
        XCTAssertThrowsError(try invalid.normalizedSchemaVersion().validated())
        var orphan=store.document;orphan.appearance?.overrides=[.init(objectID:UUID(),texture:texture)]
        XCTAssertEqual(try orphan.normalizedSchemaVersion().validated().orphanedAppearance.count,1)
        var historical=store.document;historical.previousScanAppearance=invalid.appearance
        XCTAssertNoThrow(try historical.normalizedSchemaVersion().validated())
    }
}

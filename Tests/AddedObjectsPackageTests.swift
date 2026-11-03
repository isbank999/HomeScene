import XCTest
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class AddedObjectsPackageTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func jpeg()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.6,green:0.4,blue:0.2,alpha:1));context.fill(CGRect(x:0,y:0,width:8,height:8))
        let data=NSMutableData(),target=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(target,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(target));return data as Data
    }
    @MainActor private func scene(_ folder:URL,rich:Bool=false)throws->SceneStore {
        _=try ManualRoomDefinition(name:"测试房间").buildDraft(in:folder)
        let store=SceneStore(directory:folder)
        if rich {
            let scan=folder.appendingPathComponent(store.document.modelFile+".json")
            var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
            var pose=identity;pose[13]=0.5
            raw["objects"]=[["identifier":UUID().uuidString,"dimensions":[0.6,1.0,0.6],"transform":pose,"category":["chair":[:]]]]
            try JSONSerialization.data(withJSONObject:raw).write(to:scan)
            let image=try jpeg(),frame=ScanReferenceFrame(id:UUID(),timestamp:1,capturedAt:Date(),cameraTransform:identity,intrinsics:[8,0,0,0,8,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:90,ambientColorTemperature:5500,jpeg:image,digest:ScanReferenceFrame.hash(image))
            try store.installScan(modelFile:store.document.modelFile,geometry:store.document.geometry,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:[frame]))
            let wall=try XCTUnwrap(store.document.catalog?.objects.first { $0.kind == .wall })
            XCTAssertTrue(store.saveAppearance(.init(objectID:wall.id,tintHex:"#B6936B",material:.oak,texture:.init(pattern:.woodPlanks,repeatMeters:0.25,rotationDegrees:17))))
        }
        var document=store.document
        let context=UUID().uuidString,control=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        document.points=[BindingPoint(control:control,x:0.2,y:1.1,z:0.4,localControls:[context:control])]
        XCTAssertTrue(store.commit(document));return store
    }
    @MainActor private func project(_ root:URL,rich:Bool=false)throws->WholeHomeStore {
        let store=WholeHomeStore(directory:root.appendingPathComponent("project"))
        for index in 0..<(rich ? 3:1) {
            XCTAssertTrue(store.collect(try scene(root.appendingPathComponent("source-\(index)"),rich:rich && index == 0),name:"房间 \(index+1)"))
        }
        if rich {
            let room=store.document.rooms[0],source=SceneStore(directory:store.roomDirectory(room))
            let object=try XCTUnwrap(source.document.catalog?.objects.first { $0.kind == .furniture })
            _=try saveModel(in:store,room:room,object:object,digest:try XCTUnwrap(source.document.assets?.scan))
            XCTAssertTrue(store.addPhoto(try jpeg(),roomID:room.id,objectID:object.id,note:"旧 V10 实物参考"))
            var next=store.document
            next.rooms[0].scanReferences=[.init(objectID:object.id,frameID:try XCTUnwrap(source.document.scanCapture?.frames.first?.id),scanDigest:try XCTUnwrap(source.document.assets?.scan))]
            next.renderStyle = .toonOutlined
            next.layout=WholeHomeLayout(poses:[HomeRoomPose(roomID:room.id,sourceScanDigest:try XCTUnwrap(source.document.assets?.scan),x:1.2,z:3.4,heading:17.6)])
            XCTAssertTrue(store.commit(next))
        }
        return store
    }
    @MainActor private func saveModel(in project:WholeHomeStore,room:HomeRoomRecord,object:SceneObject,digest:String)throws->FurnitureModelRecord {
        let source=SceneStore(directory:project.roomDirectory(room)),asset=try XCTUnwrap(source.modelURL)
        // Reuse this isolated room USDZ as a transport fixture; its shape is deliberately not asserted.
        let model=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:digest,title:"独立测试资源",issue:.shape,digest:try SceneAssetDigests.hash(asset),sourceDimensions:object.dimensions,imageCount:0,createdAt:Date())
        XCTAssertTrue(project.saveFurnitureModel(model,from:asset,roomID:room.id))
        let pose=FurniturePlacement(objectID:object.id,modelID:model.id,sourceScanDigest:digest,x:1.25,y:0.2,z:2.5,heading:23.4,scale:0.8)
        XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
        return model
    }
    @MainActor private func addObject(to project:WholeHomeStore,withModel:Bool=true)throws->AddedRoomObject {
        let room=project.document.rooms[0],source=SceneStore(directory:project.roomDirectory(room))
        var transform=identity;transform[12]=1.25;transform[13]=0.45;transform[14]=2.5
        let object=SceneObject(id:UUID(),kind:.furniture,category:"chair",dimensions:[0.6,0.9,0.6],transform:transform)
        let added=AddedRoomObject(object:object,sourceScanDigest:try XCTUnwrap(source.document.assets?.scan))
        var next=project.document;next.rooms[0].addedObjects=(room.addedObjects ?? [])+[added]
        XCTAssertTrue(project.commit(next))
        if withModel { _=try saveModel(in:project,room:project.document.rooms[0],object:object,digest:added.sourceScanDigest) }
        return added
    }
    @MainActor private func create(_ project:WholeHomeStore,at file:URL)throws {
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
    }
    private func forge(_ file:URL,version:Int?=nil,update:(inout [String:Any])throws->Void={ _ in })throws->URL {
        let data=try Data(contentsOf:file),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) }
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:data[44..<(44+length)]) as? [String:Any])
        if let version { raw["version"]=version };try update(&raw)
        let header=try JSONSerialization.data(withJSONObject:raw)
        var output=WholeHomePackage.magic
        output.append(contentsOf:(0..<4).map { UInt8((header.count >> ($0*8)) & 255) })
        output.append(Data(SHA256.hash(data:header)));output.append(header);output.append(data[(44+length)...])
        let result=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".homescene")
        try output.write(to:result);return result
    }

    @MainActor func testManualEmptyRoomAddedFurnitureV11RoundTripAndSingleSceneRemainsUnchanged() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try project(root),room=source.document.rooms[0],scene=SceneStore(directory:source.roomDirectory(room))
        XCTAssertFalse(scene.document.catalog?.objects.contains { $0.kind == .furniture } ?? true)
        let manifestBefore=try Data(contentsOf:scene.directory.appendingPathComponent("scene.json")),scanBefore=try Data(contentsOf:scene.directory.appendingPathComponent(scene.document.modelFile+".json"))
        let added=try addObject(to:source),file=root.appendingPathComponent("independent.homescene")
        try create(source,at:file)
        XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent("header")).version,11)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        XCTAssertTrue(target.document.rooms.isEmpty)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let reopened=WholeHomeStore(directory:target.directory),imported=reopened.document.rooms[0],importedScene=SceneStore(directory:reopened.roomDirectory(imported))
        XCTAssertEqual(imported.addedObjects,[added])
        XCTAssertEqual(imported.furnitureModels,source.document.rooms[0].furnitureModels)
        XCTAssertEqual(imported.furniturePlacements,source.document.rooms[0].furniturePlacements)
        XCTAssertEqual(imported.object(id:added.id,in:importedScene.document),added.object)
        XCTAssertEqual(reopened.furnitureItems(for:importedScene.document).count,1)
        for model in reopened.document.furnitureModels {
            XCTAssertEqual(try Data(contentsOf:reopened.furnitureURL(model)),try Data(contentsOf:source.furnitureURL(model)))
        }
        XCTAssertEqual(importedScene.document.points,scene.document.points)
        XCTAssertEqual(try Data(contentsOf:scene.directory.appendingPathComponent("scene.json")),manifestBefore)
        XCTAssertEqual(try Data(contentsOf:scene.directory.appendingPathComponent(scene.document.modelFile+".json")),scanBefore)
        let single=root.appendingPathComponent("room-only.homescene")
        try ScenePackage.create(document:importedScene.document,directory:importedScene.directory,output:single)
        let singleManifest=try ScenePackage.manifest(in:single)
        XCTAssertFalse(singleManifest.catalog?.objects.contains { $0.id == added.id } ?? true)
        XCTAssertEqual(singleManifest.points,scene.document.points)
        let raw=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(singleManifest)) as? [String:Any])
        XCTAssertNil(raw["addedObjects"])
    }

    @MainActor func testV10ThreeRoomUpgradeAndV11ImportPreserveAllPriorAssetsThenClearToV10() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let legacy=try project(root,rich:true),oldFile=root.appendingPathComponent("legacy-v10.homescene")
        try create(legacy,at:oldFile)
        XCTAssertEqual(try WholeHomePackage.extract(oldFile,to:root.appendingPathComponent("old-header")).version,10)
        let upgraded=WholeHomeStore(directory:root.appendingPathComponent("upgraded"))
        await upgraded.prepareProjectPackage(oldFile)
        XCTAssertTrue(upgraded.finishProjectImport(try XCTUnwrap(upgraded.pendingProjectImport)))
        let added=try addObject(to:upgraded),file=root.appendingPathComponent("upgraded-v11.homescene")
        try create(upgraded,at:file)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let reopened=WholeHomeStore(directory:target.directory)
        XCTAssertEqual(reopened.document.rooms.count,3)
        XCTAssertEqual(reopened.document.rooms.map(\.sceneID),legacy.document.rooms.map(\.sceneID))
        XCTAssertEqual(reopened.document.layout,legacy.document.layout)
        XCTAssertEqual(reopened.document.renderStyle,legacy.document.renderStyle)
        XCTAssertEqual(reopened.document.rooms[0].addedObjects,[added])
        for (old,new) in zip(legacy.document.rooms,reopened.document.rooms) {
            let before=SceneStore(directory:legacy.roomDirectory(old)).document,after=SceneStore(directory:reopened.roomDirectory(new)).document
            XCTAssertEqual(after.points,before.points)
            XCTAssertEqual(after.scanCapture?.frames.map(\.id),before.scanCapture?.frames.map(\.id))
            XCTAssertEqual(after.scanCapture?.frames.first?.jpeg,before.scanCapture?.frames.first?.jpeg)
            XCTAssertEqual(after.appearance?.overrides,before.appearance?.overrides)
            XCTAssertEqual(new.scanReferences,old.scanReferences)
            XCTAssertEqual(new.photos.map(\.id),old.photos.map(\.id))
            for photo in old.photos { XCTAssertEqual(try Data(contentsOf:reopened.photoURL(photo)),try Data(contentsOf:legacy.photoURL(photo))) }
            for model in old.furnitureModels ?? [] {
                XCTAssertTrue((new.furnitureModels ?? []).contains(model))
                XCTAssertEqual(try Data(contentsOf:reopened.furnitureURL(model)),try Data(contentsOf:legacy.furnitureURL(model)))
            }
            for placement in old.furniturePlacements ?? [] { XCTAssertTrue((new.furniturePlacements ?? []).contains(placement)) }
        }
        var clear=reopened.document
        clear.rooms[0].addedObjects=nil
        clear.rooms[0].furnitureModels?.removeAll { $0.objectID == added.id }
        clear.rooms[0].furniturePlacements?.removeAll { $0.objectID == added.id }
        XCTAssertTrue(reopened.commit(clear))
        let restored=root.appendingPathComponent("restored-v10.homescene")
        try create(reopened,at:restored)
        XCTAssertEqual(try WholeHomePackage.extract(restored,to:root.appendingPathComponent("restored-header")).version,10)
    }

    @MainActor func testOldVersionCannotDisguiseAddedObjectsAndClearingAllReturnsV1() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let project=try project(root),added=try addObject(to:project),file=root.appendingPathComponent("v11.homescene")
        try create(project,at:file)
        for version in [1,9,10] {
            let invalid=try forge(file,version:version),stage=root.appendingPathComponent("invalid-\(version)")
            XCTAssertThrowsError(try WholeHomePackage.extract(invalid,to:stage))
            XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        }
        let malformed=try forge(file) { header in
            var document=try XCTUnwrap(header["project"] as? [String:Any]),rooms=try XCTUnwrap(document["rooms"] as? [[String:Any]])
            rooms[0]["addedObjects"]="invalid-new-data";document["rooms"]=rooms;header["project"]=document
        }
        XCTAssertThrowsError(try WholeHomePackage.extract(malformed,to:root.appendingPathComponent("malformed")))
        var clear=project.document;clear.rooms[0].addedObjects=[]
        clear.rooms[0].furnitureModels?.removeAll { $0.objectID == added.id }
        clear.rooms[0].furniturePlacements?.removeAll { $0.objectID == added.id }
        XCTAssertTrue(project.commit(clear))
        let old=root.appendingPathComponent("restored-v1.homescene")
        try create(project,at:old)
        XCTAssertEqual(try WholeHomePackage.extract(old,to:root.appendingPathComponent("restored")).version,1)
    }

    @MainActor func testAddedObjectCannotImpersonateScanObjectOnExportImportOrPreparedCommit() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let project=try project(root),added=try addObject(to:project,withModel:false),room=project.document.rooms[0],source=SceneStore(directory:project.roomDirectory(room))
        let scanned=try XCTUnwrap(source.document.catalog?.objects.first),collision=SceneObject(id:scanned.id,kind:.furniture,category:"chair",dimensions:added.object.dimensions,transform:added.object.transform)
        var invalid=project.document;invalid.rooms[0].addedObjects=[.init(object:collision,sourceScanDigest:added.sourceScanDigest)]
        XCTAssertTrue(invalid.isValid)
        XCTAssertFalse(invalid.rooms[0].validAddedObjects(in:source.document))
        let rejected=root.appendingPathComponent("export-rejected.homescene")
        XCTAssertThrowsError(try WholeHomePackage.create(document:invalid,directory:project.directory,output:rejected))
        XCTAssertFalse(FileManager.default.fileExists(atPath:rejected.path))
        let file=root.appendingPathComponent("valid-v11.homescene");try create(project,at:file)
        let forged=try forge(file) { header in
            var document=try XCTUnwrap(header["project"] as? [String:Any]),rooms=try XCTUnwrap(document["rooms"] as? [[String:Any]])
            var values=try XCTUnwrap(rooms[0]["addedObjects"] as? [[String:Any]]),object=try XCTUnwrap(values[0]["object"] as? [String:Any])
            object["id"]=scanned.id.uuidString;values[0]["object"]=object;rooms[0]["addedObjects"]=values
            document["rooms"]=rooms;header["project"]=document
        }
        let stage=root.appendingPathComponent("forged-stage")
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:stage))
        XCTAssertFalse(FileManager.default.fileExists(atPath:stage.path))
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        let prepared=try XCTUnwrap(target.pendingProjectImport),stagedRoom=prepared.document.rooms[0]
        let manifest=prepared.directory.appendingPathComponent("rooms").appendingPathComponent(stagedRoom.folder.uuidString).appendingPathComponent("scene.json")
        var tampered=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest))
        let catalog=try XCTUnwrap(tampered.catalog)
        tampered.catalog=SceneObjectCatalog(sceneID:catalog.sceneID,modelDigest:catalog.modelDigest,scanDigest:catalog.scanDigest,objects:catalog.objects+[added.object])
        try JSONEncoder().encode(tampered).write(to:manifest)
        XCTAssertFalse(target.finishProjectImport(prepared))
        XCTAssertTrue(target.document.rooms.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.roomDirectory(stagedRoom).path))
    }

    @MainActor func testHistoricalAddedObjectAndItsModelSurviveTransferWithoutApplyingToNewScan() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let project=try project(root),added=try addObject(to:project),room=project.document.rooms[0],current=SceneStore(directory:project.roomDirectory(room))
        let models=project.document.furnitureModels,oldPlacement=project.document.rooms[0].furniturePlacements
        let replacement=try scene(root.appendingPathComponent("rescan"))
        try current.replaceWithRescan(replacement,expectedRevision:try XCTUnwrap(current.rescanRevision))
        XCTAssertTrue(project.collect(current,name:"重扫后的原房间"))
        XCTAssertNotEqual(current.document.assets?.scan,added.sourceScanDigest)
        XCTAssertNil(project.document.rooms[0].object(id:added.id,in:current.document))
        XCTAssertTrue(project.furnitureItems(for:current.document).isEmpty)
        let file=root.appendingPathComponent("historical.homescene")
        try create(project,at:file)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(file)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let imported=target.document.rooms[0],importedScene=SceneStore(directory:target.roomDirectory(imported))
        XCTAssertEqual(imported.addedObjects,[added]);XCTAssertEqual(imported.furnitureModels,models)
        XCTAssertEqual(imported.furniturePlacements,oldPlacement)
        XCTAssertNil(imported.object(id:added.id,in:importedScene.document))
        XCTAssertTrue(target.furnitureItems(for:importedScene.document).isEmpty)
        for model in models { XCTAssertNotNil(target.verifiedFurnitureURL(model)) }
    }
}

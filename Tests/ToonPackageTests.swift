import XCTest
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class ToonPackageTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]

    private func jpeg()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.8,green:0.4,blue:0.2,alpha:1));context.fill(CGRect(x:0,y:0,width:8,height:8))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
    }

    @MainActor private func fixture(_ root:URL)throws->WholeHomeStore {
        let primary=root.appendingPathComponent("source-room")
        _=try ManualRoomDefinition(name:"客厅").buildDraft(in:primary)
        let scene=SceneStore(directory:primary),scan=primary.appendingPathComponent(scene.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        var objectTransform=identity;objectTransform[12]=1;objectTransform[13]=0.45;objectTransform[14]=1
        raw["objects"]=[["identifier":UUID().uuidString,"dimensions":[0.6,0.9,0.6],"transform":objectTransform,"category":["chair":[:]]]]
        try JSONSerialization.data(withJSONObject:raw).write(to:scan)
        let image=try jpeg()
        let frame=ScanReferenceFrame(id:UUID(),timestamp:2,capturedAt:Date(),cameraTransform:identity,intrinsics:[6,0,0,0,6,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:90,ambientColorTemperature:5200,jpeg:image,digest:ScanReferenceFrame.hash(image))
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:[frame]))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"客厅"))
        let secondary=root.appendingPathComponent("second-room")
        _=try ManualRoomDefinition(name:"卧室",width:3,depth:4,height:2.79).buildDraft(in:secondary)
        XCTAssertTrue(project.collect(SceneStore(directory:secondary),name:"卧室"))
        let room=project.document.rooms[0],object=try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .furniture }),asset=try XCTUnwrap(scene.modelURL)
        XCTAssertTrue(project.addPhoto(image,roomID:room.id,objectID:object.id,note:"保留实物颜色"))
        let record=FurnitureModelRecord(id:UUID(),objectID:object.id,sourceScanDigest:try XCTUnwrap(scene.document.assets?.scan),title:"椅子",issue:.color,digest:try SceneAssetDigests.hash(asset),sourceDimensions:object.dimensions,imageCount:1,createdAt:Date())
        XCTAssertTrue(project.saveFurnitureModel(record,from:asset,roomID:room.id))
        let color=FurniturePartColor(nodePath:[0],materialIndex:0,signature:String(repeating:"d",count:64),color:.init(hex:"#C89B61"))
        let pose=FurniturePlacement(objectID:object.id,modelID:record.id,sourceScanDigest:record.sourceScanDigest,x:1.25,y:0.1,z:2,heading:17.2,scale:0.75,meshCleanup:FurnitureMeshCleanup(boundaryMode:.inspect,localDeformations:[FurnitureLocalDeformation()]),partColors:[color])
        XCTAssertTrue(project.saveFurniturePlacement(pose,objectID:object.id,roomID:room.id,expectedRevision:project.document.revision))
        let rooms=try HomeLayoutRoom.load(project:project.document,directory:project.directory)
        var layout=WholeHomeLayoutDraft(project:project.document,rooms:rooms),roomPose=try XCTUnwrap(layout.layout.poses.first)
        roomPose.x=0.37;roomPose.heading=12.4;layout.setPose(roomPose)
        XCTAssertTrue(project.saveLayout(layout));return project
    }

    private func packageHeader(_ file:URL,to directory:URL)throws->WholeHomePackage.Header {
        try WholeHomePackage.extract(file,to:directory)
    }

    @MainActor func testV9BothStylesRoundTripKeepsRoomsFramesPhotosFurnitureAndLayout() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try fixture(root),roomBefore=try Data(contentsOf:source.roomDirectory(source.document.rooms[0]).appendingPathComponent("scene.json"))
        let model=try XCTUnwrap(source.document.furnitureModels.first),modelBefore=try Data(contentsOf:source.furnitureURL(model))
        let photo=try XCTUnwrap(source.document.rooms[0].photos.first),photoBefore=try Data(contentsOf:source.photoURL(photo))
        for style in [SceneRenderStyle.toonShaded,.toonOutlined] {
            XCTAssertTrue(source.saveRenderStyle(style,expectedRevision:source.document.revision))
            XCTAssertEqual(WholeHomeStore(directory:source.directory).document.renderStyle,style)
            let file=root.appendingPathComponent(style.rawValue+".homescene")
            try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
            XCTAssertEqual(try packageHeader(file,to:root.appendingPathComponent(style.rawValue+"-header")).version,9)
            let target=WholeHomeStore(directory:root.appendingPathComponent(style.rawValue+"-target"))
            await target.prepareProjectPackage(file)
            XCTAssertTrue(target.document.rooms.isEmpty)
            let staged=try XCTUnwrap(target.pendingProjectImport)
            XCTAssertEqual(staged.document.renderStyle,style)
            XCTAssertTrue(target.finishProjectImport(staged))
            let reopened=WholeHomeStore(directory:target.directory)
            XCTAssertEqual(reopened.document.id,source.document.id)
            XCTAssertEqual(reopened.document.renderStyle,style)
            XCTAssertEqual(reopened.document.rooms.map(\.id),source.document.rooms.map(\.id))
            XCTAssertEqual(reopened.document.rooms.map(\.sceneID),source.document.rooms.map(\.sceneID))
            XCTAssertEqual(reopened.document.rooms.map(\.name),["客厅","卧室"])
            XCTAssertEqual(reopened.document.layout,source.document.layout)
            XCTAssertEqual(reopened.document.furnitureModels,source.document.furnitureModels)
            XCTAssertEqual(reopened.document.rooms[0].furniturePlacements,source.document.rooms[0].furniturePlacements)
            XCTAssertEqual(reopened.document.rooms[0].photos.map(\.id),source.document.rooms[0].photos.map(\.id))
            XCTAssertEqual(reopened.document.rooms[0].photos[0].note,photo.note)
            let roomAfter=try SceneStore(directory:reopened.roomDirectory(reopened.document.rooms[0])).document.validated()
            let roomOriginal=try JSONDecoder().decode(SceneDocument.self,from:roomBefore)
            XCTAssertEqual(roomAfter.scanCapture?.frames.map(\.id),roomOriginal.scanCapture?.frames.map(\.id))
            XCTAssertEqual(roomAfter.scanCapture?.frames.first?.jpeg,roomOriginal.scanCapture?.frames.first?.jpeg)
            XCTAssertEqual(roomAfter.scanCapture?.frames.first?.cameraTransform,identity)
            XCTAssertEqual(roomAfter.scanCapture?.frames.first?.displayRotation,90)
            XCTAssertEqual(roomAfter.scanCapture?.scanDigest,roomOriginal.scanCapture?.scanDigest)
            XCTAssertEqual(try Data(contentsOf:reopened.furnitureURL(model)),modelBefore)
            XCTAssertEqual(try Data(contentsOf:reopened.photoURL(photo)),photoBefore)
            XCTAssertEqual(try Data(contentsOf:source.roomDirectory(source.document.rooms[0]).appendingPathComponent("scene.json")),roomBefore)
        }
    }

    @MainActor func testClearingNewStylesRestoresPriorMinimumPackageVersionAndRevisionGuard() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let rich=try fixture(root),oldRevision=rich.document.revision
        XCTAssertTrue(rich.saveRenderStyle(.toonOutlined,expectedRevision:oldRevision))
        XCTAssertFalse(rich.saveRenderStyle(.original,expectedRevision:oldRevision))
        XCTAssertEqual(rich.document.renderStyle,.toonOutlined)
        XCTAssertTrue(rich.saveRenderStyle(.original,expectedRevision:rich.document.revision))
        XCTAssertNil(WholeHomeStore(directory:rich.directory).document.renderStyle)
        let v8=root.appendingPathComponent("cleared-rich.homescene")
        try WholeHomePackage.create(document:rich.document,directory:rich.directory,output:v8)
        XCTAssertEqual(try packageHeader(v8,to:root.appendingPathComponent("v8-header")).version,8)

        let plain=WholeHomeStore(directory:root.appendingPathComponent("plain")),room=root.appendingPathComponent("plain-room")
        _=try ManualRoomDefinition().buildDraft(in:room)
        XCTAssertTrue(plain.collect(SceneStore(directory:room),name:"普通房间"))
        for (style,version) in [(SceneRenderStyle.toonShaded,9),(.softCartoon,4),(.flatCartoon,7),(.original,1)] {
            XCTAssertTrue(plain.saveRenderStyle(style,expectedRevision:plain.document.revision))
            let file=root.appendingPathComponent("plain-\(style.rawValue).homescene")
            try WholeHomePackage.create(document:plain.document,directory:plain.directory,output:file)
            XCTAssertEqual(try packageHeader(file,to:root.appendingPathComponent("plain-\(style.rawValue)-header")).version,version)
        }
    }

    @MainActor func testNewStylesForgedAsV8AreRejectedBeforeExtraction() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let room=root.appendingPathComponent("room"),project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        _=try ManualRoomDefinition().buildDraft(in:room)
        XCTAssertTrue(project.collect(SceneStore(directory:room),name:"测试房间"))
        for style in [SceneRenderStyle.toonShaded,.toonOutlined] {
            XCTAssertTrue(project.saveRenderStyle(style,expectedRevision:project.document.revision))
            let file=root.appendingPathComponent(style.rawValue+".homescene")
            try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
            let bytes=try Data(contentsOf:file),length=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
            var header=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes[44..<(44+length)]) as? [String:Any]);header["version"]=8
            let encoded=try JSONSerialization.data(withJSONObject:header),newLength=encoded.count
            var forged=WholeHomePackage.magic
            forged.append(contentsOf:(0..<4).map { UInt8((newLength >> ($0*8)) & 255) })
            forged.append(Data(SHA256.hash(data:encoded)));forged.append(encoded);forged.append(bytes[(44+length)...])
            let bad=root.appendingPathComponent(style.rawValue+"-forged.homescene"),extracted=root.appendingPathComponent(style.rawValue+"-rejected")
            try forged.write(to:bad)
            XCTAssertThrowsError(try WholeHomePackage.extract(bad,to:extracted))
            XCTAssertFalse(FileManager.default.fileExists(atPath:extracted.path))
        }
    }
}

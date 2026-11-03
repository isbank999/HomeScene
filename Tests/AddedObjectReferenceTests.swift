import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class AddedObjectReferenceTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func jpeg()throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.8,green:0.6,blue:0.3,alpha:1));context.fill(CGRect(x:0,y:0,width:8,height:8))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination));return bytes as Data
    }
    private func frame(_ time:Double)throws->ScanReferenceFrame {
        let data=try jpeg()
        return ScanReferenceFrame(id:UUID(),timestamp:time,capturedAt:Date(),cameraTransform:identity,intrinsics:[6,0,0,0,6,0,4,4,1],width:8,height:8,nativeWidth:8,nativeHeight:8,displayRotation:90,ambientColorTemperature:nil,jpeg:data,digest:ScanReferenceFrame.hash(data))
    }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneStore,AddedRoomObject) {
        let source=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"空白房间").buildDraft(in:source)
        let scene=SceneStore(directory:source)
        XCTAssertTrue(scene.document.catalog?.objects.allSatisfy { $0.kind != .furniture } == true)
        var document=scene.document
        document.scanCapture=ScanAppearanceCapture(sessionID:UUID(),roomSceneID:document.id,scanDigest:document.assets?.scan,frames:[try frame(0),try frame(2)])
        document.points=[BindingPoint(control:ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:1,y:1.2,z:2)]
        XCTAssertTrue(scene.commit(document))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"空白房间"))
        var transform=identity;transform[12]=1;transform[13]=0.5;transform[14]=2
        let added=AddedRoomObject(object:SceneObject(id:UUID(),kind:.furniture,category:"lamp",dimensions:[0.4,1,0.4],transform:transform),sourceScanDigest:try XCTUnwrap(document.assets?.scan))
        var next=project.document;next.rooms[0].addedObjects=[added]
        XCTAssertTrue(project.commit(next))
        return (project,scene,added)
    }
    @MainActor private func manifest(_ store:WholeHomeStore)throws->Data {
        try Data(contentsOf:store.directory.appendingPathComponent("project.json"))
    }
    private func assets(_ directory:URL)throws->[String:Data] {
        let files=try XCTUnwrap(FileManager.default.enumerator(at:directory,includingPropertiesForKeys:[.isRegularFileKey]))
        var result:[String:Data]=[:]
        for case let file as URL in files where file.lastPathComponent != "project.json" {
            if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true {
                result[String(file.path.dropFirst(directory.path.count+1))]=try Data(contentsOf:file)
            }
        }
        return result
    }

    @MainActor func testAddedObjectReferencesPrioritizeSaveReopenAndDetachWithoutDeletingImagesOrOtherLinks() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,added)=try fixture(root),room=project.document.rooms[0]
        let scanned=try XCTUnwrap(scene.document.catalog?.objects.first),frames=try XCTUnwrap(scene.document.scanCapture?.frames)
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:nil,note:"房间整体"))
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:added.id,note:"新增灯具实物"))
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:scanned.id,note:"扫描墙面"))
        let photos=project.document.rooms[0].photos,assetBefore=try assets(project.directory)
        XCTAssertTrue(project.saveObjectReferences(roomID:room.id,objectID:scanned.id,photoIDs:[photos[2].id],frameIDs:[frames[1].id],sourceScene:scene.document,expectedRevision:project.document.revision))
        XCTAssertTrue(project.saveObjectReferences(roomID:room.id,objectID:added.id,photoIDs:[photos[1].id],frameIDs:[frames[0].id],sourceScene:scene.document,expectedRevision:project.document.revision))
        XCTAssertEqual(try assets(project.directory),assetBefore)
        let reopened=WholeHomeStore(directory:project.directory),saved=reopened.document.rooms[0]
        XCTAssertEqual(saved.photos[1].objectID,added.id)
        XCTAssertTrue((saved.scanReferences ?? []).contains(.init(objectID:added.id,frameID:frames[0].id,scanDigest:added.sourceScanDigest)))
        let values=ReferenceColorSource.sources(scene:scene,project:reopened,roomID:room.id,objectID:added.id)
        XCTAssertEqual(values.prefix(2).map(\.isAssociated),[true,true])
        XCTAssertEqual(values.first?.photoID,photos[1].id)
        XCTAssertEqual(values.dropFirst().first?.frameID,frames[0].id)
        XCTAssertTrue(values.dropFirst(2).allSatisfy { !$0.isAssociated })
        let otherLinks=(saved.scanReferences ?? []).filter { $0.objectID == scanned.id }
        XCTAssertTrue(reopened.removeAddedObject(objectID:added.id,roomID:room.id,expectedRevision:reopened.document.revision))
        let final=WholeHomeStore(directory:reopened.directory),detached=final.document.rooms[0]
        XCTAssertNil(detached.addedObjects)
        XCTAssertNil(detached.photos[1].objectID)
        XCTAssertEqual(detached.photos[2].objectID,scanned.id)
        XCTAssertEqual(detached.scanReferences,otherLinks)
        XCTAssertEqual(try assets(final.directory),assetBefore)
        XCTAssertEqual(SceneStore(directory:final.roomDirectory(detached)).document.points,scene.document.points)
        XCTAssertTrue(ReferenceColorSource.sources(scene:scene,project:final,roomID:room.id,objectID:added.id).allSatisfy { !$0.isAssociated })
    }

    @MainActor func testHistoricalAddedObjectCannotBorrowCurrentFramesOrWriteNewAssociations() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene,added)=try fixture(root),room=project.document.rooms[0],frame=try XCTUnwrap(scene.document.scanCapture?.frames.first)
        XCTAssertTrue(project.addPhoto(try jpeg(),roomID:room.id,objectID:added.id,note:"历史家具照片"))
        let photo=try XCTUnwrap(project.document.rooms[0].photos.first)
        var history=project.document
        history.rooms[0].addedObjects=[AddedRoomObject(object:added.object,sourceScanDigest:String(repeating:"0",count:64))]
        // Even a current-frame link with the same object ID cannot promote an old-scan object.
        history.rooms[0].scanReferences=[.init(objectID:added.id,frameID:frame.id,scanDigest:added.sourceScanDigest)]
        XCTAssertTrue(project.commit(history))
        let before=try manifest(project),assetBefore=try assets(project.directory)
        XCTAssertNil(project.document.rooms[0].object(id:added.id,in:scene.document))
        let values=ReferenceColorSource.sources(scene:scene,project:project,roomID:room.id,objectID:added.id)
        XCTAssertTrue(values.allSatisfy { !$0.isAssociated })
        XCTAssertNotNil(values.first { $0.frameID == frame.id })
        XCTAssertFalse(project.saveObjectReferences(roomID:room.id,objectID:added.id,photoIDs:[photo.id],frameIDs:[frame.id],sourceScene:scene.document,expectedRevision:project.document.revision))
        XCTAssertFalse(project.addPhoto(try jpeg(),roomID:room.id,objectID:added.id,note:"不可附到旧扫描家具"))
        XCTAssertEqual(try manifest(project),before)
        XCTAssertEqual(try assets(project.directory),assetBefore)
        XCTAssertEqual(project.document.rooms[0].photos.first?.objectID,added.id)
        XCTAssertEqual(project.document.rooms[0].scanReferences,history.rooms[0].scanReferences)
    }
}

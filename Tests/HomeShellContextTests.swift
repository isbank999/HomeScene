import XCTest

final class HomeShellContextTests:XCTestCase {
    private let policy=HomeControlPolicy(powerType:"power",activeType:"active")
    private func control(_ id:ControlID?=nil,type:String="power")->DeviceControl {
        .init(id:id ?? .init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),homeName:"家",name:"同名灯",room:"房间",type:type,serviceType:"light",reachable:true,readable:true,writable:true,value:true)
    }
    func testSameNamesStaySeparateAndOnlyExactServiceBindingMatches() {
        let a=control(),b=control(),c=control()
        XCTAssertEqual(HomeShellDevices.controls([a,b,c],bound:nil,policy:policy).count,3)
        let alternate=ControlID(home:b.id.home,accessory:b.id.accessory,service:b.id.service,characteristic:UUID())
        XCTAssertEqual(HomeShellDevices.controls([a,b,c],bound:[alternate],policy:policy).map(\.id),[b.id])
        XCTAssertTrue(HomeShellDevices.controls([a,b,c],bound:[],policy:policy).isEmpty)
    }
    func testPowerPreferredWhenOneServiceExposesActiveAndPower() {
        let power=control(),active=control(.init(home:power.id.home,accessory:power.id.accessory,service:power.id.service,characteristic:UUID()),type:"active")
        XCTAssertEqual(HomeShellDevices.controls([active,power],bound:nil,policy:policy).map(\.id),[power.id])
    }
    func testWholeHomePointsUseSavedWorldTransformAndLocalIdentity() {
        let a=UUID(),b=UUID(),context=UUID().uuidString,original=control().id,local=control().id
        var document=SceneDocument();document.assets = .init(model:String(repeating:"a",count:64),scan:String(repeating:"b",count:64))
        document.points=[.init(control:original,x:1,y:2,z:3,localControls:[context:local]),.init(control:original,x:8,y:0,z:1,positionNeedsReview:true)]
        let first=HomeLayoutRoom(record:.init(id:a,sceneID:document.id,folder:UUID(),name:"客厅"),document:document,modelURL:URL(fileURLWithPath:"/tmp/a.usdz"))
        var other=SceneDocument();other.assets=document.assets
        let second=HomeLayoutRoom(record:.init(id:b,sceneID:other.id,folder:UUID(),name:"卧室"),document:other,modelURL:URL(fileURLWithPath:"/tmp/b.usdz"))
        let poses=[HomeRoomPose(roomID:a,sourceScanDigest:document.assets!.scan,x:10,y:0.5,z:20,heading:90),HomeRoomPose(roomID:b,sourceScanDigest:other.assets!.scan)]
        let value=HomeShellInventory(projectID:UUID(),revision:1,rooms:[first,second],layout:.init(poses:poses),unavailable:[])
        XCTAssertTrue(value.canShowWholeHome)
        let points=value.points(scope:.wholeHome,current:document,contextID:context)
        XCTAssertEqual(points.count,1);XCTAssertEqual(points[0].x,7,accuracy:0.0001);XCTAssertEqual(points[0].y,2.5);XCTAssertEqual(points[0].z,21,accuracy:0.0001);XCTAssertEqual(points[0].control,local)
        XCTAssertEqual(document.points[0].control,original)
        let unavailable=HomeShellInventory(projectID:value.projectID,revision:1,rooms:value.rooms,layout:value.layout,unavailable:[b])
        XCTAssertFalse(unavailable.canShowWholeHome);XCTAssertTrue(unavailable.points(scope:.wholeHome,current:document,contextID:context).isEmpty)
        var stale=poses;stale[0].sourceScanDigest=String(repeating:"c",count:64)
        XCTAssertFalse(HomeShellInventory(projectID:value.projectID,revision:1,rooms:value.rooms,layout:.init(poses:stale),unavailable:[]).canShowWholeHome)
    }
    @MainActor func testReadOnlyInventoryIsolatesBrokenRoomWithoutReplacingCurrentScene()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        for i in 0..<2 {
            let folder=root.appendingPathComponent("scene-\(i)")
            _=try ManualRoomDefinition(name:"房间 \(i)",height:2.79,plan:.rectangle()).buildDraft(in:folder)
            XCTAssertTrue(project.collect(SceneStore(directory:folder),name:"房间 \(i)"))
        }
        let current=SceneStore(directory:root.appendingPathComponent("scene-0")),before=try Data(contentsOf:current.directory.appendingPathComponent("scene.json"))
        let broken=project.roomDirectory(project.document.rooms[1]),brokenScene=SceneStore(directory:broken)
        try Data([1,2,3]).write(to:broken.appendingPathComponent(brokenScene.document.modelFile))
        let snapshot=try HomeShellInventory.load(project:project.document,directory:project.directory,current:current.document,currentDirectory:current.directory)
        XCTAssertEqual(snapshot.rooms.count,1);XCTAssertEqual(snapshot.unavailable,[project.document.rooms[1].id]);XCTAssertFalse(snapshot.canShowWholeHome)
        XCTAssertEqual(try Data(contentsOf:current.directory.appendingPathComponent("scene.json")),before)
    }
}

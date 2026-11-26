import XCTest
import RealityKit

final class HomeRefinedLampTests:XCTestCase {
    func testTapPlacementStaysInFootprintAndAssignsTypeHeight()throws {
        let root=HomeFloorTestFixture.root();defer{try? FileManager.default.removeItem(at:root)}
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.lShape()]),layout=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        let floor=try XCTUnwrap(HomeDesignGeometry.floorElevation(layout.rooms[0]))
        for kind in HomeRefinedLamp.Kind.allCases {
            let placement=try XCTUnwrap(HomeRefinedLamp.place(ray:.init(origin:[-1,8,0],direction:[0,-1,0]),kind:kind,layout:layout))
            XCTAssertEqual(placement.0,layout.rooms[0].id);XCTAssertEqual(placement.1[0],-1);XCTAssertEqual(placement.1[2],0)
            XCTAssertGreaterThan(placement.1[1],floor);XCTAssertLessThan(placement.1[1],floor+layout.rooms[0].height)
        }
        XCTAssertNil(HomeRefinedLamp.place(ray:.init(origin:[1,8,1],direction:[0,-1,0]),kind:.ceiling,layout:layout),"Concave empty corner is outside the room")
        XCTAssertNil(HomeRefinedLamp.place(ray:.init(origin:[0,8,0],direction:[0,1,0]),kind:.ceiling,layout:layout))
        XCTAssertNil(HomeRefinedLamp.place(ray:.init(origin:[0,8,0],direction:[1,0,0]),kind:.ceiling,layout:layout))
    }
    func testSlantedRayKeepsAnchorUnderFingerAndStripFollowsCorners()throws {
        let root=HomeFloorTestFixture.root();defer{try? FileManager.default.removeItem(at:root)}
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.lShape()]),layout=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        let ray=FurnitureLampRay(origin:[-1,8,-1],direction:[0.12,-1,0.05])
        for kind in HomeRefinedLamp.Kind.allCases {
            let (_,position)=try XCTUnwrap(HomeRefinedLamp.place(ray:ray,kind:kind,layout:layout))
            let t=(position[1]-ray.origin.y)/ray.direction.y,expected=ray.origin+ray.direction*t
            XCTAssertEqual(position[0],expected.x,accuracy:1e-10);XCTAssertEqual(position[2],expected.z,accuracy:1e-10)
        }
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),context=UUID().uuidString
        func strip(_ path:[[Double]])->HomeRefinedLamp { .init(id:UUID(),roomID:layout.rooms[0].id,contextID:context,control:id,name:"灯带",kind:.strip,position:path[0],circuitConfirmed:false,stripPath:path,stripLevel:.ceiling) }
        let y=(try XCTUnwrap(HomeDesignGeometry.floorElevation(layout.rooms[0])))+2
        XCTAssertTrue(HomeRefinedLamp.valid([strip([[-1,y,1],[-1,y,-1],[1,y,-1]])],layout:layout))
        XCTAssertFalse(HomeRefinedLamp.valid([strip([[-1,y,1],[1,y,0.2]])],layout:layout),"Endpoints inside do not permit crossing the concave empty corner")
        XCTAssertFalse(HomeRefinedLamp.valid([strip([[-1,y,1]])],layout:layout),"An unfinished strip must not be saved")
        XCTAssertFalse(HomeRefinedLamp.valid([strip([[-1,y,1],[-0.99,y,1]])],layout:layout))
        let raw=HomeRefinedLamp(id:UUID(),roomID:layout.rooms[0].id,contextID:context,control:id,name:"旧灯带",kind:.strip,position:[-1,y,0],circuitConfirmed:false)
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(raw)) as? [String:Any]);json.removeValue(forKey:"stripPath");json.removeValue(forKey:"stripLevel")
        let old=try JSONDecoder().decode(HomeRefinedLamp.self,from:JSONSerialization.data(withJSONObject:json))
        XCTAssertEqual(old.path.count,2);XCTAssertEqual(old.position,raw.position);XCTAssertTrue(HomeRefinedLamp.valid([old],layout:layout))
    }
    @MainActor func testScreenPaddingSurvivesZoomAndCannotReachThroughWallsOrChooseAmbiguousLamp()throws {
        let root=Entity(),renderer=HomeRefinedLampRenderer(),room=UUID(),context=UUID().uuidString
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        let other=ControlID(home:id.home,accessory:id.accessory,service:UUID(),characteristic:UUID())
        func lamp(_ id:ControlID,_ x:Double)->HomeRefinedLamp { .init(id:UUID(),roomID:room,contextID:context,control:id,name:"灯",kind:.ceiling,position:[x,2,0],circuitConfirmed:false) }
        func device(_ id:ControlID)->DeviceControl { .init(id:id,homeName:"家",name:"灯",room:"卧室",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:false) }
        let first=lamp(id,0),policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light")
        renderer.apply([first],controls:[device(id)],authorized:true,busy:[],errors:[:],policy:policy,to:root)
        func tap(_ point:SIMD2<Double>,scale:Double=100)throws->FurnitureLampTarget? {
            try renderer.tapped(at:point,root:root,project:{[Double($0.x)*scale,Double($0.y)*scale]},ray:{ .init(origin:[$0.x/scale,$0.y/scale,3],direction:[0,0,-1]) })
        }
        XCTAssertEqual(try tap([20,200])?.control,id)
        XCTAssertEqual(try tap([20,100],scale:50)?.control,id)
        XCTAssertNil(try tap([26,200]))
        let wall=ModelEntity(mesh:.generateBox(size:[2,3,0.1]),materials:[SimpleMaterial()]);wall.position=[0,1.5,1];root.addChild(wall)
        XCTAssertNil(try tap([20,200]),"Padding must still respect the wall at the fixture's projected location")
        wall.isEnabled=false
        renderer.apply([first,lamp(other,0.4)],controls:[device(id),device(other)],authorized:true,busy:[],errors:[:],policy:policy,to:root)
        XCTAssertThrowsError(try tap([20,200]))
        renderer.apply([first,lamp(id,0.4)],controls:[device(id)],authorized:true,busy:[],errors:[:],policy:policy,to:root)
        XCTAssertEqual(try tap([20,200])?.control,id,"Several fixtures on one circuit still represent one command")
    }
    @MainActor func testStripMeshFollowsPolylineAndGuideIsOnlyVisibleDuringEditing()throws {
        let root=Entity(),renderer=HomeRefinedLampRenderer(),id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        let strip=HomeRefinedLamp(id:UUID(),roomID:UUID(),contextID:UUID().uuidString,control:id,name:"转角灯带",kind:.strip,position:[-1,2,0],circuitConfirmed:false,stripPath:[[-1,2,0],[1,2,0],[1,2,1]],stripLevel:.ceiling)
        let device=DeviceControl(id:id,homeName:"家",name:"灯带",room:"卧室",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:false)
        let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light")
        func apply(_ guide:HomeRefinedLampGuide?=nil,on:Bool=false) {
            let current=DeviceControl(id:device.id,homeName:device.homeName,name:device.name,room:device.room,type:device.type,serviceType:device.serviceType,reachable:device.reachable,readable:device.readable,writable:device.writable,value:NSNumber(value:on))
            renderer.apply([strip],controls:[current],authorized:true,busy:[],errors:[:],policy:policy,to:root,guide:guide)
        }
        apply()
        let fixture=try XCTUnwrap(renderer.fixtures[strip.id]),box=fixture.visualBounds(relativeTo:root)
        XCTAssertEqual(box.min.x,-1.005,accuracy:0.003);XCTAssertEqual(box.max.x,1.005,accuracy:0.003)
        XCTAssertEqual(box.min.z,-0.005,accuracy:0.003);XCTAssertEqual(box.max.z,1.005,accuracy:0.003)
        XCTAssertLessThan(box.extents.y,0.005,"No opaque housing should hang over the miniature")
        func checkTrace(_ fixture:Entity,on:Bool)throws {
            var count=0
            for node in fixture.children {
                guard let model=node.components[ModelComponent.self] else { continue }
                for material in model.materials {
                    let glow=try XCTUnwrap(material as? PhysicallyBasedMaterial,"No opaque channel or caps")
                    guard case .transparent(let opacity)=glow.blending else { return XCTFail("Light trace must be translucent") }
                    XCTAssertGreaterThan(opacity.scale,0);XCTAssertLessThan(opacity.scale,on ? 0.8:0.25)
                    XCTAssertGreaterThan(opacity.scale,on ? 0.4:0)
                    if on { XCTAssertGreaterThan(glow.emissiveIntensity,0) } else { XCTAssertEqual(glow.emissiveIntensity,0) }
                    count+=1
                }
                if #available(iOS 18.0,macCatalyst 18.0,macOS 15.0,*) {
                    XCTAssertEqual(node.components[DynamicLightShadowComponent.self]?.castsShadow,false)
                }
            }
            XCTAssertEqual(count,5)
        }
        try checkTrace(fixture,on:false)
        var triangles=0
        for node in fixture.children {
            guard let mesh=node.components[ModelComponent.self]?.mesh else { continue }
            for model in mesh.contents.models { for part in model.parts { triangles += (part.triangleIndices?.count ?? 0)/3 } }
        }
        XCTAssertLessThan(triangles,200,"A tiny light strip should not add tens of thousands of triangles")
        XCTAssertEqual(try renderer.tapped(ray:.init(origin:[1,3,0.5],direction:[0,-1,0]),root:root)?.control,id)
        let padded=try renderer.tapped(at:[0,20],root:root,project:{[Double($0.x)*100,Double($0.z)*100]},ray:{.init(origin:[$0.x/100,3,$0.y/100],direction:[0,-1,0])})
        XCTAssertEqual(padded?.control,id,"Padding applies along the entire strip, not just its endpoints")
        apply(on:true)
        try checkTrace(XCTUnwrap(renderer.fixtures[strip.id]),on:true)
        XCTAssertEqual(try renderer.tapped(ray:.init(origin:[1,3,0.5],direction:[0,-1,0]),root:root)?.control,id)
        apply(.init(lampID:strip.id,floorY:0))
        XCTAssertLessThan(try XCTUnwrap(renderer.fixtures[strip.id]).visualBounds(relativeTo:root).min.y,0.05)
        apply()
        XCTAssertGreaterThan(try XCTUnwrap(renderer.fixtures[strip.id]).visualBounds(relativeTo:root).min.y,1.9)
        XCTAssertEqual(strip.stripPath,[[-1,2,0],[1,2,0],[1,2,1]])
    }
    @MainActor func testOnlyConfirmedOnlineOnStatesLightAndWallsOccludeTaps()throws {
        let renderer=HomeRefinedLampRenderer(),root=Entity(),room=UUID(),context=UUID().uuidString
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        let lamp=HomeRefinedLamp(id:UUID(),roomID:room,contextID:context,control:id,name:"灯",kind:.ceiling,position:[0,2,0],circuitConfirmed:false)
        let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light",switchServiceType:"switch")
        func device(_ on:Bool?,reachable:Bool=true,service:String="light")->DeviceControl {
            .init(id:id,homeName:"家",name:"灯",room:"卧室",type:"power",serviceType:service,reachable:reachable,readable:true,writable:true,value:on.map{NSNumber(value:$0)})
        }
        func countLights(_ node:Entity)->Int { (node.components[SpotLightComponent.self] == nil ? 0:1)+node.children.reduce(0){$0+countLights($1)} }
        func glowingSurfaces(_ node:Entity)->Int {
            var count=0
            for material in node.components[ModelComponent.self]?.materials ?? [] {
                if let surface=material as? PhysicallyBasedMaterial,surface.emissiveIntensity>0 { count+=1 }
            }
            for child in node.children { count+=glowingSurfaces(child) }
            return count
        }
        func apply(_ item:DeviceControl,authorized:Bool=true) { renderer.apply([lamp],controls:[item],authorized:authorized,busy:[],errors:[:],policy:policy,to:root) }
        apply(device(true));XCTAssertEqual(countLights(root),1);XCTAssertTrue(renderer.states[lamp.id]?.canToggle==true)
        XCTAssertEqual(glowingSurfaces(root),2,"The cutaway view must also see the glowing shade from above")
        let ray=FurnitureLampRay(origin:[0,2,3],direction:[0,0,-1])
        XCTAssertEqual(try renderer.tapped(ray:ray,root:root)?.control,id)
        let wall=ModelEntity(mesh:.generateBox(size:[2,3,0.1]),materials:[SimpleMaterial()]);wall.position=[0,1.5,1];root.addChild(wall)
        XCTAssertNil(try renderer.tapped(ray:ray,root:root));wall.isEnabled=false
        XCTAssertEqual(try renderer.tapped(ray:ray,root:root)?.control,id)
        apply(device(false));XCTAssertEqual(countLights(root),0);XCTAssertEqual(renderer.states[lamp.id]?.status,.off)
        XCTAssertEqual(glowingSurfaces(root),0,"Off state removes emission without changing the display environment")
        apply(device(nil));XCTAssertEqual(countLights(root),0);XCTAssertEqual(renderer.states[lamp.id]?.status,.unknown)
        apply(device(true,reachable:false));XCTAssertNil(try renderer.tapped(ray:ray,root:root));XCTAssertEqual(countLights(root),0)
        apply(device(true),authorized:false);XCTAssertEqual(renderer.states[lamp.id]?.status,.denied);XCTAssertEqual(countLights(root),0)
        apply(device(true,service:"switch"));XCTAssertEqual(renderer.states[lamp.id]?.status,.unsupported);XCTAssertEqual(countLights(root),0)
        let confirmed=HomeRefinedLamp(id:lamp.id,roomID:room,contextID:context,control:id,name:lamp.name,kind:lamp.kind,position:lamp.position,circuitConfirmed:true)
        renderer.apply([confirmed],controls:[device(true,service:"switch")],authorized:true,busy:[],errors:[:],policy:policy,to:root)
        XCTAssertEqual(countLights(root),1)
        let many=(0..<5).map { i in HomeRefinedLamp(id:UUID(),roomID:room,contextID:context,control:id,name:"灯\(i)",kind:.ceiling,position:[Double(i)/4,2,0],circuitConfirmed:false) }
        renderer.apply(many,controls:[device(true)],authorized:true,busy:[],errors:[:],policy:policy,to:root)
        XCTAssertEqual(renderer.fixtures.count,5);XCTAssertEqual(countLights(root),5,"Two fixed display lights leave six local sources")
        renderer.apply(many,controls:[device(true)],authorized:true,busy:[id],errors:[:],policy:policy,to:root)
        XCTAssertEqual(countLights(root),0);XCTAssertTrue(renderer.states.values.allSatisfy{$0.status == .busy && !$0.canToggle})
        renderer.clear();XCTAssertTrue(renderer.fixtures.isEmpty);XCTAssertEqual(countLights(root),0);XCTAssertTrue(wall.parent === root)
    }
    @MainActor func testPowerChangesPreserveModelAndBudgetDistributedStripLights()throws {
        let anchor=Entity(),room=Entity(),renderer=HomeRefinedLampRenderer()
        anchor.addChild(room)
        let imported=SpotLight();imported.light.intensity=2000;room.addChild(imported)
        XCTAssertEqual(HomeMiniatureStudio.removeAuthoredLights(from:room),1)
        XCTAssertNil(imported.components[SpotLightComponent.self])
        XCTAssertTrue(imported.parent === room,"Remove lighting, not geometry or scene nodes")
        let original=ModelEntity(mesh:.generateBox(size:1),materials:[SimpleMaterial()])
        original.position=[3,0,-1];room.addChild(original)
        let originalTransform=original.transform,roomID=UUID(),context=UUID().uuidString
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        var lamps=(0..<4).map { HomeRefinedLamp(id:UUID(),roomID:roomID,contextID:context,control:id,name:"主灯\($0)",kind:.ceiling,position:[Double($0),2,0],circuitConfirmed:false) }
        let strip=HomeRefinedLamp(id:UUID(),roomID:roomID,contextID:context,control:id,name:"转角灯带",kind:.strip,position:[0,2,0],circuitConfirmed:false,stripPath:[[0,2,0],[2,2,0],[2,2,1]],stripLevel:.ceiling)
        lamps.append(strip)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let saved=try encoder.encode(lamps),policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light")
        func apply(on:Bool=true,authorized:Bool=true) {
            HomeMiniatureStudio.install(to:anchor)
            let control=DeviceControl(id:id,homeName:"家",name:"灯",room:"卧室",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:NSNumber(value:on))
            renderer.apply(lamps,controls:[control],authorized:authorized,busy:[],errors:[:],policy:policy,to:room)
        }
        func lights(_ entity:Entity)->Int {
            let own=entity.components[SpotLightComponent.self] != nil || entity.components[DirectionalLightComponent.self] != nil
            return (own ? 1:0)+entity.children.reduce(0){$0+lights($1)}
        }
        for _ in 0..<4 {
            apply()
            let studio=try XCTUnwrap(anchor.children.first{$0.name=="HomeScene-MiniatureStudio"})
            XCTAssertEqual(studio.children.count,2)
            XCTAssertEqual(lights(anchor),8,"Studio and local sources share one portable budget")
            XCTAssertEqual(renderer.fixtures.count,5)
            XCTAssertTrue(original.parent === room);XCTAssertEqual(original.transform,originalTransform)
            XCTAssertEqual(try encoder.encode(lamps),saved)
            do {
                let fixture=try XCTUnwrap(renderer.fixtures[strip.id])
                let sources=fixture.children.filter{$0.components[SpotLightComponent.self] != nil}
                XCTAssertEqual(sources.count,2,"Distribute strip light after covering every on fixture")
                XCTAssertNotEqual(sources.first?.position,sources.last?.position)
            }
        }
        apply(on:false);XCTAssertEqual(lights(anchor),2)
        XCTAssertTrue(renderer.states.values.allSatisfy{$0.status == .off})
        apply(authorized:false);XCTAssertEqual(lights(anchor),2)
        XCTAssertTrue(renderer.states.values.allSatisfy{$0.status == .denied})
    }
    @MainActor func testStripLightSourcesStayOnBentPathAndRetainTotalIntensity()throws {
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        let strip=HomeRefinedLamp(id:UUID(),roomID:UUID(),contextID:UUID().uuidString,control:id,name:"灯带",kind:.strip,position:[0,2,0],circuitConfirmed:false,stripPath:[[0,2,0],[2,2,0],[2,2,1]],stripLevel:.ceiling)
        let offsets=HomeRefinedLampRenderer.lightOffsets(for:strip,count:3)
        XCTAssertEqual(offsets.count,3)
        for (actual,expected) in zip(offsets,[SIMD3<Float>(0.5,-0.09,0),[1.5,-0.09,0],[2,-0.09,0.5]]) {
            XCTAssertEqual(actual.x,expected.x,accuracy:0.001);XCTAssertEqual(actual.y,expected.y,accuracy:0.001);XCTAssertEqual(actual.z,expected.z,accuracy:0.001)
        }
        let renderer=HomeRefinedLampRenderer(),root=Entity()
        let device=DeviceControl(id:id,homeName:"家",name:"灯",room:"卧室",type:"power",serviceType:"light",reachable:true,readable:true,writable:true,value:true)
        renderer.apply([strip],controls:[device],authorized:true,busy:[],errors:[:],policy:.init(powerType:"power",lightServiceType:"light"),to:root)
        let fixture=try XCTUnwrap(renderer.fixtures[strip.id])
        let intensities=fixture.children.compactMap{$0.components[SpotLightComponent.self]?.intensity}
        XCTAssertEqual(intensities.count,3)
        XCTAssertEqual(intensities.reduce(0,+),28800,accuracy:0.1,"More samples must not multiply the strip's calibrated display output")
    }
}

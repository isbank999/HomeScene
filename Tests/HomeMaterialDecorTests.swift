import XCTest
import simd
import RealityKit
import ImageIO
import UniformTypeIdentifiers

final class HomeMaterialDecorTests:XCTestCase {
    func testMergedAcceptedWallKeepsEachSourcePaintAndUnknownGaps()throws {
        let plan=ManualRoomPlan.rectangle(),a=plan.vertices[0],b=plan.vertices[1],length=plan.length(a.id)
        let tx=(b.x-a.x)/length,tz=(b.z-a.z)/length
        func source(_ start:Double,_ width:Double)->SceneObject {
            .init(id:UUID(),kind:.wall,category:"wall",dimensions:[width,2.8,0],transform:ManualPlanBuilder.matrix(x:a.x+tx*(start+width/2),y:1.4,z:a.z+tz*(start+width/2),tx:tx,tz:tz))
        }
        let left=source(0,1),right=source(length-1,1),room=HomeFloorRoom(id:UUID(),name:"Room",plan:plan,height:2.8,sourceObjects:[left,right])
        let colors=[left.id:ScanObjectColorEstimate(objectID:left.id,hex:"#EFE8DB",confidence:0.9,frameCount:2,sampleCount:50),right.id:.init(objectID:right.id,hex:"#406080",confidence:0.9,frameCount:2,sampleCount:50)]
        let spans=HomeWallAppearance.spans(room:room,wallID:a.id,colors:colors)
        XCTAssertEqual(spans.count,2);XCTAssertEqual(spans.map(\.hex),["#EFE8DB","#406080"])
        XCTAssertEqual(spans[0].sourceWallIDs,[left.id]);XCTAssertEqual(spans[1].sourceWallIDs,[right.id])
        XCTAssertEqual(spans[0].end-spans[0].start,1,accuracy:1e-8)
        XCTAssertFalse(spans.contains{$0.start<0 && $0.end>0},"An unobserved middle is not repainted by a short return")
        var meshes=[ManualPlanMesh](),materials=[String:String]()
        try HomeLocalMiniature.wall(name:"Wall0",transform:ManualPlanBuilder.matrix(x:0,y:0,z:0),width:length,height:2.8,thickness:0.1,holes:[.init(minX:-0.3,minY:0,maxX:0.3,maxY:2)],color:"#AAAAAA",spans:spans,meshes:&meshes,materials:&materials)
        XCTAssertEqual(meshes.count,1,"One original wall pose remains matchable for cutaway")
        XCTAssertEqual(meshes[0].materialFaces.count,2)
        for i in stride(from:0,to:meshes[0].points.count,by:3) {
            let c=(meshes[0].points[i]+meshes[0].points[i+1]+meshes[0].points[i+2])/3
            XCTAssertFalse(abs(c.x)<0.299 && c.y>0.001 && c.y<1.999)
        }
    }
    func testConflictingOverlapsNeverChooseAnArbitraryPaint() {
        let plan=ManualRoomPlan.rectangle(),a=plan.vertices[0],b=plan.vertices[1],length=plan.length(a.id)
        let transform=ManualPlanBuilder.matrix(x:(a.x+b.x)/2,y:1.4,z:(a.z+b.z)/2,tx:(b.x-a.x)/length,tz:(b.z-a.z)/length)
        let first=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[length,2.8,0],transform:transform)
        let second=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:first.dimensions,transform:transform)
        let room=HomeFloorRoom(id:UUID(),name:"Room",plan:plan,height:2.8,sourceObjects:[first,second])
        let colors=[first.id:ScanObjectColorEstimate(objectID:first.id,hex:"#FFFFFF",confidence:1,frameCount:2,sampleCount:50),second.id:.init(objectID:second.id,hex:"#000000",confidence:1,frameCount:2,sampleCount:50)]
        XCTAssertTrue(HomeWallAppearance.spans(room:room,wallID:a.id,colors:colors).isEmpty)
    }
    func frame()->ScanReferenceFrame {
        let jpeg=HomeFloorTestFixture.jpeg()
        return .init(id:UUID(),timestamp:0,capturedAt:Date(),cameraTransform:ManualPlanBuilder.matrix(x:0,y:1.5,z:1),intrinsics:[40,0,0,0,40,0,32,24,1],width:64,height:48,nativeWidth:64,nativeHeight:48,displayRotation:90,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
    }
    func testDecorRayPlacementRespectsWallOpeningAndForegroundFurniture()throws {
        let frame=frame(),wall=HomeWallDecor.Wall(id:UUID(),transform:ManualPlanBuilder.matrix(x:0,y:1.5,z:-2),width:4,height:3,thickness:0.1)
        let quad:[SIMD2<Double>]=[[0.4,0.4],[0.6,0.4],[0.6,0.6],[0.4,0.6]]
        let placed=try XCTUnwrap(HomeWallDecor.place(quad:quad,frame:frame,walls:[wall],boxes:[]))
        XCTAssertEqual(placed.wallID,wall.id);XCTAssertEqual(placed.transform[14],-1.938,accuracy:1e-8)
        XCTAssertEqual(placed.transform[13],1.5,accuracy:1e-8)
        XCTAssertEqual(placed.width,0.94016,accuracy:0.001)
        let foreground=SceneObject(id:UUID(),kind:.furniture,category:"storage",dimensions:[2,2,0.4],transform:ManualPlanBuilder.matrix(x:0,y:1.5,z:-0.6))
        XCTAssertNil(HomeWallDecor.place(quad:quad,frame:frame,walls:[wall],boxes:[ScanPhotoProjection.Box(foreground)!]))
        let window=SceneObject(id:UUID(),kind:.window,category:"window",dimensions:[2,2,0.1],transform:wall.transform)
        XCTAssertNil(HomeWallDecor.place(quad:quad,frame:frame,walls:[wall],boxes:[ScanPhotoProjection.Box(window)!]))
        let tiny=quad.map{SIMD2(0.5+($0.x-0.5)*0.01,0.5+($0.y-0.5)*0.01)}
        XCTAssertNil(HomeWallDecor.place(quad:tiny,frame:frame,walls:[wall],boxes:[]))
    }
    func testWallPatchRequiresIndependentViewsAndRejectsWoodAndCurtains()throws {
        let id=UUID(),digest=String(repeating:"a",count:64),plan=ManualRoomPlan.rectangle()
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,2.8,0.1],transform:ManualPlanBuilder.matrix(x:0,y:1.4,z:-2))
        let floor=SceneObject(id:plan.floorID,kind:.floor,category:"floor",dimensions:[4,0,4],transform:ManualPlanBuilder.matrix(x:0,y:0,z:0))
        let room=HomeFloorRoom(id:id,name:"Room",plan:plan,height:2.8,sourceObjects:[wall,floor])
        let catalog=SceneObjectCatalog(sceneID:id,modelDigest:digest,scanDigest:digest,objects:room.sourceObjects)
        let context=CGContext(data:nil,width:384,height:384,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red:0.85,green:0.80,blue:0.73,alpha:1));context.fill(CGRect(x:0,y:0,width:384,height:384))
        let data=NSMutableData(),destination=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,context.makeImage()!,nil);XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg=data as Data
        func frame(_ x:Double)->ScanReferenceFrame {
            .init(id:UUID(),timestamp:x,capturedAt:Date(),cameraTransform:ManualPlanBuilder.matrix(x:x,y:1.4,z:0),intrinsics:[300,0,0,0,300,0,192,192,1],width:384,height:384,nativeWidth:384,nativeHeight:384,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
        }
        let frames=[frame(0),frame(0.2)]
        let paint=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:frames,colors:[],classify:{_,_ in [:]})
        XCTAssertEqual(paint.records.filter{$0.objectID==wall.id}.count,1)
        XCTAssertEqual(paint.colors.first{$0.objectID==wall.id}?.frameCount,2)
        XCTAssertNil(paint.colors.first{$0.objectID==floor.id},"A brown surface is not wood without recognition")
        for label in ["wood_processed","curtain"] {
            let excluded=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:frames,colors:[],classify:{_,_ in [label:0.9]})
            XCTAssertNil(excluded.colors.first{$0.objectID==wall.id})
        }
        let duplicate=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:[frames[0],frames[0]],colors:[],classify:{_,_ in [:]})
        XCTAssertTrue(duplicate.records.isEmpty)
        let down=ScanReferenceFrame(id:UUID(),timestamp:1,capturedAt:Date(),cameraTransform:[1,0,0,0,0,0,-1,0,0,1,0,0,0,2,0,1],intrinsics:frames[0].intrinsics,width:384,height:384,nativeWidth:384,nativeHeight:384,displayRotation:0,ambientColorTemperature:nil,jpeg:jpeg,digest:ScanReferenceFrame.hash(jpeg))
        let prior=ScanObjectColorEstimate(objectID:floor.id,hex:"#D9CCBA",confidence:0.8,frameCount:3,sampleCount:200)
        let wood=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:[down],colors:[prior],classify:{_,_ in ["wood_processed":0.9]})
        XCTAssertEqual(wood.colors.first{$0.objectID==floor.id}?.textureHint,.woodPlanks)
        XCTAssertEqual(wood.colors.first{$0.objectID==floor.id}?.hex,prior.hex)
        let brown=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:[down],colors:[prior],classify:{_,_ in [:]})
        XCTAssertNil(brown.colors.first{$0.objectID==floor.id}?.textureHint)
    }
    func testObservedWoodDoesNotCrossAnInteriorPartition()throws {
        let root=HomeFloorTestFixture.root();defer{try? FileManager.default.removeItem(at:root)}
        let (files,draft)=try HomeFloorTestFixture.capture(root,plans:[.rectangle()]),storage=HomeFloorPlanFiles(capture:files)
        var layout=try storage.load(draft:draft).plan
        layout=try storage.confirm(layout,draft:draft,expectedDigest:nil).plan
        let room=layout.rooms[0]
        let partition=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[room.plan.width,room.height,0.1],transform:ManualPlanBuilder.matrix(x:0,y:room.height/2,z:0))
        layout.rooms[0] = .init(id:room.id,name:room.name,plan:room.plan,height:room.height,sourceObjects:room.sourceObjects+[partition])
        let zones=try HomeDesignGeometry.floorRegions(layout.rooms[0]);XCTAssertEqual(zones.count,2)
        let polygon=try XCTUnwrap(zones.first?.polygons.first)
        let point=[polygon.reduce(0){$0+$1[0]}/Double(polygon.count),polygon.reduce(0){$0+$1[1]}/Double(polygon.count)]
        let id=try XCTUnwrap(room.sourceObjects.first{$0.kind == .floor}?.id)
        let evidence=HomeSurfaceMaterials.Record(roomID:room.id,objectID:id,material:"recognized-wood-with-multiview-color-standard-grain-not-photo-uv",hex:"#604020",frameIDs:[UUID(),UUID()],minimumRecognition:0.9,samplePositions:[point])
        let estimate=ScanObjectColorEstimate(objectID:id,hex:evidence.hex,confidence:0.9,frameCount:2,sampleCount:50,textureHint:.woodPlanks)
        let output=try HomeLocalMiniature.render(layout:layout,colors:[room.id:[estimate]],surfaces:[room.id:[evidence]])
        XCTAssertEqual(output.report.floorZones.count,2)
        XCTAssertEqual(output.report.floorZones.filter(\.woodGrain).count,1)
        XCTAssertEqual(output.report.floorZones.first{$0.woodGrain}?.hex,evidence.hex)
        XCTAssertEqual(output.report.floorZones.first{!$0.woodGrain}?.colorSource,"neutral-unobserved-zone")
        XCTAssertTrue(output.usda.contains("wrapS=\"repeat\""));XCTAssertTrue(output.usda.contains("GeomSubset"))
        XCTAssertTrue(output.libraryEntries.contains{$0.name=="Library/wood.png"})
        XCTAssertTrue(output.libraryEntries.contains{$0.name=="Library/grain-soft.png"})
    }
}

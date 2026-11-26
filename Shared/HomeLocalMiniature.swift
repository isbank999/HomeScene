import Foundation
import simd

/// Offline, disposable preview. Layout is authoritative; photographs never supply geometry.
enum HomeLocalMiniature {
    struct ObjectRecord:Codable {
        let roomID:UUID,objectID:UUID
        let category:String,representation:String,colorSource:String
        let color:String
        let sourceTransform:[Double]
        let modelTransform:[Double]
        let displayDimensions:[Double]
    }
    struct ColorRecord:Codable {
        let roomID:UUID,objectID:UUID
        let hex:String
        let confidence:Double
        let agreeingFrames:Int
        let textureHint:String?
    }
    struct FurnitureAppearanceRecord:Codable {
        let roomID:UUID,objectID:UUID
        let bed:BedAppearanceRecipe?
        let seating:SeatingAppearanceRecipe?
        /// nil means unknown; -1/+1 refer to the source object's Z axis.
        let observedHeadboardEnd:Int?
        let frameIDs:[UUID]
    }
    struct FloorZoneRecord:Codable {
        let roomID:UUID,zoneID:String,hex:String,colorSource:String
        let woodGrain:Bool
    }
    struct Report:Codable {
        let version:String,layoutDigest:String
        let rooms:Int,catalogFurniture:Int,schematicFurniture:Int,photographedSurfaces:Int,alignedPhotos:Int
        let libraryFurniture:Int
        let windowDetails:[HomeWindowDetails.Record]
        let builtInGroups:[HomeBuiltInGrouping.Record]
        let surfaceMaterials:[HomeSurfaceMaterials.Record]
        let wallPaintSpans:[HomeWallAppearance.Span]
        let wallDecor:[HomeWallDecor.Record]
        let floorZones:[FloorZoneRecord]
        let records:[ObjectRecord]
        let appliedPhotoColors:[ColorRecord]
        let furnitureAppearance:[FurnitureAppearanceRecord]
    }
    struct Result { let directory:URL,url:URL,report:Report;let displayCatalog:SceneObjectCatalog }
    struct Output { let usda:String,report:Report;let displayCatalog:SceneObjectCatalog;let libraryEntries:[ScanStructureArchive.Entry] }

    static func prepare(files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan)throws->Result {
        func check()throws {
            guard try files.load(draft.id)==draft,
                  try HomeFloorPlanFiles(capture:files).load(draft:draft).plan==layout,
                  layout.acceptedAt != nil else { throw HomeDesignServiceFailure.stale }
        }
        try check()
        let storage=HomeRoomPhotoFiles(capture:files),document=try storage.load(draft:draft)
        var colors=[UUID:[ScanObjectColorEstimate]](),beds=[UUID:[BedPhotoEvidence]](),seating=[UUID:[SeatingPhotoEvidence]](),windows=[UUID:[HomeWindowDetails.Record]](),aligned=0
        var surfaceMaterials=[UUID:[HomeSurfaceMaterials.Record]](),decor=[UUID:[HomeWallDecor.Item]]()
        for room in layout.rooms {
            try Task.checkCancellation()
            guard let record=draft.rooms.first(where:{$0.id==room.id}) else { throw HomeDesignServiceFailure.invalid }
            let data=try files.read(files.directory(draft.id).appendingPathComponent(record.filename),limit:20_000_000)
            guard HomeStructureDraft.digest(data)==record.digest else { throw HomeDesignServiceFailure.stale }
            let original=try SceneObjectCatalog.read(data,sceneID:room.id,assets:.init(model:record.digest,scan:record.digest))
            let refs=document.photos.filter{$0.roomID==room.id && $0.layoutID==layout.id}.sorted{$0.createdAt<$1.createdAt}
            // Evenly spaced selection bounds memory and work without favouring only the first view.
            let selected=refs.count<=24 ? refs:(0..<24).map{refs[$0*(refs.count-1)/23]}
            var frames=[ScanReferenceFrame]()
            for photo in selected {
                guard let pose=photo.pose,
                      let mapping=HomePhotoLayoutAlignment.infer(raw:original.objects,room:room,layout:layout,roomDigest:record.digest,camera:pose),
                      let mapped=mapping.mapped(pose) else { continue }
                let jpeg=try files.read(storage.imageURL(photo,draftID:draft.id),limit:6_000_000)
                guard HomeStructureDraft.digest(jpeg)==photo.digest else { throw HomeDesignServiceFailure.stale }
                frames.append(.init(id:photo.id,timestamp:mapped.timestamp,capturedAt:photo.createdAt,cameraTransform:mapped.transform,
                    intrinsics:mapped.intrinsics,width:photo.width,height:photo.height,nativeWidth:photo.width,nativeHeight:photo.height,
                    displayRotation:mapped.displayRotation,ambientColorTemperature:nil,jpeg:jpeg,digest:photo.digest))
            }
            aligned += frames.count
            let catalog=SceneObjectCatalog(sceneID:room.id,modelDigest:record.digest,scanDigest:record.digest,objects:HomeBuiltInGrouping.refine(room.sourceObjects).objects)
            colors[room.id]=try ScanPhotoColors.estimate(catalog:catalog,frames:frames,inferWallPalette:false)
            let surfaces=try HomeSurfaceMaterials.estimate(room:room,catalog:catalog,frames:frames,colors:colors[room.id] ?? [])
            colors[room.id]=surfaces.colors;surfaceMaterials[room.id]=surfaces.records
            decor[room.id]=try HomeWallDecor.estimate(room:room,catalog:catalog,frames:frames)
            beds[room.id]=try BedPhotoAppearance.estimate(catalog:catalog,frames:frames)
            seating[room.id]=try SeatingPhotoAppearance.estimate(catalog:catalog,frames:frames)
            windows[room.id]=try HomeWindowDetails.estimate(room:room,catalog:catalog,frames:frames)
        }
        let output=try render(layout:layout,colors:colors,beds:beds,seating:seating,windows:windows,surfaces:surfaceMaterials,decor:decor,alignedPhotos:aligned)
        try Task.checkCancellation();try check()
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("HomeScene-Local-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do {
            let url=directory.appendingPathComponent("miniature.usdz")
            try ScanStructureArchive.pack([.init(name:"room.usda",data:Data(output.usda.utf8))]+output.libraryEntries).write(to:url,options:.atomic)
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            try encoder.encode(output.report).write(to:directory.appendingPathComponent("provenance.json"),options:.atomic)
            try encoder.encode(output.displayCatalog).write(to:directory.appendingPathComponent("display-catalog.json"),options:.atomic)
            try Task.checkCancellation();try check()
            return .init(directory:directory,url:url,report:output.report,displayCatalog:output.displayCatalog)
        } catch { try? FileManager.default.removeItem(at:directory);throw error }
    }

    static func render(layout:HomeFloorPlan,colors:[UUID:[ScanObjectColorEstimate]]=[:],beds:[UUID:[BedPhotoEvidence]]=[:],seating:[UUID:[SeatingPhotoEvidence]]=[:],windows windowsByRoom:[UUID:[HomeWindowDetails.Record]]=[:],surfaces:[UUID:[HomeSurfaceMaterials.Record]]=[:],decor:[UUID:[HomeWallDecor.Item]]=[:],alignedPhotos:Int=0)throws->Output {
        _ = try layout.validated()
        guard layout.acceptedAt != nil else { throw HomeDesignServiceFailure.stale }
        var meshes=[ManualPlanMesh](),fragments=[String](),materials=[String:String](),records=[ObjectRecord]()
        var catalogCount=0,schematicCount=0,photographed=0
        var appliedPhotoColors=[ColorRecord]()
        var libraryEntries=[ScanStructureArchive.Entry](),libraryCount=0
        var displayObjects=[SceneObject]()
        var appearanceRecords=[FurnitureAppearanceRecord]()
        var builtInGroups=[HomeBuiltInGrouping.Record]()
        var wallPaintSpans=[HomeWallAppearance.Span](),decorRecords=[HomeWallDecor.Record](),artTextures=[String:String]()
        var floorZoneRecords=[FloorZoneRecord]()
        var woodSurfaces=Set<String>(),glassMaterials=Set<String>(),metalMaterials=Set<String>(),cabinetWood=false
        func material(_ name:String,_ color:String)->String { materials[name]=color;return name }
        func block(_ name:String,_ transform:[Double],_ width:Double,_ bottom:Double,_ top:Double,_ thickness:Double,_ color:String) {
            var mesh=ManualPlanMesh(name:name,transform:transform,material:material(name,color))
            mesh.prism([[-width/2,-thickness/2],[width/2,-thickness/2],[width/2,thickness/2],[-width/2,thickness/2]],bottom:bottom,top:top)
            meshes.append(mesh)
        }
        for (ri,room) in layout.rooms.enumerated() {
            try Task.checkCancellation()
            guard let floorY=HomeDesignGeometry.floorElevation(room) else { throw HomeDesignServiceFailure.message("此扫描缺少可靠的地面高度，暂不能生成本地小屋；原资料已保留。") }
            let estimates=Dictionary(uniqueKeysWithValues:(colors[room.id] ?? []).filter{$0.source == .direct}.map{($0.objectID,$0)})
            var usedColors=Set<UUID>()
            func color(_ id:UUID,_ fallback:String)->String {
                guard let estimate=estimates[id],FurnitureSurfaceColor(hex:estimate.hex).isValid else { return fallback }
                usedColors.insert(id);return estimate.hex
            }
            let prefix="R\(ri)_",p=room.plan
            let floorID=room.sourceObjects.first(where:{$0.kind == .floor})?.id ?? p.floorID
            let floorName="Floor\(ri)",floorTransform=ManualPlanBuilder.matrix(x:0,y:floorY,z:0)
            displayObjects.append(.init(id:floorID,kind:.floor,category:"floor",dimensions:[p.width,0.08,p.depth],transform:floorTransform))
            let zones=try HomeDesignGeometry.floorRegions(room),floorMaterial=prefix+"Floor"
            var floor=ManualPlanMesh(name:floorName,transform:floorTransform,material:material(floorMaterial,"#B9B9B6"))
            if zones.count>1 {
                let evidence=surfaces[room.id]?.first{$0.objectID==floorID && $0.material.hasPrefix("recognized-wood")}
                for (zi,zone) in zones.enumerated() {
                    let observed=evidence?.samplePositions.contains{HomeSurfaceMaterials.contains(zone,point:$0)} ?? false
                    let name=floorMaterial+"Zone\(zi)",hex=observed ? color(floorID,"#B9B9B6"):"#B9B9B6",firstFace=floor.points.count/3
                    materials[name]=hex
                    for polygon in zone.polygons { floor.prism(polygon.map{SIMD2($0[0],$0[1])},bottom:-0.08,top:0) }
                    floor.materialFaces[name]=Array(firstFace..<(floor.points.count/3))
                    if observed { woodSurfaces.insert(name) }
                    floorZoneRecords.append(.init(roomID:room.id,zoneID:zone.zoneID,hex:hex,colorSource:observed ? "photo-observed-in-this-zone":"neutral-unobserved-zone",woodGrain:observed))
                }
            } else {
                materials[floorMaterial]=color(floorID,"#B9B9B6")
                if estimates[floorID]?.textureHint == .woodPlanks { woodSurfaces.insert(floorMaterial) }
                floor.prism(p.vertices.map{SIMD2($0.x,$0.z)},bottom:-0.08,top:0,triangles:try p.triangles())
            }
            meshes.append(floor)
            var windows=[(String,[Double],Double,Double)]()
            for (wi,a) in p.vertices.enumerated() {
                let b=p.vertices[(wi+1)%p.vertices.count],length=hypot(b.x-a.x,b.z-a.z)
                guard length>0.001 else { throw HomeDesignServiceFailure.invalid }
                let tx=(b.x-a.x)/length,tz=(b.z-a.z)/length
                let transform=ManualPlanBuilder.matrix(x:(a.x+b.x)/2,y:floorY,z:(a.z+b.z)/2,tx:tx,tz:tz)
                let openings=p.openings.filter{$0.wallID==a.id}
                let holes=openings.map{DoorwayRect(minX:($0.position-0.5)*length-$0.width/2,minY:$0.sill,maxX:($0.position-0.5)*length+$0.width/2,maxY:$0.sill+$0.height)}
                // Read-only cutaway uses exact names/poses of the authored outer walls.
                // Partitions stay visible; the saved USDZ always retains complete walls.
                let wallName="Wall\(displayObjects.filter{$0.kind == .wall}.count)"
                displayObjects.append(.init(id:a.id,kind:.wall,category:"wall",dimensions:[length,room.height,p.thickness],transform:transform))
                let paint=HomeWallAppearance.spans(room:room,wallID:a.id,colors:estimates)
                wallPaintSpans += paint;usedColors.formUnion(paint.flatMap(\.sourceWallIDs))
                try wall(name:wallName,transform:transform,width:length,height:room.height,thickness:p.thickness,holes:holes,color:color(a.id,"#DBDBD7"),spans:paint,meshes:&meshes,materials:&materials)
                for opening in openings where opening.kind == .window {
                    let x=a.x+(b.x-a.x)*opening.position,z=a.z+(b.z-a.z)*opening.position
                    let windowTransform=ManualPlanBuilder.matrix(x:x,y:floorY+opening.sill+opening.height/2,z:z,tx:tx,tz:tz)
                    displayObjects.append(.init(id:opening.id,kind:.window,category:"window",dimensions:[opening.width,opening.height,p.thickness],transform:windowTransform))
                    windows.append(("HSFixture_"+opening.id.uuidString.replacingOccurrences(of:"-",with:"")+"_",windowTransform,opening.width,opening.height))
                }
            }
            for (wi,item) in room.internalWalls.enumerated() {
                let t=item.transform,originalHeight=item.dimensions[1],w=item.dimensions[0]
                var base=t;for axis in 0..<3 { base[12+axis] -= t[4+axis]*originalHeight/2 }
                let h=min(originalHeight,floorY+room.height-base[13])
                guard h>0.00001 else { continue }
                guard let inverse=ScanPhotoProjection.matrix(t)?.inverse else { throw HomeDesignServiceFailure.invalid }
                let openings=room.internalPassages.filter{ opening in room.internalOpeningWalls?.contains(where:{$0.wallID==item.id && $0.openingID==opening.id}) == true }
                let holes=openings.map{ opening -> DoorwayRect in
                    let center=inverse*SIMD4(opening.transform[12],opening.transform[13],opening.transform[14],1)
                    return .init(minX:center.x-opening.dimensions[0]/2,minY:center.y+originalHeight/2-opening.dimensions[1]/2,maxX:center.x+opening.dimensions[0]/2,maxY:center.y+originalHeight/2+opening.dimensions[1]/2)
                }
                try wall(name:prefix+"Partition\(wi)",transform:base,width:w,height:h,thickness:max(0.08,item.dimensions[2]),holes:holes,color:color(item.id,"#DBDBD7"),meshes:&meshes,materials:&materials)
                for opening in openings where opening.kind == .window { windows.append((prefix+"InnerWindow\(wi)",opening.transform,opening.dimensions[0],opening.dimensions[1])) }
            }
            // Exterior windows get portable frame/glass/fabric components. Interior
            // windows keep their source frame; unsupported appearance never blocks the room.
            let details=windowsByRoom[room.id] ?? []
            let anchors=HomeWindowDetails.anchors(room:room)
            for anchor in anchors {
                let value=try HomeWindowMeshes.make(anchor:anchor,record:details.first{$0.openingID==anchor.id},room:room)
                meshes += value.meshes;materials.merge(value.colors){_,new in new}
                glassMaterials.formUnion(value.glass);metalMaterials.formUnion(value.metal)
            }
            for (name,t,w,h) in windows where name.contains("InnerWindow") {
                block(name+"Glass",t,w,-h/2,h/2,0.012,"#B7CED5")
            }
            for item in decor[room.id] ?? [] {
                let r=item.record,id=r.id.uuidString.replacingOccurrences(of:"-",with:""),path="Decor/"+id+".png"
                meshes += HomeWallDecor.meshes(item:item);decorRecords.append(r)
                materials["ArtFrame"+id]="#252625";materials["ArtImage"+id]="#FFFFFF"
                artTextures["ArtImage"+id]=path;libraryEntries.append(.init(name:path,data:item.texture))
            }
            let grouping=HomeBuiltInGrouping.refine(room.sourceObjects)
            builtInGroups += grouping.records
            let groupedFurniture=grouping.objects.filter{$0.kind == .furniture}
            displayObjects += groupedFurniture
            for (fi,item) in groupedFurniture.enumerated() {
                let original=room.furniture.first{$0.id==item.id} ?? item
                let name=prefix+"Furniture\(fi)",hex=color(item.id,"#AAA9A5"),displayDimensions=HomeMiniatureDetails.displayDimensions(item)
                var transform=item.transform
                for axis in 0..<3 { transform[12+axis] -= item.transform[4+axis]*item.dimensions[1]/2 }
                var representation="schematic"
                if let kind=FurnitureCatalogKind.suggested(for:item.category) {
                    var recipe=FurnitureCatalogRecipe(kind:kind,palette:.coolNeutral,dimensions:displayDimensions,referenceColor:.init(hex:hex))
                    if kind == .bed,let evidence=beds[room.id]?.first(where:{$0.objectID==item.id}) {
                        let headObserved=Set(evidence.headboardFrameIDs).count>=2 && evidence.headboardHex != nil && [-1,1].contains(evidence.headboardEnd)
                        let end=headObserved ? evidence.headboardEnd:nil
                        let profile=end == 1 ? evidence.topProfile.map{Array($0.reversed())}:evidence.topProfile
                        let appearance=BedAppearanceRecipe(headboardHex:headObserved ? evidence.headboardHex:nil,beddingHex:evidence.beddingHex,frameHex:evidence.frameHex,topProfile:headObserved ? profile:nil,headboardStyleHint:headObserved && profile==nil ? evidence.headboardStyle?.style:nil)
                        if appearance.isValid {
                            recipe.bedAppearance=appearance
                            if end == 1 { for axis in [0,2] { for row in 0..<3 { transform[axis*4+row] = -transform[axis*4+row] } } }
                            appearanceRecords.append(.init(roomID:room.id,objectID:item.id,bed:appearance,seating:nil,observedHeadboardEnd:end,frameIDs:evidence.frameIDs))
                        }
                    } else if let evidence=seating[room.id]?.first(where:{$0.objectID==item.id}),evidence.recipe.kind==kind,evidence.recipe.isValid {
                        recipe.seatingAppearance=evidence.recipe
                        appearanceRecords.append(.init(roomID:room.id,objectID:item.id,bed:nil,seating:evidence.recipe,observedHeadboardEnd:nil,frameIDs:evidence.frameIDs))
                    }
                    if recipe.isValid {
                        if let model=try HomeMiniatureLibrary.model(item:item,name:name,baseTransform:transform,baseHex:hex,seating:recipe.seatingAppearance) {
                            fragments.append(model.fragment);libraryEntries.append(model.entry);libraryCount += 1;representation="library-"+model.family
                        } else {
                            let grain=kind == .cabinet && estimates[item.id]?.textureHint == .woodPlanks
                            cabinetWood = cabinetWood || grain
                            fragments.append(try recipe.roomFragment(name:name,transform:transform,woodGrain:grain));representation="catalog"
                        }
                        catalogCount += 1
                    }
                }
                if representation=="schematic" { block(name,item.transform,max(0.02,item.dimensions[0]),-max(0.02,item.dimensions[1])/2,max(0.02,item.dimensions[1])/2,max(0.02,item.dimensions[2]),hex);schematicCount += 1;transform=item.transform }
                records.append(.init(roomID:room.id,objectID:item.id,category:item.category,representation:representation,colorSource:estimates[item.id]==nil ? "neutral-fallback":"same-room-photo",color:hex,sourceTransform:original.transform,modelTransform:transform,displayDimensions:displayDimensions))
            }
            photographed += usedColors.count
            appliedPhotoColors += usedColors.sorted{$0.uuidString<$1.uuidString}.compactMap { id in
                estimates[id].map{.init(roomID:room.id,objectID:id,hex:$0.hex,confidence:$0.confidence,agreeingFrames:$0.frameCount,textureHint:$0.textureHint?.rawValue)}
            }
        }
        var usd="#usda 1.0\n(defaultPrim = \"Room\"\n metersPerUnit = 1\n upAxis = \"Y\")\ndef Xform \"Room\" {\ndef Scope \"Materials\" {\n"
        for name in materials.keys.sorted() {
            let hex=materials[name]!,rgb=linearRGB(hex).map{String($0)}.joined(separator:",")
            usd += "def Material \"\(name)\" {\n token outputs:surface.connect = </Room/Materials/\(name)/Shader.outputs:surface>\n"
            if woodSurfaces.contains(name) || artTextures[name] != nil {
                usd += "def Shader \"UV\" {\n uniform token info:id=\"UsdPrimvarReader_float2\"\n token inputs:varname=\"st\"\n float2 outputs:result\n}\n"
                let path=artTextures[name] ?? "Library/grain-soft.png",space=artTextures[name] == nil ? "raw":"sRGB"
                let wrap=artTextures[name] == nil ? "repeat":"clamp"
                usd += "def Shader \"Grain\" {\n uniform token info:id=\"UsdUVTexture\"\n asset inputs:file=@\(path)@\n token inputs:sourceColorSpace=\"\(space)\"\n token inputs:wrapS=\"\(wrap)\"\n token inputs:wrapT=\"\(wrap)\"\n float2 inputs:st.connect=</Room/Materials/\(name)/UV.outputs:result>\n float4 inputs:scale=(\(rgb),1)\n float3 outputs:rgb\n}\n"
            }
            usd += "def Shader \"Shader\" {\n uniform token info:id=\"UsdPreviewSurface\"\n"
            usd += woodSurfaces.contains(name) || artTextures[name] != nil ? "color3f inputs:diffuseColor.connect=</Room/Materials/\(name)/Grain.outputs:rgb>\n":"color3f inputs:diffuseColor=(\(rgb))\n"
            let roughness=glassMaterials.contains(name) ? 0.13:metalMaterials.contains(name) ? 0.35:0.85
            usd += "float inputs:roughness=\(roughness)\n float inputs:opacity=\(glassMaterials.contains(name) ? 0.20:1.0)\n float inputs:metallic=\(metalMaterials.contains(name) ? 0.2:0.0)\n token outputs:surface\n}\n}\n"
        }
        usd += "}\n"+meshes.map(\.usda).joined(separator:"\n")+"\n"+fragments.joined(separator:"\n")+"\n}\n"
        if !libraryEntries.isEmpty || !woodSurfaces.isEmpty || cabinetWood { libraryEntries += try HomeMiniatureLibrary.textures() }
        let displayCatalog=SceneObjectCatalog(sceneID:layout.id,modelDigest:HomeStructureDraft.digest(Data(usd.utf8)),scanDigest:layout.digest,objects:displayObjects)
        guard displayCatalog.isValid else { throw HomeDesignServiceFailure.invalid }
        return .init(usda:usd,report:.init(version:"local-miniature-v5",layoutDigest:layout.digest,rooms:layout.rooms.count,catalogFurniture:catalogCount,schematicFurniture:schematicCount,photographedSurfaces:photographed,alignedPhotos:alignedPhotos,libraryFurniture:libraryCount,windowDetails:layout.rooms.flatMap{windowsByRoom[$0.id] ?? []},builtInGroups:builtInGroups,surfaceMaterials:layout.rooms.flatMap{surfaces[$0.id] ?? []},wallPaintSpans:wallPaintSpans,wallDecor:decorRecords,floorZones:floorZoneRecords,records:records,appliedPhotoColors:appliedPhotoColors,furnitureAppearance:appearanceRecords),displayCatalog:displayCatalog,libraryEntries:libraryEntries)
    }
    static func wall(name:String,transform:[Double],width:Double,height:Double,thickness:Double,holes:[DoorwayRect],color:String,spans:[HomeWallAppearance.Span]=[],meshes:inout [ManualPlanMesh],materials:inout [String:String])throws {
        let bounds=DoorwayRect(minX:-width/2,minY:0,maxX:width/2,maxY:height)
        guard bounds.isValid,holes.count<=32 else { throw HomeDesignServiceFailure.invalid }
        let cells=DoorwayWallCut.cells(wall:bounds,holes:holes) ?? [bounds]
        materials[name]=color
        var mesh=ManualPlanMesh(name:name,transform:transform,material:name)
        for cell in cells {
            let cuts=Set([cell.minX,cell.maxX]+spans.flatMap{[max(cell.minX,min(cell.maxX,$0.start)),max(cell.minX,min(cell.maxX,$0.end))]}).sorted()
            for (lo,hi) in zip(cuts,cuts.dropFirst()) where hi-lo>0.00001 {
                let firstFace=mesh.points.count/3
                mesh.prism([[lo,-thickness/2],[hi,-thickness/2],[hi,thickness/2],[lo,thickness/2]],bottom:cell.minY,top:cell.maxY)
                if let i=spans.firstIndex(where:{$0.start<=(lo+hi)/2 && $0.end>=(lo+hi)/2}) {
                    let material=name+"Paint\(i)";materials[material]=spans[i].hex
                    mesh.materialFaces[material,default:[]] += Array(firstFace..<(mesh.points.count/3))
                }
            }
        }
        if !mesh.points.isEmpty { meshes.append(mesh) }
    }
    static func linearRGB(_ hex:String)->[Double] {
        let n=UInt32(hex.dropFirst(),radix:16) ?? 0xAAAAAA
        return [16,8,0].map{ shift in let c=Double((n >> shift)&255)/255;return c<=0.04045 ? c/12.92:pow((c+0.055)/1.055,2.4) }
    }
}

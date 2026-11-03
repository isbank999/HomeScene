import Foundation
import SceneKit
import simd

/// Kept inside the scan JSON: ordinary readers still receive real USDZ geometry and
/// matching structural arrays. No viewer-only feature or new manifest field is required.
struct ScanStructurePlan:Codable {
    var version=1
    let originalAssets:SceneAssetDigests
    let originalEntry:String
    let floorY:Double
    let height:Double
    let plan:ManualRoomPlan
    var wallGroups:[String]?=nil
    var retainedWalls:[ScanRetainedWall]?=nil
    /// Save paths choose the least format that represents the current plan; imports never normalize.
    static func requiredVersion(plan:ManualRoomPlan,wallGroups:[String]?,retainedWalls:[ScanRetainedWall]?)->Int {
        plan.hasOpeningFixtures ? 4 : (plan.partitions != nil || plan.suppressedScanWalls != nil) ? 3 : (wallGroups != nil || retainedWalls != nil) ? 2 : 1
    }
    var activeRetainedWalls:[ScanRetainedWall] { (retainedWalls ?? []).filter { !($0.wallID.map { (plan.suppressedScanWalls ?? []).contains($0) } ?? false) } }
    var isValid:Bool {
        let groups=wallGroups ?? [],retained=retainedWalls ?? [],suppressed=Set(plan.suppressedScanWalls ?? [])
        let objects=retained.flatMap(\.objects),surfaces=retained.flatMap(\.surfaces),ids=objects.map(\.id)
        let outerIDs=Set(plan.vertices.map(\.id)+plan.openings.map(\.id)+[plan.floorID])
        let regularLayout=wallGroups==nil && retainedWalls==nil
        let groupedLayout = !groups.isEmpty && groups.count<=24 && retainedWalls != nil
        guard (version==1 && regularLayout || version==2 && groupedLayout || (version==3 || version==4) && (regularLayout || groupedLayout)),
              version>=3 || (plan.partitions==nil && plan.suppressedScanWalls==nil),
              version>=4 || !plan.hasOpeningFixtures,
              Set(groups).count==groups.count,groups.allSatisfy(ScanRetainedWall.validGroup),Set(retained.map(\.group)).count==retained.count,
              retained.allSatisfy({ groups.contains($0.group) && $0.objects.filter({ $0.kind == .wall }).count==1 && $0.objects.allSatisfy({ [.wall,.door,.window,.opening].contains($0.kind) && $0.isValid }) }),
              Set(ids).count==ids.count,Set(ids).isDisjoint(with:outerIDs),Set(surfaces.map(\.id))==Set(ids),surfaces.count==ids.count,
              suppressed.isSubset(of:Set(retained.compactMap(\.wallID))) else { return false }
        let originals=Set(ids)
        for wall in plan.partitions ?? [] {
            let referenced=Set([wall.id]+wall.openings.map(\.id)).intersection(originals)
            if let original=retained.first(where:{ $0.wallID==wall.id }) {
                guard suppressed.contains(wall.id),referenced.isSubset(of:Set(original.objects.map(\.id))) else { return false }
            } else if !referenced.isEmpty { return false }
        }
        return SceneObjectCatalog.isDigest(originalAssets.model) && SceneObjectCatalog.isDigest(originalAssets.scan)
        && ScanStructureArchive.validName(originalEntry) && originalEntry != ScanStructureArchive.main
        && floorY.isFinite && abs(floorY)<=50 && (try? plan.validated(height:height)) != nil
    }
}
struct ScanRoomStructureSource {
    let entries:[ScanStructureArchive.Entry]
    let raw:[String:Any]
    let record:ScanStructurePlan
    let alreadyEdited:Bool
    let retainedFurniture:Int
    private let sourceModel:URL
    private let originalObjects:Data
    init(scene:SceneDocument,raw:[String:Any],rawData:Data,modelURL:URL,repair:ScanStructurePlan?=nil)throws {
        guard scene.origin==nil,scene.assets != nil,let catalog=scene.catalog,let geometry=scene.geometry,geometry.isValid,
              raw["homeSceneSource"]==nil else { throw ScanStructureFailure.source }
        let entries=try ScanStructureArchive.read(Data(contentsOf:modelURL))
        let record:ScanStructurePlan
        if let stored=raw["homeSceneStructurePlan"] {
            guard repair==nil else { throw ScanStructureFailure.source }
            record=try JSONDecoder().decode(ScanStructurePlan.self,from:JSONSerialization.data(withJSONObject:stored))
            guard record.isValid,entries.first?.name==ScanStructureArchive.main else { throw ScanStructureFailure.source }
            let expected=try Self.geometry(record),actual=catalog.objects.filter { $0.kind != .furniture }
            guard Self.sameObjects(actual,expected.objects),Self.sameSurfaces(geometry.surfaces,expected.surfaces) else { throw ScanStructureFailure.source }
            alreadyEdited=true
        } else {
            guard let first=entries.first,first.name != ScanStructureArchive.main,
                  !entries.contains(where:{ $0.name==ScanStructureArchive.main }) else { throw ScanStructureFailure.source }
            try Self.validateOriginalGeometry(geometry,catalog:catalog)
            if (raw["walls"] as? [[String:Any]] ?? []).contains(where:{ $0["curve"] != nil && !($0["curve"] is NSNull) }) { throw ScanStructureFailure.outline }
            if let repair {
                let groups=try ScanOutlineRepairSource.wallGroups(model:modelURL,catalog:catalog,geometry:geometry)
                guard repair.isValid,repair.originalAssets.model==scene.assets?.model,repair.originalAssets.scan==scene.assets?.scan,repair.originalEntry==first.name,
                      Set(repair.wallGroups ?? [])==Set(groups.map(\.group)),
                      (repair.retainedWalls ?? []).allSatisfy({ kept in groups.contains { original in original.group==kept.group && Self.sameObjects(original.objects,kept.objects) && Self.sameSurfaces(original.surfaces,kept.surfaces) } }) else { throw ScanStructureFailure.source }
                record=repair
            } else { record=try Self.seed(scene:scene,entry:first.name) }
            alreadyEdited=false
        }
        try ScanStructureArchive.validateLayers(entries,originalEntry:record.originalEntry)
        try ScanStructureMeshAudit.validate(modelURL,catalog:catalog,missingOpeningMeshes:alreadyEdited)
        self.entries=entries;self.raw=raw;self.record=record;sourceModel=modelURL
        originalObjects=try ScanStructureJSON.objects(in:rawData);retainedFurniture=catalog.objects.filter { $0.kind == .furniture }.count
    }
    static func validateOriginalGeometry(_ geometry:ScanGeometry,catalog:SceneObjectCatalog)throws {
        let objects=catalog.objects.filter { [.wall,.door,.window,.opening].contains($0.kind) }
        guard objects.count==geometry.surfaces.count else { throw ScanStructureFailure.source }
        for surface in geometry.surfaces {
            guard let object=objects.first(where:{ $0.id==surface.id }),object.kind.rawValue==surface.kind.rawValue,
                  abs(object.dimensions[0]-surface.width)<0.0002,abs(object.dimensions[1]-surface.height)<0.0002,
                  abs(object.transform[4])<0.01,abs(object.transform[6])<0.01,abs(object.transform[5]-1)<0.01 else { throw ScanStructureFailure.source }
            let a=SIMD2(object.transform[12]-object.transform[0]*surface.width/2,object.transform[14]-object.transform[2]*surface.width/2)
            let b=SIMD2(object.transform[12]+object.transform[0]*surface.width/2,object.transform[14]+object.transform[2]*surface.width/2)
            let start=SIMD2(surface.startX,surface.startZ),end=SIMD2(surface.endX,surface.endZ)
            guard (simd_distance(a,start)<0.0002 && simd_distance(b,end)<0.0002) || (simd_distance(a,end)<0.0002 && simd_distance(b,start)<0.0002) else { throw ScanStructureFailure.source }
        }
    }
    static func sameObjects(_ a:[SceneObject],_ b:[SceneObject])->Bool {
        guard a.count==b.count else { return false }
        let other=Dictionary(uniqueKeysWithValues:b.map { ($0.id,$0) })
        return a.allSatisfy { v in
            guard let w=other[v.id],v.kind==w.kind,v.category==w.category else { return false }
            return zip(v.dimensions,w.dimensions).allSatisfy { abs($0-$1)<1e-8 } && zip(v.transform,w.transform).allSatisfy { abs($0-$1)<1e-8 }
        }
    }
    static func sameSurfaces(_ a:[PlanSurface],_ b:[PlanSurface])->Bool {
        guard a.count==b.count else { return false }
        let other=Dictionary(uniqueKeysWithValues:b.map { ($0.id,$0) })
        return a.allSatisfy { v in
            guard let w=other[v.id],v.kind==w.kind,v.curved==w.curved,v.confidence==w.confidence else { return false }
            return zip([v.startX,v.startZ,v.endX,v.endZ,v.width,v.height],[w.startX,w.startZ,w.endX,w.endZ,w.width,w.height]).allSatisfy { abs($0-$1)<1e-8 }
        }
    }
    static func geometry(_ record:ScanStructurePlan)throws->ManualPlanBuilder.Geometry {
        let value=try ManualPlanBuilder.geometry(plan:record.plan,height:record.height)
        let objects=value.objects.map { v ->SceneObject in var transform=v.transform;transform[13] += record.floorY;return .init(id:v.id,kind:v.kind,category:v.category,dimensions:v.dimensions,transform:transform) }
        let surfaces=value.surfaces.map { v in PlanSurface(id:v.id,kind:v.kind,startX:v.startX,startZ:v.startZ,endX:v.endX,endZ:v.endZ,width:v.width,height:v.height,confidence:"手动修正",curved:false) }
        let meshes=value.meshes.map { v ->ManualPlanMesh in var transform=v.transform;transform[13] += record.floorY;return .init(name:v.name,transform:transform,points:v.points,normals:v.normals,uv:v.uv,material:v.material) }
        return .init(objects:objects+record.activeRetainedWalls.flatMap(\.objects),surfaces:surfaces+record.activeRetainedWalls.flatMap(\.surfaces),meshes:meshes)
    }
    /// Only join uniquely adjacent endpoints. No sorting by angle or convex-hull guess.
    static func seed(scene:SceneDocument,entry:String)throws->ScanStructurePlan {
        guard let geometry=scene.geometry,let catalog=scene.catalog,let assets=scene.assets,
              (3...24).contains(geometry.walls.count),geometry.walls.allSatisfy({ !$0.curved }),
              catalog.objects.filter({ $0.kind == .floor }).count==1 else { throw ScanStructureFailure.outline }
        let floor=catalog.objects.first { $0.kind == .floor }!,floorY=floor.transform[13]
        let heights=geometry.walls.map(\.height).sorted(),height=scene.review?.uniformHeight ?? heights[heights.count/2]
        guard height.isFinite,(1...6).contains(height),floorY.isFinite,abs(floorY)<=50 else { throw ScanStructureFailure.outline }
        let walls=geometry.walls
        func point(_ index:Int)->SIMD2<Double> { let w=walls[index/2];return index%2==0 ? [w.startX,w.startZ]:[w.endX,w.endZ] }
        var neighbours:[Int:Int]=[:]
        for i in 0..<(walls.count*2) {
            let candidates=(0..<(walls.count*2)).filter { $0/2 != i/2 && simd_distance(point(i),point($0))<=0.25 }
            guard candidates.count==1 else { throw ScanStructureFailure.outline };neighbours[i]=candidates[0]
        }
        var vertices:[ManualPlanPoint]=[],visited:Set<Int>=[],current=0
        repeat {
            let wall=current/2
            guard !visited.contains(wall),let joint=neighbours[current] else { throw ScanStructureFailure.outline }
            visited.insert(wall);let p=(point(current)+point(joint))/2
            vertices.append(.init(id:walls[wall].id,x:p.x,z:p.y))
            guard let next=neighbours[current^1] else { throw ScanStructureFailure.outline };current=next
        } while current != 0 && vertices.count<=walls.count
        guard visited.count==walls.count,current==0 else { throw ScanStructureFailure.outline }
        var plan=ManualRoomPlan(vertices:vertices,floorID:floor.id)
        _=try plan.validated(height:height)
        for object in catalog.objects where [.door,.window,.opening].contains(object.kind) {
            let center=SIMD2(object.transform[12],object.transform[14])
            var candidates:[(UUID,Double,Double)]=[]
            for a in plan.vertices {
                let (a,b)=plan.edge(a.id)!,d=SIMD2(b.x-a.x,b.z-a.z),length=simd_length(d),axis=d/length
                let t=simd_dot(center-SIMD2(a.x,a.z),axis)/length
                let distance=abs((center.x-a.x)*axis.y-(center.y-a.z)*axis.x)
                let projected=abs(axis.x*object.transform[0]+axis.y*object.transform[2])
                if t>=0,t<=1,distance<=0.2,projected>0.98 { candidates.append((a.id,t,distance)) }
            }
            candidates.sort { $0.2<$1.2 }
            guard let match=candidates.first,candidates.count==1 || candidates[1].2-match.2>0.05 else { throw ScanStructureFailure.opening }
            let bottom=object.transform[13]-object.dimensions[1]/2-floorY
            guard bottom >= -0.15,object.kind == .window || abs(bottom)<=0.15 else { throw ScanStructureFailure.opening }
            let kind:ManualOpeningKind=object.kind == .door ? .door:object.kind == .window ? .window:.opening
            plan.openings.append(.init(id:object.id,wallID:match.0,kind:kind,position:match.1,width:object.dimensions[0],height:object.dimensions[1],sill:kind == .window ? max(0,bottom):0))
        }
        do { _=try plan.validated(height:height) } catch { throw ScanStructureFailure.opening }
        return .init(originalAssets:assets,originalEntry:entry,floorY:floorY,height:height,plan:plan)
    }
    func build(definition:ManualRoomDefinition,scene:SceneDocument,in directory:URL)throws->SceneDocument {
        guard let plan=definition.plan,definition.reference==nil else { throw SceneTransferError.invalidManifest }
        var authored=definition;authored.plan?.suppressedScanWalls=nil
        guard authored.origin.isValid else { throw SceneTransferError.invalidManifest }
        let originalIDs=Set((scene.catalog?.objects ?? []).map(\.id)),ledgerIDs=Set((record.retainedWalls ?? []).flatMap { $0.objects.map(\.id) })
        let knownPlanIDs=Set(record.plan.vertices.map(\.id)+record.plan.openings.map(\.id)+[record.plan.floorID]+(record.plan.partitions ?? []).flatMap { [$0.id]+$0.openings.map(\.id) })
        let generated=plan.vertices.map(\.id)+plan.openings.map(\.id)+[plan.floorID]+(plan.partitions ?? []).flatMap { [$0.id]+$0.openings.map(\.id) }
        guard generated.allSatisfy({ !originalIDs.contains($0) || knownPlanIDs.contains($0) || ledgerIDs.contains($0) }) else { throw ScanStructureFailure.source }
        if alreadyEdited,plan==record.plan,definition.height==record.height {
            try Task.checkCancellation();try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try FileManager.default.copyItem(at:sourceModel,to:directory.appendingPathComponent(scene.modelFile))
            try FileManager.default.copyItem(at:sourceModel.appendingPathExtension("json"),to:directory.appendingPathComponent(scene.modelFile+".json"))
            return scene
        }
        let record=ScanStructurePlan(version:ScanStructurePlan.requiredVersion(plan:plan,wallGroups:record.wallGroups,retainedWalls:record.retainedWalls),originalAssets:record.originalAssets,originalEntry:record.originalEntry,floorY:record.floorY,height:definition.height,plan:plan,wallGroups:record.wallGroups,retainedWalls:record.retainedWalls)
        guard record.isValid else { throw ScanStructureFailure.source }
        let value=try Self.geometry(record)
        var usd="#usda 1.0\n(defaultPrim = \"Room\"\n metersPerUnit = 1\n upAxis = \"Y\")\ndef Xform \"Room\" {\n"
        let kept=Set(record.activeRetainedWalls.map(\.group))
        let architecture=kept.isEmpty ? "over \"Arch_grp\" (active = false) {}\n" : "over \"Arch_grp\" {\n"+(record.wallGroups ?? []).filter { !kept.contains($0) }.map { "over \"\($0)\" (active = false) {}\n" }.joined()+"}\n"
        usd += "def Xform \"Scan\" (prepend references = @\(record.originalEntry)@) {\nover \"Parametric_grp\" {\n"+architecture+"over \"Floor_grp\" (active = false) {}\n}\n}\n"
        usd += "def Scope \"Materials\" {\n"
        for (name,color,roughness,opacity) in [("Wall","(0.82,0.79,0.73)",0.85,1.0),("Floor","(0.45,0.32,0.21)",0.65,1.0),("Frame","(0.65,0.68,0.7)",0.4,1.0),("Glass","(0.6,0.8,0.9)",0.12,0.22)]+OpeningFixtureBuilder.materials {
            usd += "def Material \"\(name)\" { token outputs:surface.connect = </Room/Materials/\(name)/Shader.outputs:surface>\ndef Shader \"Shader\" { uniform token info:id = \"UsdPreviewSurface\"\ncolor3f inputs:diffuseColor = \(color)\nfloat inputs:roughness = \(roughness)\nfloat inputs:opacity = \(opacity)\ntoken outputs:surface\n}\n}\n"
        }
        usd += "}\ndef Xform \"HomeSceneArchitecture\" {\n"+value.meshes.map(\.usda).joined(separator:"\n")+"\n}\n}\n"
        let combined=[ScanStructureArchive.Entry(name:ScanStructureArchive.main,data:Data(usd.utf8))]+entries.filter { $0.name != ScanStructureArchive.main }
        var raw=self.raw
        for (key,kind) in [("walls",SceneObjectKind.wall),("floors",.floor),("doors",.door),("windows",.window),("openings",.opening)] {
            raw[key]=value.objects.filter { $0.kind==kind }.map { ["identifier":$0.id.uuidString,"category":[$0.category:[:]],"dimensions":$0.dimensions,"transform":$0.transform] as [String:Any] }
        }
        raw["homeSceneStructurePlan"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(record))
        let filename="scan-corrected-"+UUID().uuidString+".usdz",model=directory.appendingPathComponent(filename),scan=directory.appendingPathComponent(filename+".json")
        try Task.checkCancellation();try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try ScanStructureArchive.pack(combined).write(to:model,options:.atomic)
        try ScanStructureJSON.encode(raw,objects:originalObjects).write(to:scan,options:.atomic)
        var next=scene;next.modelFile=filename;next.origin=nil;next.geometry = .init(surfaces:value.surfaces)
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        next.assets=assets;next.catalog=try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:scene.id,assets:assets)
        next.scanCapture?.scanDigest=assets.scan
        // The source layer bytes and inherited furniture poses must both remain intact.
        try ScanStructureMeshAudit.validate(model,catalog:next.catalog!,missingOpeningMeshes:true)
        let originalFurniture=scene.catalog!.objects.filter { $0.kind == .furniture }
        guard next.catalog!.objects.filter({ $0.kind == .furniture })==originalFurniture else { throw ScanStructureFailure.mesh }
        return next
    }
}
enum ScanStructureMeshAudit {
    static func nodes(_ model:URL)throws->[SceneRenderNode] {
        let scene=try SCNScene(url:model,options:nil);var result:[SceneRenderNode]=[]
        func visit(_ node:SCNNode)throws {
            try Task.checkCancellation();guard result.count<5000,node.animationKeys.isEmpty else { throw ScanStructureFailure.mesh }
            if node.geometry != nil {
                let t=node.simdWorldTransform
                result.append(.init(key:String(result.count),name:node.name ?? "",transform:(0..<4).flatMap { c in (0..<4).map { Double(t[c][$0]) } }))
            }
            for child in node.childNodes { try visit(child) }
        }
        try visit(scene.rootNode);return result
    }
    static func validate(_ model:URL,catalog:SceneObjectCatalog,missingOpeningMeshes:Bool)throws {
        let nodes=try nodes(model),matched=SceneMaterialMatching.match(objects:catalog.objects,nodes:nodes)
        let required=catalog.objects.filter { !missingOpeningMeshes || ![.door,.opening].contains($0.kind) }
        guard required.allSatisfy({ matched[$0.id] != nil }) else {
            #if DEBUG
            print("Structure audit missing",required.filter { matched[$0.id]==nil }.map { ($0.category,$0.transform) },"nodes",nodes.map { ($0.name,$0.transform) })
            #endif
            throw ScanStructureFailure.mesh
        }
        // Reject source hierarchies whose old architecture remained active under the reference.
        let architecture=nodes.filter { node in
            ["wall","floor","window","door","opening"].contains { prefix in
                let lower=node.name.lowercased(),suffix=String(lower.dropFirst(prefix.count))
                return lower.hasPrefix(prefix) && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
            }
        }
        let represented=catalog.objects.filter { $0.kind != .furniture }.compactMap { matched[$0.id] }
        guard architecture.count==represented.count,Set(architecture.map(\.key))==Set(represented) else {
            #if DEBUG
            print("Structure audit ambiguous",architecture.map(\.name),"represented",represented)
            #endif
            throw ScanStructureFailure.mesh
        }
    }
}

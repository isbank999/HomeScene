import Foundation
import SceneKit
import simd

struct ScanRetainedWall:Codable {
    let group:String
    let objects:[SceneObject]
    let surfaces:[PlanSurface]
    var wallID:UUID? { objects.first { $0.kind == .wall }?.id }
    static func validGroup(_ value:String)->Bool {
        guard value.hasPrefix("Wall_"),value.hasSuffix("_grp") else { return false }
        let number=value.dropFirst(5).dropLast(4)
        return !number.isEmpty && number.count<=4 && number.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
struct ScanWallChoice:Equatable,Identifiable {
    let id:UUID
    var reversed=false
    let bridgeID:UUID
    init(id:UUID,reversed:Bool=false,bridgeID:UUID=UUID()) { self.id=id;self.reversed=reversed;self.bridgeID=bridgeID }
}
struct ScanWallSelection {
    private(set) var walls:[ScanWallChoice]=[]
    private var past:[[ScanWallChoice]]=[]
    private var future:[[ScanWallChoice]]=[]
    var canUndo:Bool { !past.isEmpty }
    var canRedo:Bool { !future.isEmpty }
    mutating func set(_ next:[ScanWallChoice]) { guard next != walls else { return };past.append(walls);if past.count>100 { past.removeFirst() };walls=next;future=[] }
    mutating func undo() { guard let next=past.popLast() else { return };future.append(walls);walls=next }
    mutating func redo() { guard let next=future.popLast() else { return };past.append(walls);walls=next }
}
struct ScanOutlineResolution {
    let choices:[ScanWallChoice]
    let plan:ManualRoomPlan
    let removedOpenings:Set<UUID>
}
/// Selection is empty on entry. A closed outline is created only on an explicit user action.
struct ScanOutlineRepairSource {
    let resources:RoomStructureResources
    let walls:[PlanSurface]
    let groups:[ScanRetainedWall]
    let entry:String
    let floorID:UUID
    let floorY:Double
    let height:Double
    init(resources:RoomStructureResources)throws {
        try resources.validate(project:resources.project)
        let scene=resources.scene,raw=resources.raw
        guard scene.origin==nil,raw["homeSceneSource"]==nil,raw["homeSceneStructurePlan"]==nil,
              let geometry=scene.geometry,let catalog=scene.catalog,
              (3...24).contains(geometry.walls.count),geometry.walls.allSatisfy({ !$0.curved }),
              !(raw["walls"] as? [[String:Any]] ?? []).contains(where:{ $0["curve"] != nil && !($0["curve"] is NSNull) }),
              catalog.objects.filter({ $0.kind == .floor }).count==1 else { throw ScanStructureFailure.outline }
        let model=resources.directory.appendingPathComponent("rooms/"+resources.room.folder.uuidString+"/"+scene.modelFile)
        let entries=try ScanStructureArchive.read(Data(contentsOf:model))
        guard let entry=entries.first?.name,entry != ScanStructureArchive.main else { throw ScanStructureFailure.source }
        try ScanStructureArchive.validateLayers(entries,originalEntry:entry)
        try ScanRoomStructureSource.validateOriginalGeometry(geometry,catalog:catalog)
        try ScanStructureMeshAudit.validate(model,catalog:catalog,missingOpeningMeshes:false)
        self.resources=resources;walls=geometry.walls;self.entry=entry
        let floor=catalog.objects.first { $0.kind == .floor }!
        floorID=floor.id;floorY=floor.transform[13]
        let heights=walls.map(\.height).sorted();height=scene.review?.uniformHeight ?? heights[heights.count/2]
        guard floorY.isFinite,abs(floorY)<=50,height.isFinite,(1...6).contains(height) else { throw ScanStructureFailure.outline }
        groups=try Self.wallGroups(model:model,catalog:catalog,geometry:geometry)
    }
    static func wallGroups(model:URL,catalog:SceneObjectCatalog,geometry:ScanGeometry)throws->[ScanRetainedWall] {
        let scene=try SCNScene(url:model,options:nil)
        var nodes:[SceneRenderNode]=[],parents:[String:String]=[:],names:Set<String>=[]
        func visit(_ node:SCNNode,group:String?)throws {
            try Task.checkCancellation();guard nodes.count<5000,node.animationKeys.isEmpty else { throw ScanStructureFailure.mesh }
            var group=group
            if ScanRetainedWall.validGroup(node.name ?? ""),node.parent?.name=="Arch_grp",node.parent?.parent?.name=="Parametric_grp" {
                guard names.insert(node.name!).inserted else { throw ScanStructureFailure.layout };group=node.name!
            }
            if node.geometry != nil {
                let key=String(nodes.count),t=node.simdWorldTransform
                nodes.append(.init(key:key,name:node.name ?? "",transform:(0..<4).flatMap { c in (0..<4).map { Double(t[c][$0]) } }))
                if let group { parents[key]=group }
            }
            for child in node.childNodes { try visit(child,group:group) }
        }
        try visit(scene.rootNode,group:nil)
        let objects=catalog.objects.filter { [.wall,.door,.window,.opening].contains($0.kind) },matches=SceneMaterialMatching.match(objects:objects,nodes:nodes)
        var byGroup:[String:[SceneObject]]=[:]
        for object in objects {
            guard let key=matches[object.id],let name=parents[key] else { throw ScanStructureFailure.layout }
            byGroup[name,default:[]].append(object)
        }
        guard byGroup.count==geometry.walls.count,Set(byGroup.keys)==names else { throw ScanStructureFailure.layout }
        return try byGroup.keys.sorted().map { name in
            let objects=byGroup[name]!,ids=Set(objects.map(\.id)),surfaces=geometry.surfaces.filter { ids.contains($0.id) }
            guard objects.filter({ $0.kind == .wall }).count==1,surfaces.count==objects.count else { throw ScanStructureFailure.layout }
            return .init(group:name,objects:objects,surfaces:surfaces)
        }
    }
    func retained(_ choices:[ScanWallChoice])->[ScanRetainedWall] { let ids=Set(choices.map(\.id));return groups.filter { !ids.contains($0.wallID!) } }
    func openings(_ choices:[ScanWallChoice])->Set<UUID> {
        let ids=Set(choices.map(\.id));return Set(groups.filter { ids.contains($0.wallID!) }.flatMap(\.objects).filter { $0.kind != .wall }.map(\.id))
    }
    func makePlan(_ choices:[ScanWallChoice])throws->ManualRoomPlan {
        guard (3...walls.count).contains(choices.count),Set(choices.map(\.id)).count==choices.count,
              Set(choices.map(\.bridgeID)).count==choices.count else { throw RepairFailure.selection }
        let lookup=Dictionary(uniqueKeysWithValues:walls.map { ($0.id,$0) })
        let allIDs=Set(resources.scene.catalog!.objects.map(\.id))
        guard choices.allSatisfy({ lookup[$0.id] != nil && !allIDs.contains($0.bridgeID) }) else { throw RepairFailure.selection }
        var starts:[SIMD2<Double>]=[],ends:[SIMD2<Double>]=[]
        for choice in choices { let w=lookup[choice.id]!;starts.append(choice.reversed ? [w.endX,w.endZ]:[w.startX,w.startZ]);ends.append(choice.reversed ? [w.startX,w.startZ]:[w.endX,w.endZ]) }
        var joins:[Bool]=[]
        for i in choices.indices {
            let j=(i+1)%choices.count,join=simd_distance(ends[i],starts[j])<=0.25;joins.append(join)
            if join { let p=(ends[i]+starts[j])/2;ends[i]=p;starts[j]=p }
        }
        var vertices:[ManualPlanPoint]=[]
        for i in choices.indices {
            vertices.append(.init(id:choices[i].id,x:starts[i].x,z:starts[i].y))
            if !joins[i] { vertices.append(.init(id:choices[i].bridgeID,x:ends[i].x,z:ends[i].y)) }
        }
        var plan=ManualRoomPlan(vertices:vertices,floorID:floorID)
        _=try plan.validated(height:height)
        let selected=Set(choices.map(\.id))
        for group in groups where selected.contains(group.wallID!) {
            let id=group.wallID!,(a,b)=plan.edge(id)!,axis=SIMD2(b.x-a.x,b.z-a.z),length=simd_length(axis)
            for object in group.objects where object.kind != .wall {
                let center=SIMD2(object.transform[12]-a.x,object.transform[14]-a.z),position=simd_dot(center,axis)/(length*length)
                let kind:ManualOpeningKind=object.kind == .door ? .door:object.kind == .window ? .window:.opening
                let bottom=object.transform[13]-object.dimensions[1]/2-floorY
                // Keep dimensions, even when invalid: the editor explains and requires a correction.
                plan.openings.append(.init(id:object.id,wallID:id,kind:kind,position:position,width:object.dimensions[0],height:object.dimensions[1],sill:kind == .window ? max(0,bottom):0))
            }
        }
        return plan
    }
    func record(_ resolution:ScanOutlineResolution)throws->ScanStructurePlan {
        guard !resolution.plan.hasInteriorEdits else { throw ScanStructureFailure.source };_=try makePlan(resolution.choices);_ = try resolution.plan.validated(height:height)
        let retained=retained(resolution.choices),kept=Set(resolution.plan.openings.map(\.id)),original=openings(resolution.choices)
        let oldIDs=Set(resources.scene.catalog!.objects.map(\.id)),selected=Set(resolution.choices.map(\.id))
        guard resolution.plan.floorID==floorID,resolution.plan.vertices.allSatisfy({ !oldIDs.contains($0.id) || selected.contains($0.id) }),
              resolution.plan.openings.allSatisfy({ !oldIDs.contains($0.id) || original.contains($0.id) }) else { throw ScanStructureFailure.source }
        guard original.subtracting(kept)==resolution.removedOpenings else { throw RepairFailure.removed }
        let record=ScanStructurePlan(version:2,originalAssets:resources.scene.assets!,originalEntry:entry,floorY:floorY,height:height,plan:resolution.plan,wallGroups:groups.map(\.group),retainedWalls:retained)
        guard record.isValid else { throw ScanStructureFailure.source }
        return record
    }
    enum RepairFailure:LocalizedError {
        case selection,removed
        var errorDescription:String? { switch self {
        case .selection:return "请沿房间外圈依次选至少三面墙；可反向、上移或下移。每面墙只选一次，未选墙保留原样。"
        case .removed:return "部分原门窗已从修补轮廓中移除，请核对并明确确认后再继续。"
        } }
    }
}

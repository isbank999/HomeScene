import Foundation
import simd

/// A room-local edit session. Only position and yaw can change here.
struct FurnitureQuickLayoutDraft {
    let original:[FurniturePlacement]
    private(set) var placements:[FurniturePlacement]
    private var undoStack:[[FurniturePlacement]]=[]
    private var redoStack:[[FurniturePlacement]]=[]
    init(_ placements:[FurniturePlacement]) { original=placements;self.placements=placements }
    var hasChanges:Bool { placements != original }
    var changedCount:Int { zip(original,placements).filter { $0 != $1 }.count }
    var canUndo:Bool { !undoStack.isEmpty }
    var canRedo:Bool { !redoStack.isEmpty }
    static func isPoseOnly(_ after:FurniturePlacement,from before:FurniturePlacement)->Bool {
        var normalized=after;normalized.x=before.x;normalized.y=before.y;normalized.z=before.z;normalized.heading=before.heading
        return after.isValid && normalized==before
    }
    mutating func set(_ placement:FurniturePlacement) { _=setBatch([placement]) }
    /// Validate the whole operation before creating a single undo entry.
    @discardableResult mutating func setBatch(_ values:[FurniturePlacement])->Bool {
        guard !values.isEmpty,Set(values.map(\.objectID)).count==values.count else { return false }
        var next=placements
        for value in values {
            guard let index=next.firstIndex(where:{ $0.objectID==value.objectID }),
                  Self.isPoseOnly(value,from:original[index]) else { return false }
            next[index]=value
        }
        guard next != placements else { return false }
        undoStack.append(placements);if undoStack.count>100 { undoStack.removeFirst() }
        placements=next;redoStack=[];return true
    }
    mutating func undo() { guard let previous=undoStack.popLast() else { return };redoStack.append(placements);placements=previous }
    mutating func redo() { guard let next=redoStack.popLast() else { return };undoStack.append(placements);placements=next }
    func preview(_ items:[FurnitureRenderItem])->[FurnitureRenderItem] {
        items.map { item in
            guard original.contains(item.placement),let pose=placements.first(where:{ $0.objectID==item.placement.objectID }) else { return item }
            return FurnitureRenderItem(record:item.record,placement:pose,url:item.url,addedObject:item.addedObject)
        }
    }
}

/// Display bounds include cleanup and shape correction, but not overall scale/yaw.
struct FurniturePlanFootprint {
    let bounds:FurnitureModelBounds
    func center(_ pose:FurniturePlacement)->SIMD2<Double> { world(x:(bounds.min[0]+bounds.max[0])/2,z:(bounds.min[2]+bounds.max[2])/2,pose:pose) }
    func world(x:Double,z:Double,pose:FurniturePlacement)->SIMD2<Double> {
        let a=pose.heading * .pi/180,c=cos(a),s=sin(a)
        return [pose.x+(c*x-s*z)*pose.scale,pose.z+(s*x+c*z)*pose.scale]
    }
    func corners(_ pose:FurniturePlacement)->[SIMD2<Double>] {
        [(bounds.min[0],bounds.min[2]),(bounds.max[0],bounds.min[2]),(bounds.max[0],bounds.max[2]),(bounds.min[0],bounds.max[2])].map { world(x:$0.0,z:$0.1,pose:pose) }
    }
    func distance(to point:SIMD2<Double>,pose:FurniturePlacement)->Double {
        guard bounds.isValid,pose.isValid,point.x.isFinite,point.y.isFinite else { return .infinity }
        let a=pose.heading * .pi/180,c=cos(a),s=sin(a),dx=point.x-pose.x,dz=point.y-pose.z
        let x=(c*dx+s*dz)/pose.scale,z=(-s*dx+c*dz)/pose.scale
        return hypot(max(0,max(bounds.min[0]-x,x-bounds.max[0])),max(0,max(bounds.min[2]-z,z-bounds.max[2])))*pose.scale
    }
    func rotated(_ pose:FurniturePlacement,to degrees:Double)->FurniturePlacement? {
        guard degrees.isFinite,bounds.isValid else { return nil }
        let fixed=center(pose);var next=pose;next.heading=HomeRoomPose.normalizedHeading(degrees)
        let moved=center(next);next.x += fixed.x-moved.x;next.z += fixed.y-moved.y
        return next.isValid ? next:nil
    }
}

enum FurnitureLayoutAssist {
    static func snapped(_ value:Double,step:Double)->Double {
        guard value.isFinite,step.isFinite,(0.001...1).contains(step) else { return value }
        return (value/step).rounded()*step
    }
    /// Use a near-horizontal floor only where its projected extent contains the model center.
    static func floorHeight(scene:SceneDocument,at point:SIMD2<Double>)->Double? {
        guard point.x.isFinite,point.y.isFinite else { return nil }
        if let plan=scene.origin?.plan,!plan.contains(x:point.x,z:point.y) { return nil }
        var candidates:[Double]=[]
        for floor in scene.catalog?.objects ?? [] where floor.kind == .floor && floor.isValid {
            let thin=(0..<3).min(by:{ floor.dimensions[$0]<floor.dimensions[$1] })!,axes=(0..<3).filter { $0 != thin }
            func axis(_ i:Int)->SIMD3<Double> { [floor.transform[i*4],floor.transform[i*4+1],floor.transform[i*4+2]] }
            let a=axis(axes[0]),b=axis(axes[1]),normal=simd_cross(a,b),length=simd_length(normal)
            guard length>1e-9,abs(normal.y)/length>=0.98 else { continue }
            let determinant=a.x*b.z-a.z*b.x
            guard abs(determinant)>1e-9 else { continue }
            let dx=point.x-floor.transform[12],dz=point.y-floor.transform[14]
            let u=(dx*b.z-dz*b.x)/determinant,v=(a.x*dz-a.z*dx)/determinant
            guard abs(u)<=floor.dimensions[axes[0]]/2+0.01,abs(v)<=floor.dimensions[axes[1]]/2+0.01 else { continue }
            let top=floor.transform[13]+a.y*u+b.y*v+abs(axis(thin).y)*floor.dimensions[thin]/2
            if top.isFinite,abs(top)<=1000 { candidates.append(top) }
        }
        // Different floor heights under the same point need a human choice.
        guard let first=candidates.first,candidates.allSatisfy({ abs($0-first)<0.05 }) else { return nil }
        return candidates.max()
    }
    static func onFloor(_ pose:FurniturePlacement,footprint:FurniturePlanFootprint,scene:SceneDocument)->FurniturePlacement? {
        guard footprint.bounds.isValid,let floor=floorHeight(scene:scene,at:footprint.center(pose)) else { return nil }
        var next=pose;next.y=floor-footprint.bounds.min[1]*pose.scale
        return next.isValid ? next:nil
    }
    /// Keep the current side, align local width with a straight wall, and leave an explicit gap.
    static func againstWall(_ pose:FurniturePlacement,footprint:FurniturePlanFootprint,wall:PlanSurface,scene:SceneDocument,gap:Double=0.05)->FurniturePlacement? {
        guard pose.isValid,footprint.bounds.isValid,wall.kind == .wall,!wall.curved,gap.isFinite,(0...0.5).contains(gap) else { return nil }
        let start=SIMD2(wall.startX,wall.startZ),end=SIMD2(wall.endX,wall.endZ),length=simd_length(end-start)
        guard length.isFinite,length>0.05 else { return nil }
        let tangent=(end-start)/length,normal=SIMD2(-tangent.y,tangent.x),middle=(start+end)/2
        let side=simd_dot(footprint.center(pose)-middle,normal)
        guard side.isFinite,abs(side)>0.001 else { return nil }
        let heading=atan2(tangent.y,tangent.x)*180/Double.pi,reverse=HomeRoomPose.normalizedHeading(heading+180)
        let chosen=abs(HomeRoomPose.normalizedHeading(heading-pose.heading))<=abs(HomeRoomPose.normalizedHeading(reverse-pose.heading)) ? heading:reverse
        guard var next=footprint.rotated(pose,to:chosen) else { return nil }
        let center=footprint.center(next),corners=footprint.corners(next)
        let along=corners.map { abs(simd_dot($0-center,tangent)) }.max()!,across=corners.map { abs(simd_dot($0-center,normal)) }.max()!
        guard along*2<=length else { return nil }
        var halfThickness=0.0
        if let object=scene.catalog?.objects.first(where:{ $0.id==wall.id && $0.kind == .wall && $0.isValid }) {
            for i in 0..<3 { halfThickness += abs(object.transform[i*4]*normal.x+object.transform[i*4+2]*normal.y)*object.dimensions[i]/2 }
        }
        let offset=min(length/2-along,max(-length/2+along,simd_dot(center-middle,tangent)))
        let target=middle+tangent*offset+normal*((side>0 ? 1.0:-1.0)*(halfThickness+gap+across))
        next.x += target.x-center.x;next.z += target.y-center.y
        return next.isValid ? next:nil
    }
}

struct FurnitureLayoutProposal {
    struct Change { let record:FurnitureModelRecord;let before:FurniturePlacement;let after:FurniturePlacement }
    let roomID:UUID
    let sceneID:UUID
    let changes:[Change]
    private let roomFingerprint:String
    private let sceneFingerprint:String
    private let visibleModels:[FurnitureModelRecord]
    static func prepare(scene:SceneDocument,room:HomeRoomRecord,placements:[FurniturePlacement])throws->Self {
        let scene=try scene.validated()
        guard room.sceneID==scene.id,room.validAddedObjects(in:scene),!placements.isEmpty,placements.count<=100,
              Set(placements.map(\.objectID)).count==placements.count else { throw Failure.invalid }
        var changes:[Change]=[]
        for pose in placements {
            guard let before=room.furniturePlacements?.first(where:{ $0.objectID==pose.objectID && $0.modelID==pose.modelID }),
                  FurnitureQuickLayoutDraft.isPoseOnly(pose,from:before),
                  let record=room.furnitureModels?.first(where:{ $0.id==pose.modelID }),room.matches(model:record,in:scene) else { throw Failure.invalid }
            if before != pose { changes.append(.init(record:record,before:before,after:pose)) }
        }
        guard !changes.isEmpty else { throw Failure.noChange }
        let active=(room.furniturePlacements ?? []).compactMap { pose in room.furnitureModels?.first { $0.id==pose.modelID && room.matches(model:$0,in:scene) } }
        return try Self(roomID:room.id,sceneID:scene.id,changes:changes,roomFingerprint:fingerprint(room),sceneFingerprint:fingerprint(scene),visibleModels:active)
    }
    private static func fingerprint<T:Encodable>(_ value:T)throws->String { let e=JSONEncoder();e.outputFormatting = .sortedKeys;return ScanReferenceFrame.hash(try e.encode(value)) }
    fileprivate func validate(room:HomeRoomRecord,root:URL,projectDirectory:URL)throws {
        guard room.id==roomID,try Self.fingerprint(room)==roomFingerprint else { throw Failure.changed }
        let manifest=root.appendingPathComponent("scene.json"),scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
        guard scene.id==sceneID,try Self.fingerprint(scene)==sceneFingerprint,let assets=scene.assets,let catalog=scene.catalog else { throw Failure.changed }
        let model=root.appendingPathComponent(scene.modelFile),scan=root.appendingPathComponent(scene.modelFile+".json")
        for file in [manifest,model,scan] {
            let attributes=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard attributes.isRegularFile==true,attributes.isSymbolicLink != true else { throw Failure.changed }
        }
        let actual=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard actual.model==assets.model,actual.scan==assets.scan,
              try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:sceneID,assets:actual).objects==catalog.objects else { throw Failure.changed }
        for record in visibleModels { try FurnitureModelFiles.validate(projectDirectory.appendingPathComponent("furniture").appendingPathComponent(record.filename),digest:record.digest) }
    }
    enum Failure:LocalizedError {
        case invalid,changed,noChange
        var errorDescription:String? {
            switch self {
            case .invalid:return "只可调整当前已摆放模型的位置和朝向；其他参数请使用单件编辑"
            case .changed:return "项目、房间或模型已更新，请关闭快速摆放后重新打开；原数据保留"
            case .noChange:return "摆放没有变化，无需保存"
            }
        }
    }
}
extension WholeHomeStore {
    @discardableResult func saveFurnitureLayout(_ proposal:FurnitureLayoutProposal,expectedRevision:Int)->Bool {
        do {
            guard document.revision==expectedRevision,let index=document.rooms.firstIndex(where:{ $0.id==proposal.roomID }) else { throw FurnitureLayoutProposal.Failure.changed }
            try proposal.validate(room:document.rooms[index],root:roomDirectory(document.rooms[index]),projectDirectory:directory)
            var next=document
            for change in proposal.changes {
                guard let i=next.rooms[index].furniturePlacements?.firstIndex(of:change.before) else { throw FurnitureLayoutProposal.Failure.changed }
                next.rooms[index].furniturePlacements?[i]=change.after
            }
            return commit(next)
        } catch { self.error="快速摆放未保存："+error.localizedDescription;return false }
    }
}

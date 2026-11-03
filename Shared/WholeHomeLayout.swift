import Foundation

struct HomeRoomPose:Codable,Equatable,Identifiable {
    let roomID:UUID
    var sourceScanDigest:String
    var x:Double=0
    var y:Double=0
    var z:Double=0
    var heading:Double=0
    var id:UUID { roomID }
    var isValid:Bool { SceneObjectCatalog.isDigest(sourceScanDigest) && [x,y,z,heading].allSatisfy(\.isFinite) && abs(x) <= 1000 && abs(y) <= 1000 && abs(z) <= 1000 && (-180...180).contains(heading) }
    static func normalizedHeading(_ degrees:Double)->Double {
        guard degrees.isFinite else { return degrees }
        var value=degrees.truncatingRemainder(dividingBy:360)
        if value > 180 { value -= 360 };if value < -180 { value += 360 };return value
    }
    func rotated(to degrees:Double,aroundX:Double,z:Double)->Self {
        let fixed=world(x:aroundX,z:z)
        var next=self;next.heading=Self.normalizedHeading(degrees);next.x=0;next.z=0
        let rotated=next.world(x:aroundX,z:z)
        next.x=fixed.0-rotated.0;next.z=fixed.1-rotated.1;return next
    }
    /// Positive heading turns +X toward +Z in the top-down plan.
    func world(x:Double,z:Double)->(Double,Double) {
        let angle=heading*Double.pi/180
        return (self.x+cos(angle)*x-sin(angle)*z,self.z+sin(angle)*x+cos(angle)*z)
    }
}
struct HomeOpeningConnection:Codable,Equatable,Identifiable {
    var id=UUID()
    let aRoom:UUID
    let aOpening:UUID
    let bRoom:UUID
    let bOpening:UUID
    var key:String { [aRoom.uuidString+":"+aOpening.uuidString,bRoom.uuidString+":"+bOpening.uuidString].sorted().joined(separator:"|") }
}
struct WholeHomeLayout:Codable,Equatable {
    var schemaVersion=1
    var poses:[HomeRoomPose]=[]
    var connections:[HomeOpeningConnection]=[]
    func isValid(roomIDs:Set<UUID>)->Bool {
        schemaVersion == 1 && Set(poses.map(\.roomID)).count == poses.count && Set(poses.map(\.roomID)).isSubset(of:roomIDs)
        && poses.allSatisfy(\.isValid) && Set(connections.map(\.id)).count == connections.count
        && Set(connections.map(\.key)).count == connections.count
        && connections.allSatisfy { $0.aRoom != $0.bRoom && roomIDs.contains($0.aRoom) && roomIDs.contains($0.bRoom) }
    }
}
struct HomeLayoutRoom {
    let record:HomeRoomRecord
    let document:SceneDocument
    let modelURL:URL
    var surfaces:[PlanSurface] { document.geometry?.surfaces ?? [] }
    var openings:[PlanSurface] { surfaces.filter { $0.kind == .door || $0.kind == .opening } }
    var floorY:Double {
        if document.origin?.plan != nil { return 0 }
        if let floor=document.catalog?.objects.first(where: { $0.kind == .floor }) { return floor.transform[13] }
        return document.catalog?.objects.filter { $0.kind == .wall }.map { $0.transform[13]-$0.dimensions[1]/2 }.min() ?? 0
    }
    static func load(project:WholeHomeDocument,directory:URL)throws->[Self] {
        try project.rooms.map { record in
            let folder=directory.appendingPathComponent("rooms").appendingPathComponent(record.folder.uuidString),manifest=folder.appendingPathComponent("scene.json")
            guard (try manifest.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= 5_000_000 else { throw SceneTransferError.invalidManifest }
            let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
            let url=folder.appendingPathComponent(scene.modelFile),scan=folder.appendingPathComponent(scene.modelFile+".json")
            let assets=try SceneAssetDigests(modelURL:url,scanURL:scan)
            guard scene.id == record.sceneID,scene.assets?.scan == assets.scan,scene.assets?.model == assets.model,scene.geometry?.isValid == true else { throw SceneTransferError.invalidManifest }
            return Self(record:record,document:scene,modelURL:url)
        }
    }
}
struct WholeHomeLayoutDraft {
    let projectID:UUID
    let revision:Int
    let persisted:WholeHomeLayout?
    private let baseline:WholeHomeLayout
    private(set) var layout:WholeHomeLayout
    private var undoStack:[WholeHomeLayout]=[]
    private var redoStack:[WholeHomeLayout]=[]
    var hasChanges:Bool { layout != baseline }
    var needsSave:Bool { persisted != layout }
    var canUndo:Bool { !undoStack.isEmpty }
    var canRedo:Bool { !redoStack.isEmpty }
    init(project:WholeHomeDocument,rooms:[HomeLayoutRoom]) {
        projectID=project.id;revision=project.revision;persisted=project.layout
        var next=project.layout ?? WholeHomeLayout(),cursor=0.0
        for room in rooms {
            let xs=room.surfaces.flatMap { [$0.startX,$0.endX] },zs=room.surfaces.flatMap { [$0.startZ,$0.endZ] }
            let minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2
            if !next.poses.contains(where: { $0.roomID == room.record.id }) {
                next.poses.append(HomeRoomPose(roomID:room.record.id,sourceScanDigest:room.document.assets!.scan,x:cursor-minX,y:-room.floorY,z:-minZ))
            }
            cursor += max(1,maxX-minX)+1.5
        }
        baseline=next;layout=next
    }
    private mutating func replace(_ next:WholeHomeLayout) {
        guard next != layout else { return };undoStack.append(layout);layout=next;redoStack=[]
    }
    mutating func setPose(_ pose:HomeRoomPose) {
        guard pose.isValid,let index=layout.poses.firstIndex(where: { $0.roomID == pose.roomID }) else { return }
        var next=layout;next.poses[index]=pose;replace(next)
    }
    mutating func rotateRoom(_ room:HomeLayoutRoom,to degrees:Double) {
        guard degrees.isFinite,let original=layout.poses.first(where: { $0.roomID == room.record.id }) else { return }
        let xs=room.surfaces.flatMap { [$0.startX,$0.endX] },zs=room.surfaces.flatMap { [$0.startZ,$0.endZ] }
        var next=original.rotated(to:degrees,aroundX:((xs.min() ?? 0)+(xs.max() ?? 0))/2,z:((zs.min() ?? 0)+(zs.max() ?? 0))/2)
        if let digest=room.document.assets?.scan { next.sourceScanDigest=digest };setPose(next)
    }
    /// Align B's opening center and line to A, choosing the closest of the two parallel directions.
    @discardableResult mutating func alignOpenings(_ connection:HomeOpeningConnection,rooms:[HomeLayoutRoom],flip:Bool=false)->Bool {
        guard connection.aRoom != connection.bRoom,
              let a=rooms.first(where: { $0.record.id == connection.aRoom })?.openings.first(where: { $0.id == connection.aOpening }),
              let bRoom=rooms.first(where: { $0.record.id == connection.bRoom }),let b=bRoom.openings.first(where: { $0.id == connection.bOpening }),
              let pa=layout.poses.first(where: { $0.roomID == connection.aRoom }),let index=layout.poses.firstIndex(where: { $0.roomID == connection.bRoom }),
              hypot(a.endX-a.startX,a.endZ-a.startZ) > 0.01,hypot(b.endX-b.startX,b.endZ-b.startZ) > 0.01 else { return false }
        var pb=layout.poses[index]
        let heading=pa.heading+(atan2(a.endZ-a.startZ,a.endX-a.startX)-atan2(b.endZ-b.startZ,b.endX-b.startX))*180/Double.pi
        let first=HomeRoomPose.normalizedHeading(heading),second=HomeRoomPose.normalizedHeading(heading+180)
        var chosen=abs(HomeRoomPose.normalizedHeading(first-pb.heading)) <= abs(HomeRoomPose.normalizedHeading(second-pb.heading)) ? first : second
        if flip { chosen=HomeRoomPose.normalizedHeading(chosen+180) }
        pb.heading=chosen;pb.x=0;pb.z=0
        let target=pa.world(x:(a.startX+a.endX)/2,z:(a.startZ+a.endZ)/2)
        let local=pb.world(x:(b.startX+b.endX)/2,z:(b.startZ+b.endZ)/2)
        pb.x=target.0-local.0;pb.z=target.1-local.1
        if let digest=bRoom.document.assets?.scan { pb.sourceScanDigest=digest }
        guard pb.isValid else { return false }
        var next=layout;next.poses[index]=pb
        if !next.connections.contains(where: { $0.key == connection.key }) { next.connections.append(connection) }
        replace(next);return true
    }
    func openingDifferences(_ connection:HomeOpeningConnection,rooms:[HomeLayoutRoom])->(angle:Double,width:Double)? {
        guard let a=rooms.first(where: { $0.record.id == connection.aRoom })?.openings.first(where: { $0.id == connection.aOpening }),
              let b=rooms.first(where: { $0.record.id == connection.bRoom })?.openings.first(where: { $0.id == connection.bOpening }),
              let pa=layout.poses.first(where: { $0.roomID == connection.aRoom }),let pb=layout.poses.first(where: { $0.roomID == connection.bRoom }) else { return nil }
        let difference=abs(HomeRoomPose.normalizedHeading(pa.heading-pb.heading+(atan2(a.endZ-a.startZ,a.endX-a.startX)-atan2(b.endZ-b.startZ,b.endX-b.startX))*180/Double.pi))
        return (min(difference,180-difference),abs(a.width-b.width))
    }
    mutating func addConnection(_ connection:HomeOpeningConnection) {
        guard connection.aRoom != connection.bRoom,!layout.connections.contains(where: { $0.key == connection.key }) else { return }
        var next=layout;next.connections.append(connection);replace(next)
    }
    mutating func removeConnection(_ id:UUID) { var next=layout;next.connections.removeAll { $0.id == id };replace(next) }
    mutating func undo() { guard let next=undoStack.popLast() else { return };redoStack.append(layout);layout=next }
    mutating func redo() { guard let next=redoStack.popLast() else { return };undoStack.append(layout);layout=next }
    func gap(_ connection:HomeOpeningConnection,rooms:[HomeLayoutRoom])->Double? {
        guard let a=rooms.first(where: { $0.record.id == connection.aRoom })?.openings.first(where: { $0.id == connection.aOpening }),
              let b=rooms.first(where: { $0.record.id == connection.bRoom })?.openings.first(where: { $0.id == connection.bOpening }),
              let pa=layout.poses.first(where: { $0.roomID == connection.aRoom }),let pb=layout.poses.first(where: { $0.roomID == connection.bRoom }) else { return nil }
        let x=pa.world(x:(a.startX+a.endX)/2,z:(a.startZ+a.endZ)/2),y=pb.world(x:(b.startX+b.endX)/2,z:(b.startZ+b.endZ)/2)
        return hypot(x.0-y.0,x.1-y.1)
    }
}
extension WholeHomeStore {
    @discardableResult func saveLayout(_ draft:WholeHomeLayoutDraft)->Bool {
        do {
            guard document.id == draft.projectID,document.revision == draft.revision,draft.layout.isValid(roomIDs:Set(document.rooms.map(\.id))) else { throw ScenePackage.Failure.changed }
            let rooms=try HomeLayoutRoom.load(project:document,directory:directory)
            guard draft.layout.poses.count == rooms.count,rooms.allSatisfy({ room in draft.layout.poses.first { $0.roomID == room.record.id }?.sourceScanDigest == room.document.assets?.scan }) else { throw NSError(domain:"HomeScene.Layout",code:1,userInfo:[NSLocalizedDescriptionKey:"房间重扫过，请重新核对房间位置；门洞辅助可跳过"]) }
            var next=document;next.layout=draft.layout;return commit(next)
        } catch { self.error="布局未保存：\(error.localizedDescription)";return false }
    }
}

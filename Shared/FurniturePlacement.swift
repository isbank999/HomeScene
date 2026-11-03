import Foundation

struct FurnitureModelBounds:Equatable {
    let min:[Double]
    let max:[Double]
    var size:[Double] { (0..<3).map { max[$0]-min[$0] } }
    var isValid:Bool { min.count == 3 && max.count == 3 && (min+max).allSatisfy(\.isFinite) && (0..<3).allSatisfy { max[$0]-min[$0] > 0.00001 && max[$0]-min[$0] <= 10000 } }
}
/// Bottom-center pivot, room coordinates in meters; positive heading turns +X toward +Z.
struct FurniturePlacement:Codable,Equatable,Identifiable {
    let objectID:UUID
    let modelID:UUID
    let sourceScanDigest:String
    var x:Double
    var y:Double
    var z:Double
    var heading:Double
    var scale:Double
    var shapeCorrection:FurnitureShapeCorrection?=nil
    var meshCleanup:FurnitureMeshCleanup?=nil
    var surfaceColor:FurnitureSurfaceColor?=nil
    var partColors:[FurniturePartColor]?=nil
    var id:UUID { objectID }
    var isValid:Bool {
        SceneObjectCatalog.isDigest(sourceScanDigest) && [x,y,z,heading,scale].allSatisfy(\.isFinite)
        && [x,y,z].allSatisfy { abs($0) <= 1000 } && (-180...180).contains(heading) && (0.0001...1000).contains(scale)
        && (shapeCorrection?.isValid ?? true)
        && (meshCleanup?.isValid ?? true)
        && (surfaceColor?.isValid ?? true)
        && FurniturePartColor.valid(partColors ?? [])
    }
    static func valid(_ placements:[Self],models:[FurnitureModelRecord])->Bool {
        Set(placements.map(\.objectID)).count == placements.count && placements.allSatisfy { placement in
            placement.isValid && models.contains { $0.id == placement.modelID && $0.objectID == placement.objectID && $0.sourceScanDigest == placement.sourceScanDigest }
        }
    }
    static func fitted(record:FurnitureModelRecord,object:SceneObject,bounds:FurnitureModelBounds)->Self? {
        guard object.isValid,object.kind == .furniture,object.id == record.objectID,bounds.isValid else { return nil }
        guard let adjusted=(record.importOrientation ?? .asLoaded).bounds(bounds) else { return nil }
        let scale=zip(object.dimensions,adjusted.size).filter { $0.0 > 0.00001 }.map { $0.0/$0.1 }.min() ?? 1
        let next=Self(objectID:object.id,modelID:record.id,sourceScanDigest:record.sourceScanDigest,
                      x:object.transform[12],y:object.transform[13]-object.dimensions[1]/2,z:object.transform[14],
                      heading:HomeRoomPose.normalizedHeading(atan2(object.transform[2],object.transform[0])*180/Double.pi),scale:scale,
                      shapeCorrection:record.importOrientation?.correction)
        return next.isValid ? next : nil
    }
}
struct FurniturePlacementDraft {
    let initial:FurniturePlacement
    private(set) var value:FurniturePlacement
    private var undoStack:[FurniturePlacement]=[]
    private var redoStack:[FurniturePlacement]=[]
    init(_ placement:FurniturePlacement) { initial=placement;value=placement }
    var hasChanges:Bool { value != initial }
    var canUndo:Bool { !undoStack.isEmpty }
    var canRedo:Bool { !redoStack.isEmpty }
    mutating func set(_ next:FurniturePlacement) {
        guard next.isValid,next.objectID == initial.objectID,next.modelID == initial.modelID,next.sourceScanDigest == initial.sourceScanDigest,next != value else { return }
        undoStack.append(value);value=next;redoStack=[]
    }
    mutating func undo() { guard let next=undoStack.popLast() else { return };redoStack.append(value);value=next }
    mutating func redo() { guard let next=redoStack.popLast() else { return };undoStack.append(value);value=next }
}
struct FurnitureRenderItem:Equatable {
    let record:FurnitureModelRecord
    let placement:FurniturePlacement
    let url:URL
    var addedObject:SceneObject?=nil
    static func items(room:HomeRoomRecord,document:SceneDocument,directory:URL)->[Self] {
        (room.furniturePlacements ?? []).compactMap { placement in
            guard let model=room.furnitureModels?.first(where: { $0.id == placement.modelID }),room.matches(model:model,in:document),placement.isValid,
                  placement.objectID == model.objectID,placement.sourceScanDigest == model.sourceScanDigest else { return nil }
            let added=room.addedObjects?.first { $0.id == model.objectID && $0.sourceScanDigest == document.assets?.scan }?.object
            return Self(record:model,placement:placement,url:directory.appendingPathComponent("furniture").appendingPathComponent(model.filename),addedObject:added)
        }
    }
}
extension WholeHomeStore {
    func furnitureItems(for scene:SceneDocument)->[FurnitureRenderItem] {
        guard let room=document.rooms.first(where: { $0.sceneID == scene.id }) else { return [] }
        return FurnitureRenderItem.items(room:room,document:scene,directory:directory)
    }
    @discardableResult func saveFurniturePlacement(_ placement:FurniturePlacement?,objectID:UUID,roomID:UUID,expectedRevision:Int)->Bool {
        do {
            guard document.revision == expectedRevision,let index=document.rooms.firstIndex(where: { $0.id == roomID }) else { throw ScenePackage.Failure.changed }
            var next=document
            if let placement {
                guard placement.objectID == objectID,placement.isValid,let model=document.rooms[index].furnitureModels?.first(where: { $0.id == placement.modelID }) else { throw ScenePackage.Failure.invalid }
                let room=SceneStore(directory:roomDirectory(document.rooms[index]))
                guard room.error == nil,document.rooms[index].matches(model:model,in:room.document),model.sourceScanDigest == placement.sourceScanDigest,
                      try SceneAssetDigests.hash(room.directory.appendingPathComponent(room.document.modelFile+".json")) == placement.sourceScanDigest else { throw ScenePackage.Failure.changed }
                try FurnitureModelFiles.validate(furnitureURL(model),digest:model.digest)
            }
            var placements=next.rooms[index].furniturePlacements ?? []
            placements.removeAll { $0.objectID == objectID };if let placement { placements.append(placement) }
            next.rooms[index].furniturePlacements=placements.isEmpty ? nil : placements
            return commit(next)
        } catch { self.error="家具摆放未保存：\(error.localizedDescription)；原摆放保留";return false }
    }
}

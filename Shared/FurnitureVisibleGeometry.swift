import Foundation
import simd

/// Transient display bounds, measured after cleanup/correction in the placement wrapper's axes.
/// Excludes overall scale/heading; contains the offset from the original, unchanged pivot.
struct FurnitureVisibleGeometry:Equatable {
    let modelID:UUID
    let digest:String
    let placement:FurniturePlacement
    let localBounds:FurnitureModelBounds
    let uncleanedBounds:FurnitureModelBounds
    var isValid:Bool { placement.isValid && localBounds.isValid && uncleanedBounds.isValid && SceneObjectCatalog.isDigest(digest) }
    func matches(record:FurnitureModelRecord,placement:FurniturePlacement)->Bool {
        isValid && record.isValid && modelID == record.id && digest == record.digest && self.placement == placement
        && placement.modelID == record.id && placement.objectID == record.objectID && placement.sourceScanDigest == record.sourceScanDigest
    }
    var dimensions:[Double] { localBounds.size.map { $0*placement.scale } }
    var bottomCenter:SIMD3<Double> { [(localBounds.min[0]+localBounds.max[0])/2,localBounds.min[1],(localBounds.min[2]+localBounds.max[2])/2] }
    var worldCenter:SIMD3<Double> {
        let center=SIMD3<Double>((0..<3).map { (localBounds.min[$0]+localBounds.max[$0])/2 })
        let rotation=simd_quatd(angle:-placement.heading * .pi/180,axis:[0,1,0])
        return SIMD3(placement.x,placement.y,placement.z)+rotation.act(center*placement.scale)
    }
}

extension FurniturePlacement {
    /// Explicitly fit visible bounds, while retaining cleanup, correction, identity and source.
    /// The source object's dimensions are scan estimates; this is not a physical measurement.
    func fittingVisibleGeometry(_ geometry:FurnitureVisibleGeometry,record:FurnitureModelRecord,to object:SceneObject)->Self? {
        guard geometry.matches(record:record,placement:self),object.isValid,object.kind == .furniture,object.id == objectID,
              object.dimensions.allSatisfy({ $0>0.001 }) else { return nil }
        let scale=zip(object.dimensions,geometry.localBounds.size).map { $0.0/$0.1 }.min()!
        guard scale.isFinite,geometry.uncleanedBounds.size.allSatisfy({ $0*scale <= 1000 && $0*scale>0.00001 }) else { return nil }
        var next=self
        next.scale=scale
        next.heading=HomeRoomPose.normalizedHeading(atan2(object.transform[2],object.transform[0])*180/Double.pi)
        let rotation=simd_quatd(angle:-next.heading * .pi/180,axis:[0,1,0])
        let bottom=SIMD3(object.transform[12],object.transform[13]-object.dimensions[1]/2,object.transform[14])
        let position=bottom-rotation.act(geometry.bottomCenter*scale)
        next.x=position.x;next.y=position.y;next.z=position.z
        return next.isValid ? next : nil
    }
}

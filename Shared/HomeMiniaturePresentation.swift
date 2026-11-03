import Foundation
import simd

/// Pick an orbit view from source geometry, without moving a room or a control marker.
enum HomeMiniaturePresentation {
    static func preferredYaw(layout:HomeFloorPlan,displayCatalog:SceneObjectCatalog,pose:ViewerCameraPose)->Double {
        guard pose.isValid,layout.rooms.flatMap(\.sourceObjects).count<=512 else { return pose.yaw }
        let furniture=displayCatalog.objects.filter{$0.kind == .furniture}.compactMap(ScanPhotoProjection.Box.init)
        guard !furniture.isEmpty else { return pose.yaw }
        let inner=layout.rooms.flatMap(\.internalWalls)
        let openings=layout.rooms.flatMap(\.sourceObjects).filter{[.door,.window,.opening].contains($0.kind)}.compactMap(ScanPhotoProjection.Box.init)
        let outer=displayCatalog.objects.filter{$0.kind == .wall}.map { item -> SceneObject in
            var transform=item.transform
            for row in 0..<3 { transform[12+row] += transform[4+row]*item.dimensions[1]/2 }
            return .init(id:item.id,kind:.wall,category:"wall",dimensions:item.dimensions,transform:transform)
        }
        let vertices=layout.rooms.flatMap{room in room.plan.vertices.map{point in SIMD3(point.x,HomeDesignGeometry.floorElevation(room) ?? 0,point.z)}}
        let low=vertices.reduce(SIMD3<Double>(repeating:.infinity),simd_min),high=vertices.reduce(SIMD3<Double>(repeating:-.infinity),simd_max)
        let bounds=ViewerFrameBounds(min:low-SIMD3(0,0.08,0),max:high+SIMD3(0,layout.rooms.map(\.height).max() ?? 3,0))
        let diagonal=max(1,simd_length(bounds.max-bounds.min))
        let windowAnchors=layout.rooms.flatMap{HomeWindowDetails.anchors(room:$0)}
        let weights:[String:Double] = ["bed":4.0,"sofa":3.0,"chair":2.0,"table":2.0]
        var best=pose.yaw,bestScore = -Double.infinity
        for i in 0..<8 {
            let yaw=pose.yaw+Double(i)*Double.pi/4,c=pose.center,d=pose.distance
            let camera=SIMD3(c[0]+sin(yaw)*cos(pose.pitch)*d,c[1]+sin(pose.pitch)*d,c[2]+cos(yaw)*cos(pose.pitch)*d)
            let hidden=SceneCutawayGeometry.hiddenObjects(catalog:displayCatalog,camera:[camera.x,camera.y,camera.z])
            let boxes=(outer.filter{!hidden.contains($0.id)}+inner).compactMap(ScanPhotoProjection.Box.init)+furniture
            var score=0.0
            for target in furniture {
                let points=target.samples(toward:camera,surfaceGridSide:5)
                guard !points.isEmpty else { continue }
                let stride=max(1,points.count/16),samples=points.enumerated().filter{$0.offset%stride==0}.map(\.element)
                let visible=samples.filter{!ScanPhotoProjection.occluded(from:camera,to:$0,target:target.object.id,boxes:boxes,openings:openings)}.count
                let weight:Double=weights[target.object.category] ?? 1.0
                score += weight*Double(visible)/Double(samples.count)
            }
            // Keep visible window detail and avoid a view with excessive framing whitespace.
            for window in windowAnchors where !hidden.contains(window.id) {
                guard let sign=window.inwardSign else { continue }
                let t=window.transform,delta=camera-SIMD3(t[12],t[13],t[14])
                let normal=SIMD3(t[8]*sign,0,t[10]*sign)
                score += 0.3*min(2,window.width*window.height)*max(0,simd_dot(simd_normalize(delta),normal))
            }
            if let fitted=try? ViewerFraming.pose(bounds:bounds,width:1.8,height:1,yaw:yaw,pitch:pose.pitch) {
                score -= 2*fitted.distance/diagonal
            }
            // Prefer the original angle when views are effectively equivalent.
            score -= Double(i)*0.0001
            if score>bestScore { best=yaw;bestScore=score }
        }
        return best
    }
}

import Foundation
import simd

/// Accepted edges can merge several RoomPlan walls and have new identifiers.
/// Transfer only the overlapping, collinear source paint; never tint a whole edge
/// with the colour of a short return or of a neighbouring room.
enum HomeWallAppearance {
    struct Span:Codable {
        let roomID:UUID,wallID:UUID
        let sourceWallIDs:[UUID]
        let start:Double,end:Double
        let hex:String
    }
    static func spans(room:HomeFloorRoom,wallID:UUID,colors:[UUID:ScanObjectColorEstimate])->[Span] {
        guard let (a,b)=room.plan.edge(wallID) else { return [] }
        let length=hypot(b.x-a.x,b.z-a.z)
        guard length>0.001 else { return [] }
        let axis=SIMD2((b.x-a.x)/length,(b.z-a.z)/length),origin=SIMD2(a.x,a.z)
        struct Match { let id:UUID,lo:Double,hi:Double,hex:String }
        var matches=[Match]()
        for wall in room.sourceObjects where wall.kind == .wall {
            guard let color=colors[wall.id],color.source == .direct,FurnitureSurfaceColor(hex:color.hex).isValid else { continue }
            let (p,q)=HomeFloorRoom.segment(wall),pp=SIMD2(p.x,p.z)-origin,qq=SIMD2(q.x,q.z)-origin
            let direction=qq-pp,sourceLength=simd_length(direction)
            guard sourceLength>0.001,abs(simd_dot(direction/sourceLength,axis))>0.995,
                  abs(pp.x*axis.y-pp.y*axis.x)<0.08,abs(qq.x*axis.y-qq.y*axis.x)<0.08 else { continue }
            let u=simd_dot(pp,axis),v=simd_dot(qq,axis),lo=max(0,min(u,v)),hi=min(length,max(u,v))
            if hi-lo>0.02 { matches.append(.init(id:wall.id,lo:lo,hi:hi,hex:color.hex)) }
        }
        let cuts=Set([0.0,length]+matches.flatMap{[$0.lo,$0.hi]}).sorted()
        var result=[Span]()
        for (lo,hi) in zip(cuts,cuts.dropFirst()) where hi-lo>0.00001 {
            let middle=(lo+hi)/2,covering=matches.filter{$0.lo<=middle && $0.hi>=middle}
            guard let hex=covering.first?.hex,covering.allSatisfy({$0.hex==hex}) else { continue }
            result.append(.init(roomID:room.id,wallID:wallID,sourceWallIDs:covering.map(\.id).sorted{$0.uuidString<$1.uuidString},start:lo-length/2,end:hi-length/2,hex:hex))
        }
        return result
    }
}

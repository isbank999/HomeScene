import Foundation
import simd

struct FurnitureGroupMember {
    let pose:FurniturePlacement
    let footprint:FurniturePlanFootprint
    var center:SIMD2<Double> { footprint.center(pose) }
    var bounds:FurnitureGroupBounds {
        let points=footprint.corners(pose)
        return .init(minX:points.map(\.x).min()!,maxX:points.map(\.x).max()!,minZ:points.map(\.y).min()!,maxZ:points.map(\.y).max()!)
    }
}
struct FurnitureGroupBounds:Equatable {
    let minX:Double
    let maxX:Double
    let minZ:Double
    let maxZ:Double
    var center:SIMD2<Double> { [(minX+maxX)/2,(minZ+maxZ)/2] }
    func minimum(_ axis:FurnitureGroupAxis)->Double { axis == .x ? minX:minZ }
    func maximum(_ axis:FurnitureGroupAxis)->Double { axis == .x ? maxX:maxZ }
    func size(_ axis:FurnitureGroupAxis)->Double { maximum(axis)-minimum(axis) }
    var isValid:Bool { [minX,maxX,minZ,maxZ].allSatisfy(\.isFinite) && maxX>minX && maxZ>minZ }
}
enum FurnitureGroupAxis:String,CaseIterable { case x,z }
enum FurnitureGroupAlignment:String,CaseIterable {
    case minX,centerX,maxX,minZ,centerZ,maxZ
    var title:String { switch self { case .minX:return "左边对齐";case .centerX:return "X中心对齐";case .maxX:return "右边对齐";case .minZ:return "上边对齐";case .centerZ:return "Z中心对齐";case .maxZ:return "下边对齐" } }
    var axis:FurnitureGroupAxis { [.minX,.centerX,.maxX].contains(self) ? .x:.z }
    func value(_ bounds:FurnitureGroupBounds)->Double {
        switch self { case .minX:return bounds.minX;case .centerX:return bounds.center.x;case .maxX:return bounds.maxX;case .minZ:return bounds.minZ;case .centerZ:return bounds.center.y;case .maxZ:return bounds.maxZ }
    }
}
/// Ephemeral selection, not a persisted furniture group. All distances use visible world bounds.
struct FurnitureGroupLayout {
    let members:[FurnitureGroupMember]
    init(placements:[FurniturePlacement],selected:Set<UUID>,footprints:[UUID:FurniturePlanFootprint])throws {
        guard !selected.isEmpty,selected.count<=100,Set(placements.map(\.objectID)).count==placements.count,
              selected.isSubset(of:Set(placements.map(\.objectID))) else { throw Failure.selection }
        var values:[FurnitureGroupMember]=[]
        for pose in placements where selected.contains(pose.objectID) {
            guard pose.isValid,let footprint=footprints[pose.objectID],footprint.bounds.isValid else { throw Failure.geometry }
            let item=FurnitureGroupMember(pose:pose,footprint:footprint)
            guard item.bounds.isValid else { throw Failure.geometry };values.append(item)
        };members=values
    }
    var bounds:FurnitureGroupBounds {
        .init(minX:members.map { $0.bounds.minX }.min()!,maxX:members.map { $0.bounds.maxX }.max()!,minZ:members.map { $0.bounds.minZ }.min()!,maxZ:members.map { $0.bounds.maxZ }.max()!)
    }
    private func result(_ values:[FurniturePlacement])throws->[FurniturePlacement] {
        guard values.count==members.count,zip(values,members).allSatisfy({ FurnitureQuickLayoutDraft.isPoseOnly($0.0,from:$0.1.pose) }) else { throw Failure.range }
        return values
    }
    func translated(dx:Double,dz:Double)throws->[FurniturePlacement] {
        guard dx.isFinite,dz.isFinite else { throw Failure.range }
        return try result(members.map { var next=$0.pose;next.x += dx;next.z += dz;return next })
    }
    /// Rotate centers and headings about the selection's visible bounding-box center.
    func rotated(degrees:Double)throws->[FurniturePlacement] {
        guard degrees.isFinite,abs(degrees)<=3600 else { throw Failure.range }
        let normalized=HomeRoomPose.normalizedHeading(degrees)
        if normalized==0 { return members.map(\.pose) }
        let angle=normalized*Double.pi/180,c=cos(angle),s=sin(angle),pivot=bounds.center
        var values:[FurniturePlacement]=[]
        for item in members {
            let delta=item.center-pivot,target=pivot+SIMD2(c*delta.x-s*delta.y,s*delta.x+c*delta.y)
            guard var next=item.footprint.rotated(item.pose,to:item.pose.heading+degrees) else { throw Failure.range }
            next.x += target.x-item.center.x;next.z += target.y-item.center.y;values.append(next)
        };return try result(values)
    }
    func aligned(_ alignment:FurnitureGroupAlignment,anchor:UUID)throws->[FurniturePlacement] {
        guard members.count>=2,let fixed=members.first(where:{ $0.pose.objectID==anchor }) else { throw Failure.selection }
        let target=alignment.value(fixed.bounds)
        return try result(members.map { item in
            var next=item.pose
            if item.pose.objectID != anchor { let delta=target-alignment.value(item.bounds);if alignment.axis == .x { next.x += delta } else { next.z += delta } }
            return next
        })
    }
    private func ordered(_ axis:FurnitureGroupAxis)->[FurnitureGroupMember] {
        members.sorted { a,b in
            let x=axis == .x ? a.center.x:a.center.y,y=axis == .x ? b.center.x:b.center.y
            return x==y ? a.pose.objectID.uuidString<b.pose.objectID.uuidString:x<y
        }
    }
    /// Retain the two endpoint objects (ordered by visible center), move only the middle objects.
    func equalGaps(axis:FurnitureGroupAxis)throws->[FurniturePlacement] {
        guard members.count>=3 else { throw Failure.selection };let sorted=ordered(axis),first=sorted.first!,last=sorted.last!
        let middle=sorted.dropFirst().dropLast(),available=last.bounds.minimum(axis)-first.bounds.maximum(axis)-middle.reduce(0.0) { $0+$1.bounds.size(axis) }
        guard available >= -1e-9 else { throw Failure.noSpace }
        let gap=max(0,available)/Double(sorted.count-1);var cursor=first.bounds.maximum(axis),updates:[UUID:FurniturePlacement]=[:]
        for item in middle {
            let delta=cursor+gap-item.bounds.minimum(axis);var next=item.pose
            if axis == .x { next.x += delta } else { next.z += delta };updates[next.objectID]=next
            cursor += gap+item.bounds.size(axis)
        };return try result(members.map { updates[$0.pose.objectID] ?? $0.pose })
    }
    /// Keep the anchor fixed. Sort all remaining objects by their present center and pack toward +axis.
    func arranged(axis:FurnitureGroupAxis,gap:Double,anchor:UUID)throws->[FurniturePlacement] {
        guard members.count>=2,let first=members.first(where:{ $0.pose.objectID==anchor }) else { throw Failure.selection }
        guard gap.isFinite,(0...5).contains(gap) else { throw Failure.gap }
        var cursor=first.bounds.maximum(axis),updates:[UUID:FurniturePlacement]=[:]
        for item in ordered(axis) where item.pose.objectID != anchor {
            let delta=cursor+gap-item.bounds.minimum(axis);var next=item.pose
            if axis == .x { next.x += delta } else { next.z += delta };updates[next.objectID]=next
            cursor += gap+item.bounds.size(axis)
        };return try result(members.map { updates[$0.pose.objectID] ?? $0.pose })
    }
    enum Failure:LocalizedError {
        case selection,geometry,range,noSpace,gap
        var errorDescription:String? {
            switch self {
            case .selection:return "请选择当前已摆放家具；对齐／顺排至少2件，等间距至少3件，并选择基准家具。"
            case .geometry:return "模型实际外框尚未就绪，请等三维预览完成后再调整。"
            case .range:return "这次整体调整超出有效坐标或角度范围，整组保持原位。"
            case .noSpace:return "两端之间放不下这些家具，请先移开两端，或用指定间距顺排。"
            case .gap:return "请填写0–5米的有限间距。"
            }
        }
    }
}

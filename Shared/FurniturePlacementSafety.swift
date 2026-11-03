import Foundation
import simd

/// Conservative world-space boxes/convex footprints, not a mesh collision detector.
/// Coordinates are metres; polygon components are X and Z, in either winding.
struct FurnitureSafetyVolume {
    enum Kind { case furniture,wall,doorway }
    let id:UUID
    let title:String
    let kind:Kind
    let polygon:[SIMD2<Double>]
    let minY:Double
    let maxY:Double
}

struct FurnitureSafetyContext {
    let boundary:[SIMD2<Double>]?
    let obstacles:[FurnitureSafetyVolume]
    let notes:[String]
    /// An adapter sets this false if actual model bounds or blockers could not be read.
    var canSuggest:Bool = true
}

struct FurnitureSafetyIssue:Identifiable {
    enum Kind:String { case overlap,wall,doorway,outside,invalid }
    let objectID:UUID
    let otherID:UUID?
    let kind:Kind
    let message:String
    var id:String { objectID.uuidString+":"+(otherID?.uuidString ?? "room")+":"+kind.rawValue }
}

enum FurniturePlacementSafety {
    enum Failure:LocalizedError {
        case invalidInput,missingBoundary,incompleteGeometry,internalConflict,noSpace,workLimit
        var errorDescription:String? {
            switch self {
            case .invalidInput:return "家具外框、坐标或检查参数无效，未调整位置。"
            case .missingBoundary:return "需要有效的闭合房间轮廓才能建议空位；请先检查房间结构。"
            case .incompleteGeometry:return "部分实际模型外框或房间障碍尚未就绪，暂不能建议空位。"
            case .internalConflict:return "所选家具之间已重叠或间距不足；整体平移无法解决，请先分别调整。"
            case .noSpace:return "周围采样范围内没有找到符合间距的空位；可减小预留间隙、减少选择或手动调整。"
            case .workLimit:return "本次检查量过大，未调整位置；请减少所选家具或缩小搜索范围。"
            }
        }
    }

    private static let epsilon=1e-8
    private static let coordinateLimit=10_000.0
    private static let maximumMoving=100
    private static let maximumObstacles=1_024
    private static let maximumCandidates=130_000
    private struct Budget {
        var remaining=8_000_000
        mutating func spend(_ amount:Int=1)throws {
            remaining -= amount
            guard remaining>=0 else { throw Failure.workLimit }
            if remaining & 255 == 0 { try Task.checkCancellation() }
        }
    }
    private struct Shape {
        let volume:FurnitureSafetyVolume
        let min:SIMD2<Double>
        let max:SIMD2<Double>
        let axes:[SIMD2<Double>]
        init?(_ volume:FurnitureSafetyVolume) {
            let points=volume.polygon
            guard (3...32).contains(points.count),FurniturePlacementSafety.validCoordinates(points),
                  volume.minY.isFinite,volume.maxY.isFinite,
                  abs(volume.minY)<=coordinateLimit,abs(volume.maxY)<=coordinateLimit,
                  volume.maxY-volume.minY>epsilon else { return nil }
            let signedArea=FurniturePlacementSafety.area(points)
            guard abs(signedArea)>epsilon else { return nil }
            let sign=signedArea>0 ? 1.0 : -1.0
            var directions:[SIMD2<Double>]=[]
            for i in points.indices {
                let a=points[i],edge=points[(i+1)%points.count]-a,length=simd_length(edge)
                guard length>epsilon else { return nil }
                for j in points.indices where j>i { guard simd_distance(points[i],points[j])>epsilon else { return nil } }
                for point in points where FurniturePlacementSafety.cross(edge,point-a)*sign < -epsilon { return nil }
                directions.append(SIMD2(-edge.y,edge.x)/length)
            }
            self.volume=volume
            min=[points.map(\.x).min()!,points.map(\.y).min()!]
            max=[points.map(\.x).max()!,points.map(\.y).max()!]
            axes=directions
        }
        func translated(_ delta:SIMD2<Double>)->Shape? {
            let polygon=volume.polygon.map { $0+delta }
            guard FurniturePlacementSafety.validCoordinates(polygon) else { return nil }
            return .init(volume:.init(id:volume.id,title:volume.title,kind:volume.kind,polygon:polygon,minY:volume.minY,maxY:volume.maxY),min:min+delta,max:max+delta,axes:axes)
        }
        private init(volume:FurnitureSafetyVolume,min:SIMD2<Double>,max:SIMD2<Double>,axes:[SIMD2<Double>]) { self.volume=volume;self.min=min;self.max=max;self.axes=axes }
    }

    /// Reports known intersections even when a missing boundary makes a full check impossible.
    /// Positive clearance is horizontal and only applies to overlapping vertical intervals.
    /// SAT clearance can conservatively flag diagonal gaps larger than the requested distance.
    static func inspect(moving:[FurnitureSafetyVolume],context:FurnitureSafetyContext,clearance:Double=0.05)->[FurnitureSafetyIssue] {
        guard !moving.isEmpty else { return [] }
        var issues:[FurnitureSafetyIssue]=[],seen=Set<String>(),budget=Budget()
        func append(_ objectID:UUID,_ otherID:UUID?=nil,_ kind:FurnitureSafetyIssue.Kind,_ message:String) {
            let issue=FurnitureSafetyIssue(objectID:objectID,otherID:otherID,kind:kind,message:message)
            if seen.insert(issue.id).inserted { issues.append(issue) }
        }
        guard moving.count<=maximumMoving,context.obstacles.count<=maximumObstacles,validClearance(clearance) else {
            for value in moving.prefix(maximumMoving) { append(value.id,nil,.invalid,"检查数量或间距超出支持范围。") }
            return issues
        }
        let hasBoundary=context.boundary.map(validBoundary) ?? false
        let duplicateIDs=Set(Dictionary(grouping:moving,by: { $0.id }).filter { $0.value.count>1 }.keys)
        var shapes:[Shape]=[]
        for value in moving.sorted(by: { $0.id.uuidString<$1.id.uuidString }) {
            if !hasBoundary { append(value.id,nil,.invalid,"缺少有效闭合轮廓，暂不能核对是否超出房间；仍检查已知障碍。") }
            if !context.canSuggest { append(value.id,nil,.invalid,"部分模型外框或障碍未就绪，检查结果可能不完整。") }
            guard !duplicateIDs.contains(value.id),let shape=Shape(value) else { append(value.id,nil,.invalid,"家具外框或坐标无效，无法完整检查。");continue }
            shapes.append(shape)
        }
        let movingIDs=Set(moving.map(\.id)),obstacles=context.obstacles.filter { !movingIDs.contains($0.id) }
        let blockers=obstacles.compactMap(Shape.init)
        if blockers.count != obstacles.count {
            for shape in shapes { append(shape.volume.id,nil,.invalid,"部分障碍外框无效，检查结果可能不完整。") }
        }
        do {
            for i in shapes.indices {
                let shape=shapes[i]
                if hasBoundary,let boundary=context.boundary,try !contained(shape.volume.polygon,in:boundary,clearance:clearance,budget:&budget) {
                    append(shape.volume.id,nil,.outside,"\(shape.volume.title)的外框超出房间，或距边界不足。")
                }
                for j in shapes.indices where j>i {
                    if try overlaps(shape,shapes[j],clearance:clearance,budget:&budget) {
                        append(shape.volume.id,shapes[j].volume.id,.overlap,"\(shape.volume.title)与所选的\(shapes[j].volume.title)外框重叠或间距不足。")
                    }
                }
                for blocker in blockers where try overlaps(shape,blocker,clearance:clearance,budget:&budget) {
                    let kind:FurnitureSafetyIssue.Kind
                    switch blocker.volume.kind { case .furniture:kind = .overlap;case .wall:kind = .wall;case .doorway:kind = .doorway }
                    append(shape.volume.id,blocker.volume.id,kind,"\(shape.volume.title)与\(blocker.volume.title)外框重叠或间距不足。")
                }
            }
        } catch {
            for shape in shapes { append(shape.volume.id,nil,.invalid,"检查未能完整完成，请减少选择后重试。") }
        }
        return issues
    }

    /// The closest valid point on a deterministic square sampling grid inside the radius.
    /// Returns a translation only: caller previews/applies it as one undoable operation.
    /// It never changes height, heading, geometry, appearance or relative group positions.
    static func suggest(moving:[FurnitureSafetyVolume],context:FurnitureSafetyContext,clearance:Double=0.05,maxDistance:Double=3,step:Double=0.1)throws->SIMD2<Double> {
        try Task.checkCancellation()
        guard !moving.isEmpty,moving.count<=maximumMoving,context.obstacles.count<=maximumObstacles,
              Set(moving.map(\.id)).count==moving.count,validClearance(clearance),
              maxDistance.isFinite,(0...10).contains(maxDistance),step.isFinite,(0.05...1).contains(step) else { throw Failure.invalidInput }
        guard let boundary=context.boundary,validBoundary(boundary) else { throw Failure.missingBoundary }
        guard context.canSuggest else { throw Failure.incompleteGeometry }
        var shapes:[Shape]=[],blockers:[Shape]=[]
        let movingIDs=Set(moving.map(\.id))
        for value in moving { try Task.checkCancellation();guard let shape=Shape(value) else { throw Failure.invalidInput };shapes.append(shape) }
        let others=context.obstacles.filter { !movingIDs.contains($0.id) }
        for value in others { try Task.checkCancellation();guard let shape=Shape(value) else { throw Failure.invalidInput };blockers.append(shape) }
        guard shapes.count==moving.count,blockers.count==others.count else { throw Failure.invalidInput }
        var budget=Budget()
        for i in shapes.indices {
            for j in shapes.indices where j>i {
                if try overlaps(shapes[i],shapes[j],clearance:clearance,budget:&budget) { throw Failure.internalConflict }
            }
        }
        let extent=Int(floor(maxDistance/step+epsilon))
        var candidates:[(x:Int,z:Int,distance:Int)]=[]
        for x in -extent...extent {
            try Task.checkCancellation()
            for z in -extent...extent where Double(x*x+z*z)*step*step<=maxDistance*maxDistance+epsilon {
                candidates.append((x,z,x*x+z*z))
                guard candidates.count<=maximumCandidates else { throw Failure.workLimit }
            }
        }
        candidates.sort { a,b in a.distance == b.distance ? (a.x == b.x ? a.z<b.z : a.x<b.x) : a.distance<b.distance }
        for (index,candidate) in candidates.enumerated() {
            if index & 31 == 0 { try Task.checkCancellation() }
            let delta=SIMD2(Double(candidate.x)*step,Double(candidate.z)*step)
            var accepted=true
            for shape in shapes {
                try budget.spend()
                guard let translated=shape.translated(delta),try contained(translated.volume.polygon,in:boundary,clearance:clearance,budget:&budget) else { accepted=false;break }
                for blocker in blockers {
                    if try overlaps(translated,blocker,clearance:clearance,budget:&budget) { accepted=false;break }
                }
                if !accepted { break }
            }
            if accepted { return delta }
        }
        throw Failure.noSpace
    }

    private static func validClearance(_ value:Double)->Bool { value.isFinite && (0...1).contains(value) }
    private static func validCoordinates(_ points:[SIMD2<Double>])->Bool { points.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x)<=coordinateLimit && abs($0.y)<=coordinateLimit } }
    private static func cross(_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Double { a.x*b.y-a.y*b.x }
    private static func area(_ points:[SIMD2<Double>])->Double { points.indices.reduce(0) { $0+cross(points[$1],points[($1+1)%points.count]) }/2 }
    private static func onSegment(_ point:SIMD2<Double>,_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Bool {
        abs(cross(b-a,point-a))<=epsilon && simd_dot(point-a,point-b)<=epsilon
    }
    private static func segmentsMeet(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,_ d:SIMD2<Double>)->Bool {
        let ab=b-a,cd=d-c,x=cross(ab,c-a),y=cross(ab,d-a),u=cross(cd,a-c),v=cross(cd,b-c)
        if ((x>epsilon && y < -epsilon)||(x < -epsilon && y>epsilon)) && ((u>epsilon && v < -epsilon)||(u < -epsilon && v>epsilon)) { return true }
        return onSegment(c,a,b)||onSegment(d,a,b)||onSegment(a,c,d)||onSegment(b,c,d)
    }
    private static func validBoundary(_ points:[SIMD2<Double>])->Bool {
        guard (3...256).contains(points.count),validCoordinates(points),abs(area(points))>epsilon else { return false }
        for i in points.indices {
            let next=(i+1)%points.count
            guard simd_distance(points[i],points[next])>epsilon else { return false }
            for j in points.indices where j>i && j != next && (j+1)%points.count != i {
                if segmentsMeet(points[i],points[next],points[j],points[(j+1)%points.count]) { return false }
            }
        }
        return true
    }
    private static func pointInside(_ point:SIMD2<Double>,_ polygon:[SIMD2<Double>])->Bool {
        var inside=false
        for i in polygon.indices {
            let a=polygon[i],b=polygon[(i+1)%polygon.count]
            if onSegment(point,a,b) { return true }
            if (a.y>point.y) != (b.y>point.y),point.x<(b.x-a.x)*(point.y-a.y)/(b.y-a.y)+a.x { inside.toggle() }
        }
        return inside
    }
    private static func pointDistance(_ p:SIMD2<Double>,_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Double {
        let edge=b-a,t=max(0,min(1,simd_dot(p-a,edge)/simd_length_squared(edge)))
        return simd_distance(p,a+edge*t)
    }
    private static func segmentDistance(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,_ d:SIMD2<Double>)->Double {
        if segmentsMeet(a,b,c,d) { return 0 }
        return min(pointDistance(a,c,d),pointDistance(b,c,d),pointDistance(c,a,b),pointDistance(d,a,b))
    }
    /// Split each footprint edge at room-edge intersections, then test every interval.
    /// Testing only vertices misses an edge that crosses a concave notch in the room.
    private static func contained(_ points:[SIMD2<Double>],in boundary:[SIMD2<Double>],clearance:Double,budget:inout Budget)throws->Bool {
        for point in points {
            try budget.spend(boundary.count)
            if !pointInside(point,boundary) { return false }
        }
        for i in points.indices {
            let a=points[i],b=points[(i+1)%points.count],edge=b-a
            var cuts:[Double]=[0,1]
            for j in boundary.indices {
                try budget.spend()
                let c=boundary[j],d=boundary[(j+1)%boundary.count],other=d-c,denominator=cross(edge,other)
                if clearance>0,segmentDistance(a,b,c,d)<clearance-epsilon { return false }
                if abs(denominator)>epsilon {
                    let t=cross(c-a,other)/denominator,u=cross(c-a,edge)/denominator
                    if t>=0,t<=1,u>=0,u<=1 { cuts.append(t) }
                } else if abs(cross(edge,c-a))<=epsilon {
                    for endpoint in [c,d] {
                        let t=simd_dot(endpoint-a,edge)/simd_length_squared(edge)
                        if t>0,t<1 { cuts.append(t) }
                    }
                }
            }
            cuts.sort()
            for index in 1..<cuts.count where cuts[index]-cuts[index-1]>epsilon {
                try budget.spend(boundary.count)
                if !pointInside(a+edge*((cuts[index]+cuts[index-1])/2),boundary) { return false }
            }
        }
        return true
    }
    private static func overlaps(_ a:Shape,_ b:Shape,clearance:Double,budget:inout Budget)throws->Bool {
        try budget.spend()
        guard min(a.volume.maxY,b.volume.maxY)-max(a.volume.minY,b.volume.minY)>epsilon else { return false }
        if b.min.x-a.max.x>=clearance-epsilon || a.min.x-b.max.x>=clearance-epsilon || b.min.y-a.max.y>=clearance-epsilon || a.min.y-b.max.y>=clearance-epsilon { return false }
        for axis in a.axes+b.axes {
            try budget.spend(a.volume.polygon.count+b.volume.polygon.count)
            let aa=a.volume.polygon.map { simd_dot($0,axis) },bb=b.volume.polygon.map { simd_dot($0,axis) }
            if bb.min()!-aa.max()!>=clearance-epsilon || aa.min()!-bb.max()!>=clearance-epsilon { return false }
        }
        return true
    }
}

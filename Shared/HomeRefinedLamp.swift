import Foundation
import simd

struct HomeRefinedLamp:Codable,Equatable,Identifiable {
    enum Kind:String,Codable,CaseIterable {
        case ceiling,pendant,table,strip
        var title:String { switch self { case .ceiling:return "吸顶灯";case .pendant:return "吊灯";case .table:return "台灯";case .strip:return "灯带" } }
    }
    let id:UUID
    let roomID:UUID
    let contextID:String
    let control:ControlID
    let name:String
    let kind:Kind
    let position:[Double]
    let circuitConfirmed:Bool
    var stripPath:[[Double]]?=nil
    var stripLevel:StripLevel?=nil
    enum StripLevel:String,Codable,CaseIterable {
        case ceiling,cabinet,skirting
        var title:String { switch self { case .ceiling:return "天花灯槽";case .cabinet:return "柜边";case .skirting:return "踢脚线" } }
    }
    var path:[[Double]] {
        guard kind == .strip else { return [position] }
        return stripPath ?? [[position[0]-0.35,position[1],position[2]],[position[0]+0.35,position[1],position[2]]]
    }
    var complete:Bool { kind != .strip || stripPath?.count != 1 }
    var target:FurnitureLampTarget { .init(objectID:id,modelID:id,control:control,circuitConfirmed:circuitConfirmed) }
    static func valid(_ lamps:[Self],layout:HomeFloorPlan)->Bool {
        lamps.count<=128 && Set(lamps.map(\.id)).count==lamps.count && lamps.allSatisfy { lamp in
            guard UUID(uuidString:lamp.contextID) != nil,!lamp.name.isEmpty,lamp.name.count<=300,
                  lamp.position.count==3,lamp.position.allSatisfy(\.isFinite),
                  let room=layout.rooms.first(where:{$0.id==lamp.roomID}),let floor=HomeDesignGeometry.floorElevation(room),
                  room.plan.contains(x:lamp.position[0],z:lamp.position[2]) else { return false }
            guard lamp.position[1]>=floor+0.1 && lamp.position[1]<=floor+room.height else { return false }
            guard lamp.kind == .strip else { return lamp.stripPath==nil && lamp.stripLevel==nil }
            guard let path=lamp.stripPath else { return true } // Retain legacy short strips unchanged.
            return (2...32).contains(path.count) && path.first==lamp.position && path.allSatisfy { p in
                p.count==3 && p.allSatisfy(\.isFinite) && abs(p[1]-lamp.position[1])<0.001 && room.plan.contains(x:p[0],z:p[2])
            } && zip(path,path.dropFirst()).allSatisfy { a,b in
                let length=hypot(a[0]-b[0],a[2]-b[2])
                return length>=0.08 && length<=30 && segmentInside(a,b,plan:room.plan)
            }
        }
    }
    /// Intersect the actual fixture-height plane so its anchor projects exactly
    /// under the tap. Lifting a floor hit afterwards causes visible parallax.
    static func place(ray:FurnitureLampRay,kind:Kind,layout:HomeFloorPlan,stripLevel:StripLevel = .ceiling)->(UUID,[Double])? {
        guard ray.isValid,ray.direction.y < -0.00001 else { return nil }
        for room in layout.rooms {
            guard let floor=HomeDesignGeometry.floorElevation(room) else { continue }
            let height:Double
            switch kind {
            case .ceiling:height=room.height-0.10
            case .pendant:height=room.height-0.50
            case .table:height=min(0.95,room.height-0.15)
            case .strip:
                switch stripLevel { case .ceiling:height=room.height-0.14;case .cabinet:height=min(0.85,room.height-0.15);case .skirting:height=0.12 }
            }
            let distance=(floor+height-ray.origin.y)/ray.direction.y
            guard distance>0,distance<100 else { continue }
            let point=ray.origin+ray.direction*distance
            guard room.plan.contains(x:point.x,z:point.z) else { continue }
            return (room.id,[point.x,floor+height,point.z])
        };return nil
    }
    private static func segmentInside(_ a:[Double],_ b:[Double],plan:ManualRoomPlan)->Bool {
        let p=SIMD2(a[0],a[2]),r=SIMD2(b[0]-a[0],b[2]-a[2])
        func cross(_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Double { a.x*b.y-a.y*b.x }
        var cuts=[0.0,1.0]
        for i in plan.vertices.indices {
            let a=plan.vertices[i],b=plan.vertices[(i+1)%plan.vertices.count],q=SIMD2(a.x,a.z),s=SIMD2(b.x-a.x,b.z-a.z),den=cross(r,s)
            guard abs(den)>1e-10 else { continue }
            let t=cross(q-p,s)/den,u=cross(q-p,r)/den
            if t>0,t<1,u>=0,u<=1 { cuts.append(t) }
        }
        cuts.sort()
        return zip(cuts,cuts.dropFirst()).allSatisfy { lo,hi in
            if hi-lo<1e-9 { return true };let point=p+r*((lo+hi)/2)
            return plan.contains(x:point.x,z:point.y)
        }
    }
}

struct HomeRefinedLampGuide:Equatable { let lampID:UUID;let floorY:Double }

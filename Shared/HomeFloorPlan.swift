import Foundation

struct HomeOpeningWall:Codable,Equatable {
    let openingID:UUID
    let wallID:UUID
}
struct HomeFloorRoom:Codable,Equatable,Identifiable {
    let id:UUID
    var name:String
    var plan:ManualRoomPlan
    let height:Double
    let sourceObjects:[SceneObject]
    var unplacedOpenings:[SceneObject]=[]
    var internalPassages:[SceneObject]=[]
    /// Original RoomPlan parent links for openings inside the outer contour.
    /// Optional so existing layout bytes/digests remain valid when no links exist.
    var internalOpeningWalls:[HomeOpeningWall]?=nil
    var furniture:[SceneObject] { sourceObjects.filter { $0.kind == .furniture } }
    var internalWalls:[SceneObject] {
        sourceObjects.filter { wall in
            guard wall.kind == .wall else { return false }
            let (a,b)=Self.segment(wall)
            let middle=ManualPlanPoint(x:(a.x+b.x)/2,z:(a.z+b.z)/2)
            guard plan.contains(x:middle.x,z:middle.z),plan.vertices.allSatisfy({ start in
                guard let (p,q)=plan.edge(start.id) else { return true };return Self.distance(middle,p,q)>0.06
            }) else { return false }
            return !plan.vertices.contains { start in
                guard let (p,q)=plan.edge(start.id) else { return false }
                return [a,b].allSatisfy { Self.distance($0,p,q)<0.06 }
            }
        }
    }
    static func segment(_ object:SceneObject)->(ManualPlanPoint,ManualPlanPoint) {
        let t=object.transform,h=object.dimensions[0]/2
        return (.init(id:object.id,x:t[12]-t[0]*h,z:t[14]-t[2]*h),.init(x:t[12]+t[0]*h,z:t[14]+t[2]*h))
    }
    static func distance(_ p:ManualPlanPoint,_ a:ManualPlanPoint,_ b:ManualPlanPoint)->Double {
        let dx=b.x-a.x,dz=b.z-a.z,l=dx*dx+dz*dz
        guard l>0 else { return hypot(p.x-a.x,p.z-a.z) }
        let u=min(1,max(0,((p.x-a.x)*dx+(p.z-a.z)*dz)/l))
        return hypot(p.x-a.x-u*dx,p.z-a.z-u*dz)
    }
}
struct HomeSharedBoundary:Codable,Equatable,Identifiable {
    let aRoom:UUID
    let aWall:UUID
    let bRoom:UUID
    let bWall:UUID
    let reversed:Bool
    var id:String { aRoom.uuidString+aWall.uuidString+bRoom.uuidString+bWall.uuidString }
}
struct HomeFloorPlan:Codable,Equatable {
    var version=1
    var id=UUID()
    let draftID:UUID
    let coordinateSessionID:UUID
    let sourceDigest:String
    var revision=0
    var rooms:[HomeFloorRoom]
    var shared:[HomeSharedBoundary]=[]
    var acceptedAt:Date?
    var manuallyAdjusted=false
    var digest:String { (try? RoomStructureResources.fingerprint(self)).map(HomeStructureDraft.digest) ?? "" }
    static func sourceDigest(_ draft:HomeStructureDraft)throws->String {
        struct Source:Encodable { let id:UUID;let coordinateSessionID:UUID;let rooms:[HomeStructureDraft.Room] }
        return HomeStructureDraft.digest(try RoomStructureResources.fingerprint(Source(id:draft.id,coordinateSessionID:draft.coordinateSessionID,rooms:draft.rooms)))
    }
    func validated()throws->Self {
        guard version==1,(0..<1_000_000).contains(revision),HomeStructureDraft.isDigest(sourceDigest),(1...30).contains(rooms.count),
              Set(rooms.map(\.id)).count==rooms.count,shared.count<=500,Set(shared.map(\.id)).count==shared.count else { throw Failure.invalid }
        for room in rooms {
            let p=room.plan
            guard !room.name.isEmpty,room.name.count<=80,(1...8).contains(room.height),(3...128).contains(p.vertices.count),
                  p.vertices.allSatisfy({ $0.x.isFinite && $0.z.isFinite && abs($0.x)<=500 && abs($0.z)<=500 }),
                  Set(p.vertices.map(\.id)).count==p.vertices.count,abs(p.signedArea)>0.3,p.width<=100,p.depth<=100,
                  p.openings.count<=100,Set(p.openings.map(\.id)).count==p.openings.count,
                  room.sourceObjects.count<=1000,room.sourceObjects.allSatisfy({ $0.isValid && $0.dimensions.allSatisfy { $0<=100 } && $0.transform.allSatisfy { abs($0)<=1000 } }) else { throw Failure.invalid }
            guard room.unplacedOpenings.isEmpty else { throw Failure.opening }
            guard room.internalPassages.count<=100,Set(room.internalPassages.map(\.id)).count==room.internalPassages.count,
                  room.internalPassages.allSatisfy({ passage in [.door,.window,.opening].contains(passage.kind)
                      && room.sourceObjects.contains(passage) && Self.containsOrNearBoundary(x:passage.transform[12],z:passage.transform[14],plan:p) }) else { throw Failure.opening }
            let parents=room.internalOpeningWalls ?? []
            guard parents.count<=100,Set(parents.map(\.openingID)).count==parents.count,parents.allSatisfy({ link in
                room.internalPassages.contains { $0.id==link.openingID } && room.sourceObjects.contains { $0.id==link.wallID && $0.kind == .wall }
            }) else { throw Failure.opening }
            for i in p.vertices.indices {
                let a=p.vertices[i],b=p.vertices[(i+1)%p.vertices.count]
                guard hypot(a.x-b.x,a.z-b.z)>=0.08 else { throw Failure.shortWall }
                for j in p.vertices.indices where j>i && j != (i+1)%p.vertices.count && i != (j+1)%p.vertices.count {
                    if Self.intersects(a,b,p.vertices[j],p.vertices[(j+1)%p.vertices.count]) { throw Failure.crossing }
                }
            }
            _ = try p.triangles()
            for o in p.openings {
                let length=p.length(o.wallID)
                guard length>0,o.position.isFinite,o.width.isFinite,o.height.isFinite,o.sill.isFinite,
                      o.width>0.1,o.height>0.1,o.sill>=0,o.sill+o.height<=room.height+0.2,
                      o.position*length-o.width/2 >= -0.025,o.position*length+o.width/2<=length+0.025 else { throw Failure.opening }
            }
            for (i,a) in p.openings.enumerated() { for b in p.openings.dropFirst(i+1) where a.wallID==b.wallID {
                if abs(a.position-b.position)*p.length(a.wallID)<(a.width+b.width)/2-0.025 && max(a.sill,b.sill)<min(a.sill+a.height,b.sill+b.height)-0.025 { throw Failure.opening }
            } }
        }
        for link in shared {
            guard link.aRoom != link.bRoom,let a=rooms.first(where:{ $0.id==link.aRoom })?.plan.edge(link.aWall),
                  let b=rooms.first(where:{ $0.id==link.bRoom })?.plan.edge(link.bWall),
                  Self.distance(a.0,link.reversed ? b.1:b.0)<0.001,
                  Self.distance(a.1,link.reversed ? b.0:b.1)<0.001 else { throw Failure.shared }
        }
        for i in rooms.indices { for j in rooms.indices where j>i {
            if Self.overlaps(rooms[i].plan,rooms[j].plan) { throw Failure.overlap }
        } }
        return self
    }
    static func distance(_ a:ManualPlanPoint,_ b:ManualPlanPoint)->Double { hypot(a.x-b.x,a.z-b.z) }
    static func containsOrNearBoundary(x:Double,z:Double,plan:ManualRoomPlan)->Bool {
        if plan.contains(x:x,z:z) { return true }
        let point=ManualPlanPoint(x:x,z:z)
        return plan.vertices.contains { a in
            guard let (_,b)=plan.edge(a.id) else { return false };let l=plan.length(a.id)
            guard l>0 else { return false }
            let u=((x-a.x)*(b.x-a.x)+(z-a.z)*(b.z-a.z))/(l*l)
            return (0...1).contains(u) && abs(ManualRoomPlan.orient(a,b,point))/l<=0.03
        }
    }
    static func intersects(_ a:ManualPlanPoint,_ b:ManualPlanPoint,_ c:ManualPlanPoint,_ d:ManualPlanPoint)->Bool {
        func on(_ p:ManualPlanPoint,_ a:ManualPlanPoint,_ b:ManualPlanPoint)->Bool {
            abs(ManualRoomPlan.orient(a,b,p))<1e-8 && p.x>=min(a.x,b.x)-1e-8 && p.x<=max(a.x,b.x)+1e-8 && p.z>=min(a.z,b.z)-1e-8 && p.z<=max(a.z,b.z)+1e-8
        }
        return on(a,c,d) || on(b,c,d) || on(c,a,b) || on(d,a,b)
            || (ManualRoomPlan.orient(a,b,c)*ManualRoomPlan.orient(a,b,d)<0 && ManualRoomPlan.orient(c,d,a)*ManualRoomPlan.orient(c,d,b)<0)
    }
    private static func strictlyInside(_ point:ManualPlanPoint,_ p:ManualRoomPlan)->Bool {
        for i in p.vertices.indices {
            let a=p.vertices[i],b=p.vertices[(i+1)%p.vertices.count],length=hypot(b.x-a.x,b.z-a.z)
            if length>0,abs(ManualRoomPlan.orient(a,b,point))/length<0.002,
               point.x>=min(a.x,b.x)-0.002,point.x<=max(a.x,b.x)+0.002,point.z>=min(a.z,b.z)-0.002,point.z<=max(a.z,b.z)+0.002 { return false }
        }
        return p.contains(x:point.x,z:point.z)
    }
    private static func overlaps(_ a:ManualRoomPlan,_ b:ManualRoomPlan)->Bool {
        if a.vertices.contains(where:{ strictlyInside($0,b) }) || b.vertices.contains(where:{ strictlyInside($0,a) }) { return true }
        // Overlapping parallel rooms may have every vertex on the other's top
        // or bottom boundary. Their inward edge midpoints still reveal overlap.
        func edgeInside(_ p:ManualRoomPlan,_ q:ManualRoomPlan)->Bool {
            p.vertices.indices.contains { i in
                let x=p.vertices[i],y=p.vertices[(i+1)%p.vertices.count]
                return strictlyInside(.init(x:(x.x+y.x)/2,z:(x.z+y.z)/2),q)
            }
        }
        if edgeInside(a,b) || edgeInside(b,a) { return true }
        if let p=a.interiorPoint,strictlyInside(p,b) { return true }
        if let p=b.interiorPoint,strictlyInside(p,a) { return true }
        for i in a.vertices.indices { for j in b.vertices.indices {
            let a0=a.vertices[i],a1=a.vertices[(i+1)%a.vertices.count],b0=b.vertices[j],b1=b.vertices[(j+1)%b.vertices.count]
            // Use the same 2 mm boundary tolerance as strictlyInside. A nearly
            // collinear shared edge can have opposite float signs after merge;
            // an area-product epsilon incorrectly reports that as a crossing.
            func opposite(_ p:ManualPlanPoint,_ q:ManualPlanPoint,_ x:ManualPlanPoint,_ y:ManualPlanPoint)->Bool {
                let length=distance(p,q);guard length>0 else { return false }
                let d0=ManualRoomPlan.orient(p,q,x)/length,d1=ManualRoomPlan.orient(p,q,y)/length
                return (d0 > 0.002 && d1 < -0.002) || (d1 > 0.002 && d0 < -0.002)
            }
            if opposite(a0,a1,b0,b1),opposite(b0,b1,a0,a1) { return true }
        } }
        return false
    }
    enum Failure:LocalizedError {
        case invalid,crossing,shortWall,opening,shared,overlap,source,outline
        var errorDescription:String? {
            switch self {
            case .invalid:return "户型资料不完整或超出范围，请重新核对。"
            case .crossing:return "墙体发生交叉，请调整转角或撤销。"
            case .shortWall:return "两个墙角太近，请拉开一点或撤销。"
            case .opening:return "有门窗超出墙段或相互重叠，请调整位置或宽度。"
            case .shared:return "相邻房间的共用墙未接齐，请重新核对。"
            case .overlap:return "房间轮廓有重叠，请返回核对或补扫。"
            case .source:return "原扫描资料已变化，请重新打开草稿。"
            case .outline:return "这间房尚未形成可核对的完整轮廓，原扫描已保留。请补充扫描。"
            }
        }
    }
}

enum HomeFloorPlanReader {
    static func stableID(_ text:String)->UUID {
        let h=Array(HomeStructureDraft.digest(Data(text.utf8)).prefix(32))
        let parts=[String(h[0..<8]),String(h[8..<12]),String(h[12..<16]),String(h[16..<20]),String(h[20..<32])]
        return UUID(uuidString:parts.joined(separator:"-"))!
    }
    static func room(data:Data,record:HomeStructureDraft.Room)throws->HomeFloorRoom {
        guard HomeStructureDraft.digest(data)==record.digest else { throw HomeFloorPlan.Failure.source }
        return try parsedRoom(data:data,record:record)
    }
    private static func parsedRoom(data:Data,record:HomeStructureDraft.Room)throws->HomeFloorRoom {
        let digest=HomeStructureDraft.digest(data)
        guard let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw HomeFloorPlan.Failure.source }
        let objects=try SceneObjectCatalog.read(data,sceneID:record.id,assets:.init(model:digest,scan:digest)).objects
        guard objects.count<=1000,objects.allSatisfy({ $0.dimensions.allSatisfy { $0<=100 } && $0.transform.allSatisfy { abs($0)<=1000 } }) else { throw HomeFloorPlan.Failure.invalid }
        let walls=objects.filter { $0.kind == .wall },heights=walls.map { $0.dimensions[1] }.sorted()
        guard let height=heights.dropFirst(heights.count/2).first else { throw HomeFloorPlan.Failure.outline }
        var vertices:[ManualPlanPoint]=[]
        if let floor=(raw["floors"] as? [[String:Any]])?.first,
           let corners=floor["polygonCorners"] as? [[Double]],(3...128).contains(corners.count),
           let t=floor["transform"] as? [Double],t.count==16 {
            for (i,c) in corners.enumerated() {
                guard c.count==3,c.allSatisfy(\.isFinite) else { throw HomeFloorPlan.Failure.outline }
                vertices.append(.init(id:stableID(record.id.uuidString+"/floor/\(i)"),x:t[0]*c[0]+t[4]*c[1]+t[8]*c[2]+t[12],z:t[2]*c[0]+t[6]*c[1]+t[10]*c[2]+t[14]))
            }
            if let first=vertices.first,let last=vertices.last,vertices.count>3,HomeFloorPlan.distance(first,last)<0.01 { vertices.removeLast() }
        } else {
            guard (3...128).contains(walls.count) else { throw HomeFloorPlan.Failure.outline }
            let segments=walls.map { w -> (ManualPlanPoint,ManualPlanPoint) in
                let t=w.transform,h=w.dimensions[0]/2
                return (.init(id:w.id,x:t[12]-t[0]*h,z:t[14]-t[2]*h),.init(id:stableID(w.id.uuidString+"/end"),x:t[12]+t[0]*h,z:t[14]+t[2]*h))
            }
            var left=Array(segments.indices),order:[(ManualPlanPoint,ManualPlanPoint)]=[]
            let first=left.removeFirst();order.append(segments[first])
            while !left.isEmpty {
                let end=order.last!.1
                let candidates=left.flatMap { i in [(i,false,HomeFloorPlan.distance(end,segments[i].0)),(i,true,HomeFloorPlan.distance(end,segments[i].1))] }.sorted { $0.2<$1.2 }
                guard let best=candidates.first,best.2<=0.25,candidates.count<2 || candidates[1].2-best.2>0.02 else { throw HomeFloorPlan.Failure.outline }
                let edge=segments[best.0];order.append(best.1 ? (edge.1,edge.0):edge);left.removeAll { $0==best.0 }
            }
            guard HomeFloorPlan.distance(order.last!.1,order[0].0)<=0.25 else { throw HomeFloorPlan.Failure.outline }
            for i in order.indices {
                let a=order[i].0,b=order[(i+order.count-1)%order.count].1
                vertices.append(.init(id:stableID(record.id.uuidString+"/"+a.id.uuidString),x:(a.x+b.x)/2,z:(a.z+b.z)/2))
            }
        }
        guard (3...128).contains(vertices.count),vertices.allSatisfy({ $0.x.isFinite && $0.z.isFinite && abs($0.x)<=500 && abs($0.z)<=500 }) else { throw HomeFloorPlan.Failure.outline }
        var plan=ManualRoomPlan(vertices:vertices,floorID:stableID(record.id.uuidString+"/floor")),unplaced=[SceneObject](),passages=[SceneObject](),parents=[HomeOpeningWall]()
        for object in objects where [.door,.window,.opening].contains(object.kind) {
            let t=object.transform,w=object.dimensions[0],point=ManualPlanPoint(x:t[12],z:t[14])
            let candidates=vertices.compactMap { vertex -> (UUID,Double,Double)? in
                guard let (a,b)=plan.edge(vertex.id) else { return nil }
                let length=plan.length(vertex.id),dx=b.x-a.x,dz=b.z-a.z
                guard length>=w-0.05,length>0 else { return nil }
                let u=((point.x-a.x)*dx+(point.z-a.z)*dz)/(length*length),alignment=abs((dx*t[0]+dz*t[2])/length)
                guard alignment>0.94,u*length-w/2 >= -0.025,u*length+w/2<=length+0.025 else { return nil }
                return (vertex.id,u,abs(ManualRoomPlan.orient(a,b,point))/length)
            }.sorted { $0.2<$1.2 }
            guard let best=candidates.first,best.2<0.45,candidates.count<2 || candidates[1].2-best.2>0.02 else {
                let key=object.kind == .door ? "doors":object.kind == .window ? "windows":"openings"
                let original=(raw[key] as? [[String:Any]])?.first { ($0["identifier"] as? String)==object.id.uuidString }
                let parent=(original?["parentIdentifier"] as? String).flatMap(UUID.init(uuidString:))
                let a=ManualPlanPoint(x:t[12]-t[0]*w/2,z:t[14]-t[2]*w/2),b=ManualPlanPoint(x:t[12]+t[0]*w/2,z:t[14]+t[2]*w/2)
                if parent.map({ id in walls.contains { $0.id==id } })==true,
                   HomeFloorPlan.containsOrNearBoundary(x:point.x,z:point.z,plan:plan),
                   HomeFloorPlan.containsOrNearBoundary(x:a.x,z:a.z,plan:plan),HomeFloorPlan.containsOrNearBoundary(x:b.x,z:b.z,plan:plan) {
                    passages.append(object)
                    if let parent { parents.append(.init(openingID:object.id,wallID:parent)) }
                } else { unplaced.append(object) }
                continue
            }
            let kind:ManualOpeningKind=object.kind == .window ? .window:object.kind == .door ? .door:.opening
            let floor=objects.first(where:{ $0.kind == .floor })?.transform[13] ?? walls.map { $0.transform[13]-$0.dimensions[1]/2 }.min() ?? 0
            plan.openings.append(.init(id:object.id,wallID:best.0,kind:kind,position:best.1,width:w,height:object.dimensions[1],sill:kind == .window ? max(0,t[13]-object.dimensions[1]/2-floor):0))
        }
        return .init(id:record.id,name:record.name,plan:plan,height:height,sourceObjects:objects,unplacedOpenings:unplaced,internalPassages:passages,internalOpeningWalls:parents.isEmpty ? nil:parents)
    }
    static func make(draft:HomeStructureDraft,data:[UUID:Data],structureData:Data?=nil)throws->HomeFloorPlan {
        // Derived geometry never bypasses verification of the original capture.
        for record in draft.rooms { guard let bytes=data[record.id],HomeStructureDraft.digest(bytes)==record.digest else { throw HomeFloorPlan.Failure.source } }
        let derived=try structureData.map { try HomeStructureFloorGeometry.rooms(structureData:$0,draft:draft,raw:data) }
        let value=HomeFloorPlan(draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,sourceDigest:try HomeFloorPlan.sourceDigest(draft),rooms:try draft.rooms.map { room in
            guard let bytes=(derived ?? data)[room.id] else { throw HomeFloorPlan.Failure.source }
            return try parsedRoom(data:bytes,record:room)
        })
        return connectingFullBoundaries(value)
    }
    static func connectingFullBoundaries(_ plan:HomeFloorPlan)->HomeFloorPlan {
        var value=plan
        let adjusted=value.manuallyAdjusted
        // Match only unique complete boundaries. Partial/ambiguous neighbours are never guessed.
        var candidates:[HomeSharedBoundary]=[]
        for i in value.rooms.indices { for j in value.rooms.indices where j>i {
            let a=value.rooms[i],b=value.rooms[j]
            for p in a.plan.vertices { for q in b.plan.vertices {
                let ae=a.plan.edge(p.id)!,be=b.plan.edge(q.id)!
                let direct=max(HomeFloorPlan.distance(ae.0,be.0),HomeFloorPlan.distance(ae.1,be.1))
                let reverse=max(HomeFloorPlan.distance(ae.0,be.1),HomeFloorPlan.distance(ae.1,be.0))
                if min(direct,reverse)<0.001 { candidates.append(.init(aRoom:a.id,aWall:p.id,bRoom:b.id,bWall:q.id,reversed:reverse<direct)) }
            } }
        } }
        func key(_ room:UUID,_ wall:UUID)->String { room.uuidString+wall.uuidString }
        let counts=candidates.reduce(into:[String:Int]()) { $0[key($1.aRoom,$1.aWall),default:0] += 1;$0[key($1.bRoom,$1.bWall),default:0] += 1 }
        value.shared=candidates.filter { counts[key($0.aRoom,$0.aWall)]==1 && counts[key($0.bRoom,$0.bWall)]==1 }
        // Linking must never move an imported corner merely to manufacture a match.
        value.manuallyAdjusted=adjusted
        return value
    }
}

/// Uses the same post-merged surfaces/objects as the native structure preview.
/// Per-capture floor polygons describe scan coverage and may overlap; bounded
/// faces of the merged wall graph describe the actual enclosed room regions.
enum HomeStructureFloorGeometry {
    typealias Raw=[String:Any]
    private struct Segment { let a:ManualPlanPoint;let b:ManualPlanPoint }
    private struct Edge:Hashable { let a:Int;let b:Int }
    private static func fail<T>()throws->T { throw HomeFloorPlan.Failure.outline }
    private static func point(_ raw:Any?)throws->ManualPlanPoint {
        guard let values=raw as? [Double],values.count==3,values.allSatisfy(\.isFinite) else { return try fail() }
        return .init(x:values[0],z:values[2])
    }
    private static func distance(_ p:ManualPlanPoint,_ s:Segment)->Double {
        let dx=s.b.x-s.a.x,dz=s.b.z-s.a.z,l=dx*dx+dz*dz
        guard l>1e-10 else { return HomeFloorPlan.distance(p,s.a) }
        let u=min(1,max(0,((p.x-s.a.x)*dx+(p.z-s.a.z)*dz)/l))
        return hypot(p.x-s.a.x-u*dx,p.z-s.a.z-u*dz)
    }
    private static func at(_ s:Segment,_ u:Double)->ManualPlanPoint { .init(x:s.a.x+(s.b.x-s.a.x)*u,z:s.a.z+(s.b.z-s.a.z)*u) }
    private static func crossing(_ a:Segment,_ b:Segment)->(Double,Double,ManualPlanPoint)? {
        let ax=a.b.x-a.a.x,az=a.b.z-a.a.z,bx=b.b.x-b.a.x,bz=b.b.z-b.a.z,den=ax*bz-az*bx
        guard abs(den)>1e-9 else { return nil }
        let x=b.a.x-a.a.x,z=b.a.z-a.a.z,u=(x*bz-z*bx)/den,v=(x*az-z*ax)/den
        return (u,v,at(a,u))
    }
    private static func ring(_ points:[ManualPlanPoint])->ManualRoomPlan {
        var points=points
        var changed=true
        while changed,points.count>3 {
            changed=false
            for i in points.indices {
                let a=points[(i+points.count-1)%points.count],b=points[i],c=points[(i+1)%points.count]
                if HomeFloorPlan.distance(a,b)<0.005 || (abs(ManualRoomPlan.orient(a,b,c))<1e-6 && (b.x-a.x)*(c.x-b.x)+(b.z-a.z)*(c.z-b.z)>0) {
                    points.remove(at:i);changed=true;break
                }
            }
        }
        if ManualRoomPlan(vertices:points).signedArea<0 { points.reverse() }
        if let first=points.indices.min(by:{ points[$0].x==points[$1].x ? points[$0].z<points[$1].z:points[$0].x<points[$1].x }) {
            points=Array(points[first...])+Array(points[..<first])
        }
        return .init(vertices:points)
    }
    private static func floorPlan(_ floor:Raw)throws->ManualRoomPlan {
        guard let t=floor["transform"] as? [Double],t.count==16,t.allSatisfy(\.isFinite),
              let corners=floor["polygonCorners"] as? [[Double]],(3...128).contains(corners.count) else { return try fail() }
        let points=try corners.map { c -> ManualPlanPoint in
            guard c.count==3,c.allSatisfy(\.isFinite) else { return try fail() }
            return .init(x:t[0]*c[0]+t[4]*c[1]+t[8]*c[2]+t[12],z:t[2]*c[0]+t[6]*c[1]+t[10]*c[2]+t[14])
        }
        let result=ring(points);_=try result.triangles();return result
    }
    private static func wallSegment(_ wall:Raw)throws->Segment {
        guard let t=wall["transform"] as? [Double],t.count==16,t.allSatisfy(\.isFinite),
              let d=wall["dimensions"] as? [Double],d.count==3,d[0]>0 else { return try fail() }
        return .init(a:.init(x:t[12]-t[0]*d[0]/2,z:t[14]-t[2]*d[0]/2),b:.init(x:t[12]+t[0]*d[0]/2,z:t[14]+t[2]*d[0]/2))
    }
    private static func faces(floor:Raw,walls:[Raw])throws->[ManualRoomPlan] {
        let outline=try floorPlan(floor),p=outline.vertices
        let outer=p.indices.map { Segment(a:p[$0],b:p[($0+1)%p.count]) }
        var segments=outer
        for wall in walls {
            let s=try wallSegment(wall),length=HomeFloorPlan.distance(s.a,s.b)
            guard length>0.01 else { continue }
            var cuts=[(0.0,s.a),(1.0,s.b)]
            for edge in outer {
                if let (u,v,point)=crossing(s,edge),u >= -0.08/length,u<=1+0.08/length,v >= -1e-6,v<=1+1e-6 { cuts.append((u,point)) }
            }
            cuts.sort { $0.0<$1.0 }
            for pair in zip(cuts,cuts.dropFirst()) {
                let part=Segment(a:pair.0.1,b:pair.1.1),mid=at(part,0.5)
                if HomeFloorPlan.distance(part.a,part.b)>0.005,outline.contains(x:mid.x,z:mid.z),(outer.map({ distance(mid,$0) }).min() ?? 0)>0.012 { segments.append(part) }
            }
        }
        guard segments.count<=2000 else { return try fail() }
        var cuts=segments.map { [(0.0,$0.a),(1.0,$0.b)] }
        for i in segments.indices { for j in segments.indices where j>i {
            if let (u,v,point)=crossing(segments[i],segments[j]),u >= -1e-6,u<=1+1e-6,v >= -1e-6,v<=1+1e-6 {
                cuts[i].append((u,point));cuts[j].append((v,point))
            }
        } }
        var nodes=[ManualPlanPoint](),edges=Set<Edge>()
        func node(_ p:ManualPlanPoint)->Int {
            if let i=nodes.firstIndex(where:{ HomeFloorPlan.distance($0,p)<0.002 }) { return i }
            nodes.append(p);return nodes.count-1
        }
        for var group in cuts {
            group.sort { $0.0<$1.0 }
            for pair in zip(group,group.dropFirst()) {
                let a=node(pair.0.1),b=node(pair.1.1)
                if a != b { edges.insert(.init(a:min(a,b),b:max(a,b))) }
            }
        }
        guard nodes.count<=4000 else { return try fail() }
        var adjacent=[Int:[Int]]()
        let ordered=edges.sorted { $0.a==$1.a ? $0.b<$1.b:$0.a<$1.a }
        for e in ordered { adjacent[e.a,default:[]].append(e.b);adjacent[e.b,default:[]].append(e.a) }
        for key in adjacent.keys {
            adjacent[key]!.sort { atan2(nodes[$0].z-nodes[key].z,nodes[$0].x-nodes[key].x)<atan2(nodes[$1].z-nodes[key].z,nodes[$1].x-nodes[key].x) }
        }
        var seen=Set<Edge>(),result=[ManualRoomPlan]()
        for start in ordered.flatMap({ [$0,Edge(a:$0.b,b:$0.a)] }) where !seen.contains(start) {
            var e=start,path=[ManualPlanPoint](),closed=false
            for _ in 0...edges.count*2 {
                guard seen.insert(e).inserted,let next=adjacent[e.b],let index=next.firstIndex(of:e.a) else { break }
                path.append(nodes[e.a]);e = .init(a:e.b,b:next[(index+next.count-1)%next.count])
                if e==start { closed=true;break }
            }
            if closed,ManualRoomPlan(vertices:path).signedArea>0.3 {
                let face=ring(path)
                guard face.vertices.count<=128 else { return try fail() }
                _=try face.triangles();result.append(face)
            }
        }
        let total=result.reduce(0) { $0+abs($1.signedArea) }
        guard !result.isEmpty,abs(total-abs(outline.signedArea))<=max(0.02,abs(outline.signedArea)*0.005) else { return try fail() }
        return result
    }
    static func rooms(structureData:Data,draft:HomeStructureDraft,raw:[UUID:Data])throws->[UUID:Data] {
        guard let structure=try JSONSerialization.jsonObject(with:structureData) as? Raw,
              let captured=structure["rooms"] as? [Raw],captured.count==draft.rooms.count,
              let floors=structure["floors"] as? [Raw],(1...30).contains(floors.count),
              let walls=structure["walls"] as? [Raw],(1...1000).contains(walls.count),
              let objects=structure["objects"] as? [Raw],objects.count<=1000 else { return try fail() }
        func ids(_ value:Raw)->Set<String> { Set(["walls","floors","objects"].flatMap { (value[$0] as? [Raw] ?? []).compactMap { $0["identifier"] as? String } }) }
        var seeds=[UUID:ManualPlanPoint](),used=Set<Int>()
        for record in draft.rooms {
            guard let data=raw[record.id],HomeStructureDraft.digest(data)==record.digest,
                  let original=try JSONSerialization.jsonObject(with:data) as? Raw else { return try fail() }
            let originalIDs=ids(original),scores=captured.indices.map { ($0,ids(captured[$0]).intersection(originalIDs).count) }.sorted { $0.1>$1.1 }
            guard let best=scores.first,best.1>0,(scores.count<2 || scores[1].1<best.1),used.insert(best.0).inserted else { return try fail() }
            if draft.rooms.count>1 {
                guard let sections=captured[best.0]["sections"] as? [Raw],sections.count==1 else { return try fail() }
                seeds[record.id]=try point(sections[0]["center"])
            }
        }
        let wallsSorted=walls.sorted { ($0["identifier"] as? String ?? "")<($1["identifier"] as? String ?? "") }
        var regions=[(ManualRoomPlan,Raw)]()
        for floor in floors {
            regions += try (draft.rooms.count==1 ? [floorPlan(floor)]:faces(floor:floor,walls:wallsSorted)).map { ($0,floor) }
        }
        guard regions.count==draft.rooms.count else { return try fail() }
        var owned=[UUID:Int](),usedFaces=Set<Int>()
        for record in draft.rooms {
            let matches: [Int]
            if draft.rooms.count==1 { matches=[0] }
            else { let seed=seeds[record.id]!;matches=regions.indices.filter { regions[$0].0.contains(x:seed.x,z:seed.z) } }
            guard matches.count==1,usedFaces.insert(matches[0]).inserted else { return try fail() }
            owned[record.id]=matches[0]
        }
        var furnitureByRoom=[UUID:[Raw]]()
        for object in objects {
            guard let t=object["transform"] as? [Double],t.count==16 else { return try fail() }
            let owners=draft.rooms.filter { regions[owned[$0.id]!].0.contains(x:t[12],z:t[14]) }
            guard owners.count==1 else { return try fail() }
            furnitureByRoom[owners[0].id,default:[]].append(object)
        }
        var result=[UUID:Data]()
        for record in draft.rooms {
            let (plan,floor)=regions[owned[record.id]!],vertices=plan.vertices
            let edges=vertices.indices.map { Segment(a:vertices[$0],b:vertices[($0+1)%vertices.count]) }
            let selectedWalls=try wallsSorted.filter { wall in
                let s=try wallSegment(wall)
                if draft.rooms.count==1 { return true }
                let middle=at(s,0.5)
                if plan.contains(x:middle.x,z:middle.z) { return true }
                return edges.contains { e in min(distance(s.a,e),min(distance(s.b,e),distance(at(s,0.5),e)))<0.06 && abs((s.b.x-s.a.x)*(e.b.x-e.a.x)+(s.b.z-s.a.z)*(e.b.z-e.a.z))/max(1e-6,HomeFloorPlan.distance(s.a,s.b)*HomeFloorPlan.distance(e.a,e.b))>0.94 }
            }
            let t=floor["transform"] as! [Double],cx=vertices.map(\.x).reduce(0,+)/Double(vertices.count),cz=vertices.map(\.z).reduce(0,+)/Double(vertices.count)
            let localFloor:Raw=["identifier":HomeFloorPlanReader.stableID(record.id.uuidString+"/merged-floor").uuidString,"category":["floor":[:]],
                "dimensions":[plan.width,plan.depth,0],"transform":[1,0,0,0,0,0,1,0,0,-1,0,0,cx,t[13],cz,1],
                "polygonCorners":vertices.map { [$0.x-cx,$0.z-cz,0] }]
            var document:Raw=["walls":selectedWalls,"floors":[localFloor],"objects":furnitureByRoom[record.id] ?? []]
            for key in ["doors","windows","openings"] {
                document[key]=(structure[key] as? [Raw] ?? []).filter { value in
                    guard let transform=value["transform"] as? [Double],transform.count==16 else { return false }
                    let p=ManualPlanPoint(x:transform[12],z:transform[14])
                    let parent=(value["parentIdentifier"] as? String).flatMap(UUID.init(uuidString:))
                    return draft.rooms.count==1 || plan.contains(x:p.x,z:p.z)
                        || parent.map({ id in selectedWalls.contains { ($0["identifier"] as? String)==id.uuidString } })==true
                        || edges.contains { distance(p,$0)<0.08 }
                }
            }
            result[record.id]=try JSONSerialization.data(withJSONObject:document,options:[.sortedKeys])
        }
        return result
    }
}

extension HomeFloorPlan {
    mutating func moveCorner(roomID:UUID,cornerID:UUID,x:Double,z:Double) {
        guard x.isFinite,z.isFinite,abs(x)<=500,abs(z)<=500 else { return }
        var queue=[(roomID,cornerID)],visited=Set<String>()
        while !queue.isEmpty {
            let (room,corner)=queue.removeFirst(),key=room.uuidString+corner.uuidString
            guard visited.insert(key).inserted,let r=rooms.firstIndex(where:{ $0.id==room }),let v=rooms[r].plan.vertices.firstIndex(where:{ $0.id==corner }) else { continue }
            rooms[r].plan.vertices[v].x=x;rooms[r].plan.vertices[v].z=z
            for link in shared {
                let sourceRoom:UUID,sourceWall:UUID,targetRoom:UUID,targetWall:UUID
                if link.aRoom==room { sourceRoom=link.aRoom;sourceWall=link.aWall;targetRoom=link.bRoom;targetWall=link.bWall }
                else if link.bRoom==room { sourceRoom=link.bRoom;sourceWall=link.bWall;targetRoom=link.aRoom;targetWall=link.aWall }
                else { continue }
                guard let a=rooms.first(where:{ $0.id==sourceRoom })?.plan.edge(sourceWall),let b=rooms.first(where:{ $0.id==targetRoom })?.plan.edge(targetWall) else { continue }
                if a.0.id==corner { queue.append((targetRoom,link.reversed ? b.1.id:b.0.id)) }
                if a.1.id==corner { queue.append((targetRoom,link.reversed ? b.0.id:b.1.id)) }
            }
        }
        manuallyAdjusted=true;acceptedAt=nil
    }
    mutating func moveWall(roomID:UUID,wallID:UUID,dx:Double,dz:Double) {
        guard let edge=rooms.first(where:{ $0.id==roomID })?.plan.edge(wallID) else { return }
        let length=hypot(edge.1.x-edge.0.x,edge.1.z-edge.0.z);guard length>0 else { return }
        let nx=(edge.1.z-edge.0.z)/length,nz = -(edge.1.x-edge.0.x)/length,offset=dx*nx+dz*nz
        moveCorner(roomID:roomID,cornerID:edge.0.id,x:edge.0.x+nx*offset,z:edge.0.z+nz*offset)
        moveCorner(roomID:roomID,cornerID:edge.1.id,x:edge.1.x+nx*offset,z:edge.1.z+nz*offset)
    }
    mutating func moveOpening(roomID:UUID,openingID:UUID,wallID:UUID,position:Double,width:Double?=nil) {
        guard let index=rooms.firstIndex(where:{ $0.id==roomID }),rooms[index].plan.edge(wallID) != nil,position.isFinite else { return }
        if let o=rooms[index].plan.openings.firstIndex(where:{ $0.id==openingID }) {
            rooms[index].plan.openings[o].wallID=wallID;rooms[index].plan.openings[o].position=position
            if let width { rooms[index].plan.openings[o].width=width }
        } else if let o=rooms[index].unplacedOpenings.first(where:{ $0.id==openingID }) {
            let kind:ManualOpeningKind=o.kind == .window ? .window:o.kind == .door ? .door:.opening
            rooms[index].plan.openings.append(.init(id:o.id,wallID:wallID,kind:kind,position:position,width:width ?? o.dimensions[0],height:o.dimensions[1],sill:kind == .window ? max(0,(rooms[index].height-o.dimensions[1])/2):0))
            rooms[index].unplacedOpenings.removeAll { $0.id==openingID }
        } else { return }
        manuallyAdjusted=true;acceptedAt=nil
    }
}

struct HomeFloorPlanEdit {
    let original:HomeFloorPlan
    private(set) var value:HomeFloorPlan
    private var past:[HomeFloorPlan]=[],future:[HomeFloorPlan]=[]
    init(_ value:HomeFloorPlan) { original=value;self.value=value }
    var hasChanges:Bool { value != original }
    var canUndo:Bool { !past.isEmpty }
    var canRedo:Bool { !future.isEmpty }
    mutating func set(_ next:HomeFloorPlan) { guard next != value else { return };past.append(value);if past.count>60 { past.removeFirst() };value=next;future=[] }
    mutating func undo() { guard let next=past.popLast() else { return };future.append(value);value=next }
    mutating func redo() { guard let next=future.popLast() else { return };past.append(value);value=next }
}

import Foundation

struct ManualPlanPoint:Codable,Equatable,Hashable,Identifiable {
    var id=UUID()
    var x:Double
    var z:Double
}
enum ManualOpeningKind:String,Codable,CaseIterable {
    case door,window,opening
    var title:String { switch self { case .door:return "门洞";case .window:return "窗洞";case .opening:return "通道" } }
    var objectKind:SceneObjectKind { switch self { case .door:return .door;case .window:return .window;case .opening:return .opening } }
}
struct ManualPlanOpening:Codable,Equatable,Hashable,Identifiable {
    var id=UUID()
    var wallID:UUID
    var kind:ManualOpeningKind
    /// Center as a fraction of the wall's inside length, starting at its numbered corner.
    var position:Double=0.5
    var width:Double=0.9
    var height:Double=2.1
    var sill:Double=0
    var fixture:OpeningFixture?=nil
}
struct ManualRoomPlan:Codable,Equatable {
    var vertices:[ManualPlanPoint]
    var openings:[ManualPlanOpening]=[]
    var floorID=UUID()
    var thickness:Double=0.1
    var partitions:[InteriorWall]?=nil
    /// Original scan groups explicitly converted or removed; only scan metadata may use these IDs.
    var suppressedScanWalls:[UUID]?=nil
    static func rectangle()->Self { .init(vertices:[.init(x:-2,z:-1.5),.init(x:2,z:-1.5),.init(x:2,z:1.5),.init(x:-2,z:1.5)]) }
    static func lShape()->Self { .init(vertices:[.init(x:-2,z:-1.5),.init(x:2,z:-1.5),.init(x:2,z:0.3),.init(x:0.4,z:0.3),.init(x:0.4,z:1.5),.init(x:-2,z:1.5)]) }
    static func bay()->Self { .init(vertices:[.init(x:-2,z:-1.5),.init(x:-0.8,z:-1.5),.init(x:-0.65,z:-2.1),.init(x:0.65,z:-2.1),.init(x:0.8,z:-1.5),.init(x:2,z:-1.5),.init(x:2,z:1.5),.init(x:-2,z:1.5)]) }
    var width:Double { (vertices.map(\.x).max() ?? 0)-(vertices.map(\.x).min() ?? 0) }
    var depth:Double { (vertices.map(\.z).max() ?? 0)-(vertices.map(\.z).min() ?? 0) }
    var signedArea:Double { guard vertices.count>=3 else { return 0 };return vertices.indices.reduce(0.0) { let a=vertices[$1],b=vertices[($1+1)%vertices.count];return $0+(a.x*b.z-b.x*a.z)/2 } }
    func edge(_ id:UUID)->(ManualPlanPoint,ManualPlanPoint)? { guard let i=vertices.firstIndex(where:{ $0.id==id }),vertices.count>=3 else { return nil };return (vertices[i],vertices[(i+1)%vertices.count]) }
    func length(_ id:UUID)->Double { guard let (a,b)=edge(id) else { return 0 };return hypot(b.x-a.x,b.z-a.z) }
    static func orient(_ a:ManualPlanPoint,_ b:ManualPlanPoint,_ c:ManualPlanPoint)->Double { (b.x-a.x)*(c.z-a.z)-(b.z-a.z)*(c.x-a.x) }
    private static func onSegment(_ p:ManualPlanPoint,_ a:ManualPlanPoint,_ b:ManualPlanPoint)->Bool {
        abs(orient(a,b,p))<1e-8 && p.x>=min(a.x,b.x)-1e-8 && p.x<=max(a.x,b.x)+1e-8 && p.z>=min(a.z,b.z)-1e-8 && p.z<=max(a.z,b.z)+1e-8
    }
    private static func intersects(_ a:ManualPlanPoint,_ b:ManualPlanPoint,_ c:ManualPlanPoint,_ d:ManualPlanPoint)->Bool {
        if onSegment(a,c,d) || onSegment(b,c,d) || onSegment(c,a,b) || onSegment(d,a,b) { return true }
        return orient(a,b,c)*orient(a,b,d)<0 && orient(c,d,a)*orient(c,d,b)<0
    }
    func contains(x:Double,z:Double)->Bool {
        guard x.isFinite,z.isFinite,vertices.count>=3 else { return false };let p=ManualPlanPoint(x:x,z:z);var inside=false
        for i in vertices.indices {
            let a=vertices[i],b=vertices[(i+1)%vertices.count]
            if Self.onSegment(p,a,b) { return true }
            if (a.z>z) != (b.z>z),x<(b.x-a.x)*(z-a.z)/(b.z-a.z)+a.x { inside.toggle() }
        };return inside
    }
    func validated(height:Double)throws->Self {
        guard (3...24).contains(vertices.count),openings.count<=32,(0.05...0.3).contains(thickness),height.isFinite,(1...6).contains(height),
              vertices.allSatisfy({ $0.x.isFinite && $0.z.isFinite && abs($0.x)<=50 && abs($0.z)<=50 }),
              (1...50).contains(width),(1...50).contains(depth),abs(signedArea)>=1,
              Set(vertices.map(\.id)).count==vertices.count,Set(openings.map(\.id)).count==openings.count,
              !vertices.contains(where:{ $0.id==floorID }),!openings.contains(where:{ $0.id==floorID || vertices.map(\.id).contains($0.id) }) else { throw Failure.outline }
        for i in vertices.indices {
            let a=vertices[i],b=vertices[(i+1)%vertices.count],previous=vertices[(i+vertices.count-1)%vertices.count]
            guard hypot(b.x-a.x,b.z-a.z)>=0.25 else { throw Failure.shortWall }
            if abs(Self.orient(previous,a,b))<1e-8 {
                guard (a.x-previous.x)*(b.x-a.x)+(a.z-previous.z)*(b.z-a.z)>0 else { throw Failure.intersection }
            }
            for j in vertices.indices where j>i && j != (i+1)%vertices.count && i != (j+1)%vertices.count {
                if Self.intersects(a,b,vertices[j],vertices[(j+1)%vertices.count]) { throw Failure.intersection }
            }
        }
        _=try outerVertices()
        for opening in openings {
            let length=length(opening.wallID)
            guard opening.position.isFinite,opening.width.isFinite,opening.height.isFinite,opening.sill.isFinite,
                  (0...1).contains(opening.position),(0.3...8).contains(opening.width),(0.3...6).contains(opening.height),
                  opening.sill>=0,opening.sill+opening.height<=height-0.05,
                  opening.position*length-opening.width/2>=0.05,opening.position*length+opening.width/2<=length-0.05,
                  opening.kind == .window || opening.sill==0,
                  opening.fixture?.isValid(for:opening) ?? true else { throw Failure.opening }
        }
        for i in openings.indices { for j in openings.indices where j>i && openings[i].wallID==openings[j].wallID {
            let a=openings[i],b=openings[j],l=length(a.wallID)
            let horizontal=abs(a.position-b.position)*l<(a.width+b.width)/2+0.05
            let vertical=max(a.sill,b.sill)<min(a.sill+a.height,b.sill+b.height)+0.05
            if horizontal && vertical { throw Failure.overlap }
        } }
        _=try triangles();try validatePartitions();return self
    }
    /// Mitered outside corners keep the authored polygon as the inside wall boundary.
    func outerVertices()throws->[ManualPlanPoint] {
        guard vertices.count>=3 else { throw Failure.outline };let sign=signedArea>0 ? 1.0:-1.0
        var result:[ManualPlanPoint]=[]
        for i in vertices.indices {
            let p=vertices[i],a=vertices[(i+vertices.count-1)%vertices.count],b=vertices[(i+1)%vertices.count]
            let la=hypot(p.x-a.x,p.z-a.z),lb=hypot(b.x-p.x,b.z-p.z)
            guard la>0.001,lb>0.001 else { throw Failure.shortWall }
            let ax=(p.x-a.x)/la,az=(p.z-a.z)/la,bx=(b.x-p.x)/lb,bz=(b.z-p.z)/lb,denominator=1+ax*bx+az*bz
            guard denominator>0.0001 else { throw Failure.angle }
            let dx=sign*(az+bz)*thickness/denominator,dz = -sign*(ax+bx)*thickness/denominator
            guard hypot(dx,dz)<=8*thickness else { throw Failure.angle }
            result.append(.init(id:p.id,x:p.x+dx,z:p.z+dz))
        }
        for i in result.indices {
            let a=result[i],b=result[(i+1)%result.count]
            let originalA=vertices[i],originalB=vertices[(i+1)%vertices.count],length=hypot(originalB.x-originalA.x,originalB.z-originalA.z)
            guard ((b.x-a.x)*(originalB.x-originalA.x)+(b.z-a.z)*(originalB.z-originalA.z))/length>0.05 else { throw Failure.angle }
            for j in result.indices where j>i && j != (i+1)%result.count && i != (j+1)%result.count {
                if Self.intersects(a,b,result[j],result[(j+1)%result.count]) { throw Failure.angle }
            }
        };return result
    }
    /// Ear clipping, with collinear vertices removed only from floor triangulation.
    func triangles()throws->[Int] {
        guard vertices.count>=3 else { throw Failure.outline };let sign=signedArea>0 ? 1.0:-1.0
        var left=Array(vertices.indices),triangles:[Int]=[]
        var changed=true
        while changed && left.count>3 {
            changed=false
            for i in left.indices {
                let a=left[(i+left.count-1)%left.count],b=left[i],c=left[(i+1)%left.count]
                if abs(Self.orient(vertices[a],vertices[b],vertices[c]))<1e-8 { left.remove(at:i);changed=true;break }
            }
        }
        while left.count>3 {
            var clipped=false
            for i in left.indices {
                let a=left[(i+left.count-1)%left.count],b=left[i],c=left[(i+1)%left.count]
                guard Self.orient(vertices[a],vertices[b],vertices[c])*sign>1e-8 else { continue }
                let occupied=left.contains { p in
                    p != a && p != b && p != c && Self.orient(vertices[a],vertices[b],vertices[p])*sign >= -1e-8
                        && Self.orient(vertices[b],vertices[c],vertices[p])*sign >= -1e-8 && Self.orient(vertices[c],vertices[a],vertices[p])*sign >= -1e-8
                }
                guard !occupied else { continue };triangles += [a,b,c];left.remove(at:i);clipped=true;break
            };guard clipped else { throw Failure.intersection }
        };guard left.count==3,abs(Self.orient(vertices[left[0]],vertices[left[1]],vertices[left[2]]))>1e-8 else { throw Failure.intersection };return triangles+left
    }
    var interiorPoint:ManualPlanPoint? {
        guard let indices=try? triangles() else { return nil };var best:ManualPlanPoint?,area=0.0
        for i in stride(from:0,to:indices.count,by:3) {
            let a=vertices[indices[i]],b=vertices[indices[i+1]],c=vertices[indices[i+2]],value=abs(Self.orient(a,b,c))
            if value>area { area=value;best = .init(x:(a.x+b.x+c.x)/3,z:(a.z+b.z+c.z)/3) }
        };return best
    }
    func resized(width:Double,depth:Double)throws->Self {
        guard width.isFinite,depth.isFinite,(1...50).contains(width),(1...50).contains(depth),self.width>0,self.depth>0 else { throw Failure.outline }
        let cx=((vertices.map(\.x).max() ?? 0)+(vertices.map(\.x).min() ?? 0))/2,cz=((vertices.map(\.z).max() ?? 0)+(vertices.map(\.z).min() ?? 0))/2
        var next=self
        for i in vertices.indices { next.vertices[i].x=cx+(vertices[i].x-cx)*width/self.width;next.vertices[i].z=cz+(vertices[i].z-cz)*depth/self.depth }
        return next
    }
    func newOpening(kind:ManualOpeningKind,wallID:UUID,height:Double)->ManualPlanOpening? {
        let l=length(wallID);guard l>=0.5,height.isFinite,height>=1 else { return nil }
        let h=min(kind == .window ? 1.2:2.1,height-0.1),w=min(kind == .window ? 1.2:0.9,l-0.2)
        var value=ManualPlanOpening(wallID:wallID,kind:kind,width:w,height:h,sill:kind == .window ? max(0,(height-h)/2):0)
        var positions=[0.5,w/2/l+0.06/l,1-w/2/l-0.06/l]
        for other in openings where other.wallID==wallID { positions += [other.position-(other.width+w)/2/l-0.06/l,other.position+(other.width+w)/2/l+0.06/l] }
        for position in positions { value.position=position;var test=self;test.openings.append(value);if (try? test.validated(height:height)) != nil { return value } }
        return nil
    }
    enum Failure:LocalizedError {
        case outline,intersection,shortWall,angle,opening,overlap
        var errorDescription:String? {
            switch self {
            case .outline:return "轮廓需3–24个有限转角，外接长宽1–50米、面积至少1平方米；请检查坐标和层高"
            case .intersection:return "轮廓发生交叉、折返或重叠，请移动转角或撤销"
            case .shortWall:return "每段墙至少25厘米，请合并过近的转角"
            case .angle:return "转角过尖或墙厚造成外侧重叠，请调整轮廓"
            case .opening:return "门窗需落在对应墙段内，两侧和顶部至少留5厘米；门洞／通道从地面开始"
            case .overlap:return "同一墙段的门窗重叠或间距不足5厘米，请移开或缩小"
            }
        }
    }
}
struct ManualRoomDesignDraft {
    let original:ManualRoomPlan
    private(set) var plan:ManualRoomPlan
    private var past:[ManualRoomPlan]=[]
    private var future:[ManualRoomPlan]=[]
    init(_ plan:ManualRoomPlan) { original=plan;self.plan=plan }
    var hasChanges:Bool { plan != original }
    var canUndo:Bool { !past.isEmpty }
    var canRedo:Bool { !future.isEmpty }
    mutating func set(_ plan:ManualRoomPlan) { guard plan != self.plan else { return };past.append(self.plan);if past.count>100 { past.removeFirst() };self.plan=plan;future=[] }
    mutating func undo() { guard let previous=past.popLast() else { return };future.append(plan);plan=previous }
    mutating func redo() { guard let next=future.popLast() else { return };past.append(plan);plan=next }
}

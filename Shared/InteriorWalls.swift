import Foundation
import simd

/// Straight independent wall, centered on its plan segment; height is independent of the outer shell.
struct InteriorWall:Codable,Equatable,Identifiable {
    var id=UUID()
    var startX:Double
    var startZ:Double
    var endX:Double
    var endZ:Double
    var height:Double
    var thickness:Double=0.1
    var openings:[ManualPlanOpening]=[]
    var length:Double { hypot(endX-startX,endZ-startZ) }
    func validated(in plan:ManualRoomPlan)throws {
        guard [startX,startZ,endX,endZ,height,thickness].allSatisfy(\.isFinite),
              [startX,startZ,endX,endZ].allSatisfy({ abs($0)<=50 }),(0.5...6).contains(height),
              (0.05...0.3).contains(thickness),(0.25...50).contains(length),openings.count<=8 else { throw InteriorWallFailure.dimensions }
        guard Self.segmentInside(startX,startZ,endX,endZ,plan:plan) else { throw InteriorWallFailure.outside }
        for i in plan.vertices.indices {
            let a=plan.vertices[i],b=plan.vertices[(i+1)%plan.vertices.count]
            if Self.collinearOverlap(startX,startZ,endX,endZ,a.x,a.z,b.x,b.z) { throw InteriorWallFailure.overlap }
        }
        guard openings.allSatisfy({ $0.wallID==id }),Set(openings.map(\.id)).count==openings.count else { throw InteriorWallFailure.identity }
        try Self.validateOpenings(openings,length:length,height:height)
    }
    static func validateOpenings(_ openings:[ManualPlanOpening],length:Double,height:Double)throws {
        for o in openings {
            guard [o.position,o.width,o.height,o.sill].allSatisfy(\.isFinite),(0...1).contains(o.position),
                  (0.3...8).contains(o.width),(0.3...6).contains(o.height),o.sill>=0,o.sill+o.height<=height-0.05,
                  o.position*length-o.width/2>=0.05,o.position*length+o.width/2<=length-0.05,
                  o.kind == .window || o.sill==0,o.fixture?.isValid(for:o) ?? true else { throw ManualRoomPlan.Failure.opening }
        }
        for i in openings.indices { for j in openings.indices where j>i {
            let a=openings[i],b=openings[j]
            if abs(a.position-b.position)*length<(a.width+b.width)/2+0.05 && max(a.sill,b.sill)<min(a.sill+a.height,b.sill+b.height)+0.05 { throw ManualRoomPlan.Failure.overlap }
        } }
    }
    func newOpening(_ kind:ManualOpeningKind)->ManualPlanOpening? {
        guard length>=0.5,height.isFinite,height>=0.5,openings.count<8 else { return nil }
        let h=min(kind == .window ? 1.2:2.1,height-0.1),w=min(kind == .window ? 1.2:0.9,length-0.2)
        var o=ManualPlanOpening(wallID:id,kind:kind,width:w,height:h,sill:kind == .window ? max(0,(height-h)/2):0)
        var positions=[0.5,w/2/length+0.06/length,1-w/2/length-0.06/length]
        for existing in openings { positions += [existing.position-(existing.width+w)/2/length-0.06/length,existing.position+(existing.width+w)/2/length+0.06/length] }
        for p in positions { o.position=p;if (try? Self.validateOpenings(openings+[o],length:length,height:height)) != nil { return o } };return nil
    }
    /// Check every interval between polygon crossings, including narrow concave notches.
    static func segmentInside(_ ax:Double,_ az:Double,_ bx:Double,_ bz:Double,plan:ManualRoomPlan)->Bool {
        guard plan.contains(x:ax,z:az),plan.contains(x:bx,z:bz) else { return false }
        let dx=bx-ax,dz=bz-az;var cuts=[0.0,1.0]
        for i in plan.vertices.indices {
            let a=plan.vertices[i],b=plan.vertices[(i+1)%plan.vertices.count],ex=b.x-a.x,ez=b.z-a.z,den=dx*ez-dz*ex
            if abs(den)>1e-10 {
                let t=((a.x-ax)*ez-(a.z-az)*ex)/den,u=((a.x-ax)*dz-(a.z-az)*dx)/den
                if t>0,t<1,u >= -1e-9,u<=1+1e-9 { cuts.append(t) }
            }
        }
        cuts.sort()
        for i in 1..<cuts.count { let t=(cuts[i-1]+cuts[i])/2;if !plan.contains(x:ax+dx*t,z:az+dz*t) { return false } }
        return true
    }
    static func collinearOverlap(_ ax:Double,_ az:Double,_ bx:Double,_ bz:Double,_ cx:Double,_ cz:Double,_ dx:Double,_ dz:Double)->Bool {
        let x=bx-ax,z=bz-az,l=hypot(x,z);guard l>1e-8 else { return false }
        guard abs(x*(cz-az)-z*(cx-ax))/l<1e-7,abs(x*(dz-az)-z*(dx-ax))/l<1e-7 else { return false }
        let c=((cx-ax)*x+(cz-az)*z)/l,d=((dx-ax)*x+(dz-az)*z)/l
        return min(l,max(c,d))-max(0,min(c,d))>1e-6
    }
    static func convert(_ source:ScanRetainedWall,floorY:Double)throws->Self {
        guard let wall=source.objects.first(where:{ $0.kind == .wall }),let surface=source.surfaces.first(where:{ $0.id==wall.id }),!surface.curved,
              abs(wall.transform[13]-wall.dimensions[1]/2-floorY)<=0.15 else { throw InteriorWallFailure.scan }
        var result=Self(id:wall.id,startX:surface.startX,startZ:surface.startZ,endX:surface.endX,endZ:surface.endZ,height:surface.height,thickness:(0.05...0.3).contains(wall.dimensions[2]) ? wall.dimensions[2]:0.1)
        let x=surface.endX-surface.startX,z=surface.endZ-surface.startZ,l2=x*x+z*z
        guard l2>=0.0625 else { throw InteriorWallFailure.scan }
        for o in source.objects where o.kind != .wall {
            let t=((o.transform[12]-surface.startX)*x+(o.transform[14]-surface.startZ)*z)/l2
            let kind:ManualOpeningKind=o.kind == .door ? .door:o.kind == .window ? .window:.opening
            result.openings.append(.init(id:o.id,wallID:wall.id,kind:kind,position:t,width:o.dimensions[0],height:o.dimensions[1],sill:kind == .window ? max(0,o.transform[13]-o.dimensions[1]/2-floorY):0))
        };return result
    }
}
enum InteriorWallFailure:LocalizedError {
    case dimensions,outside,overlap,identity,scan
    var errorDescription:String? { switch self {
    case .dimensions:return "内墙长需0.25–50米，高0.5–6米，厚0.05–0.3米；请检查两端坐标与门窗数量。"
    case .outside:return "内墙中心线必须在房间轮廓内，不能跨过凹口；请移动端点或调整外轮廓。"
    case .overlap:return "内墙不能与外墙或另一内墙沿同一直线重叠；连接端点和交叉连接可保留。"
    case .identity:return "内墙或门窗标识重复／来源不符，请撤销或重新打开编辑。"
    case .scan:return "这面原墙的地面高度或结构暂不能转成规则内墙，原扫描墙保留。"
    } }
}
extension ManualRoomPlan {
    var hasOpeningFixtures:Bool { openings.contains { $0.fixture != nil } || (partitions ?? []).contains { $0.openings.contains { $0.fixture != nil } } }
    var hasInteriorEdits:Bool { !(partitions ?? []).isEmpty || !(suppressedScanWalls ?? []).isEmpty }
    func validatePartitions()throws {
        let walls=partitions ?? [],suppressed=suppressedScanWalls ?? []
        guard walls.count<=16,suppressed.count<=24,Set(suppressed).count==suppressed.count else { throw InteriorWallFailure.identity }
        let oldIDs=vertices.map(\.id)+openings.map(\.id)+[floorID],newIDs=walls.map(\.id)+walls.flatMap { $0.openings.map(\.id) }
        guard Set(oldIDs+newIDs).count==oldIDs.count+newIDs.count else { throw InteriorWallFailure.identity }
        for wall in walls { try wall.validated(in:self) }
        for i in walls.indices { for j in walls.indices where j>i {
            let a=walls[i],b=walls[j]
            if InteriorWall.collinearOverlap(a.startX,a.startZ,a.endX,a.endZ,b.startX,b.startZ,b.endX,b.endZ) { throw InteriorWallFailure.overlap }
        } }
    }
    func suggestedPartition(height:Double)->InteriorWall? {
        guard (partitions ?? []).count<16,height.isFinite else { return nil }
        let candidates=([interiorPoint].compactMap { $0 }) + vertices.map { .init(x:($0.x+(interiorPoint?.x ?? 0))/2,z:($0.z+(interiorPoint?.z ?? 0))/2) }
        for p in candidates { for length in [min(2,width*0.5),0.5,0.25] { for angle in [0.0,Double.pi/2,Double.pi/4] {
            let w=InteriorWall(startX:p.x-cos(angle)*length/2,startZ:p.z-sin(angle)*length/2,endX:p.x+cos(angle)*length/2,endZ:p.z+sin(angle)*length/2,height:min(6,max(0.5,height)))
            var next=self;next.setPartition(w);if (try? next.validated(height:height)) != nil { return w }
        } } };return nil
    }
    mutating func setPartition(_ wall:InteriorWall) {
        var list=partitions ?? [];if let i=list.firstIndex(where:{ $0.id==wall.id }) { list[i]=wall } else { list.append(wall) };partitions=list
    }
    mutating func removePartition(_ id:UUID) { partitions?.removeAll { $0.id==id };if partitions?.isEmpty==true { partitions=nil } }
    mutating func convertScanWall(_ wall:ScanRetainedWall,floorY:Double)throws {
        let next=try InteriorWall.convert(wall,floorY:floorY);setPartition(next)
        var ids=suppressedScanWalls ?? [];if !ids.contains(next.id) { ids.append(next.id) };suppressedScanWalls=ids
    }
    mutating func restoreScanWall(_ id:UUID) { removePartition(id);suppressedScanWalls?.removeAll { $0==id };if suppressedScanWalls?.isEmpty==true { suppressedScanWalls=nil } }
}
enum InteriorWallBuilder {
    static func geometry(_ walls:[InteriorWall],wallOffset:Int,windowOffset:Int)throws->ManualPlanBuilder.Geometry {
        var objects:[SceneObject]=[],surfaces:[PlanSurface]=[],meshes:[ManualPlanMesh]=[],windowIndex=windowOffset
        for (i,w) in walls.enumerated() {
            let l=w.length,tx=(w.endX-w.startX)/l,tz=(w.endZ-w.startZ)/l,t=w.thickness/2
            let transform=ManualPlanBuilder.matrix(x:(w.startX+w.endX)/2,y:w.height/2,z:(w.startZ+w.endZ)/2,tx:tx,tz:tz)
            objects.append(.init(id:w.id,kind:.wall,category:"wall",dimensions:[l,w.height,w.thickness],transform:transform))
            surfaces.append(.init(id:w.id,kind:.wall,startX:w.startX,startZ:w.startZ,endX:w.endX,endZ:w.endZ,width:l,height:w.height,confidence:"手动内墙",curved:false))
            let bounds=DoorwayRect(minX:-l/2,minY:0,maxX:l/2,maxY:w.height)
            let holes=w.openings.map { DoorwayRect(minX:($0.position-0.5)*l-$0.width/2,minY:$0.sill,maxX:($0.position-0.5)*l+$0.width/2,maxY:$0.sill+$0.height) }
            guard let cells=holes.isEmpty ? [bounds]:DoorwayWallCut.cells(wall:bounds,holes:holes) else { throw ManualRoomPlan.Failure.opening }
            var mesh=ManualPlanMesh(name:"Wall\(wallOffset+i)",transform:transform,material:"Wall")
            for c in cells { mesh.prism([[c.minX,-t],[c.maxX,-t],[c.maxX,t],[c.minX,t]],bottom:c.minY-w.height/2,top:c.maxY-w.height/2) };meshes.append(mesh)
            for o in w.openings {
                let s=o.position*l,pose=ManualPlanBuilder.matrix(x:w.startX+tx*s,y:o.sill+o.height/2,z:w.startZ+tz*s,tx:tx,tz:tz)
                objects.append(.init(id:o.id,kind:o.kind.objectKind,category:o.kind.rawValue,dimensions:[o.width,o.height,w.thickness],transform:pose))
                let a=s-o.width/2,b=s+o.width/2,kind:PlanSurface.Kind=o.kind == .door ? .door:o.kind == .window ? .window:.opening
                surfaces.append(.init(id:o.id,kind:kind,startX:w.startX+tx*a,startZ:w.startZ+tz*a,endX:w.startX+tx*b,endZ:w.startZ+tz*b,width:o.width,height:o.height,confidence:"手动内墙",curved:false))
                if o.fixture != nil {
                    meshes += try OpeningFixtureBuilder.meshes(opening:o,transform:pose,wallThickness:w.thickness,interiorSign:1,prefix:String(windowIndex))
                    if o.kind == .window { windowIndex += 1 }
                } else if o.kind == .window {
                    let half=o.width/2,h=o.height/2,bar=min(0.04,min(o.width,o.height)/8)
                    var glass=ManualPlanMesh(name:"Window\(windowIndex)",transform:pose,material:"Glass")
                    glass.prism([[-half+bar,-0.008],[half-bar,-0.008],[half-bar,0.008],[-half+bar,0.008]],bottom:-h+bar,top:h-bar);meshes.append(glass)
                    var frame=ManualPlanMesh(name:"WindowFrame\(windowIndex)",transform:pose,material:"Frame")
                    func strip(_ x0:Double,_ x1:Double,_ y0:Double,_ y1:Double) { frame.prism([[x0,-0.025],[x1,-0.025],[x1,0.025],[x0,0.025]],bottom:y0,top:y1) }
                    strip(-half,-half+bar,-h,h);strip(half-bar,half,-h,h);strip(-half+bar,half-bar,-h,-h+bar);strip(-half+bar,half-bar,h-bar,h);meshes.append(frame);windowIndex += 1
                }
            }
        };return .init(objects:objects,surfaces:surfaces,meshes:meshes)
    }
}

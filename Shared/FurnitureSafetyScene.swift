import Foundation
import simd

/// Read-only adapter. Boxes are estimates, never collision geometry or proof of safe passage.
enum FurnitureSafetyScene {
    static func volume(pose:FurniturePlacement,footprint:FurniturePlanFootprint,title:String)->FurnitureSafetyVolume? {
        guard pose.isValid,footprint.bounds.isValid else { return nil }
        let low=pose.y+footprint.bounds.min[1]*pose.scale,high=pose.y+footprint.bounds.max[1]*pose.scale
        let polygon=footprint.corners(pose)
        guard valid(polygon),low.isFinite,high.isFinite,high>low else { return nil }
        return .init(id:pose.objectID,title:title,kind:.furniture,polygon:polygon,minY:low,maxY:high)
    }

    static func context(scene:SceneDocument,items:[FurnitureRenderItem],geometry:[UUID:FurnitureVisibleGeometry],excluding:Set<UUID>,boundary trustedBoundary:[SIMD2<Double>]?=nil,fixtures:[FurnitureSafetyVolume]?=nil,fixturesReady:Bool=true)->FurnitureSafetyContext {
        var obstacles:[FurnitureSafetyVolume]=[],notes:[String]=[],ready=true
        func unavailable(_ message:String) { ready=false;if !notes.contains(message) { notes.append(message) } }
        guard let catalog=scene.catalog,catalog.isValid,catalog.sceneID==scene.id,
              catalog.scanDigest==scene.assets?.scan,catalog.modelDigest==scene.assets?.model else {
            return .init(boundary:nil,obstacles:[],notes:["对象目录缺失或与当前场景不符，暂不能提供完整摆放建议。"],canSuggest:false)
        }
        if !fixturesReady { unavailable("门窗构件外框未能完整读取，暂停查找空位。") }
        if let fixtures { obstacles += fixtures }
        else if scene.origin?.plan?.hasOpeningFixtures == true { unavailable("门窗构件外框尚未就绪，暂停查找空位。") }
        let replaced=Set(items.map { $0.placement.objectID })
        guard replaced.count==items.count else { return .init(boundary:nil,obstacles:[],notes:["显示模型标识重复，请重新打开摆放页面。"],canSuggest:false) }
        for item in items where !excluding.contains(item.placement.objectID) {
            guard let measured=geometry[item.record.id],measured.matches(record:item.record,placement:item.placement),
                  let box=volume(pose:item.placement,footprint:.init(bounds:measured.localBounds),title:item.record.title) else {
                unavailable("部分独立模型的实际外框尚未就绪，暂停查找空位；仍显示已知对象的冲突。");continue
            }
            obstacles.append(box)
        }
        for object in catalog.objects where object.kind == .furniture && !replaced.contains(object.id) && !excluding.contains(object.id) {
            if let box=objectVolume(object,kind:.furniture) { obstacles.append(box) }
            else { unavailable("部分原扫描家具无法形成有效外框，暂停查找空位。") }
        }
        let surfaces=scene.geometry?.surfaces ?? [],walls=catalog.objects.filter { $0.kind == .wall }
        let wallIDs=Set(walls.map(\.id)),surfaceWallIDs=Set(surfaces.filter { $0.kind == .wall }.map(\.id))
        if scene.geometry?.isValid != true || wallIDs != surfaceWallIDs {
            unavailable("墙体平面数据不完整，已知墙仍参与检查，但暂停查找空位。")
        }
        if surfaces.contains(where:{ $0.kind == .wall && $0.curved }) {
            unavailable("曲墙仅按包围外框保守检查，暂不提供自动空位建议。")
        }
        let holes=catalog.objects.filter { [.door,.window,.opening].contains($0.kind) }
        var assignments:[UUID:[SceneObject]]=[:]
        for opening in holes {
            let candidates=walls.compactMap { wall ->(SceneObject,Double)? in
                guard upright(wall),upright(opening) else { return nil }
                let p=localCenter(opening,in:wall),parallel=abs(wall.transform[0]*opening.transform[0]+wall.transform[2]*opening.transform[2])
                guard parallel>0.999,abs(p.z)<=max(0.15,wall.dimensions[2]/2+0.05),
                      abs(p.x)+opening.dimensions[0]/2<=wall.dimensions[0]/2+0.025,
                      p.y+opening.dimensions[1]/2 > -wall.dimensions[1]/2,
                      p.y-opening.dimensions[1]/2 < wall.dimensions[1]/2 else { return nil }
                return (wall,abs(p.z))
            }.sorted { $0.1<$1.1 }
            if let best=candidates.first,(candidates.count==1 || candidates[1].1-best.1>0.02) {
                assignments[best.0.id,default:[]].append(opening)
            } else { unavailable("部分门窗无法唯一对应直墙；保留整墙保守检查，暂停查找空位。") }
            if opening.kind == .window {
                // Glass and frames remain physical obstacles, with no passage clearance zone.
                if let box=objectVolume(opening,kind:.wall,minimumDepth:0.05) { obstacles.append(box) }
                else { unavailable("部分窗体外框无效，暂停查找空位。") }
            } else if let box=doorwayVolume(opening,floor:FurnitureLayoutAssist.floorHeight(scene:scene,at:[opening.transform[12],opening.transform[14]])) { obstacles.append(box) }
            else { unavailable("部分门洞外框无效，暂停查找空位。") }
        }
        if walls.contains(where:{ $0.dimensions[2]<0.001 }) { notes.append("扫描未给出墙厚的墙段按10厘米厚估算，实际墙厚仍需核对。") }
        for wall in walls {
            if upright(wall),surfaces.first(where:{ $0.id==wall.id })?.curved != true {
                let bounds=DoorwayRect(minX:-wall.dimensions[0]/2,minY:-wall.dimensions[1]/2,maxX:wall.dimensions[0]/2,maxY:wall.dimensions[1]/2)
                let cuts=(assignments[wall.id] ?? []).map { opening ->DoorwayRect in
                    let p=localCenter(opening,in:wall)
                    return .init(minX:p.x-opening.dimensions[0]/2,minY:p.y-opening.dimensions[1]/2,maxX:p.x+opening.dimensions[0]/2,maxY:p.y+opening.dimensions[1]/2)
                }
                let cells=cuts.isEmpty ? [bounds]:DoorwayWallCut.cells(wall:bounds,holes:cuts)
                if let cells {
                    for cell in cells {
                        let depth=wall.dimensions[2]<0.001 ? 0.1:wall.dimensions[2]
                        let local=FurnitureModelBounds(min:[cell.minX,cell.minY,-depth/2],max:[cell.maxX,cell.maxY,depth/2])
                        if let box=objectVolume(wall,kind:.wall,bounds:local) { obstacles.append(box) }
                        else { unavailable("部分墙段外框无效，暂停查找空位。") }
                    }
                } else {
                    if let box=objectVolume(wall,kind:.wall,minimumDepth:0.1) { obstacles.append(box) }
                    unavailable("部分墙洞无法分割，按整墙保守检查，暂停查找空位。")
                }
            } else {
                if let box=objectVolume(wall,kind:.wall,minimumDepth:0.1) { obstacles.append(box) }
                unavailable("部分墙段有倾斜、曲面或非规则变换，仅按外框检查，暂停查找空位。")
            }
        }
        let trustedPlan=trustedBoundary.map { ManualRoomPlan(vertices:$0.map { .init(x:$0.x,z:$0.y) }) }
        let checkedTrusted=(trustedPlan.flatMap { try? $0.validated(height:2.8) })?.vertices.map { SIMD2($0.x,$0.z) }
        let boundary=checkedTrusted ?? derivedBoundary(scene)
        if boundary==nil { notes.append("未找到可信的闭合房间轮廓；仍检查已知对象，请先修正外轮廓再查找空位。扫描墙有缝隙、分支或交叉时不会猜测边界。") }
        notes.append("原扫描家具按扫描估算盒检查；已放回的独立模型按当前可见外框检查。未扫描物品和真实开门范围尚不能识别。")
        return .init(boundary:boundary,obstacles:obstacles,notes:notes,canSuggest:ready && boundary != nil)
    }

    private static func upright(_ object:SceneObject)->Bool {
        guard object.isValid,object.dimensions[0]>0.001,object.dimensions[1]>0.001 else { return false }
        let t=object.transform,x=SIMD3(t[0],t[1],t[2]),y=SIMD3(t[4],t[5],t[6]),z=SIMD3(t[8],t[9],t[10])
        return abs(simd_length(x)-1)<0.0001 && simd_length(y-SIMD3(0,1,0))<0.0001 && abs(simd_length(z)-1)<0.0001 && abs(x.y)<0.0001 && abs(z.y)<0.0001 && simd_length(simd_cross(x,y)-z)<0.0001
    }
    private static func localCenter(_ object:SceneObject,in wall:SceneObject)->SIMD3<Double> {
        let t=wall.transform,d=SIMD3(object.transform[12]-t[12],object.transform[13]-t[13],object.transform[14]-t[14])
        return [simd_dot(d,SIMD3(t[0],t[1],t[2])),simd_dot(d,SIMD3(t[4],t[5],t[6])),simd_dot(d,SIMD3(t[8],t[9],t[10]))]
    }
    private static func objectVolume(_ object:SceneObject,kind:FurnitureSafetyVolume.Kind,minimumDepth:Double=0,bounds:FurnitureModelBounds?=nil)->FurnitureSafetyVolume? {
        guard object.isValid else { return nil }
        let size=[object.dimensions[0],object.dimensions[1],max(object.dimensions[2],minimumDepth)]
        let bounds=bounds ?? FurnitureModelBounds(min:size.map { -$0/2 },max:size.map { $0/2 })
        guard bounds.isValid else { return nil }
        let t=object.transform
        var points:[SIMD2<Double>]=[],ys:[Double]=[]
        for x in [bounds.min[0],bounds.max[0]] { for y in [bounds.min[1],bounds.max[1]] { for z in [bounds.min[2],bounds.max[2]] {
            let p=SIMD3(t[12]+t[0]*x+t[4]*y+t[8]*z,t[13]+t[1]*x+t[5]*y+t[9]*z,t[14]+t[2]*x+t[6]*y+t[10]*z)
            points.append([p.x,p.z]);ys.append(p.y)
        } } }
        let polygon=hull(points)
        guard valid(polygon),let low=ys.min(),let high=ys.max(),low.isFinite,high.isFinite,high-low>0.000001 else { return nil }
        return .init(id:object.id,title:object.title,kind:kind,polygon:polygon,minY:low,maxY:high)
    }
    private static func doorwayVolume(_ object:SceneObject,floor:Double?)->FurnitureSafetyVolume? {
        guard upright(object) else { return nil }
        let half=object.dimensions[0]/2,depth=max(0.45,object.dimensions[2]/2+0.45)
        // Doorway estimate covers 45 cm on each side; it is not a door-swing model.
        let bottom=min(-object.dimensions[1]/2,(floor ?? (object.transform[13]-object.dimensions[1]/2))-object.transform[13])
        return objectVolume(object,kind:.doorway,bounds:.init(min:[-half,bottom,-depth],max:[half,object.dimensions[1]/2,depth]))
    }
    /// Load once per scene revision, outside rendering and drag callbacks.
    /// The outline is accepted only when its source bytes and active catalog still agree.
    static func storedBoundary(scene:SceneDocument,directory:URL)->[SIMD2<Double>]? {
        storedStructure(scene:scene,directory:directory)?.plan.vertices.map { [$0.x,$0.z] }
    }
    private static func storedStructure(scene:SceneDocument,directory:URL)->ScanStructurePlan? {
        do {
            guard scene.origin==nil,URL(fileURLWithPath:scene.modelFile).lastPathComponent==scene.modelFile,
                  !scene.modelFile.isEmpty,let assets=scene.assets,let catalog=scene.catalog,let geometry=scene.geometry,
                  catalog.sceneID==scene.id,catalog.modelDigest==assets.model,catalog.scanDigest==assets.scan,
                  catalog.isValid,geometry.isValid else { return nil }
            let directoryAttributes=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard directoryAttributes.isDirectory==true,directoryAttributes.isSymbolicLink != true else { return nil }
            let url=directory.appendingPathComponent(scene.modelFile+".json"),attributes=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attributes.isRegularFile==true,attributes.isSymbolicLink != true,(attributes.fileSize ?? 5_000_001)<=5_000_000 else { return nil }
            let data=try Data(contentsOf:url)
            guard data.count<=5_000_000,ScanReferenceFrame.hash(data)==assets.scan,
                  let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],let stored=raw["homeSceneStructurePlan"] else { return nil }
            let record=try JSONDecoder().decode(ScanStructurePlan.self,from:JSONSerialization.data(withJSONObject:stored))
            guard record.isValid else { return nil }
            let expected=try ScanRoomStructureSource.geometry(record)
            guard ScanRoomStructureSource.sameObjects(catalog.objects.filter { $0.kind != .furniture },expected.objects),
                  ScanRoomStructureSource.sameSurfaces(geometry.surfaces,expected.surfaces) else { return nil }
            return record
        } catch { return nil }
    }
    /// Cache once alongside the outline; supplementary frames, door panels and sills
    /// are distinct from the opening used to cut the wall, so they keep their own boxes.
    static func fixtureObstacles(scene:SceneDocument,directory:URL?=nil)->[FurnitureSafetyVolume]? {
        do {
            let value:ManualPlanBuilder.Geometry
            if let origin=scene.origin,let plan=origin.plan {
                guard origin.isValid else { return nil }
                value=try ManualPlanBuilder.geometry(plan:plan,height:origin.height)
            } else if let directory,let record=storedStructure(scene:scene,directory:directory) {
                value=try ScanRoomStructureSource.geometry(record)
            } else { return [] }
            var result:[FurnitureSafetyVolume]=[]
            for mesh in value.meshes {
                guard let id=OpeningFixtureBuilder.objectID(in:mesh.name) else { continue }
                guard !mesh.points.isEmpty else { return nil }
                let low=(0..<3).map { axis in mesh.points.map { $0[axis] }.min()! },high=(0..<3).map { axis in mesh.points.map { $0[axis] }.max()! }
                let bounds=FurnitureModelBounds(min:low,max:high)
                let object=SceneObject(id:id,kind:.wall,category:"wall",dimensions:bounds.size,transform:mesh.transform)
                guard let box=objectVolume(object,kind:.wall,bounds:bounds) else { return nil }
                result.append(.init(id:id,title:"门窗构件／窗台",kind:.wall,polygon:box.polygon,minY:box.minY,maxY:box.maxY))
            }
            return result
        } catch { return nil }
    }
    private static func derivedBoundary(_ scene:SceneDocument)->[SIMD2<Double>]? {
        if let origin=scene.origin,origin.isValid {
            if let plan=origin.plan { return plan.vertices.map { [$0.x,$0.z] } }
            if origin.kind=="manualRectangle" || origin.kind=="floorPlanReference" {
                return [[-origin.width/2,-origin.depth/2],[origin.width/2,-origin.depth/2],[origin.width/2,origin.depth/2],[-origin.width/2,origin.depth/2]]
            }
        }
        guard scene.origin==nil,let walls=scene.geometry?.walls,(3...24).contains(walls.count),walls.allSatisfy({ !$0.curved }) else { return nil }
        func point(_ endpoint:Int)->SIMD2<Double> { let w=walls[endpoint/2];return endpoint%2==0 ? [w.startX,w.startZ]:[w.endX,w.endZ] }
        var neighbors:[Int:Int]=[:]
        for i in 0..<(walls.count*2) {
            let matches=(0..<(walls.count*2)).filter { $0/2 != i/2 && simd_distance(point(i),point($0))<=0.002 }
            guard matches.count==1 else { return nil };neighbors[i]=matches[0]
        }
        var vertices:[ManualPlanPoint]=[],visited:Set<Int>=[],current=0
        repeat {
            guard !visited.contains(current/2),let joint=neighbors[current],let next=neighbors[current^1] else { return nil }
            visited.insert(current/2);let p=(point(current)+point(joint))/2
            vertices.append(.init(id:walls[current/2].id,x:p.x,z:p.y));current=next
        } while current != 0 && vertices.count<=walls.count
        guard visited.count==walls.count,current==0,(try? ManualRoomPlan(vertices:vertices).validated(height:2.8)) != nil else { return nil }
        return vertices.map { [$0.x,$0.z] }
    }
    private static func cross(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>)->Double { (b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x) }
    private static func hull(_ values:[SIMD2<Double>])->[SIMD2<Double>] {
        let points=values.sorted { $0.x==$1.x ? $0.y<$1.y:$0.x<$1.x }.reduce(into:[SIMD2<Double>]()) { if $0.last != $1 { $0.append($1) } }
        guard points.count>=3 else { return [] }
        var lower:[SIMD2<Double>]=[],upper:[SIMD2<Double>]=[]
        for p in points { while lower.count>=2 && cross(lower[lower.count-2],lower.last!,p)<=1e-12 { lower.removeLast() };lower.append(p) }
        for p in points.reversed() { while upper.count>=2 && cross(upper[upper.count-2],upper.last!,p)<=1e-12 { upper.removeLast() };upper.append(p) }
        return Array(lower.dropLast())+Array(upper.dropLast())
    }
    private static func valid(_ points:[SIMD2<Double>])->Bool {
        guard points.count>=3,points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x)<=10000 && abs($0.y)<=10000 }) else { return false }
        return abs(points.indices.reduce(0.0) { let a=points[$1],b=points[($1+1)%points.count];return $0+a.x*b.y-a.y*b.x })>1e-8
    }
}

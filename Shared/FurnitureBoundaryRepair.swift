import Foundation
import simd

enum FurnitureBoundaryMode:String,Codable,CaseIterable,Sendable {
    case inspect,smallPlanarHoles
    var title:String { self == .inspect ? "仅检查边界" : "检查并补小平面洞" }
}
enum FurnitureBoundarySkip:String,CaseIterable,Sendable {
    case size,nonPlanar,opening,topology,material,overlap,complexity
    var title:String {
        switch self {
        case .size:return "边界过大或过小"
        case .nonPlanar:return "不够平坦"
        case .opening:return "普通开口或裁切口"
        case .topology:return "拓扑异常"
        case .material:return "材质或纹理接缝"
        case .overlap:return "可能覆盖已有表面"
        case .complexity:return "边界过于复杂"
        }
    }
}
struct FurnitureBoundaryReport:Equatable,Sendable {
    var boundaryEdges=0
    var closedLoops=0
    var openOrBranched=0
    var nonManifoldEdges=0
    var filledLoops=0
    var addedTriangles=0
    var limited=false
    var repairRequested=false
    var skipped:[FurnitureBoundarySkip:Int]=[:]
    var summary:String {
        if limited && closedLoops == 0 && openOrBranched == 0 {
            return (boundaryEdges>0 ? "检测到 \(boundaryEdges) 条边界边，超出本版检查上限" : "模型超出本版边界检查数量上限")+"，未补面；清理结果保留。"
        }
        var text="边界检查：\(closedLoops) 处闭环 · \(openOrBranched) 组开放／分叉 · \(nonManifoldEdges) 条异常边"
        if repairRequested {
            text += "。补面 \(filledLoops) 处（新增 \(addedTriangles) 个面）"
            let reasons=FurnitureBoundarySkip.allCases.compactMap { reason in skipped[reason].map { "\(reason.title) \($0) 处" } }
            if !reasons.isEmpty { text += "；跳过："+reasons.joined(separator:"、") }
        } else { text += "。仅检查，未补面" }
        if limited { text += "；部分检查达到数量上限" }
        return text
    }
}

/// Conservative local repair only: small planar holes, with surrounding coplanar faces.
/// Position keys identify topology; original vertices/UVs/materials are never welded or rewritten.
enum FurnitureBoundaryRepair {
    static let maximumTriangles=50_000
    static let maximumBoundaryEdges=4096
    static let maximumLoopVertices=64
    static let maximumFilledLoops=128
    struct Result { let parts:[FurnitureMeshPartData];let report:FurnitureBoundaryReport }
    private struct PositionKey:Hashable {
        let node:Int;let x:Int64;let y:Int64;let z:Int64
        init(_ p:SIMD3<Double>,node:Int,step:Double) { self.node=node;x=Int64((p.x/step).rounded());y=Int64((p.y/step).rounded());z=Int64((p.z/step).rounded()) }
    }
    private struct EdgeKey:Hashable {
        let a:Int;let b:Int
        init(_ a:Int,_ b:Int) { self.a=min(a,b);self.b=max(a,b) }
    }
    private struct Use {
        let from:Int;let to:Int;let part:Int;let a:Int;let b:Int;let third:Int
    }
    private struct Edge { var count:Int;let first:Use;var opposed=true }
    private struct Triangle { let part:Int;let a:Int;let b:Int;let c:Int }
    private struct Candidate { let vertices:[FurnitureMeshVertex];let triangles:[Int];let part:Int }
    private struct Rejected:Error { let reason:FurnitureBoundarySkip }
    private static func reject(_ reason:FurnitureBoundarySkip)throws->Never { throw Rejected(reason:reason) }
    static func process(_ input:[FurnitureMeshPartData],bounds:FurnitureModelBounds,fill:Bool,crop:FurnitureMeshCleanup?=nil,check:()throws->Void)throws->Result {
        try check()
        var report=FurnitureBoundaryReport();report.repairRequested=fill
        let count=input.reduce(0) { $0+$1.indices.count/3 }
        guard count<=maximumTriangles else { report.limited=true;return Result(parts:input,report:report) }
        guard bounds.isValid,crop?.isValid ?? true else { throw FurnitureCleanupFailure.invalid }
        let diagonal=simd_length(SIMD3<Double>(bounds.size)),step=max(diagonal*1e-7,1e-7)
        var ids:[PositionKey:Int]=[:],edges:[EdgeKey:Edge]=[:],badNodes:Set<Int>=[],triangles:[Triangle]=[]
        func id(_ vertex:FurnitureMeshVertex,node:Int)->Int {
            let key=PositionKey(vertex.reference,node:node,step:step)
            if let id=ids[key] { return id };let id=ids.count;ids[key]=id;return id
        }
        for (pi,part) in input.enumerated() {
            guard part.node>=0,part.material>=0,part.indices.count%3 == 0,part.vertices.allSatisfy(\.isValid),part.indices.allSatisfy({ Int($0)<part.vertices.count }) else { throw FurnitureCleanupFailure.invalid }
            for offset in stride(from:0,to:part.indices.count,by:3) {
                if offset%768 == 0 { try check() }
                let vertices=(0..<3).map { Int(part.indices[offset+$0]) },keys=vertices.map { id(part.vertices[$0],node:part.node) }
                if Set(keys).count<3 { badNodes.insert(part.node);continue }
                triangles.append(Triangle(part:pi,a:vertices[0],b:vertices[1],c:vertices[2]))
                for i in 0..<3 {
                    let j=(i+1)%3,key=EdgeKey(keys[i],keys[j]),use=Use(from:keys[i],to:keys[j],part:pi,a:vertices[i],b:vertices[j],third:vertices[(i+2)%3])
                    if var edge=edges[key] {
                        edge.count += 1;edge.opposed = edge.opposed && edge.first.from == use.to && edge.first.to == use.from;edges[key]=edge
                    } else { edges[key]=Edge(count:1,first:use) }
                }
            }
        }
        for edge in edges.values where edge.count>2 || (edge.count==2 && !edge.opposed) { report.nonManifoldEdges += 1;badNodes.insert(input[edge.first.part].node) }
        var boundary:[Use]=[]
        for edge in edges.values where edge.count==1 { boundary.append(edge.first) }
        boundary.sort { a,b in if a.from == b.from { return a.to < b.to };return a.from < b.from }
        report.boundaryEdges=boundary.count
        guard boundary.count<=maximumBoundaryEdges else { report.limited=true;return Result(parts:input,report:report) }
        var adjacency:[Int:[Int]]=[:]
        for (i,edge) in boundary.enumerated() { adjacency[edge.from,default:[]].append(i);adjacency[edge.to,default:[]].append(i) }
        var visited:Set<Int>=[],output=input
        for first in boundary.indices where !visited.contains(first) {
            try check();var component:[Int]=[],queue=[first];visited.insert(first)
            while let i=queue.popLast() {
                component.append(i)
                for vertex in [boundary[i].from,boundary[i].to] { for neighbor in adjacency[vertex] ?? [] where visited.insert(neighbor).inserted { queue.append(neighbor) } }
            }
            var vertices:Set<Int>=[]
            for i in component { vertices.insert(boundary[i].from);vertices.insert(boundary[i].to) }
            guard vertices.allSatisfy({ adjacency[$0]?.count == 2 }) else { report.openOrBranched += 1;continue }
            var outgoing:[Int:Int]=[:],incoming:Set<Int>=[],oriented=true
            for i in component {
                let edge=boundary[i]
                if outgoing.updateValue(i,forKey:edge.from) != nil || !incoming.insert(edge.to).inserted { oriented=false }
            }
            guard oriented else { report.openOrBranched += 1;continue }
            var loop:[Use]=[],current=boundary[first].from
            repeat {
                guard let i=outgoing[current],loop.count<component.count else { oriented=false;break }
                loop.append(boundary[i]);current=boundary[i].to
            } while current != boundary[first].from
            guard oriented,loop.count == component.count else { report.openOrBranched += 1;continue }
            report.closedLoops += 1
            guard fill else { continue }
            do {
                guard loop.count<=maximumLoopVertices,report.filledLoops<maximumFilledLoops else { try reject(.complexity) }
                guard !badNodes.contains(input[loop[0].part].node) else { try reject(.topology) }
                if let crop,crop.crops {
                    let points=loop.map { input[$0.part].vertices[$0.a].reference },tolerance=max(diagonal*1e-6,1e-6)
                    for axis in 0..<3 {
                        let low=bounds.min[axis]+bounds.size[axis]*crop.lower[axis],high=bounds.min[axis]+bounds.size[axis]*crop.upper[axis]
                        if (crop.lower[axis]>0 && points.allSatisfy({ abs($0[axis]-low)<=tolerance })) || (crop.upper[axis]<1 && points.allSatisfy({ abs($0[axis]-high)<=tolerance })) { try reject(.opening) }
                    }
                }
                let candidate=try makeCandidate(loop,parts:input,edges:edges,triangles:triangles,diagonal:diagonal,step:step,check:check)
                let vertexCount=output.reduce(0,{$0+$1.vertices.count}),triangleCount=output.reduce(0,{$0+$1.indices.count/3})
                guard vertexCount+candidate.vertices.count<=FurnitureCleanupEngine.maximumVertices*2,triangleCount+candidate.triangles.count/3<=FurnitureCleanupEngine.maximumTriangles*2 else { report.limited=true;try reject(.complexity) }
                let base=UInt32(output[candidate.part].vertices.count)
                output[candidate.part].vertices += candidate.vertices
                output[candidate.part].indices += candidate.triangles.map { base+UInt32($0) }
                report.filledLoops += 1;report.addedTriangles += candidate.triangles.count/3
            } catch let rejection as Rejected { report.skipped[rejection.reason,default:0] += 1 }
        }
        return Result(parts:output,report:report)
    }
    private static func makeCandidate(_ loop:[Use],parts:[FurnitureMeshPartData],edges:[EdgeKey:Edge],triangles:[Triangle],diagonal:Double,step:Double,check:()throws->Void)throws->Candidate {
        let part=loop[0].part,node=parts[part].node,material=parts[part].material,tolerance=max(diagonal*1e-6,1e-6)
        func sameAttributes(_ a:FurnitureMeshVertex,_ b:FurnitureMeshVertex)->Bool {
            func same(_ a:SIMD3<Float>?,_ b:SIMD3<Float>?)->Bool { if let a,let b { return simd_length(a-b)<0.001 };return a==nil && b==nil }
            let uv:Bool
            if let a=a.uv,let b=b.uv { uv=simd_length(a-b)<0.0001 } else { uv=a.uv==nil && b.uv==nil }
            return simd_length(a.reference-b.reference)<=step*2 && same(a.normal,b.normal) && same(a.tangent,b.tangent) && same(a.bitangent,b.bitangent) && uv
        }
        for (i,edge) in loop.enumerated() {
            guard parts[edge.part].node==node,parts[edge.part].material==material else { try reject(.material) }
            let next=loop[(i+1)%loop.count]
            guard sameAttributes(parts[edge.part].vertices[edge.b],parts[next.part].vertices[next.a]) else { try reject(.material) }
        }
        // Reverse boundary winding to give each existing boundary edge an opposing cap edge.
        let uses=Array(loop.reversed()),vertices=uses.map { parts[$0.part].vertices[$0.b] },ids=uses.map(\.to),points=vertices.map(\.reference)
        let center=points.reduce(.zero,+)/Double(points.count)
        var areaNormal=SIMD3<Double>.zero,diameter=0.0
        for i in points.indices {
            areaNormal += simd_cross(points[i]-center,points[(i+1)%points.count]-center)
            for j in 0..<i { diameter=max(diameter,simd_length(points[i]-points[j])) }
        }
        guard diameter<=min(diagonal*0.05,0.10),diameter>step*10 else { try reject(.size) }
        guard simd_length(areaNormal)>max(diagonal*diagonal*1e-12,1e-14) else { try reject(.complexity) }
        let normal=simd_normalize(areaNormal)
        guard points.allSatisfy({ abs(simd_dot($0-center,normal))<=tolerance }) else { try reject(.nonPlanar) }
        for edge in loop {
            let p=parts[edge.part],a=p.vertices[edge.a].reference,b=p.vertices[edge.b].reference,c=p.vertices[edge.third].reference
            let face=simd_cross(b-a,c-a)
            guard simd_length(face)>1e-15,simd_dot(simd_normalize(face),normal)>0.95 else { try reject(.opening) }
        }
        let drop=(0..<3).max(by:{ abs(normal[$0])<abs(normal[$1]) })!,axes=(0..<3).filter { $0 != drop }
        func project(_ p:SIMD3<Double>)->SIMD2<Double> { [p[axes[0]],p[axes[1]]] }
        let polygon=points.map(project),epsilon=max(diagonal*diagonal*1e-12,1e-14)
        for i in polygon.indices { for j in (i+1)..<polygon.count where j != (i+1)%polygon.count && (j+1)%polygon.count != i {
            if intersects(polygon[i],polygon[(i+1)%polygon.count],polygon[j],polygon[(j+1)%polygon.count],epsilon:epsilon) { try reject(.complexity) }
        } }
        let cap=try triangulate(polygon,epsilon:epsilon)
        // Reject cap diagonals already used by another original face.
        let rim=Set(loop.map { EdgeKey($0.from,$0.to) })
        var capEdges:[EdgeKey:[(Int,Int)]]=[:]
        for offset in stride(from:0,to:cap.count,by:3) { for k in 0..<3 {
            let a=ids[cap[offset+k]],b=ids[cap[offset+(k+1)%3]],key=EdgeKey(a,b)
            capEdges[key,default:[]].append((a,b))
        } }
        for (key,uses) in capEdges {
            if rim.contains(key) {
                guard uses.count==1,let edge=edges[key],edge.first.from==uses[0].1,edge.first.to==uses[0].0 else { try reject(.topology) }
            } else {
                guard uses.count==2,uses[0].0==uses[1].1,uses[0].1==uses[1].0,edges[key]==nil else { try reject(.topology) }
            }
        }
        guard rim.allSatisfy({ capEdges[$0]?.count==1 }) else { try reject(.topology) }
        // Prevent a small coplanar island/overlapping surface inside a candidate from being covered.
        let low=polygon.reduce(SIMD2<Double>(repeating:.infinity),simd_min),high=polygon.reduce(SIMD2<Double>(repeating:-.infinity),simd_max)
        for (index,triangle) in triangles.enumerated() {
            if index%256==0 { try check() }
            guard parts[triangle.part].node==node else { continue }
            let p=parts[triangle.part],raw=[triangle.a,triangle.b,triangle.c].map { p.vertices[$0].reference }
            guard raw.allSatisfy({ abs(simd_dot($0-center,normal))<=tolerance }) else { continue }
            let t=raw.map(project),tLow=t.reduce(SIMD2<Double>(repeating:.infinity),simd_min),tHigh=t.reduce(SIMD2<Double>(repeating:-.infinity),simd_max)
            guard tHigh.x>=low.x,tHigh.y>=low.y,tLow.x<=high.x,tLow.y<=high.y else { continue }
            for offset in stride(from:0,to:cap.count,by:3) {
                let a=polygon[cap[offset]],b=polygon[cap[offset+1]],c=polygon[cap[offset+2]]
                if strictlyInside((a+b+c)/3,t[0],t[1],t[2],epsilon:epsilon) || strictlyInside((t[0]+t[1]+t[2])/3,a,b,c,epsilon:epsilon) { try reject(.overlap) }
                for point in t where strictlyInside(point,a,b,c,epsilon:epsilon) { try reject(.overlap) }
                for i in 0..<3 { for j in 0..<3 {
                    let v=[a,b,c]
                    if crosses(t[i],t[(i+1)%3],v[j],v[(j+1)%3],epsilon:epsilon) { try reject(.overlap) }
                } }
            }
        }
        return Candidate(vertices:vertices,triangles:cap,part:part)
    }
    private static func orient(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>)->Double { (b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x) }
    private static func crosses(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,_ d:SIMD2<Double>,epsilon:Double)->Bool {
        let ab=(orient(a,b,c),orient(a,b,d)),cd=(orient(c,d,a),orient(c,d,b))
        return ((ab.0>epsilon && ab.1 < -epsilon)||(ab.0 < -epsilon && ab.1>epsilon)) && ((cd.0>epsilon && cd.1 < -epsilon)||(cd.0 < -epsilon && cd.1>epsilon))
    }
    private static func intersects(_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,_ d:SIMD2<Double>,epsilon:Double)->Bool {
        if crosses(a,b,c,d,epsilon:epsilon) { return true }
        func on(_ p:SIMD2<Double>,_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Bool {
            abs(orient(a,b,p))<=epsilon && simd_dot(p-a,p-b)<=epsilon
        }
        return on(a,c,d)||on(b,c,d)||on(c,a,b)||on(d,a,b)
    }
    private static func strictlyInside(_ p:SIMD2<Double>,_ a:SIMD2<Double>,_ b:SIMD2<Double>,_ c:SIMD2<Double>,epsilon:Double)->Bool {
        let values=[orient(a,b,p),orient(b,c,p),orient(c,a,p)]
        return values.allSatisfy({ $0>epsilon }) || values.allSatisfy({ $0 < -epsilon })
    }
    private static func triangulate(_ polygon:[SIMD2<Double>],epsilon:Double)throws->[Int] {
        let area=polygon.indices.reduce(0.0) { $0+orient(.zero,polygon[$1],polygon[($1+1)%polygon.count]) },sign=area>0 ? 1.0 : -1.0
        guard abs(area)>epsilon else { try reject(.complexity) }
        var left=Array(polygon.indices),result:[Int]=[]
        while left.count>3 {
            var clipped=false
            for i in left.indices {
                let a=left[(i+left.count-1)%left.count],b=left[i],c=left[(i+1)%left.count]
                guard orient(polygon[a],polygon[b],polygon[c])*sign>epsilon else { continue }
                let occupied=left.contains { point in
                    guard point != a,point != b,point != c else { return false }
                    let p=polygon[point],v=[orient(polygon[a],polygon[b],p),orient(polygon[b],polygon[c],p),orient(polygon[c],polygon[a],p)]
                    return v.allSatisfy { $0*sign >= -epsilon }
                }
                guard !occupied else { continue }
                result += [a,b,c];left.remove(at:i);clipped=true;break
            }
            guard clipped else { try reject(.complexity) }
        }
        guard orient(polygon[left[0]],polygon[left[1]],polygon[left[2]])*sign>epsilon else { try reject(.complexity) }
        return result+left
    }
}

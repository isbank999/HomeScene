import Foundation
import simd

/// Keep box in the unmodified model's parent-space bounds, before tilt/placement.
struct FurnitureMeshCleanup:Codable,Equatable,Hashable,Sendable {
    var lower:[Double]=[0,0,0]
    var upper:[Double]=[1,1,1]
    var minimumIslandAreaRatio:Double=0
    var boundaryMode:FurnitureBoundaryMode?=nil
    var localDeformations:[FurnitureLocalDeformation]?=nil
    var isIdentity:Bool { self == Self() }
    var isValid:Bool {
        lower.count == 3 && upper.count == 3 && (lower+upper).allSatisfy { $0.isFinite && (0...1).contains($0) }
        && (0..<3).allSatisfy { upper[$0]-lower[$0] >= 0.01-1e-9 }
        && (localDeformations.map { $0.count<=8 && $0.allSatisfy(\.isValid) } ?? true)
        && minimumIslandAreaRatio.isFinite && (0...0.005).contains(minimumIslandAreaRatio)
    }
    var crops:Bool { lower != [0,0,0] || upper != [1,1,1] }
}
struct FurnitureCleanupReport:Equatable,Sendable {
    let sourceTriangles:Int
    let outputTriangles:Int
    let clippedSourceTriangles:Int
    let removedIslands:Int
    var boundary:FurnitureBoundaryReport?=nil
    var deformation:FurnitureDeformationReport?=nil
    var summary:String { "保留 \(outputTriangles) 个面 · 裁切涉及 \(clippedSourceTriangles) 个原面 · 移除 \(removedIslands) 块小碎片" }
}
enum FurnitureCleanupFailure:LocalizedError {
    case invalid,unsupported,tooComplex,empty,timeout,deformation
    var errorDescription:String? {
        switch self {
        case .deformation:return "此推拉会使部分网格翻转或塌陷，请减小范围或推拉量；原模型保留"
        case .invalid:return "清理参数或网格数据无效"
        case .unsupported:return "此模型包含暂不支持的动画、实例变换或特殊顶点数据，未进行清理"
        case .tooComplex:return "此模型超出本版清理的复杂度上限，请先使用较低精度的家具模型"
        case .empty:return "此范围会清空模型，请扩大保留范围或降低碎片筛选强度"
        case .timeout:return "清理超时，请缩小模型或降低处理范围后重试"
        }
    }
}
struct FurnitureMeshVertex:Sendable {
    var position:SIMD3<Float>
    var reference:SIMD3<Double>
    var normal:SIMD3<Float>?
    var tangent:SIMD3<Float>?
    var bitangent:SIMD3<Float>?
    var uv:SIMD2<Float>?
    func mixed(with b:Self,t:Double)->Self {
        let f=Float(t)
        func vector(_ a:SIMD3<Float>?,_ b:SIMD3<Float>?)->SIMD3<Float>? {
            guard let a,let b else { return nil };let v=a+(b-a)*f
            return simd_length_squared(v)>0.00000001 ? simd_normalize(v) : a
        }
        return Self(position:position+(b.position-position)*f,reference:reference+(b.reference-reference)*t,
                    normal:vector(normal,b.normal),tangent:vector(tangent,b.tangent),bitangent:vector(bitangent,b.bitangent),
                    uv:uv.flatMap { a in b.uv.map { a+($0-a)*f } })
    }
    var isValid:Bool {
        [position.x,position.y,position.z].allSatisfy(\.isFinite) && [reference.x,reference.y,reference.z].allSatisfy { $0.isFinite && abs($0)<=100000 }
        && [normal,tangent,bitangent].allSatisfy { v in v.map { [$0.x,$0.y,$0.z].allSatisfy(\.isFinite) } ?? true }
        && (uv.map { [$0.x,$0.y].allSatisfy(\.isFinite) } ?? true)
    }
}
struct FurnitureMeshPartData:Sendable {
    let node:Int
    let material:Int
    var vertices:[FurnitureMeshVertex]
    var indices:[UInt32]
    var localFromReference:simd_double3x3=matrix_identity_double3x3
}
struct FurnitureCleanupResult:Sendable {
    let parts:[FurnitureMeshPartData]
    let report:FurnitureCleanupReport
}

/// CPU work only. Clips triangles without caps, interpolates attributes, then filters small islands.
enum FurnitureCleanupEngine {
    static let maximumTriangles=200_000
    static let maximumVertices=600_000
    static let maximumParts=256
    private struct Triangle { let part:Int;let indices:SIMD3<UInt32>;let area:Double }
    private struct PositionKey:Hashable {
        let x:Int64;let y:Int64;let z:Int64
        init(_ p:SIMD3<Double>,step:Double) { x=Int64((p.x/step).rounded());y=Int64((p.y/step).rounded());z=Int64((p.z/step).rounded()) }
    }
    private struct DisjointSet {
        var parent:[Int]
        var rank:[UInt8]
        init(_ count:Int) { parent=Array(0..<count);rank=Array(repeating:0,count:count) }
        mutating func root(_ i:Int)->Int {
            var p=i
            while parent[p] != p { parent[p]=parent[parent[p]];p=parent[p] }
            return p
        }
        mutating func join(_ a:Int,_ b:Int) {
            var a=root(a),b=root(b);guard a != b else { return }
            if rank[a]<rank[b] { swap(&a,&b) };parent[b]=a;if rank[a]==rank[b] { rank[a] += 1 }
        }
    }
    static func process(_ input:[FurnitureMeshPartData],bounds:FurnitureModelBounds,options:FurnitureMeshCleanup)throws->FurnitureCleanupResult {
        guard options.isValid,bounds.isValid,!input.isEmpty else { throw FurnitureCleanupFailure.invalid }
        guard input.count<=maximumParts,input.reduce(0,{$0+$1.vertices.count})<=maximumVertices,
              input.reduce(0,{$0+$1.indices.count/3})<=maximumTriangles else { throw FurnitureCleanupFailure.tooComplex }
        let start=Date()
        func check()throws { try Task.checkCancellation();guard Date().timeIntervalSince(start)<20 else { throw FurnitureCleanupFailure.timeout } }
        let low=SIMD3<Double>((0..<3).map { bounds.min[$0]+bounds.size[$0]*options.lower[$0] })
        let high=SIMD3<Double>((0..<3).map { bounds.min[$0]+bounds.size[$0]*options.upper[$0] })
        let epsilon=max(bounds.size.max()!*1e-9,1e-10)
        func clip(_ polygon:[FurnitureMeshVertex],axis:Int,bound:Double,sign:Double)->[FurnitureMeshVertex] {
            guard var a=polygon.last else { return [] };var result:[FurnitureMeshVertex]=[]
            var da=(a.reference[axis]-bound)*sign
            for b in polygon {
                let db=(b.reference[axis]-bound)*sign,aInside=da >= -epsilon,bInside=db >= -epsilon
                if aInside != bInside {
                    let t=min(1,max(0,da/(da-db)));result.append(a.mixed(with:b,t:t))
                }
                if bInside { result.append(b) };a=b;da=db
            }
            return result
        }
        var output:[FurnitureMeshPartData]=[],triangles:[Triangle]=[],sourceCount=0,clipped=0,vertexCount=0
        for (pi,part) in input.enumerated() {
            try check()
            guard part.indices.count%3 == 0,part.node>=0,part.material>=0,part.vertices.allSatisfy(\.isValid),
                  part.indices.allSatisfy({ Int($0)<part.vertices.count }) else { throw FurnitureCleanupFailure.invalid }
            if let first=part.vertices.first {
                guard part.vertices.allSatisfy({ ($0.normal == nil)==(first.normal == nil) && ($0.uv == nil)==(first.uv == nil) && ($0.tangent == nil)==(first.tangent == nil) && ($0.bitangent == nil)==(first.bitangent == nil) }) else { throw FurnitureCleanupFailure.invalid }
            }
            var next=FurnitureMeshPartData(node:part.node,material:part.material,vertices:[],indices:[],localFromReference:part.localFromReference)
            for offset in stride(from:0,to:part.indices.count,by:3) {
                sourceCount += 1;if sourceCount%256 == 0 { try check() }
                var polygon=(0..<3).map { part.vertices[Int(part.indices[offset+$0])] }
                if options.crops {
                    if polygon.contains(where:{ p in (0..<3).contains { p.reference[$0]<low[$0]-epsilon || p.reference[$0]>high[$0]+epsilon } }) { clipped += 1 }
                    for axis in 0..<3 { polygon=clip(polygon,axis:axis,bound:low[axis],sign:1);polygon=clip(polygon,axis:axis,bound:high[axis],sign:-1) }
                }
                guard polygon.count>=3 else { continue }
                vertexCount += polygon.count
                guard vertexCount<=maximumVertices*2 else { throw FurnitureCleanupFailure.tooComplex }
                let base=UInt32(next.vertices.count);next.vertices += polygon
                for j in 1..<(polygon.count-1) {
                    let area=simd_length(simd_cross(polygon[j].reference-polygon[0].reference,polygon[j+1].reference-polygon[0].reference))/2
                    guard area.isFinite else { throw FurnitureCleanupFailure.invalid };if area<=1e-16 { continue }
                    triangles.append(Triangle(part:pi,indices:[base,base+UInt32(j),base+UInt32(j+1)],area:area))
                    guard triangles.count<=maximumTriangles*2 else { throw FurnitureCleanupFailure.tooComplex }
                }
            }
            output.append(next)
        }
        guard !triangles.isEmpty else { throw FurnitureCleanupFailure.empty }
        var removed:Set<Int>=[],set=DisjointSet(triangles.count)
        if options.minimumIslandAreaRatio>0 {
            var owners:[PositionKey:Int]=[:]
            let step=max(bounds.size.max()!*1e-7,1e-7)
            for (i,t) in triangles.enumerated() {
                if i%256 == 0 { try check() }
                for k in 0..<3 {
                    let key=PositionKey(output[t.part].vertices[Int(t.indices[k])].reference,step:step)
                    if let owner=owners[key] { set.join(i,owner) } else { owners[key]=i }
                }
            }
            var areas:[Int:Double]=[:];let total=triangles.reduce(0,{$0+$1.area})
            for (i,t) in triangles.enumerated() { areas[set.root(i),default:0] += t.area }
            removed=Set(areas.compactMap { $0.value<total*options.minimumIslandAreaRatio ? $0.key : nil })
        }
        for (i,t) in triangles.enumerated() where !removed.contains(set.root(i)) { output[t.part].indices += [t.indices.x,t.indices.y,t.indices.z] }
        var kept:[FurnitureMeshPartData]=[]
        for var part in output where !part.indices.isEmpty {
            try check();var vertices:[FurnitureMeshVertex]=[],map:[UInt32:UInt32]=[:],indices:[UInt32]=[]
            for (i,index) in part.indices.enumerated() {
                if i%1024 == 0 { try check() }
                if let next=map[index] { indices.append(next) }
                else { let next=UInt32(vertices.count);map[index]=next;indices.append(next);vertices.append(part.vertices[Int(index)]) }
            }
            part.vertices=vertices;part.indices=indices;kept.append(part)
        }
        guard !kept.isEmpty else { throw FurnitureCleanupFailure.empty }
        var boundary:FurnitureBoundaryReport?
        if let mode=options.boundaryMode {
            let result=try FurnitureBoundaryRepair.process(kept,bounds:bounds,fill:mode == .smallPlanarHoles,crop:options,check:check)
            kept=result.parts;boundary=result.report
        }
        var deformation:FurnitureDeformationReport?
        if let strokes=options.localDeformations,!strokes.isEmpty {
            let result=try FurnitureLocalDeformer.process(kept,bounds:bounds,strokes:strokes,check:check)
            kept=result.parts;deformation=result.report
        }
        return FurnitureCleanupResult(parts:kept,report:FurnitureCleanupReport(sourceTriangles:sourceCount,outputTriangles:kept.reduce(0,{$0+$1.indices.count/3}),clippedSourceTriangles:clipped,removedIslands:removed.count,boundary:boundary,deformation:deformation))
    }
}

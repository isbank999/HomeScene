import Foundation
import ModelIO
import simd

struct NativeRoomTileReport:Codable,Sendable {
    enum Status:String,Codable { case combined,fallback }
    let status:Status,requestedCells:Int,sharedPlanes:Int,sampledPlanes:Int
    let maximumGapMeters:Double?
    var reason:String?
    var baselineSeconds:Double?
    var detailSeconds:Double?
    var usdMetadata:String {
        guard let data=try? JSONEncoder().encode(self) else { return "" }
        return " string homesceneTilingV1 = \"\(data.base64EncodedString())\""
    }
}

enum NativeRoomTilePolicy {
    /// Native crops changed their shared boundary in real captures. Keep this
    /// research path out of ordinary scans until the seam acceptance passes.
    static var experimentallyEnabled:Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--native-tiles-experiment")
        #else
        return false
        #endif
    }
    static let maximumExtraSeconds=120.0
    static func canAttempt(baselineSeconds:Double,views:Int)->Bool {
        baselineSeconds.isFinite && baselineSeconds>=0 && baselineSeconds<=60 && views>=12
    }
}

struct NativeRoomTilePlan:Codable,Sendable {
    struct Cell:Codable,Sendable {
        let index:Int,x:Int,z:Int,low:[Double],high:[Double]
    }
    let cells:[Cell]
    static func adaptive(model:URL,low:[Double],high:[Double])throws->Self? {
        guard low.count==3,high.count==3 else { return nil }
        let whole=Cell(index:0,x:0,z:0,low:low,high:high)
        let surface=try NativeRoomTileSurface.load(model,cell:whole)
        guard let cut=try NativeRoomPartition.bestCut(vertices:surface.vertices,indices:surface.indices) else { return nil }
        var a=high,b=low;a[cut.axis]=cut.position;b[cut.axis]=cut.position
        return .init(cells:[.init(index:0,x:0,z:0,low:low,high:a),.init(index:1,x:cut.axis==0 ? 1:0,z:cut.axis==2 ? 1:0,low:b,high:high)])
    }
    /// Bounded automatic partition in the reconstruction session's own frame.
    /// Exact shared planes: no per-tile centering, guessed scale or overlap.
    static func make(low:[Double],high:[Double])->Self? {
        guard low.count==3,high.count==3,zip(low,high).allSatisfy({ $0.isFinite && $1.isFinite && abs($0)<100 && abs($1)<100 && $1>$0 }),
              high[0]-low[0]<=12,high[2]-low[2]<=12,high[1]-low[1]<=6 else { return nil }
        let width=high[0]-low[0],depth=high[2]-low[2]
        var nx=1,nz=1
        while max(width/Double(nx),depth/Double(nz))>1.8 {
            if width/Double(nx)>=depth/Double(nz),(nx+1)*nz<=4 { nx+=1 }
            else if nx*(nz+1)<=4 { nz+=1 }
            else { break }
        }
        guard nx*nz>1 else { return nil }
        var cells=[Cell]()
        for z in 0..<nz { for x in 0..<nx {
            let a=[low[0]+width*Double(x)/Double(nx),low[1],low[2]+depth*Double(z)/Double(nz)]
            let b=[low[0]+width*Double(x+1)/Double(nx),high[1],low[2]+depth*Double(z+1)/Double(nz)]
            cells.append(.init(index:cells.count,x:x,z:z,low:a,high:b))
        } }
        return .init(cells:cells)
    }
}

enum NativeRoomTileFailure:Error { case unsupported,geometry,seam,limit }
struct NativeRoomTileSurface:Sendable {
    let vertices:[SIMD3<Double>],indices:[UInt32]
    static func load(_ url:URL,cell:NativeRoomTilePlan.Cell)throws->Self {
        try autoreleasepool {
        let asset=MDLAsset(url:url),meshes=asset.childObjects(of:MDLMesh.self).compactMap { $0 as? MDLMesh }
        guard !meshes.isEmpty,meshes.count<=16 else { throw NativeRoomTileFailure.unsupported }
        var positions=[SIMD3<Double>](),indices=[UInt32]()
        for mesh in meshes {
            try Task.checkCancellation()
            guard positions.count+mesh.vertexCount<=100_000,
                  let a=mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributePosition,as:.float3),a.stride>=12 else { throw NativeRoomTileFailure.limit }
            let base=UInt32(positions.count),m=MDLTransform.globalTransform(with:mesh,atTime:0)
            for i in 0..<mesh.vertexCount {
                let p=a.dataStart.advanced(by:i*a.stride)
                let v=m*SIMD4<Float>(p.load(as:Float.self),p.load(fromByteOffset:4,as:Float.self),p.load(fromByteOffset:8,as:Float.self),1)
                let point=SIMD3<Double>(Double(v.x),Double(v.y),Double(v.z))
                guard (0..<3).allSatisfy({ point[$0].isFinite && point[$0]>=cell.low[$0]-0.002 && point[$0]<=cell.high[$0]+0.002 }) else { throw NativeRoomTileFailure.geometry }
                positions.append(point)
            }
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                guard submesh.geometryType == .triangles,submesh.indexCount%3==0,indices.count+submesh.indexCount<=300_000 else { throw NativeRoomTileFailure.limit }
                let data=submesh.indexBuffer.map().bytes
                for i in 0..<submesh.indexCount {
                    let index:UInt32
                    switch submesh.indexType {
                    case .uInt8:index=UInt32(data.load(fromByteOffset:i,as:UInt8.self))
                    case .uInt16:index=UInt32(data.load(fromByteOffset:i*2,as:UInt16.self))
                    case .uInt32:index=data.load(fromByteOffset:i*4,as:UInt32.self)
                    default:throw NativeRoomTileFailure.unsupported
                    }
                    guard Int(index)<mesh.vertexCount else { throw NativeRoomTileFailure.geometry };indices.append(base+index)
                }
            }
        }
        guard !indices.isEmpty else { throw NativeRoomTileFailure.geometry }
        return .init(vertices:positions,indices:indices)
        }
    }
    private func boundary(axis:Int,plane:Double)throws->[(SIMD3<Double>,SIMD3<Double>)] {
        var result=[(SIMD3<Double>,SIMD3<Double>)](),seen=Set<String>()
        for i in stride(from:0,to:indices.count,by:3) {
            if i%3072==0 { try Task.checkCancellation() }
            let ids=Array(indices[i..<i+3]),p=ids.map { vertices[Int($0)] }
            // Thin triangles can lie within the plane tolerance while belonging
            // to the real surface. Reject only faces parallel to the cut plane.
            let normal=simd_cross(p[1]-p[0],p[2]-p[0]),length=simd_length(normal)
            if p.allSatisfy({ abs($0[axis]-plane)<=0.001 }),length>1e-6,abs(normal[axis])/length>0.9999 { throw NativeRoomTileFailure.seam }
            for (a,b) in [(0,1),(1,2),(2,0)] where abs(p[a][axis]-plane)<=0.001 && abs(p[b][axis]-plane)<=0.001 {
                let key="\(min(ids[a],ids[b])):\(max(ids[a],ids[b]))"
                if seen.insert(key).inserted { result.append((p[a],p[b])) }
                guard result.count<=4096 else { throw NativeRoomTileFailure.limit }
            }
        }
        return result
    }
    struct Check:Codable,Sendable { let sharedPlanes:Int,sampledPlanes:Int,samples:Int,maximumGapMeters:Double }
    static func validate(_ surfaces:[Self],plan:NativeRoomTilePlan)throws->Check {
        guard surfaces.count==plan.cells.count,(2...4).contains(surfaces.count),surfaces.reduce(0,{ $0+$1.vertices.count })<=300_000 else { throw NativeRoomTileFailure.limit }
        for (surface,cell) in zip(surfaces,plan.cells) {
            guard !surface.indices.isEmpty,surface.indices.count%3==0,surface.indices.allSatisfy({ Int($0)<surface.vertices.count }),
                  surface.vertices.allSatisfy({ p in (0..<3).allSatisfy { p[$0].isFinite && p[$0]>=cell.low[$0]-0.002 && p[$0]<=cell.high[$0]+0.002 } }) else { throw NativeRoomTileFailure.geometry }
        }
        var planes=0,sampled=0,samples=0,maxGap=0.0
        for i in surfaces.indices { for j in surfaces.indices where j>i {
            let a=plan.cells[i],b=plan.cells[j]
            let axis:Int
            if a.z==b.z,abs(a.high[0]-b.low[0])<1e-7 { axis=0 }
            else if a.x==b.x,abs(a.high[2]-b.low[2])<1e-7 { axis=2 }
            else { continue }
            planes+=1;let p=a.high[axis]
            let left=try surfaces[i].boundary(axis:axis,plane:p),right=try surfaces[j].boundary(axis:axis,plane:p)
            if left.isEmpty && right.isEmpty { continue }
            guard !left.isEmpty,!right.isEmpty else { throw NativeRoomTileFailure.seam };sampled+=1
            for (from,to) in [(left,right),(right,left)] {
                for (start,end) in from {
                    let count=max(1,Int(ceil(simd_distance(start,end)/0.05)))
                    guard count<=256 else { throw NativeRoomTileFailure.limit }
                    for k in 0...count {
                        try Task.checkCancellation();samples+=1
                        guard samples<=8192 else { throw NativeRoomTileFailure.limit }
                        let q=start+(end-start)*Double(k)/Double(count)
                        var best=Double.infinity
                        for (c,d) in to {
                            let delta=d-c,n=simd_length_squared(delta)
                            let t=n>1e-16 ? min(1,max(0,simd_dot(q-c,delta)/n)):0
                            best=min(best,simd_length_squared(q-(c+t*delta)))
                        }
                        guard best<=0.005*0.005 else { throw NativeRoomTileFailure.seam };maxGap=max(maxGap,sqrt(best))
                    }
                }
            }
        } }
        return .init(sharedPlanes:planes,sampledPlanes:sampled,samples:samples,maximumGapMeters:maxGap)
    }
}

enum NativeRoomTileArchive {
    static func assemble(models:[URL],plan:NativeRoomTilePlan,directory:URL)throws->(URL,NativeRoomTileReport) {
        guard models.count==plan.cells.count,(2...4).contains(models.count) else { throw NativeRoomTileFailure.geometry }
        let surfaces=try zip(models,plan.cells).map { try NativeRoomTileSurface.load($0.0,cell:$0.1) }
        let check=try NativeRoomTileSurface.validate(surfaces,plan:plan)
        var files=[(name:String,url:URL)](),prims=""
        for (i,model) in models.enumerated() {
            try Task.checkCancellation()
            let folder=directory.appendingPathComponent("extracted-\(i)"),entries=try NativeRoomArchive.extract(model,to:folder)
            guard let root=entries.first,["usdc","usda"].contains((root.name as NSString).pathExtension) else { throw NativeRoomTileFailure.unsupported }
            files+=entries.map { ("Tiles/\(i)/"+$0.name,folder.appendingPathComponent($0.name)) }
            prims+=" def Xform \"Tile\(i)\" (prepend references = @Tiles/\(i)/\(root.name)@) {}\n"
        }
        let report=try JSONEncoder().encode(check)
        let root=directory.appendingPathComponent("SolidScan.usda")
        try Data(("#usda 1.0\n(defaultPrim = \"RoomTiles\"\n metersPerUnit = 1\n upAxis = \"Y\"\n customLayerData = { string homesceneTileSeamsV1 = \""+report.base64EncodedString()+"\" })\ndef Xform \"RoomTiles\" {\n"+prims+"}\n").utf8).write(to:root)
        let output=directory.appendingPathComponent("tiled.usdz")
        try SolidScanStoredArchive.write([("SolidScan.usda",root)]+files,to:output)
        return (output,.init(status:.combined,requestedCells:models.count,sharedPlanes:check.sharedPlanes,sampledPlanes:check.sampledPlanes,maximumGapMeters:check.maximumGapMeters))
    }
}

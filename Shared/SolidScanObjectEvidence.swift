import Foundation
import CryptoKit
import simd

/// Measurements of uniquely associated scan surfaces, not recognition scores or
/// a claim that the entire object (including hidden sides) has been captured.
struct SolidScanObjectObservation: Codable, Equatable, Sendable, Identifiable {
    let id:UUID
    let category:String
    let triangleCount:Int
    let ambiguousTriangleCount:Int
    let observedColorTriangleCount:Int
    let surfaceArea:Double
    let observedColorArea:Double
    let localBounds:[Double]?
    let dominantRGB:UInt32?
    var shapeMatch:SolidFurnitureShapeMatch? = nil
    var photoEvidence:SolidObjectPhotoEvidence? = nil
    var colorCoverage:Double { surfaceArea>0 ? observedColorArea/surfaceArea:0 }
    var statusText:String {
        if triangleCount>0 { return "已对应实景表面" }
        return ambiguousTriangleCount>0 ? "范围重叠，保留扫描原样":"实景对应不足，保留扫描原样"
    }
    var isValid:Bool {
        guard !category.isEmpty,category.count<=128,(0...SolidScanSnapshot.maxTriangles).contains(triangleCount),
              (0...SolidScanSnapshot.maxTriangles).contains(ambiguousTriangleCount),
              (0...triangleCount).contains(observedColorTriangleCount),surfaceArea.isFinite,observedColorArea.isFinite,
              surfaceArea>=0,surfaceArea<=1e12,observedColorArea>=0,observedColorArea<=surfaceArea+1e-8,
              shapeMatch.map({ $0.isValid && $0.candidates.allSatisfy { $0.category==category } }) ?? true,
              photoEvidence.map(\.isValid) ?? true else { return false }
        if triangleCount==0 { return surfaceArea==0 && observedColorArea==0 && localBounds==nil && dominantRGB==nil && observedColorTriangleCount==0 && photoEvidence==nil }
        guard surfaceArea>0,let b=localBounds,b.count==6,b.allSatisfy({ $0.isFinite && abs($0)<=1000 }),
              (0..<3).allSatisfy({ b[$0]<=b[$0+3] }) else { return false }
        return observedColorTriangleCount==0 ? observedColorArea==0 && dominantRGB==nil : observedColorArea>0 && dominantRGB.map { $0<=0xffffff } == true
    }
}

struct SolidScanObjectEvidence: Codable, Equatable, Sendable {
    static let maximumObjects=128
    static let maximumMetadataBytes=180_000
    static let metadataKey="homesceneObjectEvidenceV1"
    let version:Int
    let semanticDigest:String
    let triangleCount:Int
    let ambiguousTriangleCount:Int
    let objects:[SolidScanObjectObservation]
    var assignedTriangleCount:Int { objects.reduce(0) { $0+$1.triangleCount } }
    var isValid:Bool {
        version==1 && SceneObjectCatalog.isDigest(semanticDigest) && (1...SolidScanSnapshot.maxTriangles).contains(triangleCount)
        && (0...triangleCount).contains(ambiguousTriangleCount) && objects.count<=Self.maximumObjects
        && Set(objects.map(\.id)).count==objects.count && objects.allSatisfy(\.isValid)
        && assignedTriangleCount<=triangleCount && ambiguousTriangleCount<=triangleCount-assignedTriangleCount
    }
    func matches(_ catalog:SceneObjectCatalog)->Bool {
        let furniture=catalog.objects.filter { $0.kind == .furniture }
        return isValid && catalog.isValid && semanticDigest==catalog.scanDigest && furniture.count==objects.count
            && objects.allSatisfy { entry in furniture.contains { $0.id==entry.id && $0.category==entry.category } }
    }
    func encodedMetadata()throws->String {
        guard isValid else { throw SolidScanMeshError.invalidGeometry }
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        var bytes=try encoder.encode(self)
        if bytes.count>Self.maximumMetadataBytes {
            var base=objects
            for i in base.indices { base[i].shapeMatch=nil;base[i].photoEvidence=nil }
            bytes=try encoder.encode(Self(version:version,semanticDigest:semanticDigest,triangleCount:triangleCount,ambiguousTriangleCount:ambiguousTriangleCount,objects:base))
        }
        guard bytes.count<=Self.maximumMetadataBytes else { throw SolidScanMeshError.limit }
        return bytes.base64EncodedString()
    }
    /// Optional USD layer metadata travels inside the existing model asset.
    /// Legacy files have no evidence. A stale or corrupt record is never used.
    static func read(modelURL:URL,catalog:SceneObjectCatalog,rootPrefix:Data?=nil)throws->Self? {
        let prefix=try rootPrefix ?? SolidScanStoredArchive.rootLayerPrefix(modelURL,maximumBytes:256_000)
        guard let text=String(data:prefix,encoding:.utf8) else { return nil }
        let marker="string \(metadataKey) = \""
        guard let start=text.range(of:marker)?.upperBound,let end=text[start...].firstIndex(of:"\"") else { return nil }
        let base64=String(text[start..<end])
        guard base64.utf8.count<=maximumMetadataBytes*4/3+4,
              let data=Data(base64Encoded:base64),data.count<=maximumMetadataBytes else { throw SolidScanMeshError.invalidGeometry }
        let report=try JSONDecoder().decode(Self.self,from:data)
        guard report.matches(catalog) else { throw SolidScanMeshError.invalidGeometry }
        return report
    }
}

/// Whole triangles only: overlapping or structurally ambiguous faces stay in
/// the original unassigned mesh. All surfaces are exported exactly once.
struct SolidScanObjectPartition:Sendable {
    let evidence:SolidScanObjectEvidence
    let assignments:[UUID:[Int16]]
    func matches(_ snapshot:SolidScanSnapshot)->Bool {
        guard evidence.isValid,evidence.triangleCount==snapshot.statistics.triangleCount,assignments.count==snapshot.chunks.count else { return false }
        var counts=[Int](repeating:0,count:evidence.objects.count)
        for chunk in snapshot.chunks {
            guard let a=assignments[chunk.id],a.count==chunk.indices.count/3 else { return false }
            for i in a where i != -1 {
                guard counts.indices.contains(Int(i)) else { return false };counts[Int(i)]+=1
            }
        }
        return counts==evidence.objects.map(\.triangleCount)
    }
    private struct Cell:Hashable {
        let x:Int,y:Int,z:Int
        init(_ p:SIMD3<Double>) { x=Int(floor(p.x/0.5));y=Int(floor(p.y/0.5));z=Int(floor(p.z/0.5)) }
        init(_ x:Int,_ y:Int,_ z:Int) { self.x=x;self.y=y;self.z=z }
    }
    private struct Region {
        let object:SceneObject
        let inverse:simd_double4x4
        let half:SIMD3<Double>
        let cells:[Cell]
        init?(_ object:SceneObject) {
            guard object.isValid,object.dimensions.allSatisfy({ $0<=100 }),
                  object.transform.allSatisfy({ abs($0)<=10_000 }) else { return nil }
            let t=object.transform,m=simd_double4x4((0..<4).map { SIMD4(t[$0*4],t[$0*4+1],t[$0*4+2],t[$0*4+3]) })
            guard abs(simd_determinant(m))>1e-8 else { return nil }
            inverse=m.inverse;self.object=object
            half=SIMD3(object.dimensions[0],object.dimensions[1],object.dimensions[2])/2+SIMD3(repeating:0.025)
            var low=SIMD3<Double>(repeating:.infinity),high=SIMD3<Double>(repeating:-.infinity)
            for x in [-1.0,1] { for y in [-1.0,1] { for z in [-1.0,1] {
                let p=m*SIMD4(half*SIMD3(x,y,z),1),v=SIMD3(p.x,p.y,p.z)
                low=simd_min(low,v);high=simd_max(high,v)
            } } }
            let a=Cell(low),b=Cell(high)
            guard b.x-a.x<128,b.y-a.y<128,b.z-a.z<128,
                  (b.x-a.x+1)*(b.y-a.y+1)*(b.z-a.z+1)<=4096 else { return nil }
            var result:[Cell]=[]
            for x in a.x...b.x { for y in a.y...b.y { for z in a.z...b.z { result.append(Cell(x,y,z)) } } }
            cells=result
        }
        func local(_ p:SIMD3<Double>)->SIMD3<Double> { let q=inverse*SIMD4(p,1);return SIMD3(q.x,q.y,q.z) }
        func contains(_ p:SIMD3<Double>)->Bool { let q=simd_abs(local(p));return q.x<=half.x && q.y<=half.y && q.z<=half.z }
    }
    private struct Accumulator {
        struct Bin { var area=0.0;var sample:UInt32;var sampleArea=0.0 }
        var faces=0,ambiguous=0,colored=0,area=0.0,colorArea=0.0
        var low=SIMD3<Double>(repeating:.infinity),high=SIMD3<Double>(repeating:-.infinity)
        var bins:[UInt16:Bin]=[:]
        mutating func add(_ points:[SIMD3<Double>],area:Double,color:UInt32?) {
            faces+=1;self.area+=area
            for p in points { low=simd_min(low,p);high=simd_max(high,p) }
            guard let color,color<=0xffffff else { return }
            colored+=1;colorArea+=area
            let red=(color>>20)&15,green=(color>>12)&15,blue=(color>>4)&15
            let key=UInt16(red*256+green*16+blue)
            var b=bins[key] ?? Bin(sample:color)
            b.area+=area
            if area>b.sampleArea || (area==b.sampleArea && color<b.sample) { b.sample=color;b.sampleArea=area }
            bins[key]=b
        }
        func record(_ object:SceneObject)->SolidScanObjectObservation {
            let dominant=bins.sorted { $0.value.area == $1.value.area ? $0.key<$1.key:$0.value.area>$1.value.area }.first?.value.sample
            return .init(id:object.id,category:object.category,triangleCount:faces,ambiguousTriangleCount:ambiguous,
                         observedColorTriangleCount:colored,surfaceArea:area,observedColorArea:colorArea,
                         localBounds:faces==0 ? nil:[low.x,low.y,low.z,high.x,high.y,high.z],dominantRGB:dominant)
        }
    }
    static func prepare(snapshot:SolidScanSnapshot,catalog:SceneObjectCatalog,maximumCandidateChecks:Int = 2_000_000)throws->Self? {
        try Task.checkCancellation()
        let started=ProcessInfo.processInfo.systemUptime
        let snapshot=try snapshot.validated()
        let objects=catalog.objects.filter { $0.kind == .furniture }.sorted { $0.id.uuidString<$1.id.uuidString }
        guard catalog.isValid,!objects.isEmpty,objects.count<=SolidScanObjectEvidence.maximumObjects,catalog.objects.count<=640,
              catalog.objects.allSatisfy({ $0.category.utf8.count<=512 }) else { return nil }
        var furniture:[Region]=[],blockers:[Region]=[],references=0
        for object in objects+catalog.objects.filter({ $0.kind != .furniture }) {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime-started<3,let region=Region(object) else { return nil }
            references+=region.cells.count;guard references<=100_000 else { return nil }
            if object.kind == .furniture { furniture.append(region) } else { blockers.append(region) }
        }
        var grid:[Cell:[Int]]=[:],structural:[Cell:[Int]]=[:]
        for (i,r) in furniture.enumerated() { for c in r.cells { grid[c,default:[]].append(i);if grid[c]!.count>32 { return nil } } }
        for (i,r) in blockers.enumerated() { for c in r.cells { structural[c,default:[]].append(i);if structural[c]!.count>32 { return nil } } }
        var accum=objects.map { _ in Accumulator() },assignments:[UUID:[Int16]]=[:],ambiguous=0,partCount=0
        var candidateChecks=0
        for chunk in snapshot.chunks {
            try Task.checkCancellation()
            let t=chunk.transform,m=simd_double4x4((0..<4).map { SIMD4(Double(t[$0*4]),Double(t[$0*4+1]),Double(t[$0*4+2]),Double(t[$0*4+3])) })
            let world=chunk.positions.map { p -> SIMD3<Double> in let q=m*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1);return SIMD3(q.x,q.y,q.z) }
            var assigned=[Int16](repeating:-1,count:chunk.indices.count/3),parts=Set<Int>()
            for f in assigned.indices {
                if f%512==0 { try Task.checkCancellation();if ProcessInfo.processInfo.systemUptime-started>=3 { return nil } }
                let kind=chunk.faceClassifications.isEmpty ? 0:chunk.faceClassifications[f]
                if [1,2,3,6,7].contains(kind) { parts.insert(kind==1 ? -2:kind==2 ? -3:kind==3 ? -4:-1);continue }
                let points=(0..<3).map { world[Int(chunk.indices[f*3+$0])] },center=(points[0]+points[1]+points[2])/3
                let samplePoints=points+[center]
                var possibleSet=Set<Int>()
                for p in samplePoints { possibleSet.formUnion(grid[Cell(p)] ?? []) }
                let possible=possibleSet.sorted()
                candidateChecks+=possible.count;guard candidateChecks<=maximumCandidateChecks else { return nil }
                let candidates=possible.filter { i in points.allSatisfy { furniture[i].contains($0) } }
                guard !candidates.isEmpty else { parts.insert(-1);continue }
                let touched=possible.filter { i in samplePoints.contains { furniture[i].contains($0) } }
                var structuralCandidates=Set<Int>()
                for p in samplePoints { structuralCandidates.formUnion(structural[Cell(p)] ?? []) }
                candidateChecks+=structuralCandidates.count;guard candidateChecks<=maximumCandidateChecks else { return nil }
                let blocked=structuralCandidates.contains { i in
                    let r=blockers[i]
                    if [.door,.window,.opening].contains(r.object.kind) { return samplePoints.contains { r.contains($0) } }
                    return r.contains(center) || points.allSatisfy { r.contains($0) }
                }
                guard candidates.count==1,touched.count==1,!blocked else {
                    ambiguous+=1;for i in touched { accum[i].ambiguous+=1 };parts.insert(-1);continue
                }
                let i=candidates[0],area=simd_length(simd_cross(points[1]-points[0],points[2]-points[0]))/2
                guard area.isFinite,area>1e-12 else { parts.insert(-1);continue }
                accum[i].add(points.map { furniture[i].local($0) },area:area,color:chunk.faceColors.isEmpty ? nil:chunk.faceColors[f])
                assigned[f]=Int16(i);parts.insert(i)
            }
            assignments[chunk.id]=assigned;partCount+=parts.count
            guard partCount<=1536 else { return nil }
        }
        let evidence=SolidScanObjectEvidence(version:1,semanticDigest:catalog.scanDigest,triangleCount:snapshot.statistics.triangleCount,
            ambiguousTriangleCount:ambiguous,objects:objects.indices.map { accum[$0].record(objects[$0]) })
        guard evidence.isValid else { return nil }
        return Self(evidence:evidence,assignments:assignments)
    }
}

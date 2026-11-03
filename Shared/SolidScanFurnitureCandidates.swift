import Foundation
import simd

enum SolidFurnitureFamily:String,Codable,CaseIterable,Sendable {
    case original,soft,slender,leftPedestal,rightPedestal
    var title:String {
        switch self {
        case .original:return "简洁轮廓"
        case .soft:return "厚实轮廓"
        case .slender:return "细框轮廓"
        case .leftPedestal,.rightPedestal:return "桌面与侧柜"
        }
    }
    func recipe(kind:FurnitureCatalogKind,dimensions:[Double])->FurnitureCatalogRecipe? {
        let silhouette:FurnitureCatalogSilhouette=self == .soft || self == .leftPedestal || self == .rightPedestal ? .soft:self == .slender ? .slender:.original
        var appearance:SeatingAppearanceRecipe?
        if self == .leftPedestal || self == .rightPedestal {
            guard kind == .table || kind == .desk else { return nil }
            appearance=SeatingAppearanceRecipe(kind:kind,tableStyle:self == .leftPedestal ? .leftPedestal:.rightPedestal)
        }
        let recipe=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:dimensions,silhouette:silhouette,seatingAppearance:appearance)
        return recipe.isValid ? recipe:nil
    }
}

/// Distances and sample support are geometric measurements, never a calibrated
/// recognition confidence. A candidate is not permission to replace a scan.
struct SolidFurnitureCandidate:Codable,Equatable,Sendable {
    let category:String
    let family:SolidFurnitureFamily
    let headingDegrees:Int
    let medianDistanceMeters:Double
    let percentile90DistanceMeters:Double
    let supportedSampleShare:Double
    var error:Double { medianDistanceMeters+percentile90DistanceMeters*0.25 }
    var isValid:Bool {
        !category.isEmpty && category.utf8.count<=512 && [0,180].contains(headingDegrees)
        && medianDistanceMeters.isFinite && (0...20).contains(medianDistanceMeters)
        && percentile90DistanceMeters.isFinite && (medianDistanceMeters...20).contains(percentile90DistanceMeters)
        && supportedSampleShare.isFinite && (0...1).contains(supportedSampleShare)
        && (![.leftPedestal,.rightPedestal].contains(family) || ["table","desk"].contains(category))
    }
}
struct SolidFurnitureShapeMatch:Codable,Equatable,Sendable {
    enum Status:String,Codable,Sendable { case insufficientGeometry,unsupportedCategory,noSimilarAsset,ambiguous,candidates }
    let version:Int
    let sampledCells:Int
    let normalAxes:Int
    let lowSurfaceCells:Int
    let status:Status
    let candidates:[SolidFurnitureCandidate]
    var requiresReview:Bool { true }
    var statusText:String {
        switch status {
        case .insufficientGeometry:return "已见外形还不足以比较款式"
        case .unsupportedCategory:return "继续保留实物扫描外形"
        case .noSimilarAsset:return "现有款式与实物差异较大"
        case .ambiguous:return "有相近外形，暂时无法区分款式"
        case .candidates:return "已找到几何相近的造型参考"
        }
    }
    var isValid:Bool {
        guard version==1,(0...256).contains(sampledCells),(0...3).contains(normalAxes),(0...512).contains(lowSurfaceCells),
              candidates.count<=2,candidates.allSatisfy(\.isValid),Set(candidates.map { $0.family }).count==candidates.count else { return false }
        if status == .ambiguous || status == .candidates {
            return sampledCells>=24 && normalAxes>=2 && lowSurfaceCells>=2 && (status == .ambiguous ? candidates.count==2:!candidates.isEmpty)
        }
        return candidates.isEmpty
    }
}

enum SolidScanFurnitureMatcher {
    private struct Sample {
        let point:SIMD3<Double>
        var weight:Double
        var representativeWeight:Double
    }
    private struct Collector {
        let object:SceneObject
        let kind:FurnitureCatalogKind
        let inverse:simd_double4x4
        var cells:[Int:Sample]=[:]
        var axes=[Double](repeating:0,count:3)
        var minimumY=Double.infinity,maximumY = -Double.infinity
        mutating func add(_ world:[SIMD3<Double>]) {
            let local=world.map { p -> SIMD3<Double> in
                let q=inverse*SIMD4(p,1)
                return SIMD3(q.x,q.y+object.dimensions[1]/2,q.z)
            }
            let cross=simd_cross(local[1]-local[0],local[2]-local[0]),length=simd_length(cross)
            guard length>1e-10 else { return }
            let normal=simd_abs(cross/length),axis=(0..<3).max { normal[$0]<normal[$1] }!
            axes[axis]+=length/2
            var points=local
            points.append((local[0]+local[1])*0.5)
            points.append((local[1]+local[2])*0.5)
            points.append((local[2]+local[0])*0.5)
            points.append((local[0]+local[1]+local[2])/3.0)
            let weight=length/Double(points.count*2),d=object.dimensions
            for p in points {
                let x=max(0,min(7,Int(floor((p.x/d[0]+0.5)*8))))
                let y=max(0,min(7,Int(floor(p.y/d[1]*8))))
                let z=max(0,min(7,Int(floor((p.z/d[2]+0.5)*8))))
                let key=x+y*8+z*64
                if var old=cells[key] {
                    let total=old.weight+weight
                    if weight>old.representativeWeight { old=Sample(point:p,weight:total,representativeWeight:weight) }
                    else { old.weight=total }
                    cells[key]=old
                } else { cells[key]=Sample(point:p,weight:weight,representativeWeight:weight) }
                minimumY=min(minimumY,p.y);maximumY=max(maximumY,p.y)
            }
        }
        var normalAxes:Int { let area=axes.reduce(0,+);return area>0 ? axes.filter { $0>=area*0.08 }.count:0 }
        var lowCells:Int { cells.values.filter { $0.point.y<=object.dimensions[1]*0.30 }.count }
        var lowQuadrants:Int {
            var quadrants=Set<Int>()
            for sample in cells.values where sample.point.y<=object.dimensions[1]*0.30 {
                let x=sample.point.x>=0 ? 1:0,z=sample.point.z>=0 ? 2:0
                quadrants.insert(x+z)
            }
            return quadrants.count
        }
        var samples:[Sample] {
            let all=cells.sorted { $0.key<$1.key }.map(\.value)
            guard all.count>256 else { return all }
            return (0..<256).map { all[$0*all.count/256] }
        }
    }
    private struct RoundedPart {
        let center:SIMD3<Double>,half:SIMD3<Double>,radius:Double
        init(_ part:FurnitureCatalogPart) {
            center=SIMD3(part.center[0],part.center[1],part.center[2]);half=SIMD3(part.dimensions[0],part.dimensions[1],part.dimensions[2])/2
            radius=max(0,min(part.cornerRadius,min(half.x,min(half.y,half.z))))
        }
        func signedDistance(_ point:SIMD3<Double>)->Double {
            let q=simd_abs(point-center)-(half-SIMD3(repeating:radius))
            return simd_length(simd_max(q,.zero))+min(max(q.x,max(q.y,q.z)),0)-radius
        }
    }
    private static func collector(_ object:SceneObject)->Collector? {
        guard object.isValid,object.dimensions.allSatisfy({ (0.1...20).contains($0) }),
              let kind=FurnitureCatalogKind.suggested(for:object.category) ?? FurnitureCatalogKind(rawValue:object.category),
              !kind.isLight else { return nil }
        let t=object.transform,m=simd_double4x4((0..<4).map { SIMD4(t[$0*4],t[$0*4+1],t[$0*4+2],t[$0*4+3]) })
        let basis=(0..<3).map { c in SIMD3(m[c].x,m[c].y,m[c].z) }
        guard basis.allSatisfy({ abs(simd_length($0)-1)<0.02 }),abs(simd_dot(basis[0],basis[1]))<0.01,
              abs(simd_dot(basis[0],basis[2]))<0.01,abs(simd_dot(basis[1],basis[2]))<0.01,simd_determinant(m)>0.9 else { return nil }
        return Collector(object:object,kind:kind,inverse:m.inverse)
    }
    /// Optional local search. Any budget expiry keeps the complete base evidence
    /// and raw mesh, without returning a partial "best" result as recognition.
    static func enrich(snapshot:SolidScanSnapshot,partition:SolidScanObjectPartition,catalog:SceneObjectCatalog,maximumDistanceChecks:Int = 2_000_000)throws->SolidScanObjectPartition {
        try Task.checkCancellation()
        let snapshot=try snapshot.validated()
        guard partition.matches(snapshot),partition.evidence.matches(catalog),partition.evidence.objects.count<=32 else { return partition }
        let started=ProcessInfo.processInfo.systemUptime
        let map=Dictionary(uniqueKeysWithValues:catalog.objects.map { ($0.id,$0) })
        var collectors=partition.evidence.objects.map { map[$0.id].flatMap(collector) }
        for chunk in snapshot.chunks {
            let t=chunk.transform,m=simd_double4x4((0..<4).map { SIMD4(Double(t[$0*4]),Double(t[$0*4+1]),Double(t[$0*4+2]),Double(t[$0*4+3])) })
            let assignments=partition.assignments[chunk.id]!
            for f in assignments.indices {
                if f%512==0 { try Task.checkCancellation();if ProcessInfo.processInfo.systemUptime-started>=3 { return partition } }
                guard assignments[f]>=0 else { continue }
                let i=Int(assignments[f]);guard collectors[i] != nil else { continue }
                let world=(0..<3).map { v -> SIMD3<Double> in
                    let p=chunk.positions[Int(chunk.indices[f*3+v])],q=m*SIMD4(Double(p[0]),Double(p[1]),Double(p[2]),1)
                    return SIMD3(q.x,q.y,q.z)
                }
                collectors[i]!.add(world)
            }
        }
        var observations=partition.evidence.objects,checks=0
        for i in observations.indices {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime-started<3 else { return partition }
            guard let collector=collectors[i] else {
                observations[i].shapeMatch = .init(version:1,sampledCells:0,normalAxes:0,lowSurfaceCells:0,status:.unsupportedCategory,candidates:[]);continue
            }
            let samples=collector.samples
            func result(_ status:SolidFurnitureShapeMatch.Status,_ candidates:[SolidFurnitureCandidate]=[])->SolidFurnitureShapeMatch {
                .init(version:1,sampledCells:samples.count,normalAxes:collector.normalAxes,lowSurfaceCells:collector.lowCells,status:status,candidates:candidates)
            }
            guard samples.count>=24,collector.normalAxes>=2,collector.lowCells>=2,collector.lowQuadrants>=2,
                  collector.maximumY-collector.minimumY>=collector.object.dimensions[1]*0.65 else {
                observations[i].shapeMatch=result(.insufficientGeometry);continue
            }
            let tolerance=max(0.012,min(0.04,collector.object.dimensions.min()!*0.06))
            var candidates:[SolidFurnitureCandidate]=[]
            for family in SolidFurnitureFamily.allCases {
                guard let recipe=family.recipe(kind:collector.kind,dimensions:collector.object.dimensions) else { continue }
                let parts=recipe.parts.map(RoundedPart.init)
                guard !parts.isEmpty,parts.count<=48 else { continue }
                var best:SolidFurnitureCandidate?
                for heading in [0,180] {
                    var distances:[(Double,Double)]=[],total=0.0,supported=0.0
                    for sample in samples {
                        checks+=parts.count;guard checks<=maximumDistanceChecks,ProcessInfo.processInfo.systemUptime-started<3 else { return partition }
                        try Task.checkCancellation()
                        let point=heading==0 ? sample.point:SIMD3(-sample.point.x,sample.point.y,-sample.point.z)
                        let distance=abs(parts.reduce(Double.infinity) { min($0,$1.signedDistance(point)) })
                        distances.append((distance,sample.weight));total+=sample.weight
                        if distance<=tolerance { supported+=sample.weight }
                    }
                    guard total>0 else { continue }
                    distances.sort { $0.0<$1.0 }
                    func percentile(_ share:Double)->Double {
                        var sum=0.0
                        for (distance,weight) in distances { sum+=weight;if sum>=total*share { return distance } }
                        return distances.last!.0
                    }
                    let median=percentile(0.5),p90=percentile(0.9),share=supported/total
                    guard median<=tolerance,p90<=tolerance*3,share>=0.70 else { continue }
                    let candidate=SolidFurnitureCandidate(category:collector.object.category,family:family,headingDegrees:heading,
                        medianDistanceMeters:median,percentile90DistanceMeters:p90,supportedSampleShare:share)
                    if best==nil || candidate.error<best!.error { best=candidate }
                }
                if let best { candidates.append(best) }
            }
            candidates.sort {
                if abs($0.error-$1.error)>1e-10 { return $0.error<$1.error }
                if abs($0.supportedSampleShare-$1.supportedSampleShare)>1e-10 { return $0.supportedSampleShare>$1.supportedSampleShare }
                return $0.family.rawValue<$1.family.rawValue
            }
            let top=Array(candidates.prefix(2))
            let status:SolidFurnitureShapeMatch.Status=top.isEmpty ? .noSimilarAsset:top.count==2 && abs(top[0].error-top[1].error)<=0.005 ? .ambiguous:.candidates
            observations[i].shapeMatch=result(status,top)
        }
        let base=partition.evidence
        let evidence=SolidScanObjectEvidence(version:base.version,semanticDigest:base.semanticDigest,triangleCount:base.triangleCount,ambiguousTriangleCount:base.ambiguousTriangleCount,objects:observations)
        guard evidence.isValid else { return partition }
        return .init(evidence:evidence,assignments:partition.assignments)
    }
}

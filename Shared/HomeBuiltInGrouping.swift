import Foundation
import simd

/// A RoomPlan aggregate may enclose a separately identified desk and its overhead
/// cabinet. Only an unambiguous edge compartment is split; source records stay intact.
enum HomeBuiltInGrouping {
    struct Record:Codable {
        let aggregateID:UUID,deskID:UUID,overheadID:UUID
        let sourceDimensions:[Double],displayDimensions:[Double]
        let sourceTransform:[Double],displayTransform:[Double]
        let basis:String
    }
    struct Result { let objects:[SceneObject];let records:[Record] }
    static func refine(_ objects:[SceneObject])->Result {
        guard objects.count<=512 else { return .init(objects:objects,records:[]) }
        var replacements=[UUID:SceneObject](),records=[Record]()
        for parent in objects where ["storage","cabinet"].contains(parent.category) && parent.kind == .furniture && parent.dimensions[0]>=2 && parent.dimensions[1]>=1.8 {
            guard let transform=ScanPhotoProjection.matrix(parent.transform),ScanPhotoProjection.isRigid(parent.transform) else { continue }
            let inverse=transform.inverse,half=parent.dimensions[0]/2
            func bounds(_ item:SceneObject)->(SIMD3<Double>,SIMD3<Double>)? {
                guard ScanPhotoProjection.isRigid(item.transform),let source=ScanPhotoProjection.matrix(item.transform) else { return nil }
                // Keep only components whose width axes share the aggregate's width axis.
                let alignment=abs(simd_dot(SIMD3(parent.transform[0],parent.transform[1],parent.transform[2]),SIMD3(item.transform[0],item.transform[1],item.transform[2])))
                guard alignment>0.98 else { return nil }
                var lo=SIMD3<Double>(repeating:.infinity),hi=SIMD3<Double>(repeating:-.infinity)
                let localToParent:simd_double4x4=inverse*source
                for i in 0..<8 {
                    let x:Double=(i&1==0 ? -0.5:0.5)*item.dimensions[0]
                    let y:Double=(i&2==0 ? -0.5:0.5)*item.dimensions[1]
                    let z:Double=(i&4==0 ? -0.5:0.5)*item.dimensions[2]
                    let p:SIMD4<Double>=localToParent*SIMD4<Double>(x,y,z,1)
                    let point=SIMD3(p.x,p.y,p.z);lo=simd_min(lo,point);hi=simd_max(hi,point)
                };return (lo,hi)
            }
            var proposals=[(SceneObject,SceneObject,Double,Double)]()
            for desk in objects where desk.kind == .furniture && ["table","desk"].contains(desk.category) && (0.55...1.2).contains(desk.dimensions[1]) {
                guard let (d0,d1)=bounds(desk),d0.x>=(-half-0.08),d1.x<=half+0.08,
                      d1.x-d0.x>=0.65,d1.x-d0.x<=parent.dimensions[0]*0.55,
                      abs((d0.z+d1.z)/2)<=parent.dimensions[2]*0.35,
                      abs(d0.y+parent.dimensions[1]/2)<0.12,
                      min(abs(d0.x+half),abs(d1.x-half))<0.12 else { continue }
                let overhead=objects.filter { item in
                    guard item.id != parent.id,item.kind == .furniture,["storage","cabinet","shelf"].contains(item.category),let (a,b)=bounds(item) else { return false }
                    return abs((a.x+b.x-d0.x-d1.x)/2)<0.12 && abs((b.x-a.x)-(d1.x-d0.x))<0.20
                        && a.y>d1.y+0.25 && b.y<=parent.dimensions[1]/2+0.12
                        && abs((a.z+b.z)/2)<=parent.dimensions[2]/2
                }
                if overhead.count==1 { proposals.append((desk,overhead[0],max(-half,d0.x),min(half,d1.x))) }
            }
            guard proposals.count==1,let (desk,overhead,x0,x1)=proposals.first else { continue }
            let nearLeft=abs(x0+half)<0.12
            let lo=nearLeft ? x1+0.01:-half,hi=nearLeft ? half:x0-0.01
            guard hi-lo>=parent.dimensions[0]*0.4 else { continue }
            var pose=parent.transform
            for row in 0..<3 { pose[12+row] += parent.transform[row]*(lo+hi)/2 }
            let dimensions=[hi-lo,parent.dimensions[1],parent.dimensions[2]]
            replacements[parent.id] = .init(id:parent.id,kind:parent.kind,category:parent.category,dimensions:dimensions,transform:pose)
            records.append(.init(aggregateID:parent.id,deskID:desk.id,overheadID:overhead.id,sourceDimensions:parent.dimensions,displayDimensions:dimensions,sourceTransform:parent.transform,displayTransform:pose,basis:"contained-edge-desk-and-separate-overhead-source-boxes"))
        }
        return .init(objects:objects.map{replacements[$0.id] ?? $0},records:records)
    }
}

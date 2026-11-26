import Foundation
import ImageIO
import UniformTypeIdentifiers

enum HomeDesignGeometry {
    static let cameraVersion="camera-batches-v1"
    struct FloorRegion:Equatable { let zoneID:String;let polygons:[[[Double]]] }
    static func floorRegions(_ room:HomeFloorRoom)throws->[FloorRegion] {
        let indices=try room.plan.triangles(),outline=room.plan.vertices.map { [$0.x,$0.z] }
        let base=stride(from:0,to:indices.count,by:3).map { n in [outline[indices[n]],outline[indices[n+1]],outline[indices[n+2]]] }
        var walls=room.internalWalls.filter { let (a,b)=HomeFloorRoom.segment($0);return hypot(a.x-b.x,a.z-b.z)>=0.08 }.sorted { $0.id.uuidString<$1.id.uuidString }
        if walls.count>8 { walls=[] }
        func area(_ p:[[Double]])->Double { p.indices.reduce(0) { let a=p[$1],b=p[($1+1)%p.count];return $0+(a[0]*b[1]-b[0]*a[1])/2 } }
        func orient(_ a:[Double],_ b:[Double],_ c:[Double])->Double { (b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]) }
        func distance(_ a:[Double],_ b:[Double])->Double { let x=a[0]-b[0],z=a[1]-b[1];return x*x+z*z }
        func clip(_ p:[[Double]],_ a:[Double],_ b:[Double],_ side:Double)->[[Double]] {
            var result=[[Double]]()
            for i in p.indices {
                let u=p[i],v=p[(i+1)%p.count],du=orient(a,b,u)*side,dv=orient(a,b,v)*side
                if du>=0 { result.append(u) }
                if (du<0 && dv>0) || (dv<0 && du>0) { let t=du/(du-dv);result.append([u[0]+(v[0]-u[0])*t,u[1]+(v[1]-u[1])*t]) }
            }
            var clean=[[Double]]()
            for p in result { if clean.last.map({ distance($0,p)>1e-16 }) ?? true { clean.append(p) } }
            if clean.count>1,distance(clean[0],clean[clean.count-1])<=1e-16 { clean.removeLast() }
            return clean.count>=3 && abs(area(clean))>1e-8 ? clean:[]
        }
        var cells=base.map { ("",$0) }
        for wall in walls {
            let (a,b)=HomeFloorRoom.segment(wall);var next=[(String,[[Double]])]()
            for (key,p) in cells { for (bit,side) in [("0",-1.0),("1",1.0)] {
                let part=clip(p,[a.x,a.z],[b.x,b.z],side);if !part.isEmpty { next.append((key+bit,part)) }
            } }
            cells=next
            if cells.count>256 { walls=[];cells=base.map { ("",$0) };break }
        }
        var groups=[String:[[[Double]]]]()
        for (key,p) in cells { groups[key,default:[]].append(p) }
        if groups.count>64 { walls=[];groups=["":base] }
        let prefix=room.id.uuidString+"|"+walls.map { $0.id.uuidString }.joined(separator:"|")+"|"
        return groups.keys.sorted().map { key in .init(zoneID:"zone_"+HomeStructureDraft.digest(Data((prefix+key).utf8)).prefix(16),polygons:groups[key]!) }
    }
    static func furnitureFit(_ item:SceneObject,room:HomeFloorRoom,mode:String,extent:[Double])throws->(mode:String,size:[Double],center:[Double]) {
        guard ["scan-bounds","photo-proportions"].contains(mode),extent.count==3,extent.allSatisfy({ $0.isFinite && (0.001...100).contains($0) }) else { throw HomeDesignServiceFailure.invalid }
        let d=item.dimensions,t=item.transform;var size=[d[0],d[2],d[1]],center=[0.0,0,0],applied="scan-bounds"
        if mode=="photo-proportions",let floor=floorElevation(room),["bed","chair","sofa","table","storage","toilet"].contains(item.category),
           abs(t[5]-1)<0.01,abs(t[4])<0.01,abs(t[6])<0.01,abs(t[13]-d[1]/2-floor)<=0.20 {
            let scale=sqrt(size[0]/extent[0]*size[1]/extent[1]),top=min(d[1]*2.5,room.height-(t[13]-d[1]/2-floor)-0.15)
            if top>=d[1]*0.75 { size[2]=max(d[1]*0.75,min(top,extent[2]*scale));center[2]=(size[2]-d[1])/2;applied=mode }
        }
        return (applied,size,center)
    }
    /// Rebuild the preview frame from the accepted layout, independently of the service audit.
    static func cutawayCamera(_ layout:HomeFloorPlan,index:Int)->(eye:[Double],target:[Double],span:Double)? {
        guard (0..<8).contains(index) else { return nil }
        var points=[[Double]]()
        for room in layout.rooms {
            guard let floor=floorElevation(room) else { return nil }
            for v in room.plan.vertices { for h in [0,room.height] { points.append([v.x,floor+h,v.z]) } }
        }
        guard !points.isEmpty else { return nil }
        let low=(0..<3).map { i in points.map { $0[i] }.min()! },high=(0..<3).map { i in points.map { $0[i] }.max()! }
        let span=max(high[0]-low[0],high[2]-low[2],1),angle=Double(index) * .pi/4
        var target=[(low[0]+high[0])/2,low[1]+0.5,(low[2]+high[2])/2]
        let delta=[cos(angle)*span*2,span*3.2,sin(angle)*span*2]
        func dot(_ a:[Double],_ b:[Double])->Double { zip(a,b).reduce(0) { $0+$1.0*$1.1 } }
        func unit(_ a:[Double])->[Double] { let n=sqrt(dot(a,a));return a.map { $0/n } }
        func cross(_ a:[Double],_ b:[Double])->[Double] { [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]] }
        let forward=unit(delta.map { -$0 }),right=unit(cross(forward,[0,1,0])),up=unit(cross(right,forward))
        let projected=points.map { p -> [Double] in let d=zip(p,target).map { $0-$1 };return [dot(d,right),dot(d,up)] }
        let lo=(0..<2).map { i in projected.map { $0[i] }.min()! },hi=(0..<2).map { i in projected.map { $0[i] }.max()! }
        let horizontalShift=(lo[0]+hi[0])/2,verticalShift=(lo[1]+hi[1])/2
        for i in 0..<3 { target[i] += right[i]*horizontalShift+up[i]*verticalShift }
        let eye=zip(target,delta).map { $0+$1 }
        return (eye,target,max(hi[0]-lo[0],hi[1]-lo[1])*1.12)
    }
    static func viewCounts(_ room:HomeFloorRoom)->[Int] {
        let facade=room.furniture.filter { facadeEligible($0,room:room) }.count
        return [room.furniture.count-facade,facade]
    }
    static func atlasGroups(_ room:HomeFloorRoom,cameraSeparated:Bool)->[[SceneObject]] {
        let items=room.furniture.sorted { $0.id.uuidString<$1.id.uuidString }
        let groups=cameraSeparated ? [items.filter { !facadeEligible($0,room:room) },items.filter { facadeEligible($0,room:room) }]:[items]
        return groups.flatMap { group in stride(from:0,to:group.count,by:9).map { Array(group[$0..<min($0+9,group.count)]) } }
    }
    static func floorElevation(_ room:HomeFloorRoom)->Double? {
        let levels=room.sourceObjects.filter { $0.kind == .floor && $0.isValid }.compactMap { item -> Double? in
            let axis=(0..<3).min(by:{ item.dimensions[$0]<item.dimensions[$1] })!,t=item.transform
            let length=sqrt(t[axis*4]*t[axis*4]+t[axis*4+1]*t[axis*4+1]+t[axis*4+2]*t[axis*4+2])
            return length>=0.9 && abs(t[axis*4+1])/length>=0.94 ? t[13]:nil
        }.sorted()
        guard let low=levels.first,let high=levels.last,high-low<=0.12 else { return nil }
        return (levels[(levels.count-1)/2]+levels[levels.count/2])/2
    }
    static func elevated(_ item:SceneObject,room:HomeFloorRoom)->Bool {
        guard item.isValid,let floor=floorElevation(room) else { return false }
        let half=(0..<3).reduce(0.0) { $0+abs(item.transform[$1*4+1])*item.dimensions[$1]/2 }
        return item.transform[13]-half-floor>=0.6
    }
    static func representation(_ item:SceneObject,room:HomeFloorRoom,contextual:Bool)->String {
        if facadeEligible(item,room:room) { return "wall_facade" }
        return contextual && elevated(item,room:room) ? "elevated_furniture":"floor_furniture"
    }
    static func renderKind(_ kind:String)->String { kind=="wall_facade" ? "wall_facade":kind=="elevated_furniture" ? "elevated_asset":"floor_asset" }
    static func facadeEligible(_ item:SceneObject,room:HomeFloorRoom)->Bool {
        guard item.isValid else { return false }
        let w=item.dimensions[0],h=item.dimensions[1],d=item.dimensions[2],major=max(w,d),t=item.transform
        guard item.category=="storage",major>=0.6,min(w,d)<=0.08,h>=1.4 else { return false }
        let vx=w>=d ? t[0]:t[8],vz=w>=d ? t[2]:t[10],axis=hypot(vx,vz)
        guard axis>=0.9 else { return false };var total=0.0
        for vertex in room.plan.vertices {
            guard let (a,b)=room.plan.edge(vertex.id) else { continue }
            let dx=b.x-a.x,dz=b.z-a.z,length=hypot(dx,dz)
            guard abs((dx*vx+dz*vz)/(length*axis))>=0.94,abs(dx*(t[14]-a.z)-dz*(t[12]-a.x))/length<=0.12 else { continue }
            let center=((t[12]-a.x)*dx+(t[14]-a.z)*dz)/length,half=abs((dx*vx+dz*vz)/length)*major/2
            let overlap=min(length,center+half)-max(0,center-half)
            if overlap>0.1 { total += overlap }
        }
        return total>=major*0.4
    }
}

struct HomeDesignRun:Codable {
    var workflow:HomeDesignWorkflow
    let request:HomeDesignRequest
    let estimate:HomeDesignEstimate
    let servicePin:String
    var status="uploading"
    var serverApprovalID:UUID?
    var rejectedCandidate:HomeDesignReview?=nil
    var rejectedAppearanceCandidate:HomeDesignAppearanceReview?=nil
    var photoReview:HomeDesignPhotoReview?=nil
    var canResumeLocalRender:Bool?=nil
    var model:HomeGeneratedRun?=nil
}
struct HomeDesignRunFiles {
    private struct Representation:Decodable { let kind:String;let evidenceSufficient:Bool;let evidencePhotoIDs:[UUID] }
    private struct RoomFrame:Decodable { let size:Int;let scale:Double;let originX:Double;let originZ:Double }
    private struct RoomAsset:Decodable { let file:String;let digest:String;let guideDigest:String;let frame:RoomFrame }
    private struct RoomInspection:Decodable {
        struct Item:Decodable { let id:UUID;let visible:Bool;let box:[Double];let appearanceMatchesReferences:Bool }
        let topDown:Bool;let sameRoomShape:Bool;let extraMajorObjects:Int;let labelsOrGridVisible:Bool;let objects:[Item]
    }
    private struct AtlasPage:Decodable {
        struct Source:Decodable { let format:String;let width:Int;let height:Int }
        struct Inspection:Decodable {
            struct Item:Decodable {
                let id:UUID;let objectCount:Int;let visible:Bool;let categoryMatches:Bool;let appearanceMatchesReferences:Bool
                let topDown:Bool;let frontFacesBottom:Bool;let isolated:Bool
                let expectedViewMatches:Bool?;let identityMatches:Bool?
            }
            let noLabels:Bool;let objects:[Item]
        }
        let roomID:UUID;let index:Int;let gridSide:Int;let objectIDs:[UUID]
        let file:String;let digest:String;let guideDigest:String;let sourceImage:Source
        let bounds:[String:[Double]];let inspection:Inspection
        struct Extraction:Decodable {
            struct Subject:Decodable { let bounds:[Double];let pixels:Int }
            let imageDigest:String;let objects:[String:Subject];let ignoredTinyPixels:Int
            let requiresVisualInspection:Bool;let inspectionComplete:Bool;let canPublish:Bool
        }
        let extractionVersion:String?;let extraction:Extraction?
        let cameraView:String?
    }
    private struct Composition:Decodable {
        struct Frame:Decodable { let width:Int;let height:Int;let scale:Double;let originX:Double;let originZ:Double }
        struct Placement:Decodable { let corners:[[Double]];let renderKind:String? }
        let version:String;let frame:Frame;let placements:[String:Placement]
    }
    let capture:HomeStructureDraftFiles
    let draft:HomeStructureDraft
    var file:URL { capture.directory(draft.id).appendingPathComponent("generation.json") }
    func directory(_ request:HomeDesignRequest)->URL { capture.directory(draft.id).appendingPathComponent("designs/"+request.id.uuidString) }
    func load()throws->(HomeDesignRun,String)? {
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let data=try capture.read(file,limit:100_000),value=try JSONDecoder().decode(HomeDesignRun.self,from:data)
        guard value.workflow.inputs.projectID==draft.id,value.request.inputDigest==value.workflow.inputs.digest,
              value.workflow.previewRequest?.id==value.request.id || value.workflow.preview?.request.id==value.request.id,
              value.estimate.inputDigest==value.request.inputDigest,HomeStructureDraft.isDigest(value.servicePin),
              value.rejectedCandidate.map({ $0.requestID==value.request.id && $0.inputDigest==value.workflow.inputs.digest }) ?? true,
              value.rejectedAppearanceCandidate.map({ $0.requestID==value.request.id && $0.inputDigest==value.workflow.inputs.digest && value.workflow.preview==nil }) ?? true,
              value.photoReview.map({ $0.requestID==value.request.id && $0.inputDigest==value.workflow.inputs.digest && value.workflow.preview==nil }) ?? true else { throw HomeDesignServiceFailure.invalid }
        if let model=value.model {
            guard model.request.inputDigest==value.workflow.inputs.digest,
                  value.workflow.generationRequest==model.request || (value.workflow.modelDigest==model.modelDigest && model.modelDigest != nil),
                  model.manifestDigest.map(HomeStructureDraft.isDigest) ?? true,model.modelDigest.map(HomeStructureDraft.isDigest) ?? true else { throw HomeDesignServiceFailure.invalid }
        }
        return (value,HomeStructureDraft.digest(data))
    }
    func save(_ value:HomeDesignRun,expected:String?)throws->String {
        try capture.withDraftLock(draft.id) {
            guard try capture.load(draft.id)==draft else { throw HomeDesignServiceFailure.stale }
            if FileManager.default.fileExists(atPath:file.path) {
                guard try HomeStructureDraft.digest(capture.read(file,limit:100_000))==expected else { throw HomeDesignServiceFailure.stale }
            } else { guard expected==nil else { throw HomeDesignServiceFailure.stale } }
            let data=try JSONEncoder().encode(value),history=directory(value.request)
            try FileManager.default.createDirectory(at:history,withIntermediateDirectories:true);try capture.checkDirectory(history)
            try data.write(to:history.appendingPathComponent("run.json"),options:.atomic)
            try data.write(to:file,options:.atomic);return HomeStructureDraft.digest(data)
        }
    }
    func storeArtifacts(image:Data,design:Data,result:HomeDesignServiceResult,snapshot:HomeDesignSubmission,request:HomeDesignRequest,estimate:HomeDesignEstimate?=nil)throws {
        struct Finish:Decodable { let color:String;let material:String }
        struct Item:Decodable { let id:UUID;let color:String;let material:String;let style:String;let representation:Representation? }
        struct Appearance:Decodable { let wall:Finish;let floor:Finish;let objects:[Item] }
        struct Asset:Decodable { let file:String;let digest:String }
        struct Manifest:Decodable {
            let layout:HomeFloorPlan;let layoutDigest:String;let photosDigest:String;let styleDigest:String;let provider:String
            let appearances:[String:Appearance];let referencePhotoIDs:[String:[UUID]];let assets:[String:Asset]
            let generationMode:String?;let roomPreviews:[String:RoomAsset]?;let roomInspections:[String:RoomInspection]?
            let atlasPages:[String:AtlasPage]?;let compositionVersion:String?;let composition:Composition?
            let appearanceRepresentationVersion:String?
            let photoSelectionVersion:String?
            let sourceContextVersion:String?
            let atlasCameraVersion:String?
            let analysisReuseVersion:String?
            let analysisReuses:[HomeDesignAnalysisReuse]?
            let analysisCallCount:Int?
            let analysisProofDigest:String?
        }
        guard image.count<=30_000_000,design.count<=20_000_000,result.inputDigest==snapshot.inputs.digest,
              HomeStructureDraft.digest(image)==result.imageDigest,HomeStructureDraft.digest(design)==result.designDigest,
              result.provider=="openai",let source=CGImageSourceCreateWithData(image as CFData,nil),CGImageSourceGetType(source) as String?==UTType.png.identifier,
              let p=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],let width=p[kCGImagePropertyPixelWidth] as? Int,let height=p[kCGImagePropertyPixelHeight] as? Int,
              (32...4096).contains(width),(32...4096).contains(height) else { throw HomeDesignServiceFailure.invalid }
        if let header=try JSONSerialization.jsonObject(with:design) as? [String:Any],let mode=header["generationMode"] as? String,["experimental-geometry-recipe",HomeMiniaturePreviewContract.mode].contains(mode) {
            if mode==HomeMiniaturePreviewContract.mode {
                try HomeMiniaturePreviewDesign.validate(design,imageDigest:result.imageDigest,snapshot:snapshot,estimate:estimate,width:width,height:height)
            } else { try Self.validateGeometryDesign(design,imageDigest:result.imageDigest,snapshot:snapshot,estimate:estimate,width:width,height:height) }
            let folder=directory(request)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try capture.checkDirectory(folder)
            try image.write(to:folder.appendingPathComponent("preview.png"),options:.atomic)
            try design.write(to:folder.appendingPathComponent("design.json"),options:.atomic)
            return
        }
        let manifest=try JSONDecoder().decode(Manifest.self,from:design)
        guard manifest.layout==snapshot.layout,manifest.layoutDigest==snapshot.inputs.layoutDigest,manifest.photosDigest==snapshot.inputs.photosDigest,manifest.styleDigest==snapshot.inputs.styleDigest,manifest.provider=="openai" else { throw HomeDesignServiceFailure.invalid }
        let rooms=Set(snapshot.layout.rooms.map { $0.id.uuidString })
        guard Set(manifest.appearances.keys)==rooms,Set(manifest.referencePhotoIDs.keys)==rooms else { throw HomeDesignServiceFailure.invalid }
        let mode=manifest.generationMode ?? "experimental-per-object",batch=mode=="experimental-room-batch",atlas=mode=="experimental-room-atlas"
        guard batch || atlas || mode=="experimental-per-object" else { throw HomeDesignServiceFailure.invalid }
        if let estimate {
            guard estimate.generationMode.map({ $0==mode }) ?? !atlas else { throw HomeDesignServiceFailure.invalid }
            guard manifest.analysisReuseVersion==estimate.analysisReuseVersion,manifest.analysisReuses==estimate.analysisReuses,
                  manifest.analysisCallCount==estimate.analysisCallCount,manifest.analysisProofDigest==estimate.analysisProofDigest else { throw HomeDesignServiceFailure.invalid }
            _ = try estimate.validateReuse(snapshot:snapshot)
        }
        if manifest.analysisReuseVersion != nil || manifest.analysisReuses != nil || manifest.analysisCallCount != nil || manifest.analysisProofDigest != nil {
            guard atlas,manifest.analysisReuseVersion=="retained-analysis-v1",let reuses=manifest.analysisReuses,
                  let proof=snapshot.analysisSourceProof(),let proofData=try? JSONSerialization.data(withJSONObject:proof,options:.sortedKeys),
                  manifest.analysisProofDigest==HomeStructureDraft.digest(proofData),reuses.count<=rooms.count,
                  Set(reuses.map(\.roomID)).count==reuses.count,manifest.analysisCallCount==rooms.count-reuses.count else { throw HomeDesignServiceFailure.invalid }
            for reuse in reuses {
                let photos=snapshot.photos.filter { $0.roomID==reuse.roomID }
                guard rooms.contains(reuse.roomID.uuidString),!photos.isEmpty,(1...photos.count).contains(reuse.retainedPhotoCount),
                      HomeStructureDraft.isDigest(reuse.analysisDigest),HomeStructureDraft.isDigest(reuse.sourceInputDigest),
                      !reuse.referencePhotoIDs.isEmpty,reuse.referencePhotoIDs.count<=reuse.retainedPhotoCount,
                      Set(reuse.referencePhotoIDs).count==reuse.referencePhotoIDs.count,Set(reuse.referencePhotoIDs).isSubset(of:Set(photos.map(\.id))) else { throw HomeDesignServiceFailure.invalid }
            }
        }
        if batch {
            guard manifest.assets.isEmpty,Set(manifest.roomPreviews?.keys.map { $0 } ?? [])==rooms,
                  Set(manifest.roomInspections?.keys.map { $0 } ?? [])==rooms else { throw HomeDesignServiceFailure.invalid }
        } else {
            guard manifest.roomPreviews?.isEmpty != false,manifest.roomInspections?.isEmpty != false else { throw HomeDesignServiceFailure.invalid }
        }
        if atlas {
            guard manifest.atlasCameraVersion==nil || manifest.atlasCameraVersion==HomeDesignGeometry.cameraVersion,
                  estimate.map({ $0.atlasCameraVersion==manifest.atlasCameraVersion }) ?? true else { throw HomeDesignServiceFailure.invalid }
            let cameraSeparated=manifest.atlasCameraVersion != nil
            guard manifest.photoSelectionVersion==nil || manifest.photoSelectionVersion=="album-views-v1",
                  estimate.map({ $0.photoSelectionVersion==manifest.photoSelectionVersion }) ?? true else { throw HomeDesignServiceFailure.invalid }
            guard manifest.compositionVersion=="layout-atlas-v1",let pages=manifest.atlasPages,let composition=manifest.composition else { throw HomeDesignServiceFailure.invalid }
            guard [nil,"surface-aware-v1","surface-aware-v2"].contains(manifest.appearanceRepresentationVersion) else { throw HomeDesignServiceFailure.invalid }
            let surfaceAware=manifest.appearanceRepresentationVersion != nil
            let contextual=manifest.appearanceRepresentationVersion=="surface-aware-v2"
            guard !cameraSeparated || contextual else { throw HomeDesignServiceFailure.invalid }
            guard contextual ? manifest.sourceContextVersion=="source-context-v1":manifest.sourceContextVersion==nil,
                  estimate.map({ $0.sourceContextVersion==manifest.sourceContextVersion }) ?? true else { throw HomeDesignServiceFailure.invalid }
            if let estimate {
                if surfaceAware {
                    guard estimate.atlasExtractionVersion=="isolated-subjects-v1",estimate.appearanceRepresentationVersion==manifest.appearanceRepresentationVersion else { throw HomeDesignServiceFailure.invalid }
                } else {
                    guard estimate.atlasExtractionVersion==nil,estimate.appearanceRepresentationVersion==nil else { throw HomeDesignServiceFailure.invalid }
                }
            }
            var representations=[String:Representation]()
            for room in snapshot.layout.rooms {
                for item in manifest.appearances[room.id.uuidString]?.objects ?? [] {
                    if let rep=item.representation { representations[room.id.uuidString+"/"+item.id.uuidString]=rep }
                }
            }
            try Self.validateAtlas(layout:snapshot.layout,pages:pages,composition:composition,width:width,height:height,
                                   surfaceAware:surfaceAware,contextual:contextual,cameraSeparated:cameraSeparated,representations:representations,referenceIDs:manifest.referencePhotoIDs)
        } else {
            guard manifest.atlasPages?.isEmpty != false,manifest.composition==nil else { throw HomeDesignServiceFailure.invalid }
        }
        func color(_ value:String)->Bool { value.count==7 && value.first=="#" && value.dropFirst().allSatisfy { "0123456789abcdefABCDEF".contains($0) } }
        var assets=Set<String>()
        for room in snapshot.layout.rooms {
            guard let appearance=manifest.appearances[room.id.uuidString],color(appearance.wall.color),color(appearance.floor.color),
                  appearance.objects.count==room.furniture.count,Set(appearance.objects.map(\.id))==Set(room.furniture.map(\.id)),
                  appearance.objects.allSatisfy({ color($0.color) && $0.style.count<=1600 && $0.material.count<=300 }),
                  let refs=manifest.referencePhotoIDs[room.id.uuidString],!refs.isEmpty,refs.count<=(manifest.photoSelectionVersion=="album-views-v1" ? 240:8),Set(refs).count==refs.count,
                  refs.allSatisfy({ id in snapshot.photos.contains { $0.id==id && $0.roomID==room.id } }) else { throw HomeDesignServiceFailure.invalid }
            if batch {
                guard let asset=manifest.roomPreviews?[room.id.uuidString],let inspection=manifest.roomInspections?[room.id.uuidString] else { throw HomeDesignServiceFailure.invalid }
                try Self.validateBatch(room:room,asset:asset,inspection:inspection)
                continue
            }
            for item in room.furniture {
                let key=room.id.uuidString+"/"+item.id.uuidString;assets.insert(key)
                guard let asset=manifest.assets[key],asset.file==room.id.uuidString+"-"+item.id.uuidString+".png",HomeStructureDraft.isDigest(asset.digest) else { throw HomeDesignServiceFailure.invalid }
            }
        }
        guard Set(manifest.assets.keys)==assets else { throw HomeDesignServiceFailure.invalid }
        let folder=directory(request)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try capture.checkDirectory(folder)
        try image.write(to:folder.appendingPathComponent("preview.png"),options:.atomic)
        try design.write(to:folder.appendingPathComponent("design.json"),options:.atomic)
    }
    /// Independently validate the new preview protocol; never infer 3D approval
    /// from hidden intermediate geometry or a successful renderer exit code.
    private static func validateGeometryDesign(_ data:Data,imageDigest:String,snapshot:HomeDesignSubmission,estimate:HomeDesignEstimate?,width:Int,height:Int)throws {
        struct Audit:Decodable {
            struct Room:Decodable { let roomID:UUID;let floorY:Double;let vertices:[ManualPlanPoint];let openings:[ManualPlanOpening] }
            struct Item:Decodable {
                let roomID:UUID;let sourceID:UUID;let sourceTransformYUp:[Double];let sourceDimensions:[Double]
                let fitMode:String?;let unfittedExtentsZUp:[Double]?;let localExtentsZUp:[Double]?;let localCenterZUp:[Double]?
            }
            struct Floor:Decodable { let roomID:UUID;let zoneID:String;let polygons:[[[Double]]];let material:String;let referencePhotoIDs:[UUID] }
            struct Camera:Decodable { let projection:String;let view:String;let x:Double;let z:Double;let span:Double;let pixels:Int;let candidateIndex:Int?;let positionYUp:[Double]?;let targetYUp:[Double]? }
            struct Cut:Decodable { let roomID:UUID;let wallID:UUID;let visibleHeight:Double }
            let artifactKind:String;let productionThreeD:Bool;let rendererVersion:String;let inputDigest:String;let planDigest:String
            let imageDigest:String;let rooms:[Room];let objects:[Item];let camera:Camera
            let cutawayWalls:[Cut]?
            let floorRegions:[Floor]?
        }
        struct Manifest:Decodable {
            let version:Int;let generationMode:String;let layout:HomeFloorPlan;let layoutDigest:String;let photosDigest:String;let styleDigest:String
            let geometryRecipeVersion:String;let rendererVersion:String;let planDigest:String;let planData:Data;let renderAudit:Audit;let provider:String
        }
        let m=try JSONDecoder().decode(Manifest.self,from:data),a=m.renderAudit
        guard let estimate,estimate.generationMode=="experimental-geometry-recipe",m.version==1,m.layout==snapshot.layout,
              m.layoutDigest==snapshot.inputs.layoutDigest,m.photosDigest==snapshot.inputs.photosDigest,m.styleDigest==snapshot.inputs.styleDigest,
              m.provider=="openai",m.geometryRecipeVersion==estimate.geometryRecipeVersion,m.rendererVersion==estimate.rendererVersion,
              m.planData.count<=2_000_000,HomeStructureDraft.digest(m.planData)==m.planDigest,
              a.artifactKind=="internal-2d-preview",!a.productionThreeD,a.rendererVersion==m.rendererVersion,
              a.inputDigest==snapshot.inputs.digest,a.planDigest==m.planDigest,a.imageDigest==imageDigest,width==1600,height==1600,
              a.camera.projection=="orthographic",a.camera.pixels==1600 else { throw HomeDesignServiceFailure.invalid }
        let vertices=snapshot.layout.rooms.flatMap { $0.plan.vertices }
        guard let minX=vertices.map(\.x).min(),let maxX=vertices.map(\.x).max(),let minZ=vertices.map(\.z).min(),let maxZ=vertices.map(\.z).max(),
              a.rooms.count==snapshot.layout.rooms.count,Set(a.rooms.map(\.roomID))==Set(snapshot.layout.rooms.map(\.id)) else { throw HomeDesignServiceFailure.invalid }
        let sceneSpan=max(maxX-minX,maxZ-minZ,1)
        if m.rendererVersion==HomeRoomAppearanceContract.rendererVersion {
            guard a.camera.view=="oblique-cutaway",let index=a.camera.candidateIndex,(0..<8).contains(index),
                  let eye=a.camera.positionYUp,let target=a.camera.targetYUp,eye.count==3,target.count==3,
                  let frame=HomeDesignGeometry.cutawayCamera(snapshot.layout,index:index),
                  (eye+target).allSatisfy({ $0.isFinite }),a.camera.span.isFinite,
                  zip(eye,frame.eye).allSatisfy({ abs($0-$1)<1e-5 }),zip(target,frame.target).allSatisfy({ abs($0-$1)<1e-5 }),
                  abs(a.camera.span-frame.span)<1e-5,abs(a.camera.x-target[0])<1e-5,abs(a.camera.z-target[2])<1e-5,
                  let cuts=a.cutawayWalls,cuts.allSatisfy({ abs($0.visibleHeight-0.32)<1e-6 }) else { throw HomeDesignServiceFailure.invalid }
            var expectedCuts=Set<String>()
            for room in snapshot.layout.rooms {
                for v in room.plan.vertices {
                    guard let (p,q)=room.plan.edge(v.id) else { throw HomeDesignServiceFailure.invalid }
                    let dx=q.x-p.x,dz=q.z-p.z,length=hypot(dx,dz),x=(p.x+q.x)/2,z=(p.z+q.z)/2
                    var nx = -dz/length,nz=dx/length
                    if !room.plan.contains(x:x+nx*0.04,z:z+nz*0.04) { nx = -nx;nz = -nz }
                    if nx*(eye[0]-x)+nz*(eye[2]-z)<0 { expectedCuts.insert(room.id.uuidString+"/"+v.id.uuidString) }
                }
                for wall in room.internalWalls {
                    let (p,q)=HomeFloorRoom.segment(wall)
                    if hypot(p.x-q.x,p.z-q.z)>=0.08 { expectedCuts.insert(room.id.uuidString+"/"+wall.id.uuidString) }
                }
            }
            guard cuts.count==expectedCuts.count,Set(cuts.map { $0.roomID.uuidString+"/"+$0.wallID.uuidString })==expectedCuts else { throw HomeDesignServiceFailure.invalid }
        } else {
            guard a.camera.view=="top-down",abs(a.camera.x-(minX+maxX)/2)<1e-5,abs(a.camera.z-(minZ+maxZ)/2)<1e-5,
                  abs(a.camera.span-sceneSpan*1.13)<1e-5 else { throw HomeDesignServiceFailure.invalid }
        }
        var expected=Set<String>()
        for room in snapshot.layout.rooms {
            guard let audit=a.rooms.first(where:{ $0.roomID==room.id }),audit.vertices==room.plan.vertices,audit.openings==room.plan.openings,
                  let floor=HomeDesignGeometry.floorElevation(room),abs(audit.floorY-floor)<1e-5 else { throw HomeDesignServiceFailure.invalid }
            for item in room.furniture {
                let key=room.id.uuidString+"/"+item.id.uuidString;expected.insert(key)
                guard let audit=a.objects.first(where:{ $0.roomID==room.id && $0.sourceID==item.id }),
                      audit.sourceTransformYUp==item.transform,audit.sourceDimensions==item.dimensions else { throw HomeDesignServiceFailure.invalid }
            }
        }
        guard a.objects.count==expected.count,Set(a.objects.map { $0.roomID.uuidString+"/"+$0.sourceID.uuidString })==expected,
              let plan=try JSONSerialization.jsonObject(with:m.planData) as? [String:Any],
              Set(plan.keys)==["version","inputDigest","styleDigest","rooms"],plan["version"] as? String=="blender-room-plan-v1",
              plan["inputDigest"] as? String==snapshot.inputs.digest,plan["styleDigest"] as? String==snapshot.inputs.styleDigest,
              let rooms=plan["rooms"] as? [[String:Any]],rooms.count==snapshot.layout.rooms.count else { throw HomeDesignServiceFailure.invalid }
        var seen=Set<UUID>(),objectKeys=Set<String>(),partCount=0,wallArt=[String:[String:Any]]()
        var materialPatches=[String:(spec:[String:Any],color:String,photo:HomeDesignPhotoDescriptor)]()
        var windowTreatments=[String:(spec:[String:Any],wall:UUID)]()
        var expectedWalls=[String:(material:String,refs:[String],coverage:[Double]?)]()
        var expectedFloors=[String:(region:HomeDesignGeometry.FloorRegion,material:String,refs:[String])]()
        for r in rooms {
            let base:Set<String>=["roomID","materials","wall","floor","objects"]
            guard base.isSubset(of:Set(r.keys)),Set(r.keys).isSubset(of:base.union(["wallArt","floorFinishes","wallFinishes","materialPatches","simplifiedObjects","windowTreatments"])),let rid=(r["roomID"] as? String).flatMap(UUID.init(uuidString:)),
                  let room=snapshot.layout.rooms.first(where:{ $0.id==rid }),seen.insert(rid).inserted,
                  let materials=r["materials"] as? [[String:Any]],(1...64).contains(materials.count),
                  let objects=r["objects"] as? [[String:Any]],objects.count==room.furniture.count else { throw HomeDesignServiceFailure.invalid }
            if estimate.roomAppearanceVersion != nil,r["wallArt"]==nil { throw HomeDesignServiceFailure.invalid }
            if let raw=r["wallArt"] {
                guard let surfaces=raw as? [[String:Any]],surfaces.count<=16 else { throw HomeDesignServiceFailure.invalid }
                let walls=Set(room.plan.vertices.map(\.id)+room.internalWalls.map(\.id))
                for spec in surfaces {
                    guard Set(spec.keys)==["id","photoID","wallID","quad","frameColor","border","depth"],
                          let id=spec["id"] as? String,id.range(of:"^[a-zA-Z][a-zA-Z0-9_]{0,39}$",options:.regularExpression) != nil,
                          let photoID=(spec["photoID"] as? String).flatMap(UUID.init(uuidString:)),
                          snapshot.photos.contains(where:{ $0.id==photoID && $0.roomID==rid }),
                          let wall=(spec["wallID"] as? String).flatMap(UUID.init(uuidString:)),walls.contains(wall),
                          let quad=spec["quad"] as? [[Double]],quad.count==4,quad.allSatisfy({ $0.count==2 && $0.allSatisfy({ $0.isFinite && (0...1).contains($0) }) }),
                          let color=spec["frameColor"] as? String,color.range(of:"^#[a-fA-F0-9]{6}$",options:.regularExpression) != nil,
                          let border=spec["border"] as? Double,(0.005...0.12).contains(border),
                          let depth=spec["depth"] as? Double,(0.003...0.1).contains(depth) else { throw HomeDesignServiceFailure.invalid }
                    let key=rid.uuidString+"/"+id
                    guard wallArt[key]==nil else { throw HomeDesignServiceFailure.invalid };wallArt[key]=spec
                }
            }
            let materialIDs=materials.compactMap { $0["id"] as? String }
            guard Set(materialIDs).count==materials.count else { throw HomeDesignServiceFailure.invalid }
            let photoIDs=Set(snapshot.photos.filter { $0.roomID==rid }.map { $0.id.uuidString })
            func refs(_ value:Any?)->Bool {
                guard let refs=value as? [String],(1...24).contains(refs.count),Set(refs).count==refs.count else { return false }
                return Set(refs).isSubset(of:photoIDs)
            }
            if let value=r["simplifiedObjects"] {
                guard let ids=value as? [String],Set(ids).count==ids.count,ids.allSatisfy({ id in
                    guard let item=room.furniture.first(where:{$0.id.uuidString==id}) else { return false }
                    return ["table","toilet"].contains(item.category) ||
                        (["storage","cabinet","nightstand","coffeeTable","stool","shelf"].contains(item.category) && item.dimensions[0]*item.dimensions[2]<0.35 && item.dimensions[1]<=1.2)
                }) else { throw HomeDesignServiceFailure.invalid }
            }
            let wallIDs=Set((room.plan.vertices.map(\.id)+room.internalWalls.map(\.id)).map(\.uuidString))
            guard (r["windowTreatments"] != nil)==(estimate.windowAppearanceVersion==HomeRoomAppearanceContract.windowVersion) else { throw HomeDesignServiceFailure.invalid }
            if let raw=r["windowTreatments"] {
                guard let windows=raw as? [[String:Any]],windows.count<=16 else { throw HomeDesignServiceFailure.invalid }
                for spec in windows {
                    guard Set(spec.keys)==["openingID","frameMaterial","glassMaterial","sillMaterial","curtainMaterial","curtain","sillStyle","mullions","referencePhotoIDs"],
                          let id=(spec["openingID"] as? String).flatMap(UUID.init(uuidString:)),
                          ["none","open-long","open-short","roller"].contains(spec["curtain"] as? String ?? ""),
                          ["none","thin","bay-sill"].contains(spec["sillStyle"] as? String ?? ""),let count=spec["mullions"] as? Int,(0...3).contains(count),refs(spec["referencePhotoIDs"]),
                          ["frameMaterial","glassMaterial","sillMaterial","curtainMaterial"].allSatisfy({ key in (spec[key] as? String).map(materialIDs.contains) ?? false }) else { throw HomeDesignServiceFailure.invalid }
                    let parent=room.plan.openings.first(where:{$0.id==id && $0.kind == .window})?.wallID ??
                        (room.internalPassages.contains(where:{$0.id==id && $0.kind == .window}) ? room.internalOpeningWalls?.first(where:{$0.openingID==id})?.wallID:nil)
                    guard let parent,wallIDs.contains(parent.uuidString),windowTreatments[rid.uuidString+"/"+id.uuidString]==nil else { throw HomeDesignServiceFailure.invalid }
                    windowTreatments[rid.uuidString+"/"+id.uuidString]=(spec,parent)
                }
            }
            if estimate.roomAppearanceVersion==HomeRoomAppearanceContract.version {
                guard r["materialPatches"] != nil,r["wallFinishes"] != nil else { throw HomeDesignServiceFailure.invalid }
            }
            if let raw=r["wallFinishes"] {
                guard let finishes=raw as? [[String:Any]],finishes.count<=256,let base=r["wall"] as? [String:Any] else { throw HomeDesignServiceFailure.invalid }
                var overrides=[String:[String:Any]]()
                var sideOverrides=[String:[String:Any]]()
                for finish in finishes {
                    let keys=Set(finish.keys)
                    guard (keys==["wallID","material","referencePhotoIDs"] || keys==["wallID","side","material","referencePhotoIDs"] || keys==["wallID","side","coverage","material","referencePhotoIDs"]),let id=finish["wallID"] as? String,wallIDs.contains(id),
                          let mid=finish["material"] as? String,materialIDs.contains(mid),refs(finish["referencePhotoIDs"]) else { throw HomeDesignServiceFailure.invalid }
                    if finish["coverage"] != nil {
                        guard let range=finish["coverage"] as? [Double],range.count==2,range.allSatisfy({$0.isFinite && (0...1).contains($0)}),range[1]-range[0]>=0.00001 else { throw HomeDesignServiceFailure.invalid }
                    }
                    if finish["side"] != nil {
                        guard let side=finish["side"] as? String,["positive","negative"].contains(side),overrides[id]==nil,sideOverrides[id+"/"+side]==nil else { throw HomeDesignServiceFailure.invalid }
                        sideOverrides[id+"/"+side]=finish
                    } else {
                        guard overrides[id]==nil,sideOverrides[id+"/positive"]==nil,sideOverrides[id+"/negative"]==nil else { throw HomeDesignServiceFailure.invalid }
                        overrides[id]=finish
                    }
                }
                for id in wallIDs {
                    let finish=overrides[id] ?? base
                    guard let mid=finish["material"] as? String,let ids=finish["referencePhotoIDs"] as? [String] else { throw HomeDesignServiceFailure.invalid }
                    expectedWalls[rid.uuidString+"/"+id]=(mid,ids,nil)
                }
                for (key,finish) in sideOverrides {
                    guard let mid=finish["material"] as? String,let ids=finish["referencePhotoIDs"] as? [String] else { throw HomeDesignServiceFailure.invalid }
                    expectedWalls[rid.uuidString+"/"+key]=(mid,ids,finish["coverage"] as? [Double])
                }
            }
            if let raw=r["materialPatches"] {
                guard let patches=raw as? [[String:Any]],patches.count<=32 else { throw HomeDesignServiceFailure.invalid }
                for spec in patches {
                    guard Set(spec.keys)==["materialID","photoID","quad","quarterTurns","lighting","repeatMeters"],let mid=spec["materialID"] as? String,
                          let material=materials.first(where:{$0["id"] as? String==mid}),let color=material["color"] as? String,
                          let photo=snapshot.photos.first(where:{$0.roomID==rid && $0.id.uuidString==spec["photoID"] as? String}),
                          let quad=spec["quad"] as? [[Double]],quad.count==4,quad.allSatisfy({$0.count==2 && $0.allSatisfy({$0.isFinite && (0...1).contains($0)})}),
                          let turns=spec["quarterTurns"] as? Int,(0...3).contains(turns),["preserve","flatten-broad-shading"].contains(spec["lighting"] as? String ?? ""),
                          let repeatMeters=spec["repeatMeters"] as? [Double],repeatMeters.count==2,repeatMeters.allSatisfy({$0.isFinite && (0.05...10).contains($0)}) else { throw HomeDesignServiceFailure.invalid }
                    let key=rid.uuidString+"/"+mid
                    guard materialPatches[key]==nil else { throw HomeDesignServiceFailure.invalid }
                    var cited=false
                    for f in [r["wall"],r["floor"]].compactMap({$0 as? [String:Any]})+(r["wallFinishes"] as? [[String:Any]] ?? [])+(r["floorFinishes"] as? [[String:Any]] ?? []) {
                        if f["material"] as? String==mid,(f["referencePhotoIDs"] as? [String])?.contains(photo.id.uuidString)==true { cited=true }
                    }
                    for o in objects where (o["referencePhotoIDs"] as? [String])?.contains(photo.id.uuidString)==true {
                        if (o["parts"] as? [[String:Any]] ?? []).contains(where:{$0["material"] as? String==mid || $0["seamMaterial"] as? String==mid}) { cited=true }
                    }
                    for w in r["windowTreatments"] as? [[String:Any]] ?? [] {
                        if (w["referencePhotoIDs"] as? [String])?.contains(photo.id.uuidString)==true,["frameMaterial","glassMaterial","sillMaterial","curtainMaterial"].contains(where:{w[$0] as? String==mid}) { cited=true }
                    }
                    guard cited else { throw HomeDesignServiceFailure.invalid };materialPatches[key]=(spec,color,photo)
                }
            }
            for key in ["wall","floor"] {
                guard let f=r[key] as? [String:Any],Set(f.keys)==["material","referencePhotoIDs"],let mid=f["material"] as? String,
                      materialIDs.contains(mid),refs(f["referencePhotoIDs"]) else { throw HomeDesignServiceFailure.invalid }
            }
            if estimate.roomAppearanceVersion==HomeRoomAppearanceContract.version,r["floorFinishes"]==nil { throw HomeDesignServiceFailure.invalid }
            if let value=r["floorFinishes"] {
                guard let finishes=value as? [[String:Any]],finishes.count<=64,let base=r["floor"] as? [String:Any] else { throw HomeDesignServiceFailure.invalid }
                let zones=try HomeDesignGeometry.floorRegions(room);var overrides=[String:[String:Any]]()
                for finish in finishes {
                    guard Set(finish.keys)==["zoneID","material","referencePhotoIDs"],let id=finish["zoneID"] as? String,zones.contains(where:{ $0.zoneID==id }),overrides[id]==nil,
                          let mid=finish["material"] as? String,materialIDs.contains(mid),refs(finish["referencePhotoIDs"]) else { throw HomeDesignServiceFailure.invalid }
                    overrides[id]=finish
                }
                for zone in zones {
                    let finish=overrides[zone.zoneID] ?? base
                    expectedFloors[rid.uuidString+"/"+zone.zoneID]=(zone,finish["material"] as! String,finish["referencePhotoIDs"] as! [String])
                }
            }
            for o in objects {
                let base:Set<String>=["roomID","sourceID","sourceLongAxis","frontSign","referencePhotoIDs","parts"]
                guard Set(o.keys)==base || Set(o.keys)==base.union(["fitMode"]),
                      o["roomID"] as? String==rid.uuidString,let id=o["sourceID"] as? String,
                      expected.contains(rid.uuidString+"/"+id),objectKeys.insert(rid.uuidString+"/"+id).inserted,
                      ["x","z"].contains(o["sourceLongAxis"] as? String ?? ""),[-1,1].contains(o["frontSign"] as? Int ?? 0),refs(o["referencePhotoIDs"]),
                      let parts=o["parts"] as? [[String:Any]],(1...256).contains(parts.count) else { throw HomeDesignServiceFailure.invalid }
                let mode=o["fitMode"] as? String ?? "scan-bounds"
                guard ["scan-bounds","photo-proportions"].contains(mode),mode=="scan-bounds" || ["room-photo-appearance-v2",HomeRoomAppearanceContract.version].contains(estimate.roomAppearanceVersion ?? ""),
                      estimate.roomAppearanceVersion != HomeRoomAppearanceContract.version || o["fitMode"] != nil,
                      let item=room.furniture.first(where:{ $0.id.uuidString==id }),let record=a.objects.first(where:{ $0.roomID==rid && $0.sourceID==item.id }) else { throw HomeDesignServiceFailure.invalid }
                if let applied=record.fitMode {
                    guard let extent=record.unfittedExtentsZUp,let size=record.localExtentsZUp,let center=record.localCenterZUp else { throw HomeDesignServiceFailure.invalid }
                    let fit=try HomeDesignGeometry.furnitureFit(item,room:room,mode:mode,extent:extent)
                    func close(_ a:[Double],_ b:[Double])->Bool { a.count==b.count && zip(a,b).allSatisfy({ $0.isFinite && abs($0-$1)<1e-5 }) }
                    guard fit.mode==applied,close(size,fit.size),close(center,fit.center) else { throw HomeDesignServiceFailure.invalid }
                } else if mode != "scan-bounds" { throw HomeDesignServiceFailure.invalid }
                partCount += parts.count
                guard parts.allSatisfy({ p in
                    guard let kind=p["kind"] as? String,let mid=p["material"] as? String,materialIDs.contains(mid),
                          ["box","cylinder","ellipsoid","cushion","tube"].contains(kind),
                          let position=p["position"] as? [Double],position.count==3,position.allSatisfy({ $0.isFinite && abs($0)<=20 }),
                          let rotation=p["rotation"] as? [Double],rotation.count==3,rotation.allSatisfy({ $0.isFinite && abs($0)<=2 * .pi }) else { return false }
                    return true
                }) else { throw HomeDesignServiceFailure.invalid }
            }
        }
        guard objectKeys==expected,partCount<=2048 else { throw HomeDesignServiceFailure.invalid }
        let floors=a.floorRegions ?? [];var floorKeys=Set<String>()
        for floor in floors {
            let key=floor.roomID.uuidString+"/"+floor.zoneID
            guard let expected=expectedFloors[key],floorKeys.insert(key).inserted,floor.material==expected.material,floor.referencePhotoIDs.map(\.uuidString)==expected.refs,
                  floor.polygons.count==expected.region.polygons.count else { throw HomeDesignServiceFailure.invalid }
            for (actual,wanted) in zip(floor.polygons,expected.region.polygons) {
                guard actual.count==wanted.count else { throw HomeDesignServiceFailure.invalid }
                for (a,b) in zip(actual,wanted) { guard a.count==2,zip(a,b).allSatisfy({ $0.isFinite && abs($0-$1)<1e-7 }) else { throw HomeDesignServiceFailure.invalid } }
            }
        }
        guard floorKeys==Set(expectedFloors.keys) else { throw HomeDesignServiceFailure.invalid }
        let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any]
        let audit=raw?["renderAudit"] as? [String:Any]
        let windowAudit=audit?["windowAppearance"] as? [[String:Any]] ?? [];var windowKeys=Set<String>()
        guard windowAudit.count==windowTreatments.count else { throw HomeDesignServiceFailure.invalid }
        for window in windowAudit {
            guard let rid=window["roomID"] as? String,let id=window["openingID"] as? String,let expected=windowTreatments[rid+"/"+id],windowKeys.insert(rid+"/"+id).inserted,
                  window["wallID"] as? String==expected.wall.uuidString,
                  expected.spec.allSatisfy({ key,value in NSDictionary(dictionary:[key:value]).isEqual(to:[key:window[key] ?? NSNull()]) }),
                  window["positionBasis"] as? String=="accepted-window-opening",let depth=window["sillDepth"] as? Double,depth.isFinite,(0...1.2).contains(depth) else { throw HomeDesignServiceFailure.invalid }
        }
        let finishes=audit?["wallFinishes"] as? [[String:Any]] ?? [];var wallKeys=Set<String>()
        for finish in finishes {
            var suffix=""
            if finish["side"] != nil {
                guard let side=finish["side"] as? String,["positive","negative"].contains(side) else { throw HomeDesignServiceFailure.invalid }
                suffix="/"+side
            }
            guard let rid=finish["roomID"] as? String,let wid=finish["wallID"] as? String,let expected=expectedWalls[rid+"/"+wid+suffix],wallKeys.insert(rid+"/"+wid+suffix).inserted,
                  finish["material"] as? String==expected.material,finish["referencePhotoIDs"] as? [String]==expected.refs,
                  (finish["coverage"] as? [Double])==expected.coverage,
                  (finish["coverage"]==nil)==(expected.coverage==nil) else { throw HomeDesignServiceFailure.invalid }
        }
        guard wallKeys==Set(expectedWalls.keys) else { throw HomeDesignServiceFailure.invalid }
        let photoMaterials=audit?["photoMaterials"] as? [[String:Any]] ?? [];var materialKeys=Set<String>()
        guard photoMaterials.count==materialPatches.count,photoMaterials.count<=32 else { throw HomeDesignServiceFailure.invalid }
        for asset in photoMaterials {
            guard let spec=asset["spec"] as? [String:Any],let receipt=asset["receipt"] as? [String:Any],let rid=receipt["roomID"] as? String,let mid=receipt["materialID"] as? String,
                  let wanted=materialPatches[rid+"/"+mid],materialKeys.insert(rid+"/"+mid).inserted,NSDictionary(dictionary:wanted.spec).isEqual(to:spec),
                  receipt["version"] as? String=="frozen-room-materials-v2",receipt["photoID"] as? String==wanted.photo.id.uuidString,receipt["sourceDigest"] as? String==wanted.photo.digest,
                  receipt["appearanceColor"] as? String==wanted.color,receipt["repeatMeters"] as? [Double]==wanted.spec["repeatMeters"] as? [Double],
                  let digest=receipt["textureDigest"] as? String,HomeStructureDraft.isDigest(digest),let bytes=receipt["textureBytes"] as? Int,(1...3_000_000).contains(bytes) else { throw HomeDesignServiceFailure.invalid }
        }
        if estimate.roomAppearanceVersion==HomeRoomAppearanceContract.version {
            guard let digest=raw?["materialAssetsDigest"] as? String,HomeStructureDraft.isDigest(digest),let color=raw?["colorEvidenceDigest"] as? String,HomeStructureDraft.isDigest(color) else { throw HomeDesignServiceFailure.invalid }
        }
        let surfaces=audit?["photoSurfaces"] as? [[String:Any]] ?? []
        guard wallArt.count<=32,surfaces.count==wallArt.count else { throw HomeDesignServiceFailure.invalid }
        if estimate.roomAppearanceVersion != nil {
            guard let digest=raw?["photoAssetsDigest"] as? String,HomeStructureDraft.isDigest(digest) else { throw HomeDesignServiceFailure.invalid }
        }
        var checked=Set<String>()
        for surface in surfaces {
            guard let spec=surface["spec"] as? [String:Any],let receipt=surface["receipt"] as? [String:Any],
                  let rid=receipt["roomID"] as? String,let id=receipt["id"] as? String,
                  let expected=wallArt[rid+"/"+id],NSDictionary(dictionary:expected).isEqual(to:spec),checked.insert(rid+"/"+id).inserted,
                  receipt["photoID"] as? String==spec["photoID"] as? String,receipt["wallID"] as? String==spec["wallID"] as? String,
                  receipt["layoutID"] as? String==snapshot.layout.id.uuidString,receipt["sourceInputDigest"] as? String==snapshot.inputs.digest,
                  let photo=snapshot.photos.first(where:{ $0.id.uuidString==receipt["photoID"] as? String && $0.roomID.uuidString==rid }),
                  receipt["sourcePhotoDigest"] as? String==photo.digest,receipt["contentTreatment"] as? String=="observed-photo-pixels",
                  let digest=receipt["textureDigest"] as? String,HomeStructureDraft.isDigest(digest),
                  let bytes=receipt["textureBytes"] as? Int,(1...3_000_000).contains(bytes) else { throw HomeDesignServiceFailure.invalid }
            if receipt["placementStatus"] as? String=="unplaced" {
                guard receipt["centerYUp"]==nil,receipt["positionBasis"] as? String=="not-inferred",
                      receipt["placementIssue"] as? String=="wall-position-unresolved" else { throw HomeDesignServiceFailure.invalid }
            } else {
                guard receipt["placementStatus"]==nil || receipt["placementStatus"] as? String=="placed",
                      photo.poseAlignmentStatus=="matched-source-objects",let center=receipt["centerYUp"] as? [Double],center.count==3,
                      center.allSatisfy({ $0.isFinite && abs($0)<=1000 }) else { throw HomeDesignServiceFailure.invalid }
            }
        }
    }
    private static func validateAtlas(layout:HomeFloorPlan,pages:[String:AtlasPage],composition:Composition,width:Int,height:Int,surfaceAware:Bool,contextual:Bool,cameraSeparated:Bool,
                                      representations:[String:Representation],referenceIDs:[String:[UUID]])throws {
        let vertices=layout.rooms.flatMap { $0.plan.vertices }
        guard let minX=vertices.map(\.x).min(),let maxX=vertices.map(\.x).max(),let minZ=vertices.map(\.z).min(),let maxZ=vertices.map(\.z).max(),
              composition.version=="layout-atlas-v1" else { throw HomeDesignServiceFailure.invalid }
        let scale=min(3800/max(1,maxX-minX),3800/max(1,maxZ-minZ)),ox=minX-70/scale,oz=minZ-70/scale
        guard composition.frame.width==width,composition.frame.height==height,width==max(512,Int((maxX-minX)*scale)+140),
              height==max(512,Int((maxZ-minZ)*scale)+140),abs(composition.frame.scale-scale)<1e-6,
              abs(composition.frame.originX-ox)<1e-6,abs(composition.frame.originZ-oz)<1e-6 else { throw HomeDesignServiceFailure.invalid }
        var keys=Set<String>(),placements=Set<String>()
        for room in layout.rooms {
            let rid=room.id.uuidString
            for (index,group) in HomeDesignGeometry.atlasGroups(room,cameraSeparated:cameraSeparated).enumerated() {
                let key=rid+"/\(index)"
                keys.insert(key)
                guard let page=pages[key],page.roomID==room.id,page.index==index,page.objectIDs==group.map(\.id),
                      page.file==rid+"-atlas-\(index).png",HomeStructureDraft.isDigest(page.digest),HomeStructureDraft.isDigest(page.guideDigest),
                      page.sourceImage.format=="PNG",page.sourceImage.width==page.sourceImage.height,(768...4096).contains(page.sourceImage.width),
                      page.inspection.noLabels,page.inspection.objects.count==group.count,
                      Set(page.inspection.objects.map(\.id))==Set(group.map(\.id)),Set(page.bounds.keys)==Set(group.map { $0.id.uuidString }) else { throw HomeDesignServiceFailure.invalid }
                let side=Int(ceil(sqrt(Double(group.count)))),cell=1536/side,margin=max(8,Int((Double(cell)*0.035).rounded()))
                guard page.gridSide==side else { throw HomeDesignServiceFailure.invalid }
                if cameraSeparated {
                    let expected=HomeDesignGeometry.facadeEligible(group[0],room:room) ? "front_elevation":"overhead"
                    guard page.cameraView==expected else { throw HomeDesignServiceFailure.invalid }
                }
                if surfaceAware {
                    guard page.extractionVersion=="isolated-subjects-v1",let extraction=page.extraction,
                          extraction.imageDigest==page.digest,extraction.requiresVisualInspection,extraction.inspectionComplete,extraction.canPublish,
                          (0...32).contains(extraction.ignoredTinyPixels),Set(extraction.objects.keys)==Set(page.bounds.keys) else { throw HomeDesignServiceFailure.invalid }
                } else {
                    guard page.extractionVersion==nil,page.extraction==nil else { throw HomeDesignServiceFailure.invalid }
                }
                var claimed=Set<Int>(),previousBounds=[[Double]]()
                for (i,item) in group.enumerated() {
                    guard let report=page.inspection.objects.first(where:{ $0.id==item.id }),report.objectCount==1,report.visible,
                          report.categoryMatches,report.appearanceMatchesReferences,report.isolated,
                          let box=page.bounds[item.id.uuidString],box.count==4,box.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw HomeDesignServiceFailure.invalid }
                    let x=Double(i%side*cell),y=Double(i/side*cell),bounds=box.map { $0*1536 }
                    guard bounds[2]-bounds[0]>=16-1e-6,bounds[3]-bounds[1]>=16-1e-6 else { throw HomeDesignServiceFailure.invalid }
                    if surfaceAware {
                        guard bounds[0]>0,bounds[1]>0,bounds[2]<1536,bounds[3]<1536,
                              let rep=representations[rid+"/"+item.id.uuidString],rep.evidenceSufficient,
                              rep.kind==HomeDesignGeometry.representation(item,room:room,contextual:contextual),!rep.evidencePhotoIDs.isEmpty,rep.evidencePhotoIDs.count<=8,
                              Set(rep.evidencePhotoIDs).count==rep.evidencePhotoIDs.count,Set(rep.evidencePhotoIDs).isSubset(of:Set(referenceIDs[rid] ?? [])),
                              report.expectedViewMatches==true,report.identityMatches==true,
                              (rep.kind=="wall_facade" && !report.topDown && !report.frontFacesBottom) || (rep.kind != "wall_facade" && report.topDown && report.frontFacesBottom),
                              let subject=page.extraction?.objects[item.id.uuidString],subject.bounds==box,
                              subject.pixels>=2359,Double(subject.pixels)<=(bounds[2]-bounds[0])*(bounds[3]-bounds[1])+1 else { throw HomeDesignServiceFailure.invalid }
                        let cx=(bounds[0]+bounds[2])/2,cy=(bounds[1]+bounds[3])/2
                        let distances=group.indices.map { n in (n,hypot(cx-(Double(n%side)+0.5)*Double(cell),cy-(Double(n/side)+0.5)*Double(cell))) }.sorted { $0.1<$1.1 }
                        guard distances[0].0==i,claimed.insert(i).inserted,distances[0].1<=Double(cell)*0.4+1e-6,
                              distances.count==1 || distances[1].1-distances[0].1>Double(cell)*0.08,
                              previousBounds.allSatisfy({ b in box[2]<=b[0] || b[2]<=box[0] || box[3]<=b[1] || b[3]<=box[1] }) else { throw HomeDesignServiceFailure.invalid }
                        previousBounds.append(box)
                    } else {
                        guard report.topDown,report.frontFacesBottom,bounds[0]>=x+Double(margin)-1e-6,bounds[1]>=y+Double(margin)-1e-6,
                              bounds[2]<=x+Double(cell-margin)+1e-6,bounds[3]<=y+Double(cell-margin)+1e-6 else { throw HomeDesignServiceFailure.invalid }
                    }
                }
            }
            for item in room.furniture {
                let key=rid+"/"+item.id.uuidString;placements.insert(key)
                guard let placement=composition.placements[key],placement.corners.count==4 else { throw HomeDesignServiceFailure.invalid }
                let t=item.transform,w=item.dimensions[0]/2,d=item.dimensions[2]/2
                guard abs(t[0]*t[10]-t[8]*t[2])>0.05 else { throw HomeDesignServiceFailure.invalid }
                if surfaceAware {
                    guard let rep=representations[key],placement.renderKind==HomeDesignGeometry.renderKind(rep.kind) else { throw HomeDesignServiceFailure.invalid }
                } else { guard placement.renderKind==nil else { throw HomeDesignServiceFailure.invalid } }
                for (point,local) in zip(placement.corners,[(-w,-d),(w,-d),(w,d),(-w,d)]) {
                    let x=(t[12]+t[0]*local.0+t[8]*local.1-ox)*scale,z=(t[14]+t[2]*local.0+t[10]*local.1-oz)*scale
                    guard point.count==2,point.allSatisfy(\.isFinite),abs(point[0]-x)<1e-6,abs(point[1]-z)<1e-6,
                          x>=0,x<Double(width),z>=0,z<Double(height) else { throw HomeDesignServiceFailure.invalid }
                }
            }
        }
        guard Set(pages.keys)==keys,Set(composition.placements.keys)==placements else { throw HomeDesignServiceFailure.invalid }
    }
    private static func validateBatch(room:HomeFloorRoom,asset:RoomAsset,inspection:RoomInspection)throws {
        guard asset.file==room.id.uuidString+"-room.png",HomeStructureDraft.isDigest(asset.digest),HomeStructureDraft.isDigest(asset.guideDigest),
              asset.frame.size==1024,inspection.topDown,inspection.sameRoomShape,!inspection.labelsOrGridVisible,inspection.extraMajorObjects==0,
              inspection.objects.count==room.furniture.count,Set(inspection.objects.map(\.id))==Set(room.furniture.map(\.id)),
              let minX=room.plan.vertices.map(\.x).min(),let maxX=room.plan.vertices.map(\.x).max(),
              let minZ=room.plan.vertices.map(\.z).min(),let maxZ=room.plan.vertices.map(\.z).max() else { throw HomeDesignServiceFailure.invalid }
        let scale=928/max(maxX-minX,maxZ-minZ),originX=(minX+maxX)/2-512/scale,originZ=(minZ+maxZ)/2-512/scale
        guard abs(asset.frame.scale-scale)<0.000001,abs(asset.frame.originX-originX)<0.000001,abs(asset.frame.originZ-originZ)<0.000001 else { throw HomeDesignServiceFailure.invalid }
        for item in room.furniture {
            guard let visible=inspection.objects.first(where:{ $0.id==item.id }),visible.visible,visible.appearanceMatchesReferences,
                  visible.box.count==4,visible.box.allSatisfy({ $0.isFinite && (0...1).contains($0) }),visible.box[0]<visible.box[2],visible.box[1]<visible.box[3] else { throw HomeDesignServiceFailure.invalid }
            let t=item.transform,w=item.dimensions[0]/2,d=item.dimensions[2]/2
            let corners=[(-w,-d),(w,-d),(w,d),(-w,d)]
            let xs=corners.map { ((t[12]+t[0]*$0.0+t[8]*$0.1-originX)*scale)/1024 }
            let zs=corners.map { ((t[14]+t[2]*$0.0+t[10]*$0.1-originZ)*scale)/1024 }
            let expected=[xs.min()!,zs.min()!,xs.max()!,zs.max()!]
            guard expected.allSatisfy({ (0...1).contains($0) }) else { throw HomeDesignServiceFailure.invalid }
            for axis in 0...1 {
                let size=expected[axis+2]-expected[axis],observed=visible.box[axis+2]-visible.box[axis]
                guard size*1024>=3,abs((visible.box[axis]+visible.box[axis+2]-expected[axis]-expected[axis+2])/2)<=max(0.012,size*0.18),
                      (0.7...1.3).contains(observed/size) else { throw HomeDesignServiceFailure.invalid }
            }
        }
    }
    static func unplacedArtworkCount(in data:Data)->Int {
        guard let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let audit=value["renderAudit"] as? [String:Any],let surfaces=audit["photoSurfaces"] as? [[String:Any]],surfaces.count<=32 else { return 0 }
        return surfaces.filter { ($0["receipt"] as? [String:Any])?["placementStatus"] as? String=="unplaced" }.count
    }
    func unplacedArtworkCount(_ run:HomeDesignRun)->Int {
        guard let preview=run.workflow.preview,let data=try? capture.read(directory(run.request).appendingPathComponent("design.json"),limit:20_000_000),
              HomeStructureDraft.digest(data)==preview.designDigest else { return 0 }
        return Self.unplacedArtworkCount(in:data)
    }
    static func simplifiedObjectCount(in data:Data)->Int {
        guard let design=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let encoded=design["planData"] as? String,
              let raw=Data(base64Encoded:encoded),raw.count<=2_000_000,
              let plan=try? JSONSerialization.jsonObject(with:raw) as? [String:Any],let rooms=plan["rooms"] as? [[String:Any]],rooms.count<=30 else{return 0}
        return rooms.reduce(0){ count,room in count+((room["simplifiedObjects"] as? [String])?.filter{UUID(uuidString:$0) != nil}.count ?? 0) }
    }
    func simplifiedObjectCount(_ run:HomeDesignRun)->Int {
        guard let preview=run.workflow.preview,let data=try? capture.read(directory(run.request).appendingPathComponent("design.json"),limit:20_000_000),
              HomeStructureDraft.digest(data)==preview.designDigest else{return 0}
        return Self.simplifiedObjectCount(in:data)
    }
    func image(_ run:HomeDesignRun)->Data? {
        guard let preview=run.workflow.preview,let data=try? capture.read(directory(run.request).appendingPathComponent("preview.png"),limit:30_000_000),HomeStructureDraft.digest(data)==preview.imageDigest else { return nil };return data
    }
    func storeRejectedReview(image:Data,review:HomeDesignReview,snapshot:HomeDesignSubmission,request:HomeDesignRequest)throws {
        try review.validate(snapshot:snapshot,request:request)
        guard image.count<=12_000_000,HomeStructureDraft.digest(image)==review.imageDigest,
              let source=CGImageSourceCreateWithData(image as CFData,nil),CGImageSourceGetType(source) as String?==UTType.png.identifier,
              let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              properties[kCGImagePropertyPixelWidth] as? Int==1024,properties[kCGImagePropertyPixelHeight] as? Int==1024 else { throw HomeDesignServiceFailure.invalid }
        let folder=directory(request)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try capture.checkDirectory(folder)
        try image.write(to:folder.appendingPathComponent("rejected-review.png"),options:.atomic)
    }
    func rejectedImage(_ run:HomeDesignRun)->Data? {
        guard let review=run.rejectedCandidate,review.requestID==run.request.id,review.inputDigest==run.workflow.inputs.digest,
              let data=try? capture.read(directory(run.request).appendingPathComponent("rejected-review.png"),limit:12_000_000),
              HomeStructureDraft.digest(data)==review.imageDigest else { return nil }
        return data
    }
    func storeRejectedAppearance(image:Data,review:HomeDesignAppearanceReview,snapshot:HomeDesignSubmission,request:HomeDesignRequest)throws {
        try review.validate(snapshot:snapshot,request:request)
        guard image.count<=18_000_000,HomeStructureDraft.digest(image)==review.imageDigest,
              let source=CGImageSourceCreateWithData(image as CFData,nil),CGImageSourceGetType(source) as String?==UTType.png.identifier,
              let p=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],p[kCGImagePropertyPixelWidth] as? Int==review.size,
              p[kCGImagePropertyPixelHeight] as? Int==review.size else { throw HomeDesignServiceFailure.invalid }
        let folder=directory(request);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);try capture.checkDirectory(folder)
        try image.write(to:folder.appendingPathComponent("appearance-candidate.png"),options:.atomic)
    }
    func rejectedAppearanceImage(_ run:HomeDesignRun)->Data? {
        guard let review=run.rejectedAppearanceCandidate,review.requestID==run.request.id,review.inputDigest==run.workflow.inputs.digest,
              let data=try? capture.read(directory(run.request).appendingPathComponent("appearance-candidate.png"),limit:18_000_000),
              HomeStructureDraft.digest(data)==review.imageDigest else { return nil };return data
    }
}

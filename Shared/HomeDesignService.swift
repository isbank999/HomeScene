import Foundation
import Security
import CoreFoundation

struct HomeGeneratorConnection:Codable,Equatable {
    var version=1
    let url:URL
    let certificatePin:String
    let token:String
    var isValid:Bool { version==1 && url.scheme=="https" && url.host != nil && url.user==nil && url.password==nil && url.query==nil && url.fragment==nil && ["","/"].contains(url.path) && HomeStructureDraft.isDigest(certificatePin) && HomeStructureDraft.isDigest(token) }
    static func decode(_ data:Data)throws->Self { guard data.count<=8192 else { throw HomeDesignServiceFailure.invalid };let value=try JSONDecoder().decode(Self.self,from:data);guard value.isValid else { throw HomeDesignServiceFailure.invalid };return value }
    static func code(_ text:String)throws->Self {
        guard text.utf8.count<=12000,let url=URLComponents(string:text),url.scheme=="homescene-generator",url.host=="connect",let encoded=url.queryItems?.first(where:{ $0.name=="data" })?.value else { throw HomeDesignServiceFailure.invalid }
        var value=encoded.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/");while value.count%4 != 0 { value += "=" }
        guard let bytes=Data(base64Encoded:value) else { throw HomeDesignServiceFailure.invalid };return try decode(bytes)
    }
    /// A connection delivered to this device can be reviewed in-app without
    /// exposing all saved scenes in Files or taking over the photo camera.
    static func provided(in documents:URL=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0])throws->Self? {
        let file=documents.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("HomeScene-Connection.homescene-generator")
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,(1...8192).contains(info.fileSize ?? 0) else { throw HomeDesignServiceFailure.invalid }
        return try decode(Data(contentsOf:file))
    }
    private static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.example.HomeScene.generator",kSecAttrAccount as String:"connection-v1"] }
    static func load()->Self? { var q=query;q[kSecReturnData as String]=true;var value:CFTypeRef?;guard SecItemCopyMatching(q as CFDictionary,&value)==errSecSuccess,let data=value as? Data else { return nil };return try? decode(data) }
    func save()throws {
        guard isValid else { throw HomeDesignServiceFailure.invalid };let data=try JSONEncoder().encode(self)
        let update=SecItemUpdate(Self.query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if update==errSecItemNotFound { var q=Self.query;q[kSecValueData as String]=data;q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly;guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else { throw HomeDesignServiceFailure.connection } }
        else if update != errSecSuccess { throw HomeDesignServiceFailure.connection }
    }
}
enum HomeDesignServiceFailure:LocalizedError {
    case invalid,connection,stale,notFound,message(String)
    var errorDescription:String? { switch self { case .invalid:return "生成资料或服务连接无法验证。";case .connection:return "无法连接生成服务，请核对连接后重试；原资料仍保留。";case .stale:return "户型或照片已变化，请返回重新准备方案。";case .notFound:return "任务尚未建立。";case .message(let text):return text } }
}
struct HomeGeneratorCapability:Decodable {
    let configured:Bool;let provider:String;let visionModel:String;let imageModel:String
    let threeDConfigured:Bool;let message:String;let styleDigest:String
    let generationMode:String?
    let roomAppearanceVersion:String?

    var canGenerateInterior:Bool {
        configured && threeDConfigured && styleDigest == HomeDesignSubmission.styleDigest &&
        generationMode == "experimental-geometry-recipe" &&
        roomAppearanceVersion == HomeRoomAppearanceContract.version
    }
}
#if DEBUG
enum HomeDesignProbePolicy {
    static func readOnly(arguments:[String])->Bool { arguments.contains("--analysis-quote-only") || arguments.contains("--analysis-resume-page") }
}
#endif
struct HomeDesignAnalysisReuse:Codable,Equatable {
    let roomID:UUID;let sourceJobID:UUID;let sourceInputDigest:String;let analysisDigest:String
    let referencePhotoIDs:[UUID];let retainedPhotoCount:Int
}
enum HomeRoomAppearanceContract {
    static let version="room-photo-appearance-v3"
    static let windowVersion="accepted-window-appearance-v1"
    static let rendererVersion="fixed-room-cutaway-v1"
    static func supports(_ estimate:HomeDesignEstimate)->Bool {
        estimate.generationMode=="experimental-geometry-recipe" &&
        estimate.roomAppearanceVersion==version && estimate.rendererVersion==rendererVersion
    }
    static func readable(_ estimate:HomeDesignEstimate)->Bool {
        estimate.generationMode=="experimental-geometry-recipe" && ["room-photo-appearance-v1","room-photo-appearance-v2",version].contains(estimate.roomAppearanceVersion ?? "")
    }
}
struct HomeDesignEstimate:Codable {
    let id:UUID;let inputDigest:String;let roomCount:Int;let objectCount:Int;let photoCount:Int;let photoBytes:Int
    let estimatedUSD:Double?;let expiresAt:Double;let provider:String;let visionModel:String;let imageModel:String;let styleDigest:String;let disclosure:String
    var billingMode:String?=nil
    var providerRoute:String?=nil
    var generationMode:String?=nil
    var imageCount:Int?=nil
    var maximumProviderCalls:Int?=nil
    var roomObjectCounts:[Int]?=nil
    var atlasCapacity:Int?=nil
    var compositionVersion:String?=nil
    var pricingImageUnits:Int?=nil
    var atlasExtractionVersion:String?=nil
    var appearanceRepresentationVersion:String?=nil
    var photoSelectionVersion:String?=nil
    var sourceContextVersion:String?=nil
    var atlasCameraVersion:String?=nil
    var roomViewCounts:[[Int]]?=nil
    var analysisReuseVersion:String?=nil
    var analysisReuses:[HomeDesignAnalysisReuse]?=nil
    var analysisCallCount:Int?=nil
    var analysisProofDigest:String?=nil
    var geometryRecipeVersion:String?=nil
    var rendererVersion:String?=nil
    var roomAppearanceVersion:String?=nil
    var windowAppearanceVersion:String?=nil
    var scenePreviewVersion:String?=nil
    var sceneReferenceVersion:String?=nil
    var sceneGenerationUnit:String?=nil
    var presentation:String?=nil
    func validateReuse(snapshot:HomeDesignSubmission)throws->Int {
        guard analysisReuseVersion != nil else {
            guard analysisReuses==nil,analysisCallCount==nil,analysisProofDigest==nil else { throw HomeDesignServiceFailure.invalid }
            return roomCount
        }
        guard analysisReuseVersion=="retained-analysis-v1",generationMode=="experimental-room-atlas",let reuses=analysisReuses,
              reuses.count<=roomCount,Set(reuses.map(\.roomID)).count==reuses.count,
              analysisCallCount==roomCount-reuses.count,let proof=snapshot.analysisSourceProof(),
              let data=try? JSONSerialization.data(withJSONObject:proof,options:[.sortedKeys]),
              analysisProofDigest==HomeStructureDraft.digest(data) else { throw HomeDesignServiceFailure.invalid }
        for reuse in reuses {
            let photos=snapshot.photos.filter { $0.roomID==reuse.roomID },ids=Set(photos.map(\.id))
            guard snapshot.layout.rooms.contains(where:{ $0.id==reuse.roomID }),HomeStructureDraft.isDigest(reuse.sourceInputDigest),
                  HomeStructureDraft.isDigest(reuse.analysisDigest),!photos.isEmpty,(1...photos.count).contains(reuse.retainedPhotoCount),
                  !reuse.referencePhotoIDs.isEmpty,reuse.referencePhotoIDs.count<=reuse.retainedPhotoCount,Set(reuse.referencePhotoIDs).count==reuse.referencePhotoIDs.count,
                  Set(reuse.referencePhotoIDs).isSubset(of:ids) else { throw HomeDesignServiceFailure.invalid }
        }
        return roomCount-reuses.count
    }
    func validate(snapshot:HomeDesignSubmission)throws {
        guard inputDigest==snapshot.inputs.digest,styleDigest==snapshot.inputs.styleDigest,roomCount==snapshot.layout.rooms.count,
              objectCount==snapshot.objectCount,photoCount==snapshot.photos.count,photoBytes==snapshot.photoBytes,
              provider=="openai",expiresAt.isFinite,expiresAt>Date().timeIntervalSince1970,
              disclosure.count<=4000,[nil,"experimental-per-object","experimental-room-batch","experimental-room-atlas","experimental-geometry-recipe",HomeMiniaturePreviewContract.mode].contains(generationMode) else { throw HomeDesignServiceFailure.invalid }
        let analysisCalls=try validateReuse(snapshot:snapshot)
        if billingMode=="proxy_unpriced" {
            guard estimatedUSD==nil,providerRoute=="local-proxy",["experimental-room-atlas","experimental-geometry-recipe",HomeMiniaturePreviewContract.mode].contains(generationMode) else { throw HomeDesignServiceFailure.invalid }
        } else {
            guard billingMode==nil || billingMode=="estimated-usd",let amount=estimatedUSD,amount.isFinite,
                  amount>0 || (amount==0 && analysisReuseVersion != nil && maximumProviderCalls==0) else { throw HomeDesignServiceFailure.invalid }
        }
        if generationMode=="experimental-room-atlas" {
            let counts=snapshot.layout.rooms.map { $0.furniture.count }
            var pages=counts.reduce(0) { $0+($1+8)/9 }
            if let atlasCameraVersion {
                let views=snapshot.layout.rooms.map { HomeDesignGeometry.viewCounts($0) }
                guard atlasCameraVersion==HomeDesignGeometry.cameraVersion,roomViewCounts==views,
                      appearanceRepresentationVersion=="surface-aware-v2" else { throw HomeDesignServiceFailure.invalid }
                pages=views.flatMap { $0 }.reduce(0) { $0+($1+8)/9 }
            } else if roomViewCounts != nil { throw HomeDesignServiceFailure.invalid }
            guard roomObjectCounts==counts,atlasCapacity==9,compositionVersion=="layout-atlas-v1",imageCount==pages,
                  pricingImageUnits==pages,maximumProviderCalls==analysisCalls+2*pages else { throw HomeDesignServiceFailure.invalid }
            if atlasExtractionVersion != nil || appearanceRepresentationVersion != nil {
                guard atlasExtractionVersion=="isolated-subjects-v1",["surface-aware-v1","surface-aware-v2"].contains(appearanceRepresentationVersion ?? "") else { throw HomeDesignServiceFailure.invalid }
            }
            guard photoSelectionVersion==nil || photoSelectionVersion=="album-views-v1" else { throw HomeDesignServiceFailure.invalid }
            guard appearanceRepresentationVersion=="surface-aware-v2" ? sourceContextVersion=="source-context-v1":sourceContextVersion==nil else { throw HomeDesignServiceFailure.invalid }
        }
        if generationMode=="experimental-geometry-recipe" {
            guard windowAppearanceVersion==nil || windowAppearanceVersion==HomeRoomAppearanceContract.windowVersion else { throw HomeDesignServiceFailure.invalid }
            guard geometryRecipeVersion=="blender-room-plan-v1",["fixed-layout-preview-v1",HomeRoomAppearanceContract.rendererVersion].contains(rendererVersion ?? ""),
                  roomAppearanceVersion==nil || roomAppearanceVersion==HomeRoomAppearanceContract.version,
                  roomObjectCounts==snapshot.layout.rooms.map({ $0.furniture.count }),maximumProviderCalls==roomCount,
                  imageCount==0,pricingImageUnits==0,analysisReuseVersion==nil,analysisReuses==nil,analysisCallCount==nil,
                  analysisProofDigest==nil,atlasCameraVersion==nil,atlasCapacity==nil,compositionVersion==nil else { throw HomeDesignServiceFailure.invalid }
            if rendererVersion==HomeRoomAppearanceContract.rendererVersion,roomAppearanceVersion != HomeRoomAppearanceContract.version { throw HomeDesignServiceFailure.invalid }
        } else if geometryRecipeVersion != nil || rendererVersion != nil || roomAppearanceVersion != nil || windowAppearanceVersion != nil { throw HomeDesignServiceFailure.invalid }
        if generationMode==HomeMiniaturePreviewContract.mode {
            guard scenePreviewVersion==HomeMiniaturePreviewContract.version,sceneReferenceVersion==HomeMiniaturePreviewContract.referenceVersion,
                  sceneGenerationUnit==(roomCount==1 ? "room":"home"),presentation=="oblique-cutaway",
                  imageCount==1,pricingImageUnits==1,maximumProviderCalls==1,
                  analysisReuseVersion==nil,analysisReuses==nil,analysisCallCount==nil,analysisProofDigest==nil,
                  atlasCapacity==nil,atlasCameraVersion==nil,compositionVersion==nil else { throw HomeDesignServiceFailure.invalid }
        } else if scenePreviewVersion != nil || sceneReferenceVersion != nil || sceneGenerationUnit != nil || presentation != nil { throw HomeDesignServiceFailure.invalid }
    }
}
struct HomeDesignServiceResult:Codable { let id:UUID;let imageDigest:String;let designDigest:String;let inputDigest:String;let provider:String }
struct HomeDesignReview:Codable,Equatable {
    struct Frame:Codable,Equatable { let size:Int;let scale:Double;let originX:Double;let originZ:Double }
    struct Issue:Codable,Equatable { let code:String;let objectID:UUID? }
    let version:Int;let requestID:UUID;let inputDigest:String;let layoutDigest:String;let roomID:UUID
    let imageDigest:String;let guideDigest:String;let frame:Frame;let issues:[Issue]
    func validate(snapshot:HomeDesignSubmission,request:HomeDesignRequest)throws {
        let codes:Set<String>=["unchecked","incomplete","viewpoint","room_shape","labels","furniture_count","missing_furniture","appearance","position","size"]
        guard version==1,requestID==request.id,inputDigest==request.inputDigest,inputDigest==snapshot.inputs.digest,
              layoutDigest==snapshot.inputs.layoutDigest,HomeStructureDraft.isDigest(imageDigest),HomeStructureDraft.isDigest(guideDigest),
              frame.size==1024,!issues.isEmpty,issues.count<=300,
              let room=snapshot.layout.rooms.first(where:{ $0.id==roomID }),
              issues.allSatisfy({ issue in codes.contains(issue.code) && (issue.objectID.map { id in room.furniture.contains { $0.id==id } } ?? true) }),
              let minX=room.plan.vertices.map(\.x).min(),let maxX=room.plan.vertices.map(\.x).max(),
              let minZ=room.plan.vertices.map(\.z).min(),let maxZ=room.plan.vertices.map(\.z).max() else { throw HomeDesignServiceFailure.invalid }
        let scale=928/max(maxX-minX,maxZ-minZ),ox=(minX+maxX)/2-512/scale,oz=(minZ+maxZ)/2-512/scale
        guard abs(frame.scale-scale)<0.000001,abs(frame.originX-ox)<0.000001,abs(frame.originZ-oz)<0.000001 else { throw HomeDesignServiceFailure.invalid }
    }
    var summary:String {
        let codes=Set(issues.map(\.code))
        if codes.contains("room_shape") { return "部分墙线与已确认户型不同。" }
        if !codes.isDisjoint(with:["position","size"]) { return "部分家具的位置或占位与户型不同。" }
        if !codes.isDisjoint(with:["furniture_count","missing_furniture"]) { return "主要家具有遗漏或数量不一致。" }
        if codes.contains("appearance") { return "部分家具外观仍需核对。" }
        if codes.contains("viewpoint") { return "这版的视角不便核对平面布局。" }
        if codes.contains("labels") { return "图片中仍有布局标记，需要整理。" }
        return "这张房间候选尚未完成全屋核对。"
    }
}
struct HomeDesignAppearanceReview:Codable,Equatable {
    let version:Int;let requestID:UUID;let inputDigest:String;let layoutDigest:String;let roomID:UUID
    let pageIndex:Int;let objectIDs:[UUID];let imageDigest:String;let guideDigest:String;let size:Int;let issues:[String]
    var atlasCameraVersion:String?=nil
    func validate(snapshot:HomeDesignSubmission,request:HomeDesignRequest)throws {
        let codes:Set<String>=["atlas_unchecked","atlas_incomplete","atlas_cell_overlap","atlas_extra_object","atlas_missing_object","atlas_small_object","atlas_visual_review"]
        guard version==1,requestID==request.id,inputDigest==request.inputDigest,inputDigest==snapshot.inputs.digest,
              layoutDigest==snapshot.inputs.layoutDigest,HomeStructureDraft.isDigest(imageDigest),HomeStructureDraft.isDigest(guideDigest),size==1536,
              !issues.isEmpty,issues.count<=8,Set(issues).count==issues.count,issues.allSatisfy(codes.contains),
              let room=snapshot.layout.rooms.first(where:{ $0.id==roomID }) else { throw HomeDesignServiceFailure.invalid }
        guard atlasCameraVersion==nil || atlasCameraVersion==HomeDesignGeometry.cameraVersion else { throw HomeDesignServiceFailure.invalid }
        let groups=HomeDesignGeometry.atlasGroups(room,cameraSeparated:atlasCameraVersion != nil)
        guard groups.indices.contains(pageIndex),objectIDs==groups[pageIndex].map(\.id) else { throw HomeDesignServiceFailure.invalid }
    }
    var summary:String {
        if issues.contains("atlas_cell_overlap") { return "这组家具的排列还没有通过核对，暂时不能组合全屋。" }
        if issues.contains("atlas_missing_object") || issues.contains("atlas_extra_object") { return "候选中的主要家具数量仍需核对。" }
        if issues.contains("atlas_visual_review") { return "部分家具的款式或视角尚未通过核对。" }
        return "已保留返回的家具外观，整屋方案仍未完成核对。"
    }
}
struct HomeDesignPhotoReview:Codable,Equatable {
    struct Room:Codable,Equatable { let roomID:UUID;let objectIDs:[UUID];let referencePhotoIDs:[UUID] }
    let version:Int;let requestID:UUID;let inputDigest:String;let layoutDigest:String;let rooms:[Room]
    func validate(snapshot:HomeDesignSubmission,request:HomeDesignRequest)throws {
        guard version==1,requestID==request.id,inputDigest==request.inputDigest,inputDigest==snapshot.inputs.digest,
              layoutDigest==snapshot.inputs.layoutDigest,!rooms.isEmpty,rooms.count<=snapshot.layout.rooms.count,
              Set(rooms.map(\.roomID)).count==rooms.count else { throw HomeDesignServiceFailure.invalid }
        for value in rooms {
            guard let room=snapshot.layout.rooms.first(where:{ $0.id==value.roomID }),!value.objectIDs.isEmpty,
                  Set(value.objectIDs).count==value.objectIDs.count,Set(value.objectIDs).isSubset(of:Set(room.furniture.map(\.id))),
                  !value.referencePhotoIDs.isEmpty,value.referencePhotoIDs.count<=240,
                  Set(value.referencePhotoIDs).count==value.referencePhotoIDs.count,
                  value.referencePhotoIDs.allSatisfy({ id in snapshot.photos.contains { $0.id==id && $0.roomID==room.id } }) else { throw HomeDesignServiceFailure.invalid }
        }
    }
}
struct HomeDesignServiceStatus:Decodable {
    struct Problem:Decodable { let code:String;let message:String }
    let id:UUID;let inputDigest:String;let status:String;let stage:String;let completed:Int;let total:Int
    let result:HomeDesignServiceResult?;let error:Problem?;let approvalID:UUID?
    let review:HomeDesignReview?
    let appearanceReview:HomeDesignAppearanceReview?
    let photoReview:HomeDesignPhotoReview?
    let canResumeLocalRender:Bool?
}
/// Binds retained automatic-frame depth to its image and submitted camera.
/// This is capture provenance, not proof of furniture identity or visibility.
struct HomeDesignDepthEvidence:Codable {
    let version:String
    let frameID:UUID
    let photoDigest:String
    let depthDigest:String
    let timestamp:Double
    let coordinateSessionID:UUID
    let imageWidth:Int
    let imageHeight:Int
    let orientation:String
    let sourceDepthDigest:String
    let sourceWidth:Int
    let sourceHeight:Int
    let reduction:String

    /// Select an existing centre measurement only when every source pixel in
    /// its cell is valid and agrees. Never average, interpolate or fill holes.
    static func transport(_ source:ScanReferenceDepth)->ScanReferenceDepth? {
        guard source.isValid else { return nil }
        if max(source.width,source.height)<=96 { return source }
        let scale=96.0/Double(max(source.width,source.height))
        let width=max(1,Int((Double(source.width)*scale).rounded())),height=max(1,Int((Double(source.height)*scale).rounded()))
        var bytes=Data();bytes.reserveCapacity(width*height*2)
        for y in 0..<height { for x in 0..<width {
            let x0=x*source.width/width,x1=(x+1)*source.width/width
            let y0=y*source.height/height,y1=(y+1)*source.height/height
            var low=Double.infinity,high=0.0,valid=true
            for yy in y0..<y1 { for xx in x0..<x1 {
                if let value=source.meters(x:xx,y:yy) { low=min(low,value);high=max(high,value) }
                else { valid=false }
            } }
            let center=source.meters(x:(x0+x1-1)/2,y:(y0+y1-1)/2)
            let sample:UInt16
            if valid,let center,high-low<=max(0.035,center*0.015)+1e-9 { sample=UInt16((center*1000).rounded()) }
            else { sample=0 }
            bytes.append(UInt8(sample & 255));bytes.append(UInt8(sample >> 8))
        } }
        return .init(width:width,height:height,millimeters:bytes)
    }
}
struct HomeDesignPhotoDescriptor:Codable {
    let id:UUID;let roomID:UUID;let layoutID:UUID;let digest:String;let width:Int;let height:Int;let bytes:Int
    let pose:HomePhotoPose?;let depthDigest:String?
    var poseAlignment:HomePhotoLayoutAlignment?=nil
    var poseAlignmentStatus:String?=nil
    var depthEvidence:HomeDesignDepthEvidence?=nil
}
struct HomeDesignSubmission {
    static let styleDigest=HomeStructureDraft.digest(Data("HS-LOOK-001/2026-10-27/v1|c7bf9160315e96c065e1088abe10e0be4a79dffcd6dcf08a21b4900dd2b3e6c8|soft-comic-clutter-v1".utf8))
    let inputs:HomeDesignInputs
    let layout:HomeFloorPlan
    let layoutData:Data
    let photosData:Data
    let photos:[HomeDesignPhotoDescriptor]
    let paths:[UUID:URL]
    var objectCount:Int { layout.rooms.reduce(0) { $0+$1.furniture.count } }
    var photoBytes:Int { photos.reduce(0) { $0+$1.bytes } }
    static func make(files:HomeStructureDraftFiles,draft:HomeStructureDraft,layout:HomeFloorPlan)throws->Self {
        let current=try HomeFloorPlanFiles(capture:files).load(draft:draft).plan
        guard current.id==layout.id,current.digest==layout.digest,current.acceptedAt != nil else { throw HomeDesignServiceFailure.stale }
        let storage=HomeRoomPhotoFiles(capture:files),document=try storage.load(draft:draft)
        let refs=document.photos.filter { $0.layoutID==current.id }.sorted { $0.id.uuidString<$1.id.uuidString }
        guard current.rooms.allSatisfy({ r in refs.contains { $0.roomID==r.id } }) else { throw HomeDesignServiceFailure.message("请先给每个房间补充当前户型的照片。") }
        var originals=[UUID:[SceneObject]]()
        for room in draft.rooms where refs.contains(where:{ $0.roomID==room.id && $0.pose != nil }) {
            let raw=try files.read(files.directory(draft.id).appendingPathComponent(room.filename),limit:20_000_000)
            guard HomeStructureDraft.digest(raw)==room.digest else { throw HomeDesignServiceFailure.stale }
            originals[room.id]=try SceneObjectCatalog.read(raw,sceneID:room.id,assets:.init(model:room.digest,scan:room.digest)).objects
        }
        let photos=try refs.map { photo -> HomeDesignPhotoDescriptor in
            let path=storage.imageURL(photo,draftID:draft.id),size=try path.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            var alignment:HomePhotoLayoutAlignment?,pose:HomePhotoPose?
            if let camera=photo.pose,let room=current.rooms.first(where:{ $0.id==photo.roomID }),let record=draft.rooms.first(where:{ $0.id==photo.roomID }),let raw=originals[photo.roomID] {
                alignment=HomePhotoLayoutAlignment.infer(raw:raw,room:room,layout:current,roomDigest:record.digest,camera:camera)
                pose=alignment?.mapped(camera)
            }
            var depthEvidence:HomeDesignDepthEvidence?
            // Bound metadata size without requiring users to recapture older
            // full-resolution depth. Preserve the original archive unchanged.
            if let frameID=photo.automaticFrameID,let mapped=pose,let original=mapped.depth,
               let depth=HomeDesignDepthEvidence.transport(original) {
                pose?.depth=depth
                depthEvidence = .init(version:"automatic-frame-depth-v2",frameID:frameID,photoDigest:photo.digest,
                    depthDigest:depth.fingerprint,timestamp:mapped.timestamp,coordinateSessionID:mapped.coordinateSessionID,
                    imageWidth:photo.width,imageHeight:photo.height,orientation:"raw-sensor",sourceDepthDigest:original.fingerprint,
                    sourceWidth:original.width,sourceHeight:original.height,reduction:original==depth ? "none":"conservative-cell-center-v1")
            } else { pose?.depth=nil }
            return .init(id:photo.id,roomID:photo.roomID,layoutID:photo.layoutID,digest:photo.digest,width:photo.width,height:photo.height,bytes:size,pose:pose,depthDigest:pose?.depth?.fingerprint ?? photo.pose?.depth?.fingerprint,
                poseAlignment:alignment,poseAlignmentStatus:photo.pose==nil ? nil:pose==nil ? "appearance-reference-only":"matched-source-objects",depthEvidence:depthEvidence)
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let layoutData=try RoomStructureResources.fingerprint(current),photosData=try encoder.encode(photos)
        guard layoutData.count+photosData.count<=12_000_000 else { throw HomeDesignServiceFailure.invalid }
        return .init(inputs:.init(projectID:draft.id,layoutDigest:HomeStructureDraft.digest(layoutData),photosDigest:HomeStructureDraft.digest(photosData),styleDigest:styleDigest),layout:current,layoutData:layoutData,photosData:photosData,photos:photos,paths:Dictionary(uniqueKeysWithValues:refs.map { ($0.id,storage.imageURL($0,draftID:draft.id)) }))
    }
    /// Decimal JSON spelling differs across Foundation/Python. Encode numbers
    /// as IEEE754 bits so every photo field, including pose/depth, stays bound.
    static func photoRecordFingerprint(_ value:Any)throws->String {
        func encode(_ value:Any)throws->String {
            if value is NSNull { return "z" }
            if let value=value as? String { return "s\(value.utf8.count):\(value)" }
            if let value=value as? NSNumber {
                if CFGetTypeID(value)==CFBooleanGetTypeID() { return value.boolValue ? "b1":"b0" }
                let n=value.doubleValue;guard n.isFinite else { throw HomeDesignServiceFailure.invalid }
                return "n"+String(format:"%016llx",n==0 ? UInt64(0):n.bitPattern)
            }
            if let value=value as? [Any] { return "a\(value.count):"+(try value.map(encode)).joined() }
            guard let value=value as? [String:Any],value.keys.allSatisfy({ $0.utf8.allSatisfy { $0<128 } }) else { throw HomeDesignServiceFailure.invalid }
            return "o\(value.count):"+(try value.keys.sorted().map { try encode($0)+encode(value[$0]!) }).joined()
        }
        return HomeStructureDraft.digest(Data(("photo-record-v1|"+(try encode(value))).utf8))
    }
    func analysisSourceProof()->[String:Any]? {
        guard HomeStructureDraft.digest(photosData)==inputs.photosDigest,
              let raw=try? JSONSerialization.jsonObject(with:photosData) as? [[String:Any]],raw.count==photos.count,
              let fingerprints=try? raw.map({ p -> [String:Any] in
                  guard let id=p["id"] as? String,let roomID=p["roomID"] as? String else { throw HomeDesignServiceFailure.invalid }
                  return ["id":id,"roomID":roomID,"recordDigest":try Self.photoRecordFingerprint(p)]
              }).sorted(by:{ ($0["id"] as! String)<($1["id"] as! String) }) else { return nil }
        return ["version":"retained-analysis-v1","inputs":["projectID":inputs.projectID.uuidString,"layoutDigest":inputs.layoutDigest,"photosDigest":inputs.photosDigest,"styleDigest":inputs.styleDigest],
                "roomIDs":layout.rooms.map { $0.id.uuidString },"photos":fingerprints]
    }
    func estimateBody()->[String:Any] {
        var body:[String:Any]=["inputDigest":inputs.digest,"roomCount":layout.rooms.count,"objectCount":objectCount,"roomObjectCounts":layout.rooms.map { $0.furniture.count },"roomViewCounts":layout.rooms.map { HomeDesignGeometry.viewCounts($0) },"photoCount":photos.count,"photoBytes":photoBytes,"supportsUnpricedProxy":true,"supportsSurfaceAwareAtlas":true,"supportsSourceContext":true,"supportsCameraBatches":true,"supportsGeometryRecipe":true,"supportsRoomPhotoAppearance":HomeRoomAppearanceContract.version]
        body["supportsMiniatureScene"]=HomeMiniaturePreviewContract.version
        body["supportsWindowAppearance"]=true
        if let proof=analysisSourceProof() { body["analysisSource"]=proof };return body
    }
    func jobBody(request:HomeDesignRequest,estimate:HomeDesignEstimate)throws->Data {
        struct Amount:Encodable {
            let value:Double?
            func encode(to encoder:Encoder)throws { var container=encoder.singleValueContainer();if let value { try container.encode(value) } else { try container.encodeNil() } }
        }
        struct Body:Encodable {
            let version=1;let inputs:HomeDesignInputs;let request:HomeDesignRequest;let layoutData:Data;let photosData:Data;let estimateID:UUID;let acceptedEstimateUSD:Amount
            struct Consent:Encodable { let upload=true;let providerProcessing=true;let estimatedUSD:Amount;let acknowledgeUnpricedProxy:Bool? }
            let consent:Consent
        }
        guard estimate.inputDigest==inputs.digest,request.inputDigest==inputs.digest,estimate.styleDigest==Self.styleDigest,estimate.expiresAt>Date().timeIntervalSince1970 else { throw HomeDesignServiceFailure.stale }
        try estimate.validate(snapshot:self)
        let amount=Amount(value:estimate.estimatedUSD)
        return try JSONEncoder().encode(Body(inputs:inputs,request:request,layoutData:layoutData,photosData:photosData,estimateID:estimate.id,acceptedEstimateUSD:amount,consent:.init(estimatedUSD:amount,acknowledgeUnpricedProxy:estimate.billingMode=="proxy_unpriced" ? true:nil)))
    }
}

final class HomeDesignClient:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    let connection:HomeGeneratorConnection
    #if DEBUG
    var debugTransportState="not_started"
    #endif
    private lazy var session:URLSession = { let config=URLSessionConfiguration.ephemeral;config.timeoutIntervalForRequest=120;config.timeoutIntervalForResource=240;return URLSession(configuration:config,delegate:self,delegateQueue:nil) }()
    init(_ connection:HomeGeneratorConnection) { self.connection=connection }
    func close() { session.invalidateAndCancel() }
    func data(_ path:String,method:String="GET",body:Data?=nil,contentType:String="application/json")async throws->Data {
        guard connection.isValid,path.hasPrefix("v1/"),!path.contains(".."),!path.contains("?") else { throw HomeDesignServiceFailure.invalid }
        var request=URLRequest(url:connection.url.appendingPathComponent(path));request.httpMethod=method;request.httpBody=body
        request.setValue("Bearer "+connection.token,forHTTPHeaderField:"Authorization");request.setValue(contentType,forHTTPHeaderField:"Content-Type")
        let (data,response)=try await session.data(for:request)
        guard let response=response as? HTTPURLResponse,data.count<=30_000_000 else { throw HomeDesignServiceFailure.invalid }
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode==404 { throw HomeDesignServiceFailure.notFound }
            let error=try? JSONDecoder().decode(HomeDesignServiceStatus.Problem.self,from:data)
            throw HomeDesignServiceFailure.message(error.map { String($0.message.prefix(2000)) } ?? "生成服务暂时无法完成请求。")
        }
        return data
    }
    /// Download assets to disk, keeping the 30 MB JSON/image path unchanged.
    func downloadModel(_ id:UUID,to destination:URL,expectedBytes:Int,expectedDigest:String)async throws {
        guard connection.isValid,(1...200_000_000).contains(expectedBytes),HomeStructureDraft.isDigest(expectedDigest),
              !FileManager.default.fileExists(atPath:destination.path) else { throw HomeDesignServiceFailure.invalid }
        var request=URLRequest(url:connection.url.appendingPathComponent("v1/models/"+id.uuidString+"/model.usdz"))
        request.setValue("Bearer "+connection.token,forHTTPHeaderField:"Authorization")
        let (temporary,response)=try await session.download(for:request)
        defer { try? FileManager.default.removeItem(at:temporary) }
        guard let response=response as? HTTPURLResponse,response.statusCode==200,
              response.expectedContentLength==expectedBytes,
              try temporary.resourceValues(forKeys:[.fileSizeKey]).fileSize==expectedBytes,
              try HomeDesignRunFiles.fileDigest(temporary)==expectedDigest else { throw HomeDesignServiceFailure.invalid }
        try Task.checkCancellation()
        try FileManager.default.copyItem(at:temporary,to:destination)
    }
    func json<T:Decodable>(_ type:T.Type,_ path:String,method:String="GET",object:[String:Any]?=nil,body:Data?=nil)async throws->T {
        let bytes=try object.map { try JSONSerialization.data(withJSONObject:$0) } ?? body
        return try JSONDecoder().decode(type,from:await data(path,method:method,body:bytes))
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) { completionHandler(nil) }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        #if DEBUG
        debugTransportState="response_length/\(response.expectedContentLength)"
        #endif
        completionHandler((0...30_000_000).contains(response.expectedContentLength) ? .allow:.cancel)
    }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,completionHandler:@escaping(URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        #if DEBUG
        debugTransportState="challenge"
        #endif
        guard challenge.protectionSpace.authenticationMethod==NSURLAuthenticationMethodServerTrust,let trust=challenge.protectionSpace.serverTrust else { completionHandler(.cancelAuthenticationChallenge,nil);return }
        guard let chain=SecTrustCopyCertificateChain(trust) as? [SecCertificate],let certificate=chain.first else {
            #if DEBUG
            debugTransportState="missing_chain"
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        guard HomeStructureDraft.digest(SecCertificateCopyData(certificate) as Data)==connection.certificatePin else {
            #if DEBUG
            debugTransportState="pin_mismatch"
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        SecTrustSetPolicies(trust,SecPolicyCreateSSL(true,connection.url.host as CFString?))
        SecTrustSetAnchorCertificates(trust,[certificate] as CFArray);SecTrustSetAnchorCertificatesOnly(trust,true)
        var failure:CFError?
        guard SecTrustEvaluateWithError(trust,&failure) else {
            #if DEBUG
            debugTransportState="trust_failure/\(failure.map { CFErrorGetCode($0) } ?? 0)"
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        #if DEBUG
        debugTransportState="trust_accepted"
        #endif
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
}

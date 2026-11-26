import Foundation
import ImageIO
import CoreGraphics

struct HomeScanCoverageTile:Sendable {
    let x:Double,y:Double,width:Double,height:Double
    /// 0: depth unknown, 1: measured shape, 2: a retained view sees this surface.
    let state:Int
}
enum HomeScanPhotoCoverage {
    static func tiles(depth:ScanReferenceDepth,transform:[Double],intrinsics:[Double],nativeWidth:Int,nativeHeight:Int,
                      displayToImage:CGAffineTransform,columns:Int,rows:Int,photos:[ScanReferenceFrame])->[HomeScanCoverageTile] {
        guard depth.isValid,ScanReferenceFrame.validTransform(transform),intrinsics.count==9,intrinsics.allSatisfy(\.isFinite),
              intrinsics[0]>0,intrinsics[4]>0,nativeWidth>0,nativeHeight>0,(1...40).contains(columns),(1...80).contains(rows) else { return [] }
        let views=photos.filter { $0.depth?.isValid==true && ScanReferenceFrame.validTransform($0.cameraTransform) && $0.intrinsics.count==9 && $0.width>0 && $0.height>0 }
        var result=[HomeScanCoverageTile]();result.reserveCapacity(columns*rows)
        for row in 0..<rows { for column in 0..<columns {
            let u=(Double(column)+0.5)/Double(columns),v=(Double(row)+0.5)/Double(rows)
            let raw=CGPoint(x:u,y:v).applying(displayToImage);var state=0
            if (0..<1).contains(raw.x),(0..<1).contains(raw.y),let distance=depth.meters(x:Int(raw.x*Double(depth.width)),y:Int(raw.y*Double(depth.height))) {
                state=1
                let x=(raw.x*Double(nativeWidth)-intrinsics[6])*distance/intrinsics[0]
                let y = -(raw.y*Double(nativeHeight)-intrinsics[7])*distance/intrinsics[4]
                var world=[Double](repeating:0,count:3)
                for axis in 0..<3 {
                    let a=transform[axis]*x,b=transform[4+axis]*y,c=transform[8+axis]*distance
                    world[axis]=transform[12+axis]+a+b-c
                }
                for photo in views {
                    let t=photo.cameraTransform,k=photo.intrinsics
                    let dx=world[0]-t[12],dy=world[1]-t[13],dz=world[2]-t[14]
                    let d = -(dx*t[8]+dy*t[9]+dz*t[10])
                    guard (0.18...6).contains(d) else { continue }
                    let px=dx*t[0]+dy*t[1]+dz*t[2],py=dx*t[4]+dy*t[5]+dz*t[6]
                    let pu=(k[0]*px/d+k[6])/Double(photo.width),pv=(-k[4]*py/d+k[7])/Double(photo.height)
                    if (0.02...0.98).contains(pu),(0.02...0.98).contains(pv),photo.depth?.supports(u:pu,v:pv,depth:d)==true { state=2;break }
                }
            }
            result.append(.init(x:Double(column)/Double(columns),y:Double(row)/Double(rows),width:1/Double(columns),height:1/Double(rows),state:state))
        } }
        return result
    }
}

/// An old currentFrame immediately after opening a paused session is not a live sample.
struct HomePhotoFrameClock {
    private var timestamp:Double?
    private var advancedAt:Double?
    mutating func sample(timestamp next:Double,now:Double)->Bool {
        guard next.isFinite,next>=0,now.isFinite else { return false }
        guard let previous=timestamp else { timestamp=next;return false }
        if next<previous { timestamp=next;advancedAt=nil;return false }
        if next>previous { timestamp=next;advancedAt=now }
        guard let advancedAt else { return false }
        return (0...0.6).contains(now-advancedAt)
    }
}

/// A recovered map must authorize this draft and this recovery attempt.
/// Frames or async callbacks from an invalidated attempt cannot grant a pose.
struct HomePhotoCoordinateRecovery {
    private var attempt:UUID?
    private var point:HomeCaptureCheckpoint?
    private var gate=HomeRelocalizationGate()
    mutating func begin(point:HomeCaptureCheckpoint,draft:HomeStructureDraft)->UUID? {
        invalidate();guard point.matches(draft) else { return nil }
        let token=UUID();self.attempt=token;self.point=point;return token
    }
    mutating func observe(attempt:UUID,timestamp:Double,now:Double,tracking:HomeRelocalizationGate.Tracking,anchorID:UUID?,anchorName:String?)->Bool {
        guard self.attempt==attempt,let point else { return false }
        return gate.observe(timestamp:timestamp,now:now,tracking:tracking,markerFound:anchorID==point.anchorID && anchorName==point.anchorName)
    }
    func permits(_ draft:HomeStructureDraft)->Bool { gate.ready && point?.matches(draft)==true && attempt != nil }
    mutating func invalidate() { attempt=nil;point=nil;gate=HomeRelocalizationGate() }
}

struct HomePhotoPose:Codable,Equatable {
    let coordinateSessionID:UUID
    let timestamp:Double
    let transform:[Double]
    let intrinsics:[Double]
    let displayRotation:Int
    var depth:ScanReferenceDepth?=nil
    var isValid:Bool {
        timestamp.isFinite && timestamp>=0 && ScanReferenceFrame.validTransform(transform)
        && transform.allSatisfy { abs($0)<=1000 } && intrinsics.count==9 && intrinsics.allSatisfy(\.isFinite)
        && intrinsics[0]>0 && intrinsics[4]>0 && abs(intrinsics[8]-1)<0.001 && [0,90,180,270].contains(displayRotation) && (depth?.isValid ?? true)
    }
}
/// Measured conversion from the original AR capture to the confirmed merged
/// layout. Photo files keep their original pose; only a submission is converted.
struct HomePhotoLayoutAlignment:Codable,Equatable {
    var version="scan-to-layout-rigid-v1"
    let roomID:UUID
    let layoutID:UUID
    let sourceRoomDigest:String
    let anchorIDs:[UUID]
    let captureToLayout:[Double]
    let captureCamera:[Double]
    let rmsResidual:Double
    let maxResidual:Double
    let layoutManuallyAdjusted:Bool
    static func multiply(_ a:[Double],_ b:[Double])->[Double] {
        var result=[Double](repeating:0,count:16)
        for column in 0..<4 { for row in 0..<4 {
            var value=0.0
            for k in 0..<4 { value += a[k*4+row]*b[column*4+k] }
            result[column*4+row]=value
        } }
        return result
    }
    static func infer(raw:[SceneObject],room:HomeFloorRoom,layout:HomeFloorPlan,roomDigest:String,camera:HomePhotoPose)->Self? {
        guard camera.isValid,camera.coordinateSessionID==layout.coordinateSessionID,HomeStructureDraft.isDigest(roomDigest) else { return nil }
        let originals=Dictionary(raw.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let pairs=room.sourceObjects.sorted { $0.id.uuidString<$1.id.uuidString }.compactMap { target -> (SceneObject,SceneObject)? in
            guard target.kind != .furniture,let source=originals[target.id],source.kind==target.kind,source.isValid,target.isValid else { return nil }
            return (source,target)
        }
        guard pairs.count>=3 else { return nil }
        let count=Double(pairs.count)
        let ax=pairs.reduce(0) { $0+$1.0.transform[12] }/count,az=pairs.reduce(0) { $0+$1.0.transform[14] }/count
        let bx=pairs.reduce(0) { $0+$1.1.transform[12] }/count,bz=pairs.reduce(0) { $0+$1.1.transform[14] }/count
        var xx=0.0,zz=0.0,xz=0.0,c=0.0,s=0.0
        for (a,b) in pairs {
            let x=a.transform[12]-ax,z=a.transform[14]-az,u=b.transform[12]-bx,v=b.transform[14]-bz
            xx += x*x;zz += z*z;xz += x*z;c += x*u+z*v;s += x*v-z*u
        }
        let trace=xx+zz
        guard trace>0.25,xx*zz-xz*xz>trace*trace*0.001 else { return nil }
        let angle=atan2(s,c),cosine=cos(angle),sine=sin(angle)
        let tx=bx-cosine*ax+sine*az,tz=bz-sine*ax-cosine*az
        let ys=pairs.map { $0.1.transform[13]-$0.0.transform[13] }.sorted(),ty=(ys[(ys.count-1)/2]+ys[ys.count/2])/2
        let matrix=[cosine,0,sine,0, 0,1,0,0, -sine,0,cosine,0, tx,ty,tz,1]
        let errors=pairs.map { a,b -> Double in
            let p=multiply(matrix,a.transform)
            return sqrt((12...14).reduce(0) { $0+pow(p[$1]-b.transform[$1],2) })
        }
        let rms=sqrt(errors.reduce(0) { $0+$1*$1 }/count),maximum=errors.max() ?? .infinity
        // This is a coordinate-evidence threshold, never a photo/capture gate.
        guard rms.isFinite,rms<=0.12,maximum<=0.25 else { return nil }
        return .init(roomID:room.id,layoutID:layout.id,sourceRoomDigest:roomDigest,anchorIDs:pairs.map { $0.0.id },
            captureToLayout:matrix,captureCamera:camera.transform,rmsResidual:rms,maxResidual:maximum,layoutManuallyAdjusted:layout.manuallyAdjusted)
    }
    func mapped(_ camera:HomePhotoPose)->HomePhotoPose? {
        guard camera.isValid,camera.transform==captureCamera else { return nil }
        let next=HomePhotoPose(coordinateSessionID:camera.coordinateSessionID,timestamp:camera.timestamp,
            transform:Self.multiply(captureToLayout,camera.transform),intrinsics:camera.intrinsics,displayRotation:camera.displayRotation,depth:camera.depth)
        return next.isValid ? next:nil
    }
}
struct HomeRoomPhoto:Codable,Equatable,Identifiable {
    let id:UUID
    let roomID:UUID
    let layoutID:UUID
    let digest:String
    let width:Int
    let height:Int
    let createdAt:Date
    let pose:HomePhotoPose?
    var automaticFrameID:UUID?=nil
    var filename:String { id.uuidString+".jpg" }
}
struct HomeRoomPhotoDocument:Codable,Equatable {
    var version=1
    let draftID:UUID
    var revision=0
    var photos:[HomeRoomPhoto]=[]
    var digest:String { (try? RoomStructureResources.fingerprint(self)).map(HomeStructureDraft.digest) ?? "" }
}

/// Scan-time views are kept before a layout is confirmed. The room record and
/// shared sensor coordinates are original evidence, not an AI room assignment.
struct HomeAutomaticPhotoBatch:Codable {
    var version=1
    let draftID:UUID
    let coordinateSessionID:UUID
    let roomID:UUID
    let roomDigest:String
    let frames:[ScanReferenceFrame]
}
struct HomeAutomaticPhotoBuffer {
    private(set) var frames:[ScanReferenceFrame]=[]
    func shouldSample(timestamp:Double,transform:[Double])->Bool {
        guard timestamp.isFinite,ScanReferenceFrame.validTransform(transform) else { return false }
        guard let last=frames.last else { return true }
        let elapsed=timestamp-last.timestamp
        guard elapsed>=1 else { return false }
        let distance=sqrt((12...14).reduce(0) { $0+pow(transform[$1]-last.cameraTransform[$1],2) })
        let dot=(8...10).reduce(0) { $0+transform[$1]*last.cameraTransform[$1] }
        return distance>=0.22 || dot<cos(12 * Double.pi/180)
    }
    mutating func append(_ frame:ScanReferenceFrame) {
        guard frame.isValid,!frames.contains(where:{ $0.id==frame.id }),frames.last.map({ frame.timestamp>$0.timestamp }) ?? true else { return }
        frames.append(frame)
        func separation(_ a:ScanReferenceFrame,_ b:ScanReferenceFrame)->Double {
            let d=sqrt((12...14).reduce(0) { $0+pow(a.cameraTransform[$1]-b.cameraTransform[$1],2) })
            let dot=(8...10).reduce(0) { $0+a.cameraTransform[$1]*b.cameraTransform[$1] }
            return d+acos(min(1,max(-1,dot)))
        }
        while frames.count>24 {
            let index=(1..<(frames.count-1)).min { a,b in
                min(separation(frames[a-1],frames[a]),separation(frames[a],frames[a+1])) < min(separation(frames[b-1],frames[b]),separation(frames[b],frames[b+1]))
            }!
            frames.remove(at:index)
        }
    }
}
struct HomeAutomaticPhotoFiles {
    let capture:HomeStructureDraftFiles
    func save(_ frames:[ScanReferenceFrame],room:HomeStructureDraft.Room,draft:HomeStructureDraft)throws {
        guard !frames.isEmpty else { return }
        try capture.withDraftLock(draft.id) {
            guard try capture.load(draft.id)==draft,draft.rooms.contains(room),frames.count<=24,
                  Set(frames.map(\.id)).count==frames.count,frames.allSatisfy(\.isValid) else { throw HomeFloorPlan.Failure.source }
            let folder=capture.directory(draft.id).appendingPathComponent("automatic-photos")
            if FileManager.default.fileExists(atPath:folder.path) { try capture.checkDirectory(folder) }
            else { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false) }
            let value=HomeAutomaticPhotoBatch(draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,roomID:room.id,roomDigest:room.digest,frames:frames)
            let bytes=try JSONEncoder().encode(value)
            guard bytes.count<=25_000_000 else { throw HomeFloorPlan.Failure.source }
            try bytes.write(to:folder.appendingPathComponent(room.id.uuidString+".json"),options:.withoutOverwriting)
        }
    }
    func load(draft:HomeStructureDraft)throws->[HomeAutomaticPhotoBatch] {
        let folder=capture.directory(draft.id).appendingPathComponent("automatic-photos")
        guard FileManager.default.fileExists(atPath:folder.path) else { return [] }
        try capture.checkDirectory(folder)
        let perRoom=min(24,max(1,240/max(1,draft.rooms.count)))
        return try draft.rooms.compactMap { room in try autoreleasepool {
            let file=folder.appendingPathComponent(room.id.uuidString+".json")
            guard FileManager.default.fileExists(atPath:file.path) else { return nil }
            let value=try JSONDecoder().decode(HomeAutomaticPhotoBatch.self,from:capture.read(file,limit:25_000_000))
            guard value.version==1,value.draftID==draft.id,value.coordinateSessionID==draft.coordinateSessionID,value.roomID==room.id,
                  value.roomDigest==room.digest,value.frames.count<=24,Set(value.frames.map(\.id)).count==value.frames.count,value.frames.allSatisfy(\.isValid) else { throw HomeFloorPlan.Failure.source }
            if value.frames.count<=perRoom { return value }
            let selected=(0..<perRoom).map { value.frames[$0*(value.frames.count-1)/max(1,perRoom-1)] }
            return HomeAutomaticPhotoBatch(draftID:value.draftID,coordinateSessionID:value.coordinateSessionID,roomID:value.roomID,roomDigest:value.roomDigest,frames:selected)
        } }
    }
}
struct HomeRoomPhotoFiles {
    let capture:HomeStructureDraftFiles
    // Up to 240 poses can include 256x256 UInt16 depth. Base64 alone can
    // occupy 42 MB; a single ordinary 24-view room already exceeds 2 MB.
    static let maximumDocumentBytes=48_000_000
    private func encode(_ value:HomeRoomPhotoDocument)throws->Data {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let bytes=try encoder.encode(value)
        guard bytes.count<=Self.maximumDocumentBytes else { throw HomeFloorPlan.Failure.source }
        return bytes
    }
    func imageURL(_ photo:HomeRoomPhoto,draftID:UUID)->URL { capture.directory(draftID).appendingPathComponent("photos/"+photo.filename) }
    func load(draft:HomeStructureDraft)throws->HomeRoomPhotoDocument {
        guard try capture.load(draft.id)==draft else { throw HomeFloorPlan.Failure.source }
        let file=capture.directory(draft.id).appendingPathComponent("references.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return .init(draftID:draft.id) }
        let value=try JSONDecoder().decode(HomeRoomPhotoDocument.self,from:capture.read(file,limit:Self.maximumDocumentBytes))
        guard value.version==1,value.draftID==draft.id,(0..<1_000_000).contains(value.revision),value.photos.count<=240,
              Set(value.photos.map(\.id)).count==value.photos.count else { throw HomeFloorPlan.Failure.invalid }
        let roomIDs=Set(draft.rooms.map(\.id));var total=0
        if !value.photos.isEmpty { try capture.checkDirectory(capture.directory(draft.id).appendingPathComponent("photos")) }
        for photo in value.photos {
            guard roomIDs.contains(photo.roomID),HomeStructureDraft.isDigest(photo.digest),
                  photo.pose.map({ $0.isValid && $0.coordinateSessionID==draft.coordinateSessionID }) ?? true else { throw HomeFloorPlan.Failure.invalid }
            let data=try capture.read(imageURL(photo,draftID:draft.id),limit:6_000_000);total += data.count
            guard total<=300_000_000,HomeStructureDraft.digest(data)==photo.digest,
                  let size=Self.pixelSize(data),size.0==photo.width,size.1==photo.height else { throw HomeFloorPlan.Failure.source }
        }
        return value
    }
    /// Attach scan-time views in one transaction. Reopening never duplicates
    /// them; a new layout keeps the old photo records and creates new bindings.
    func attachAutomatic(draft:HomeStructureDraft,layout:HomeFloorPlan)throws->HomeRoomPhotoDocument {
        try capture.withDraftLock(draft.id) {
            guard try capture.load(draft.id)==draft,
                  try HomeFloorPlanFiles(capture:capture).load(draft:draft).plan==layout,layout.acceptedAt != nil else { throw HomeFloorPlan.Failure.source }
            let batches=try HomeAutomaticPhotoFiles(capture:capture).load(draft:draft)
            var value=try load(draft:draft),created=[URL]()
            let folder=capture.directory(draft.id).appendingPathComponent("photos")
            var total=value.photos.reduce(0) { $0+((try? imageURL($1,draftID:draft.id).resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 300_000_001) }
            do {
                // Round-robin retains every room when the shared archive nears its limit.
                for index in 0..<24 { for batch in batches {
                    guard index<batch.frames.count,layout.rooms.contains(where:{ $0.id==batch.roomID }) else { continue }
                    let frame=batch.frames[index]
                    guard !value.photos.contains(where:{ $0.layoutID==layout.id && $0.automaticFrameID==frame.id }),
                          value.photos.count<240,total+frame.jpeg.count<=300_000_000 else { continue }
                    if !FileManager.default.fileExists(atPath:folder.path) { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false) }
                    try capture.checkDirectory(folder)
                    let pose=HomePhotoPose(coordinateSessionID:draft.coordinateSessionID,timestamp:frame.timestamp,transform:frame.cameraTransform,intrinsics:frame.intrinsics,displayRotation:frame.displayRotation,depth:frame.depth)
                    guard pose.isValid else { throw HomeFloorPlan.Failure.source }
                    let photo=HomeRoomPhoto(id:UUID(),roomID:batch.roomID,layoutID:layout.id,digest:frame.digest,width:frame.width,height:frame.height,createdAt:frame.capturedAt,pose:pose,automaticFrameID:frame.id)
                    let file=imageURL(photo,draftID:draft.id);try frame.jpeg.write(to:file,options:.withoutOverwriting);created.append(file)
                    value.photos.append(photo);value.revision += 1;total += frame.jpeg.count
                } }
                if !created.isEmpty { try encode(value).write(to:capture.directory(draft.id).appendingPathComponent("references.json"),options:.atomic) }
                return value
            } catch { for file in created { try? FileManager.default.removeItem(at:file) };throw error }
        }
    }
    func add(_ data:Data,pose:HomePhotoPose?,roomID:UUID,layout:HomeFloorPlan,draft:HomeStructureDraft,expectedRevision:Int)throws->HomeRoomPhotoDocument {
        try capture.withDraftLock(draft.id) { try addLocked(data,pose:pose,roomID:roomID,layout:layout,draft:draft,expectedRevision:expectedRevision) }
    }
    private func addLocked(_ data:Data,pose:HomePhotoPose?,roomID:UUID,layout:HomeFloorPlan,draft:HomeStructureDraft,expectedRevision:Int)throws->HomeRoomPhotoDocument {
        let layoutFile=HomeFloorPlanFiles(capture:capture)
        let current=try layoutFile.load(draft:draft).plan
        guard current.id==layout.id,current.digest==layout.digest,layout.acceptedAt != nil,
              layout.rooms.contains(where:{ $0.id==roomID }),!data.isEmpty,data.count<=6_000_000,
              pose.map({ $0.isValid && $0.coordinateSessionID==draft.coordinateSessionID }) ?? true,
              let size=Self.pixelSize(data) else { throw HomeFloorPlan.Failure.source }
        var next=try load(draft:draft)
        guard next.revision==expectedRevision,next.photos.count<240 else { throw HomeFloorPlan.Failure.source }
        let folder=capture.directory(draft.id).appendingPathComponent("photos")
        if FileManager.default.fileExists(atPath:folder.path) { try capture.checkDirectory(folder) }
        else { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false) }
        let photo=HomeRoomPhoto(id:UUID(),roomID:roomID,layoutID:layout.id,digest:HomeStructureDraft.digest(data),width:size.0,height:size.1,createdAt:Date(),pose:pose)
        let bytes=next.photos.reduce(0) { total,p in total+((try? imageURL(p,draftID:draft.id).resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 300_000_001) }
        guard bytes+data.count<=300_000_000 else { throw HomeFloorPlan.Failure.invalid }
        next.photos.append(photo);next.revision += 1
        let image=imageURL(photo,draftID:draft.id);try data.write(to:image,options:.withoutOverwriting)
        do { try encode(next).write(to:capture.directory(draft.id).appendingPathComponent("references.json"),options:.atomic) }
        catch { try? FileManager.default.removeItem(at:image);throw error }
        return next
    }
    static func pixelSize(_ data:Data)->(Int,Int)? {
        guard data.starts(with:[0xff,0xd8]),let source=CGImageSourceCreateWithData(data as CFData,nil),
              let p=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=p[kCGImagePropertyPixelWidth] as? Int,let h=p[kCGImagePropertyPixelHeight] as? Int,
              (32...6000).contains(w),(32...6000).contains(h) else { return nil }
        return (w,h)
    }
}

/// Pose-driven RGB-D keyframe selector for unified Phase 1 capture.
/// Targets >=80 paired RGB + LiDAR depth + confidence frames per ordinary room
/// while staying bounded in memory and disk via spatial thinning.
struct HomeKeyframeSampler:Sendable {
    struct Entry:Sendable,Equatable {
        let id:UUID
        let timestamp:Double
        let transform:[Double]
    }
    var minimumInterval:Double=0.30
    var minimumTranslation:Double=0.14
    var minimumRotationRadians:Double=7.0 * Double.pi/180.0
    var maximumGap:Double=2.0
    var maximumFrames:Int=120
    private(set) var entries:[Entry]=[]

    func shouldSample(timestamp:Double,transform:[Double],hasDepth:Bool)->Bool {
        guard hasDepth,timestamp.isFinite,timestamp>=0,ScanReferenceFrame.validTransform(transform) else { return false }
        guard let last=entries.last else { return true }
        let elapsed=timestamp-last.timestamp
        guard elapsed>=minimumInterval else { return false }
        let distance=sqrt((12...14).reduce(0) { $0+pow(transform[$1]-last.transform[$1],2) })
        let dot=min(1,max(-1,(8...10).reduce(0) { $0+transform[$1]*last.transform[$1] }))
        let angle=acos(dot)
        return distance>=minimumTranslation || angle>=minimumRotationRadians || elapsed>=maximumGap
    }

    /// Appends a new entry and returns any evicted entry IDs when exceeding `maximumFrames`.
    @discardableResult
    mutating func append(id:UUID,timestamp:Double,transform:[Double])->[UUID] {
        guard timestamp.isFinite,timestamp>=0,ScanReferenceFrame.validTransform(transform),
              !entries.contains(where:{ $0.id==id }),
              entries.last.map({ timestamp>$0.timestamp }) ?? true else { return [] }
        entries.append(.init(id:id,timestamp:timestamp,transform:transform))
        var evicted:[UUID]=[]
        func separation(_ a:Entry,_ b:Entry)->Double {
            let d=sqrt((12...14).reduce(0) { $0+pow(a.transform[$1]-b.transform[$1],2) })
            let dot=min(1,max(-1,(8...10).reduce(0) { $0+a.transform[$1]*b.transform[$1] }))
            return d+0.5*acos(dot)
        }
        while entries.count>max(2,maximumFrames) {
            let index=(1..<(entries.count-1)).min { a,b in
                min(separation(entries[a-1],entries[a]),separation(entries[a],entries[a+1])) <
                min(separation(entries[b-1],entries[b]),separation(entries[b],entries[b+1]))
            }!
            evicted.append(entries.remove(at:index).id)
        }
        return evicted
    }
}

struct HomeKeyframeRecord:Codable,Equatable,Identifiable,Sendable {
    let id:UUID
    let index:Int
    let timestamp:Double
    let capturedAt:Date
    let cameraTransform:[Double]
    let intrinsics:[Double]
    let width:Int
    let height:Int
    let nativeWidth:Int
    let nativeHeight:Int
    let displayRotation:Int
    let ambientColorTemperature:Double?
    let imageFile:String
    let imageSHA256:String
    let depthFile:String
    let depthSHA256:String
    let depthWidth:Int
    let depthHeight:Int
    let confidenceFile:String
    let confidenceSHA256:String
    var isValid:Bool {
        index>=0 && timestamp.isFinite && timestamp>=0 && ScanReferenceFrame.validTransform(cameraTransform)
        && intrinsics.count==9 && intrinsics.allSatisfy(\.isFinite) && intrinsics[0]>0 && intrinsics[4]>0 && abs(intrinsics[8]-1)<0.001
        && (1...1920).contains(width) && (1...1920).contains(height)
        && nativeWidth>=width && nativeHeight>=height && nativeWidth<=10000 && nativeHeight<=10000
        && [0,90,180,270].contains(displayRotation)
        && ambientColorTemperature.map({ $0.isFinite && $0>0 }) ?? true
        && (1...256).contains(depthWidth) && (1...256).contains(depthHeight)
        && HomeStructureDraft.isDigest(imageSHA256) && HomeStructureDraft.isDigest(depthSHA256) && HomeStructureDraft.isDigest(confidenceSHA256)
        && imageFile.hasPrefix("frames/") && depthFile.hasPrefix("depth/") && confidenceFile.hasPrefix("depth/")
        && !imageFile.contains("..") && !depthFile.contains("..") && !confidenceFile.contains("..")
    }
}

struct HomeKeyframeManifest:Codable,Equatable,Sendable {
    static let currentSchema="homescene-rgbd-keyframes-v1"
    var schema=HomeKeyframeManifest.currentSchema
    let draftID:UUID
    let coordinateSessionID:UUID
    let roomID:UUID
    let roomDigest:String
    var coordinateConvention="ARKit camera-to-world column-major; metres; camera looks along local -Z; native image x right y down"
    var depthUnit="millimeters-uint16-le"
    var confidenceUnit="arkit-confidence-uint8-0-1-2"
    let frames:[HomeKeyframeRecord]
    var isValid:Bool {
        schema==Self.currentSchema && HomeStructureDraft.isDigest(roomDigest)
        && !frames.isEmpty && frames.count<=120
        && Set(frames.map(\.id)).count==frames.count
        && frames.allSatisfy(\.isValid)
        && zip(frames,frames.dropFirst()).allSatisfy { $0.0.timestamp<$0.1.timestamp }
    }
}

/// Bounded streaming writer for per-room RGB-D keyframes.
/// Writes JPEG + raw UInt16 depth + UInt8 confidence directly to a staging directory
/// on a serial background queue so live scanning never buffers 100+ full images in RAM.
final class HomeKeyframeRecorder:@unchecked Sendable {
    let stagingDirectory:URL
    private let queue=DispatchQueue(label:"HomeScene.KeyframeRecorder",qos:.utility)
    private let lock=NSLock()
    private var pending=0
    private var accepting=true
    private var nextIndex=0
    private var sampler:HomeKeyframeSampler
    private var records:[UUID:HomeKeyframeRecord]=[:]
    private var backpressureDrops=0
    private var writeError:Error?

    init(stagingRoot:URL=FileManager.default.temporaryDirectory,sampler:HomeKeyframeSampler=HomeKeyframeSampler())throws {
        self.sampler=sampler
        let dir=stagingRoot.appendingPathComponent("HomeSceneKeyframes-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("frames",isDirectory:true),withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("depth",isDirectory:true),withIntermediateDirectories:true)
        self.stagingDirectory=dir
    }

    var count:Int { lock.lock();defer { lock.unlock() };return records.count }
    var drops:Int { lock.lock();defer { lock.unlock() };return backpressureDrops }

    func shouldSample(timestamp:Double,transform:[Double],hasDepth:Bool)->Bool {
        lock.lock();defer { lock.unlock() }
        guard accepting,writeError==nil,pending<2 else { return false }
        return sampler.shouldSample(timestamp:timestamp,transform:transform,hasDepth:hasDepth)
    }

    /// Submits a raw camera frame for bounded asynchronous encoding and disk write.
    /// Calls `onRecorded` on the background queue with the updated keyframe count and
    /// reusable `ScanReferenceFrame` (so `HomeAutomaticPhotoBuffer` needs zero duplicate JPEG work).
    @discardableResult
    func submit(_ input:ScanFrameInput,onRecorded:(@Sendable (Int,ScanReferenceFrame)->Void)?=nil)->Bool {
        lock.lock()
        guard accepting,writeError==nil,pending<2,
              sampler.shouldSample(timestamp:input.timestamp,transform:input.transform,hasDepth:input.depth != nil && input.confidence != nil) else {
            if accepting,pending>=2 { backpressureDrops += 1 }
            lock.unlock();return false
        }
        pending += 1
        lock.unlock()
        queue.async { [self] in
            defer { lock.lock();pending -= 1;lock.unlock() }
            guard let payload=ScanFrameEncoder.encodeKeyframe(input) else { return }
            let frame=payload.referenceFrame
            do {
                lock.lock()
                guard writeError==nil else { lock.unlock();return }
                let idx=nextIndex;nextIndex += 1
                lock.unlock()
                let imageFile=String(format:"frames/%06d.jpg",idx)
                let depthFile=String(format:"depth/%06d.u16",idx)
                let confFile=String(format:"depth/%06d.conf.u8",idx)
                try frame.jpeg.write(to:stagingDirectory.appendingPathComponent(imageFile),options:.atomic)
                try payload.rawDepthMillimeters.write(to:stagingDirectory.appendingPathComponent(depthFile),options:.atomic)
                try payload.rawConfidence.write(to:stagingDirectory.appendingPathComponent(confFile),options:.atomic)
                let record=HomeKeyframeRecord(
                    id:frame.id,index:idx,timestamp:frame.timestamp,capturedAt:frame.capturedAt,
                    cameraTransform:frame.cameraTransform,intrinsics:frame.intrinsics,
                    width:frame.width,height:frame.height,nativeWidth:frame.nativeWidth,nativeHeight:frame.nativeHeight,
                    displayRotation:frame.displayRotation,ambientColorTemperature:frame.ambientColorTemperature,
                    imageFile:imageFile,imageSHA256:frame.digest,
                    depthFile:depthFile,depthSHA256:HomeStructureDraft.digest(payload.rawDepthMillimeters),
                    depthWidth:payload.depthWidth,depthHeight:payload.depthHeight,
                    confidenceFile:confFile,confidenceSHA256:HomeStructureDraft.digest(payload.rawConfidence))
                lock.lock()
                let evicted=sampler.append(id:record.id,timestamp:record.timestamp,transform:record.cameraTransform)
                records[record.id]=record
                var removed:[HomeKeyframeRecord]=[]
                for oldID in evicted {
                    if let old=records.removeValue(forKey:oldID) { removed.append(old) }
                }
                let total=records.count
                lock.unlock()
                for old in removed {
                    try? FileManager.default.removeItem(at:stagingDirectory.appendingPathComponent(old.imageFile))
                    try? FileManager.default.removeItem(at:stagingDirectory.appendingPathComponent(old.depthFile))
                    try? FileManager.default.removeItem(at:stagingDirectory.appendingPathComponent(old.confidenceFile))
                }
                onRecorded?(total,frame)
            } catch {
                lock.lock();writeError=error;lock.unlock()
            }
        }
        return true
    }

    /// Stops accepting new frames, drains in-flight writes, and returns ordered records.
    func finish()async throws->[HomeKeyframeRecord] {
        lock.lock();accepting=false;lock.unlock()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                lock.lock()
                let err=writeError
                let ordered=sampler.entries.compactMap { records[$0.id] }
                lock.unlock()
                if let err { continuation.resume(throwing:err) }
                else { continuation.resume(returning:ordered) }
            }
        }
    }

    func discard() {
        lock.lock();accepting=false;lock.unlock()
        queue.async { [stagingDirectory] in
            try? FileManager.default.removeItem(at:stagingDirectory)
        }
    }
}

struct HomeKeyframeFiles {
    let capture:HomeStructureDraftFiles
    func roomDirectory(draftID:UUID,roomID:UUID)->URL {
        capture.directory(draftID).appendingPathComponent("keyframes",isDirectory:true).appendingPathComponent(roomID.uuidString,isDirectory:true)
    }
    func commit(stagingDirectory:URL,records:[HomeKeyframeRecord],room:HomeStructureDraft.Room,draft:HomeStructureDraft)throws->HomeKeyframeManifest {
        guard !records.isEmpty else { throw HomeFloorPlan.Failure.source }
        return try capture.withDraftLock(draft.id) {
            guard try capture.load(draft.id)==draft,draft.rooms.contains(room) else { throw HomeFloorPlan.Failure.source }
            let manifest=HomeKeyframeManifest(draftID:draft.id,coordinateSessionID:draft.coordinateSessionID,roomID:room.id,roomDigest:room.digest,frames:records)
            guard manifest.isValid else { throw HomeFloorPlan.Failure.source }
            let root=capture.directory(draft.id).appendingPathComponent("keyframes",isDirectory:true)
            if FileManager.default.fileExists(atPath:root.path) { try capture.checkDirectory(root) }
            else { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false) }
            let destination=root.appendingPathComponent(room.id.uuidString,isDirectory:true)
            guard !FileManager.default.fileExists(atPath:destination.path) else { throw HomeStructureDraftFiles.Failure.changed }
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            let manifestBytes=try encoder.encode(manifest)
            try manifestBytes.write(to:stagingDirectory.appendingPathComponent("manifest.json"),options:.atomic)
            try FileManager.default.moveItem(at:stagingDirectory,to:destination)
            return manifest
        }
    }
    func load(draft:HomeStructureDraft)throws->[HomeKeyframeManifest] {
        let root=capture.directory(draft.id).appendingPathComponent("keyframes",isDirectory:true)
        guard FileManager.default.fileExists(atPath:root.path) else { return [] }
        try capture.checkDirectory(root)
        return try draft.rooms.compactMap { room in
            let folder=root.appendingPathComponent(room.id.uuidString,isDirectory:true)
            guard FileManager.default.fileExists(atPath:folder.path) else { return nil }
            try capture.checkDirectory(folder)
            let manifest=try JSONDecoder().decode(HomeKeyframeManifest.self,from:capture.read(folder.appendingPathComponent("manifest.json"),limit:5_000_000))
            guard manifest.isValid,manifest.draftID==draft.id,manifest.coordinateSessionID==draft.coordinateSessionID,
                  manifest.roomID==room.id,manifest.roomDigest==room.digest else { throw HomeFloorPlan.Failure.source }
            for frame in manifest.frames {
                let image=try capture.read(folder.appendingPathComponent(frame.imageFile),limit:500_000)
                guard HomeStructureDraft.digest(image)==frame.imageSHA256 else { throw HomeFloorPlan.Failure.source }
                let depth=try capture.read(folder.appendingPathComponent(frame.depthFile),limit:frame.depthWidth*frame.depthHeight*2)
                guard depth.count==frame.depthWidth*frame.depthHeight*2,HomeStructureDraft.digest(depth)==frame.depthSHA256 else { throw HomeFloorPlan.Failure.source }
                let conf=try capture.read(folder.appendingPathComponent(frame.confidenceFile),limit:frame.depthWidth*frame.depthHeight)
                guard conf.count==frame.depthWidth*frame.depthHeight,HomeStructureDraft.digest(conf)==frame.confidenceSHA256 else { throw HomeFloorPlan.Failure.source }
            }
            return manifest
        }
    }
}

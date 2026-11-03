import Foundation
import ImageIO
import CryptoKit

/// Sparse sensor depth in the raw camera orientation. Zero means unavailable,
/// never a far surface. Only high-confidence, finite depth enters this record.
struct ScanReferenceDepth:Codable,Equatable,Sendable {
    let width:Int
    let height:Int
    let millimeters:Data
    var isValid:Bool {
        (1...256).contains(width) && (1...256).contains(height) && millimeters.count==width*height*2
    }
    var fingerprint:String {
        ScanReferenceFrame.hash(Data("\(width)x\(height):".utf8)+millimeters)
    }
    func meters(x:Int,y:Int)->Double? {
        guard isValid,(0..<width).contains(x),(0..<height).contains(y) else { return nil }
        let offset=(y*width+x)*2
        let value=UInt16(millimeters[offset]) | UInt16(millimeters[offset+1])<<8
        return (180...6000).contains(value) ? Double(value)/1000:nil
    }
    /// Conservative cross-pixel depth agreement rejects silhouettes, holes and
    /// foreground occluders. No inferred depth is filled in between observations.
    func supports(u:Double,v:Double,depth:Double)->Bool {
        guard isValid,u.isFinite,v.isFinite,depth.isFinite,(0...1).contains(u),(0...1).contains(v),
              (0.18...6).contains(depth) else { return false }
        let x=Int(u*Double(width)),y=Int(v*Double(height))
        let tolerance=max(0.035,depth*0.015)
        for (dx,dy) in [(0,0),(-1,0),(1,0),(0,-1),(0,1)] {
            guard let observed=meters(x:x+dx,y:y+dy),abs(observed-depth)<=tolerance else { return false }
        }
        return true
    }
}

struct ScanReferenceFrame:Codable,Identifiable,Sendable {
    let id:UUID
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
    let jpeg:Data
    let digest:String
    var depth:ScanReferenceDepth? = nil
    /// High-detail input retained in the model's recovery layer, never a small
    /// manifest reference. The live buffer remains independent from references.
    var textureKeyframe:Bool? = nil
    var fingerprint:String? {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map(Self.hash)
    }
    static func hash(_ data:Data)->String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    /// Display-only clockwise correction from AR world up; unavailable near a vertical camera view.
    var levelingDegrees:Double? {
        Self.levelingDegrees(transform:cameraTransform,rotation:displayRotation)
    }
    static func levelingDegrees(transform:[Double],rotation:Int)->Double? {
        guard Self.validTransform(transform) else { return nil }
        let x=transform[1],y=transform[5]
        guard hypot(x,y) >= 0.25 else { return nil }
        let angle=Double(rotation)*Double.pi/180
        let displayX=cos(angle)*x+sin(angle)*y
        let displayY=sin(angle)*x-cos(angle)*y
        return atan2(-displayX,-displayY)*180/Double.pi
    }
    var isValid:Bool {
        let detail=textureKeyframe == true,maximumSide=detail ? 1920:1280,maximumBytes=detail ? 350_000:100_000
        guard timestamp.isFinite,timestamp >= 0,Self.validTransform(cameraTransform),intrinsics.count == 9,intrinsics.allSatisfy(\.isFinite),intrinsics[0] > 0,intrinsics[4] > 0,abs(intrinsics[8]-1) < 0.001,
              (1...maximumSide).contains(width),(1...maximumSide).contains(height),nativeWidth >= width,nativeHeight >= height,nativeWidth <= 10000,nativeHeight <= 10000,
              [0,90,180,270].contains(displayRotation),ambientColorTemperature.map({ $0.isFinite && $0 > 0 }) ?? true,
              jpeg.count <= maximumBytes,jpeg.starts(with:[0xff,0xd8]),digest == Self.hash(jpeg),depth.map(\.isValid) ?? true,
              (detail || (depth.map({ $0.width<=96 && $0.height<=96 }) ?? true)),
              let source=CGImageSourceCreateWithData(jpeg as CFData,nil),let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              properties[kCGImagePropertyPixelWidth] as? Int == width,properties[kCGImagePropertyPixelHeight] as? Int == height else { return false }
        if let depth,abs(Double(depth.width)/Double(depth.height)-Double(width)/Double(height))>2/Double(depth.height) { return false }
        return true
    }
    static func validTransform(_ matrix:[Double])->Bool {
        matrix.count == 16 && matrix.allSatisfy(\.isFinite) && abs(matrix[3]) < 0.001 && abs(matrix[7]) < 0.001 && abs(matrix[11]) < 0.001 && abs(matrix[15]-1) < 0.001
    }
}
struct ScanAppearanceCapture:Codable {
    var schemaVersion=1
    let sessionID:UUID
    var coordinateSpace="arSession"
    var roomSceneID:UUID?
    var scanDigest:String?
    var referenceOriginTransform:[Double]?
    var frames:[ScanReferenceFrame]
    var isValid:Bool {
        schemaVersion == 1 && coordinateSpace == "arSession" && roomSceneID != nil && scanDigest.map(SceneObjectCatalog.isDigest) == true
        && (referenceOriginTransform.map(ScanReferenceFrame.validTransform) ?? true) && frames.count <= 20
        && frames.reduce(0,{ $0+$1.jpeg.count }) <= 2_000_000 && Set(frames.map(\.id)).count == frames.count
        && frames.allSatisfy({ $0.textureKeyframe != true && $0.isValid }) && zip(frames,frames.dropFirst()).allSatisfy { pair in pair.0.timestamp < pair.1.timestamp }
    }
}

/// Independent from the twenty small reference photographs. Export retains the
/// complete bounded buffer for local reprocessing, including unused viewpoints.
struct ScanTextureBuffer {
    static let maximumFrames=64,maximumJPEGBytes=20_000_000
    private(set) var frames:[ScanReferenceFrame]=[]
    func shouldSample(timestamp:Double,transform:[Double])->Bool {
        guard timestamp.isFinite,timestamp>=0,ScanReferenceFrame.validTransform(transform) else { return false }
        guard let last=frames.last else { return true }
        let elapsed=timestamp-last.timestamp
        guard elapsed>=0.8 else { return false }
        let distance=sqrt((12...14).reduce(0) { $0+pow(transform[$1]-last.cameraTransform[$1],2) })
        let dot=(8...10).reduce(0) { $0+transform[$1]*last.cameraTransform[$1] }
        return distance>=0.15 || dot<cos(10 * Double.pi/180) || elapsed>=3
    }
    mutating func append(_ frame:ScanReferenceFrame) {
        guard frame.textureKeyframe==true,frame.depth != nil,frame.isValid,
              !frames.contains(where:{ $0.id==frame.id }),frames.last.map({ frame.timestamp>$0.timestamp }) ?? true else { return }
        frames.append(frame)
        func separation(_ a:ScanReferenceFrame,_ b:ScanReferenceFrame)->Double {
            let distance=sqrt((12...14).reduce(0) { $0+pow(a.cameraTransform[$1]-b.cameraTransform[$1],2) })
            let dot=(8...10).reduce(0) { $0+a.cameraTransform[$1]*b.cameraTransform[$1] }
            return distance+0.5*acos(min(1,max(-1,dot)))
        }
        while frames.count>Self.maximumFrames || frames.reduce(0,{ $0+$1.jpeg.count })>Self.maximumJPEGBytes {
            guard frames.count>2 else { frames.removeFirst();continue }
            let index=(1..<(frames.count-1)).min { a,b in
                min(separation(frames[a-1],frames[a]),separation(frames[a],frames[a+1])) < min(separation(frames[b-1],frames[b]),separation(frames[b],frames[b+1]))
            }!
            frames.remove(at:index)
        }
    }
}
struct ScanReferenceBuffer {
    private(set) var frames:[ScanReferenceFrame]=[]
    func shouldSample(timestamp:Double,transform:[Double])->Bool {
        guard timestamp.isFinite,timestamp >= 0,ScanReferenceFrame.validTransform(transform) else { return false }
        guard let last=frames.last else { return true }
        let elapsed=timestamp-last.timestamp
        guard elapsed >= 2 else { return false }
        let distance=sqrt((12...14).reduce(0) { $0+pow(transform[$1]-last.cameraTransform[$1],2) })
        let dot=(8...10).reduce(0) { $0+transform[$1]*last.cameraTransform[$1] }
        return distance >= 0.35 || dot < cos(0.25) || elapsed >= 8
    }
    mutating func append(_ frame:ScanReferenceFrame) {
        guard frame.textureKeyframe != true,frame.isValid,!frames.contains(where: { $0.id == frame.id }),frames.last.map({ frame.timestamp > $0.timestamp }) ?? true else { return }
        frames.append(frame)
        if frames.count > 20 {
            let redundant=(1..<(frames.count-1)).min { frames[$0+1].timestamp-frames[$0-1].timestamp < frames[$1+1].timestamp-frames[$1-1].timestamp }!
            frames.remove(at:redundant)
        }
    }
}

struct ScanQualityObservations {
    private(set) var samples=0
    private(set) var unstable=0
    private(set) var tilted=0
    private(set) var distanceWarnings=0
    mutating func observe(tracking:Bool,roll:Double?,distance:Double?) {
        samples += 1
        if !tracking { unstable += 1 }
        if let roll,roll.isFinite,abs(roll) > 15 { tilted += 1 }
        if let distance,distance.isFinite,distance > 0,(distance < 0.5 || distance > 3) { distanceWarnings += 1 }
    }
    var summary:String {
        "每秒抽查共 \(samples) 次：跟踪不稳定 \(unstable) 次、侧倾超过 15° \(tilted) 次、中心表面距离超出建议范围 \(distanceWarnings) 次。\n这些是过程提醒，不代表尺寸精度合格。若漏扫或形状明显不符，请继续补扫；保存后仍需核对户型。"
    }
}

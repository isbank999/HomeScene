import Foundation
import Vision
import CryptoKit

/// On-device Vision classification of automatically projected reference regions.
/// No network client, manual target points, geometry writes or asset selection.
@main struct ClassifyFurnitureReferences {
    struct Item:Codable { let sourceObjectID:String;let photoID:String;let photoDigest:String;let cropDigest:String;let path:String }
    struct Packet:Decodable { let version:Int;let reportDigest:String;let items:[Item] }
    static func main() throws {
        guard CommandLine.arguments.count==3 else { throw NSError(domain:"FurnitureReferences",code:1) }
        let input=URL(fileURLWithPath:CommandLine.arguments[1]),output=URL(fileURLWithPath:CommandLine.arguments[2])
        let packet=try JSONDecoder().decode(Packet.self,from:Data(contentsOf:input))
        guard packet.version==1,packet.items.count<=1536 else { throw NSError(domain:"FurnitureReferences",code:2) }
        var observations=[[String:Any]]()
        let started=Date()
        for item in packet.items {
            var row:[String:Any]=["sourceObjectID":item.sourceObjectID,"photoID":item.photoID,
                "photoDigest":item.photoDigest,"cropDigest":item.cropDigest]
            do {
                let bytes=try Data(contentsOf:URL(fileURLWithPath:item.path))
                guard bytes.count<=6_000_000,SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==item.cropDigest else { throw NSError(domain:"FurnitureReferences",code:3) }
                let request=VNClassifyImageRequest();request.revision=VNClassifyImageRequestRevision2
                try VNImageRequestHandler(data:bytes,orientation:.up).perform([request])
                row["labels"]=(request.results ?? []).prefix(30).map { ["identifier":$0.identifier,"confidence":Double($0.confidence)] as [String:Any] }
                row["status"]="classified"
            } catch { row["status"]="unavailable";row["errorDomain"]=(error as NSError).domain;row["errorCode"]=(error as NSError).code;row["labels"]=[] }
            observations.append(row)
        }
        let result:[String:Any]=["version":1,"reportDigest":packet.reportDigest,"provider":"AppleVision",
            "requestRevision":2,"osVersion":ProcessInfo.processInfo.operatingSystemVersionString,
            "observations":observations,"seconds":Date().timeIntervalSince(started),"networkCalls":0,
            "visibilityVerified":false,"instanceIdentityVerified":false]
        try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]).write(to:output,options:.withoutOverwriting)
    }
}

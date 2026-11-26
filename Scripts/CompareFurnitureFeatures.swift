import Foundation
import Vision
import CryptoKit

/// Generic local image feature distance, not a trained furniture identity model.
@main struct CompareFurnitureFeatures {
    struct Image:Decodable { let id:String;let path:String;let digest:String }
    struct Packet:Decodable { let queries:[Image];let assets:[Image] }
    static func feature(_ image:Image)throws->VNFeaturePrintObservation {
        let data=try Data(contentsOf:URL(fileURLWithPath:image.path))
        guard data.count<=8_000_000,SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==image.digest else { throw NSError(domain:"FurnitureFeatures",code:1) }
        let request=VNGenerateImageFeaturePrintRequest();request.revision=2
        try VNImageRequestHandler(data:data,orientation:.up).perform([request])
        guard let result=request.results?.first else { throw NSError(domain:"FurnitureFeatures",code:2) }
        return result
    }
    static func main()throws {
        guard CommandLine.arguments.count==3 else { throw NSError(domain:"FurnitureFeatures",code:3) }
        let bytes=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let packet=try JSONDecoder().decode(Packet.self,from:bytes)
        guard packet.queries.count<=64,packet.assets.count<=512 else { throw NSError(domain:"FurnitureFeatures",code:4) }
        let started=Date();var assets=[String:VNFeaturePrintObservation]();var failed=[String]()
        for a in packet.assets { do { assets[a.id]=try feature(a) } catch { failed.append(a.id) } }
        var rows=[[String:Any]]()
        for q in packet.queries {
            do {
                let f=try feature(q);var distances=[[String:Any]]()
                for id in assets.keys.sorted() {
                    var value:Float=0;try f.computeDistance(&value,to:assets[id]!)
                    guard value.isFinite,value>=0 else { throw NSError(domain:"FurnitureFeatures",code:5) }
                    distances.append(["assetViewID":id,"distance":Double(value)])
                }
                rows.append(["queryID":q.id,"queryDigest":q.digest,"status":"compared","distances":distances])
            } catch { rows.append(["queryID":q.id,"queryDigest":q.digest,"status":"unavailable","distances":[]]) }
        }
        let result:[String:Any]=["version":1,"requestRevision":2,"provider":"AppleVisionFeaturePrint",
            "inputDigest":SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined(),"rows":rows,
            "failedAssetViews":failed,"seconds":Date().timeIntervalSince(started),"networkCalls":0,
            "distanceIsNotProbability":true]
        try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[2]),options:.withoutOverwriting)
    }
}

import Foundation
import Vision
import CoreImage
import CryptoKit

/// Export foreground candidates, never choose the largest as the target.
@main struct SegmentFurnitureReferences {
    struct Item:Decodable { let sourceObjectID:String;let photoID:String;let photoDigest:String;let cropDigest:String;let path:String }
    struct Packet:Decodable { let version:Int;let reportDigest:String;let items:[Item] }
    static func hash(_ data:Data)->String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    static func main() throws {
        guard CommandLine.arguments.count==3 else { throw NSError(domain:"FurnitureMasks",code:1) }
        let packet=try JSONDecoder().decode(Packet.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        guard packet.version==1,packet.items.count<=64 else { throw NSError(domain:"FurnitureMasks",code:2) }
        let out=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
        guard !FileManager.default.fileExists(atPath:out.path) else { throw NSError(domain:"FurnitureMasks",code:3) }
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        var rows=[[String:Any]]();let started=Date();let context=CIContext()
        for (index,item) in packet.items.enumerated() {
            var row:[String:Any]=["sourceObjectID":item.sourceObjectID,"photoID":item.photoID,"photoDigest":item.photoDigest,"cropDigest":item.cropDigest]
            do {
                let bytes=try Data(contentsOf:URL(fileURLWithPath:item.path))
                guard bytes.count<=6_000_000,hash(bytes)==item.cropDigest else { throw NSError(domain:"FurnitureMasks",code:4) }
                let handler=VNImageRequestHandler(data:bytes,orientation:.up)
                let request=VNGenerateForegroundInstanceMaskRequest();request.revision=1
                try handler.perform([request])
                guard let result=request.results?.first else { throw NSError(domain:"FurnitureMasks",code:5) }
                let mask=result.instanceMask;CVPixelBufferLockBaseAddress(mask,.readOnly)
                defer { CVPixelBufferUnlockBaseAddress(mask,.readOnly) }
                guard CVPixelBufferGetPixelFormatType(mask)==kCVPixelFormatType_OneComponent8,let base=CVPixelBufferGetBaseAddress(mask) else { throw NSError(domain:"FurnitureMasks",code:6) }
                let w=CVPixelBufferGetWidth(mask),h=CVPixelBufferGetHeight(mask),stride=CVPixelBufferGetBytesPerRow(mask)
                guard w>0,h>0,w<=2048,h<=2048 else { throw NSError(domain:"FurnitureMasks",code:7) }
                var raw=Data();for y in 0..<h { raw.append(base.advanced(by:y*stride).assumingMemoryBound(to:UInt8.self),count:w) }
                let file="mask-\(index).bin";try raw.write(to:out.appendingPathComponent(file),options:.withoutOverwriting)
                row["mask"]=["file":file,"width":w,"height":h,"digest":hash(raw)]
                row["instanceCount"]=result.allInstances.count
                var instances=[[String:Any]]()
                for id in result.allInstances.prefix(8) {
                    var instance:[String:Any]=["id":id]
                    do {
                        let pixels=try result.generateMaskedImage(ofInstances:IndexSet(integer:id),from:handler,croppedToInstancesExtent:false)
                        let image=CIImage(cvPixelBuffer:pixels),name="instance-\(index)-\(id).png"
                        try context.writePNGRepresentation(of:image,to:out.appendingPathComponent(name),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
                        let png=try Data(contentsOf:out.appendingPathComponent(name))
                        instance["file"]=name;instance["digest"]=hash(png);instance["status"]="exported"
                    } catch { instance["status"]="unavailable" }
                    instances.append(instance)
                }
                row["instances"]=instances;row["status"]="segmented"
                row["unexportedInstances"]=max(0,result.allInstances.count-8)
            } catch { row["status"]="unavailable";row["errorDomain"]=(error as NSError).domain;row["errorCode"]=(error as NSError).code }
            rows.append(row)
        }
        let result:[String:Any]=["version":1,"reportDigest":packet.reportDigest,"packetDigest":hash(try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))),
            "provider":"AppleVisionForeground","requestRevision":1,"observations":rows,
            "seconds":Date().timeIntervalSince(started),"networkCalls":0,"instanceIdentityVerified":false]
        try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]).write(to:out.appendingPathComponent("observations.json"),options:.withoutOverwriting)
    }
}

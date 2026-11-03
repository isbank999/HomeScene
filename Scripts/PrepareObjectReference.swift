import Foundation
import Vision
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// Local reference preparation experiment. Writes only the selected output
/// directory. No generation request, original-photo edit or user-store write.
@main struct PrepareObjectReference {
    static func main() throws {
        let args=CommandLine.arguments
        guard [3,4,5].contains(args.count) else {throw NSError(domain:"ObjectReference",code:1,userInfo:[NSLocalizedDescriptionKey:"photo outputDirectory [category | normalizedX normalizedY]"])}
        let point:CGPoint?
        if args.count==5,let x=Double(args[3]),let y=Double(args[4]),(0...1).contains(x),(0...1).contains(y) {point=CGPoint(x:x,y:y)}
        else if args.count==5 {throw NSError(domain:"ObjectReference",code:1,userInfo:[NSLocalizedDescriptionKey:"Invalid target point"])}
        else {point=nil}
        let category=args.count==4 ? args[3].lowercased():""
        let input=URL(fileURLWithPath:CommandLine.arguments[1]),out=URL(fileURLWithPath:CommandLine.arguments[2]),start=Date()
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        do {
            let bytes=try Data(contentsOf:input)
            guard let image=CIImage(data:bytes,options:[.applyOrientationProperty:true]) else {
                throw NSError(domain:"ObjectReference",code:2,userInfo:[NSLocalizedDescriptionKey:"Image unreadable"])
            }
            let handler=VNImageRequestHandler(ciImage:image)
            let request=VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let result=request.results?.first else { throw NSError(domain:"ObjectReference",code:3,userInfo:[NSLocalizedDescriptionKey:"No foreground instances"])}
            let mask=result.instanceMask
            CVPixelBufferLockBaseAddress(mask,.readOnly);defer{CVPixelBufferUnlockBaseAddress(mask,.readOnly)}
            guard CVPixelBufferGetPixelFormatType(mask)==kCVPixelFormatType_OneComponent8,let base=CVPixelBufferGetBaseAddress(mask) else {
                throw NSError(domain:"ObjectReference",code:4,userInfo:[NSLocalizedDescriptionKey:"Unexpected instance-mask encoding"])
            }
            let w=CVPixelBufferGetWidth(mask),h=CVPixelBufferGetHeight(mask),row=CVPixelBufferGetBytesPerRow(mask)
            let labels=base.assumingMemoryBound(to:UInt8.self)
            var counts:[Int:Int]=[:]
            for y in 0..<h {for x in 0..<w {let id=Int(labels[y*row+x]);if id>0 {counts[id,default:0]+=1}}}
            guard !counts.isEmpty else {throw NSError(domain:"ObjectReference",code:5,userInfo:[NSLocalizedDescriptionKey:"No foreground to isolate; keep original reference"])}
            var classificationByInstance:[Int:[[String:Any]]]=[:]
            func classify(_ id:Int)throws->[[String:Any]] {
                if let existing=classificationByInstance[id] {return existing}
                let pixels=try result.generateMaskedImage(ofInstances:IndexSet(integer:id),from:handler,croppedToInstancesExtent:true)
                let request=VNClassifyImageRequest()
                try VNImageRequestHandler(ciImage:CIImage(cvPixelBuffer:pixels)).perform([request])
                let rows=(request.results ?? []).prefix(24).map{["identifier":$0.identifier,"confidence":$0.confidence] as [String:Any]}
                classificationByInstance[id]=rows;return rows
            }
            let aliases:[String:Set<String>] = ["chair":["chair","armchair","swivel_chair","seat"],"table":["table","desk","dining_table"],
                "bed":["bed","bedroom","bedding"],"sofa":["sofa","couch","loveseat"],"storage":["cabinet","cupboard","wardrobe","chest_of_drawers"],
                "lamp":["lamp","lampshade","lighting"],"toilet":["toilet","toilet_seat"],"sink":["sink","washbasin"]]
            func categoryScore(_ rows:[[String:Any]])->Double {
                rows.compactMap {row -> Double? in
                    guard let name=row["identifier"] as? String,aliases[category]?.contains(name)==true else {return nil}
                    return (row["confidence"] as? Float).map(Double.init)
                }.max() ?? 0
            }
            var selected:Int
            if let point {
                let px=min(w-1,Int(point.x*Double(w))),py=min(h-1,Int(point.y*Double(h)))
                selected=Int(labels[py*row+px])
            } else {
                let largest=counts.sorted{a,b in a.value==b.value ? a.key<b.key:a.value>b.value}
                selected=largest[0].key
                if aliases[category] != nil {
                    var bestScore = -Double.infinity
                    for entry in largest.prefix(6) {
                        let rows=(try? classify(entry.key)) ?? []
                        let score=categoryScore(rows)+0.02*sqrt(Double(entry.value)/Double(w*h))
                        if score>bestScore {bestScore=score;selected=entry.key}
                    }
                }
            }
            guard selected>0,result.allInstances.contains(selected) else { throw NSError(domain:"ObjectReference",code:5,userInfo:[NSLocalizedDescriptionKey:"Target point is not an identified foreground instance"])}
            let pixels=try result.generateMaskedImage(ofInstances:IndexSet(integer:selected),from:handler,croppedToInstancesExtent:true)
            let ci=CIImage(cvPixelBuffer:pixels),context=CIContext()
            try context.writePNGRepresentation(of:ci,to:out.appendingPathComponent("object.png"),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            // Preserve the full image-space mask. Cropping from only the tight
            // upholstery silhouette can throw away thin metal legs/casters.
            let fullPixels=try result.generateMaskedImage(ofInstances:IndexSet(integer:selected),from:handler,croppedToInstancesExtent:false)
            let full=CIImage(cvPixelBuffer:fullPixels)
            try context.writePNGRepresentation(of:full,to:out.appendingPathComponent("object-full.png"),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            let classifications=(try? classify(selected)) ?? []
            let data=try Data(contentsOf:out.appendingPathComponent("object.png"))
            let report:[String:Any] = ["prepared":true,"method":"Vision foreground instance","sourceDigest":SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined(),
                "referenceDigest":SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined(),"selectedInstance":selected,"instanceCount":result.allInstances.count,
                "targetSelection":point == nil ? "automatic category-weighted foreground; identity remains unverified":"authored normalized point; not automatic identity recognition",
                "objectIdentityVerified":false,"categoryScore":categoryScore(classifications),
                "requestedCategory":category,"classifications":classifications,"foregroundPixels":counts[selected]!,"maskPixels":w*h,
                "fullMaskSize":[Int(full.extent.width),Int(full.extent.height)],"outputSize":[Int(ci.extent.width),Int(ci.extent.height)],
                "sourceModified":false,"externalCalls":0,"generationComplete":false,"visualAcceptance":false,"seconds":Date().timeIntervalSince(start)]
            try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:out.appendingPathComponent("preparation.json"))
            print("Object reference prepared locally; generation and visual acceptance remain unproven.")
        } catch {
            let e=error as NSError
            let report:[String:Any] = ["prepared":false,"errorDomain":e.domain,"errorCode":e.code,"seconds":Date().timeIntervalSince(start),"sourceModified":false,"externalCalls":0]
            try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:out.appendingPathComponent("preparation.json"))
            throw error
        }
    }
}

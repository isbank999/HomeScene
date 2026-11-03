import Foundation
import ImageIO

struct FloorPlanReference: Codable,Equatable {
    let name: String
    let jpeg: Data
    var calibration:FloorPlanCalibration?=nil
    static func sameImage(_ a:Self?,_ b:Self?)->Bool {
        switch (a,b) { case (nil,nil):return true;case let (.some(a),.some(b)):return a.name==b.name && a.jpeg==b.jpeg;default:return false }
    }
    var pixelSize:(width:Double,height:Double)? {
        guard let source=CGImageSourceCreateWithData(jpeg as CFData,nil),let p=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=p[kCGImagePropertyPixelWidth] as? Int,let h=p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (Double(w),Double(h))
    }
    var isValid: Bool {
        guard !name.isEmpty, name.count <= 160, jpeg.count <= 2_000_000, jpeg.starts(with:[0xff,0xd8]),
              let source=CGImageSourceCreateWithData(jpeg as CFData,nil),
              let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=properties[kCGImagePropertyPixelWidth] as? Int,
              let height=properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...1536).contains(width) && (1...1536).contains(height) && (calibration.map { (try? $0.metersPerPixel(width:Double(width),height:Double(height))) != nil } ?? true)
    }
}
struct SceneOrigin: Codable {
    let kind: String
    let name: String
    let width: Double
    let depth: Double
    let height: Double
    var reference: FloorPlanReference?
    var plan: ManualRoomPlan?
    var isValid: Bool {
        ["manualRectangle","manualOutline","floorPlanReference"].contains(kind) && !name.isEmpty && name.count <= 80
        && [width,depth].allSatisfy { $0.isFinite && (1...50).contains($0) }
        && height.isFinite && (1...6).contains(height) && (reference?.isValid ?? true)
        && (kind != "floorPlanReference" || reference != nil)
        && (kind != "manualOutline" || plan != nil)
        && plan?.suppressedScanWalls == nil
        && (plan == nil || kind != "manualRectangle")
        && (plan.map { (try? $0.validated(height:height)) != nil && abs($0.width-width)<1e-7 && abs($0.depth-depth)<1e-7 } ?? true)
    }
}
struct ManualRoomDefinition {
    var name = "我的房间"
    var width = 4.0
    var depth = 3.0
    var height = 2.8
    var reference: FloorPlanReference?
    var plan: ManualRoomPlan?
    var origin: SceneOrigin { SceneOrigin(kind:reference == nil ? (plan == nil ? "manualRectangle":"manualOutline") : "floorPlanReference",name:name.trimmingCharacters(in:.whitespacesAndNewlines),width:width,depth:depth,height:height,reference:reference,plan:plan) }
    func buildDraft(in directory: URL) throws -> SceneDocument {
        guard origin.isValid else { throw NSError(domain:"HomeScene.ManualRoom",code:1,userInfo:[NSLocalizedDescriptionKey:"房间名最多 80 字；长宽为 1–50 米，层高为 1–6 米，请填写有效数值"] ) }
        if let plan { return try ManualPlanBuilder.build(plan:plan,origin:origin,in:directory) }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let t = 0.1
        struct Part { let id: UUID; let category: String; let dimensions:[Double]; let position:[Double] }
        let parts = [
            Part(id:UUID(),category:"wall",dimensions:[width+2*t,height,t],position:[0,height/2,-depth/2-t/2]),
            Part(id:UUID(),category:"wall",dimensions:[t,height,depth],position:[width/2+t/2,height/2,0]),
            Part(id:UUID(),category:"wall",dimensions:[width+2*t,height,t],position:[0,height/2,depth/2+t/2]),
            Part(id:UUID(),category:"wall",dimensions:[t,height,depth],position:[-width/2-t/2,height/2,0]),
            Part(id:UUID(),category:"floor",dimensions:[width,t,depth],position:[0,-t/2,0])
        ]
        func matrix(_ p:Part) -> [Double] { [1,0,0,0, 0,1,0,0, 0,0,1,0, p.position[0],p.position[1],p.position[2],1] }
        var walls:[[String:Any]]=[]; var floors:[[String:Any]]=[]
        var surfaces:[PlanSurface]=[]
        var usd = "#usda 1.0\n(defaultPrim = \"Room\"\n metersPerUnit = 1\n upAxis = \"Y\")\ndef Xform \"Room\" {\n"
        for (index,p) in parts.enumerated() {
            let isSide = index == 1 || index == 3
            let dims = isSide ? [p.dimensions[2],p.dimensions[1],p.dimensions[0]] : p.dimensions
            // Side walls use a Y rotation so local X remains the wall-length axis.
            let transform:[Double] = isSide ? [0,0,-1,0, 0,1,0,0, 1,0,0,0, p.position[0],p.position[1],p.position[2],1] : matrix(p)
            let entry:[String:Any] = ["identifier":p.id.uuidString,"category":[p.category:[:]],"dimensions":dims,"transform":transform]
            if p.category == "floor" { floors.append(entry) } else {
                walls.append(entry)
                let axisX = transform[0], axisZ = transform[2]
                surfaces.append(PlanSurface(id:p.id,kind:.wall,startX:p.position[0]-axisX*dims[0]/2,startZ:p.position[2]-axisZ*dims[0]/2,endX:p.position[0]+axisX*dims[0]/2,endZ:p.position[2]+axisZ*dims[0]/2,width:dims[0],height:height,confidence:"手动估算",curved:false))
            }
            let rows=(0..<4).map { row in "("+(0..<4).map { String(transform[row*4+$0]) }.joined(separator:",")+")" }.joined(separator:",")
            let node = p.category == "floor" ? "Floor0" : "Wall\(index)"
            usd += "def Cube \"\(node)\" {\n double size = 1\n matrix4d xformOp:transform = (\(rows))\n double3 xformOp:scale = (\(dims[0]),\(dims[1]),\(dims[2]))\n uniform token[] xformOpOrder = [\"xformOp:transform\",\"xformOp:scale\"]\n}\n"
        }
        usd += "}\n"
        let file = "manual-\(UUID()).usdz"
        try USDZArchive.pack(Data(usd.utf8),name:"room.usda").write(to:directory.appendingPathComponent(file),options:.atomic)
        let raw:[String:Any] = ["homeSceneSource":origin.kind,"walls":walls,"floors":floors,"doors":[],"windows":[],"openings":[],"objects":[]]
        try JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys]).write(to:directory.appendingPathComponent(file+".json"),options:.atomic)
        var document=SceneDocument(modelFile:file,geometry:ScanGeometry(surfaces:surfaces),review:ScanReview())
        document.origin=origin
        let assets=try SceneAssetDigests(modelURL:directory.appendingPathComponent(file),scanURL:directory.appendingPathComponent(file+".json"))
        document.assets=assets
        document.catalog=try SceneObjectCatalog.read(Data(contentsOf:directory.appendingPathComponent(file+".json")),sceneID:document.id,assets:assets)
        document.appearance=SceneAppearanceLayer(sceneID:document.id,scanDigest:assets.scan)
        try JSONEncoder().encode(document.validated()).write(to:directory.appendingPathComponent("scene.json"),options:.atomic)
        return document
    }
}
// USDZ stores uncompressed ZIP entries on 64-byte boundaries.
enum USDZArchive {
    static func pack(_ contents:Data,name:String) -> Data {
        let filename=Data(name.utf8)
        var crc:UInt32=0xffffffff
        for byte in contents { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) } }
        crc ^= 0xffffffff
        var result=Data()
        func u16(_ value:UInt16) { var v=value.littleEndian; withUnsafeBytes(of:&v) { result.append(contentsOf:$0) } }
        func u32(_ value:UInt32) { var v=value.littleEndian; withUnsafeBytes(of:&v) { result.append(contentsOf:$0) } }
        var pad=(64-(30+filename.count)%64)%64
        if pad > 0 && pad < 4 { pad += 64 }
        u32(0x04034b50);u16(20);u16(0);u16(0);u16(0);u16(0x21);u32(crc);u32(UInt32(contents.count));u32(UInt32(contents.count));u16(UInt16(filename.count));u16(UInt16(pad));result.append(filename)
        if pad > 0 { u16(0x1986);u16(UInt16(pad-4));result.append(Data(repeating:0,count:pad-4)) }
        result.append(contents)
        let offset=result.count
        u32(0x02014b50);u16(20);u16(20);u16(0);u16(0);u16(0);u16(0x21);u32(crc);u32(UInt32(contents.count));u32(UInt32(contents.count));u16(UInt16(filename.count));u16(0);u16(0);u16(0);u16(0);u32(0);u32(0);result.append(filename)
        let centralSize=result.count-offset
        u32(0x06054b50);u16(0);u16(0);u16(1);u16(1);u32(UInt32(centralSize));u32(UInt32(offset));u16(0)
        return result
    }
}

import Foundation
import simd

/// Triangle meshes authored in metres; holes are baked into the source, not viewer-only cuts.
struct ManualPlanMesh {
    let name:String
    let transform:[Double]
    var points:[SIMD3<Double>]=[]
    var normals:[SIMD3<Double>]=[]
    var uv:[SIMD2<Double>]=[]
    let material:String
    /// Optional face subsets, used when a confirmed edge joins differently painted
    /// source walls. Empty preserves the existing manual/catalog export verbatim.
    var materialFaces:[String:[Int]]=[:]
    mutating func triangle(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ c:SIMD3<Double>) {
        let cross=simd_cross(b-a,c-a),length=simd_length(cross)
        guard length>1e-10 else { return }
        let n=cross/length
        for p in [a,b,c] { points.append(p);normals.append(n);uv.append(abs(n.y)>0.5 ? SIMD2(p.x,p.z):SIMD2(abs(n.x)>0.5 ? p.z:p.x,p.y)) }
    }
    mutating func prism(_ polygon:[SIMD2<Double>],bottom:Double,top:Double,triangles:[Int]?=nil) {
        guard polygon.count>=3,top-bottom>1e-8 else { return }
        var area=0.0
        for i in polygon.indices { let a=polygon[i],b=polygon[(i+1)%polygon.count];area += a.x*b.y-b.x*a.y }
        let indices=triangles ?? (1..<(polygon.count-1)).flatMap { [0,$0,$0+1] }
        func point(_ i:Int,_ y:Double)->SIMD3<Double> { [polygon[i].x,y,polygon[i].y] }
        for i in stride(from:0,to:indices.count,by:3) {
            let a=indices[i],b=indices[i+1],c=indices[i+2]
            if area>0 { triangle(point(a,top),point(c,top),point(b,top));triangle(point(a,bottom),point(b,bottom),point(c,bottom)) }
            else { triangle(point(a,top),point(b,top),point(c,top));triangle(point(a,bottom),point(c,bottom),point(b,bottom)) }
        }
        for i in polygon.indices {
            let j=(i+1)%polygon.count,a=point(i,bottom),b=point(j,bottom),c=point(j,top),d=point(i,top)
            if area>0 { triangle(a,d,c);triangle(a,c,b) } else { triangle(a,b,c);triangle(a,c,d) }
        }
    }
    var usda:String {
        func number(_ x:Double)->String { String(x==0 ? 0:x) }
        func vector(_ v:SIMD3<Double>)->String { "(\(number(v.x)),\(number(v.y)),\(number(v.z)))" }
        let rows=(0..<4).map { r in "("+(0..<4).map { number(transform[r*4+$0]) }.joined(separator:",")+")" }.joined(separator:",")
        let subsets=materialFaces.keys.sorted().map { name in
            """
            def GeomSubset "Paint_\(name)" {
              uniform token elementType = "face"
              uniform token familyName = "materialBind"
              int[] indices = [\(materialFaces[name]!.map(String.init).joined(separator:","))]
              rel material:binding = </Room/Materials/\(name)>
            }
            """
        }.joined(separator:"\n")
        return """
        def Mesh "\(name)" {
          matrix4d xformOp:transform = (\(rows))
          uniform token[] xformOpOrder = ["xformOp:transform"]
          uniform token subdivisionScheme = "none"
          uniform token orientation = "rightHanded"
          bool doubleSided = false
          point3f[] points = [\(points.map(vector).joined(separator:","))]
          normal3f[] normals = [\(normals.map(vector).joined(separator:","))] (interpolation = "vertex")
          texCoord2f[] primvars:st = [\(uv.map { "(\(number($0.x)),\(number($0.y)))" }.joined(separator:","))] (interpolation = "vertex")
          int[] faceVertexCounts = [\(Array(repeating:"3",count:points.count/3).joined(separator:","))]
          int[] faceVertexIndices = [\(points.indices.map(String.init).joined(separator:","))]
          rel material:binding = </Room/Materials/\(material)>\(subsets.isEmpty ? "":"\n"+subsets)
        }
        """
    }
}
enum ManualPlanBuilder {
    struct Geometry { let objects:[SceneObject];let surfaces:[PlanSurface];let meshes:[ManualPlanMesh] }
    static func matrix(x:Double,y:Double,z:Double,tx:Double=1,tz:Double=0)->[Double] { [tx,0,tz,0,0,1,0,0,-tz,0,tx,0,x,y,z,1] }
    static func clip(_ points:[SIMD2<Double>],x:Double,keepGreater:Bool)->[SIMD2<Double>] {
        guard !points.isEmpty else { return [] };var result:[SIMD2<Double>]=[]
        func inside(_ p:SIMD2<Double>)->Bool { keepGreater ? p.x>=x-1e-9:p.x<=x+1e-9 }
        for i in points.indices {
            let a=points[i],b=points[(i+1)%points.count],ia=inside(a),ib=inside(b)
            if ia { result.append(a) }
            if ia != ib,abs(b.x-a.x)>1e-10 { let t=(x-a.x)/(b.x-a.x);result.append(a+(b-a)*t) }
        };return result
    }
    static func geometry(plan:ManualRoomPlan,height:Double)throws->Geometry {
        let plan=try plan.validated(height:height),outer=try plan.outerVertices()
        var objects:[SceneObject]=[],surfaces:[PlanSurface]=[],meshes:[ManualPlanMesh]=[]
        for i in plan.vertices.indices {
            let a=plan.vertices[i],b=plan.vertices[(i+1)%plan.vertices.count],l=plan.length(a.id),tx=(b.x-a.x)/l,tz=(b.z-a.z)/l
            func local(_ p:ManualPlanPoint)->SIMD2<Double> { let dx=p.x-a.x,dz=p.z-a.z;return [dx*tx+dz*tz,-dx*tz+dz*tx] }
            let quad=[local(a),local(b),local(outer[(i+1)%outer.count]),local(outer[i])]
            let minX=quad.map(\.x).min()!,maxX=quad.map(\.x).max()!,minZ=quad.map(\.y).min()!,maxZ=quad.map(\.y).max()!
            guard maxX-minX>=0.25,maxZ-minZ>=0.049 else { throw ManualRoomPlan.Failure.angle }
            let cx=(minX+maxX)/2,cz=(minZ+maxZ)/2,transform=matrix(x:a.x+tx*cx-tz*cz,y:height/2,z:a.z+tz*cx+tx*cz,tx:tx,tz:tz)
            objects.append(SceneObject(id:a.id,kind:.wall,category:"wall",dimensions:[maxX-minX,height,maxZ-minZ],transform:transform))
            surfaces.append(PlanSurface(id:a.id,kind:.wall,startX:a.x,startZ:a.z,endX:b.x,endZ:b.z,width:l,height:height,confidence:"手动估算",curved:false))
            let holes=plan.openings.filter { $0.wallID==a.id }.map { DoorwayRect(minX:$0.position*l-$0.width/2,minY:$0.sill,maxX:$0.position*l+$0.width/2,maxY:$0.sill+$0.height) }
            let wall=DoorwayRect(minX:minX,minY:0,maxX:maxX,maxY:height),cells=DoorwayWallCut.cells(wall:wall,holes:holes) ?? [wall]
            var mesh=ManualPlanMesh(name:"Wall\(i)",transform:transform,material:"Wall")
            for cell in cells {
                let clipped=clip(clip(quad,x:cell.minX,keepGreater:true),x:cell.maxX,keepGreater:false).map { SIMD2($0.x-cx,$0.y-cz) }
                mesh.prism(clipped,bottom:cell.minY-height/2,top:cell.maxY-height/2)
            };meshes.append(mesh)
        }
        let minX=plan.vertices.map(\.x).min()!,maxX=plan.vertices.map(\.x).max()!,minZ=plan.vertices.map(\.z).min()!,maxZ=plan.vertices.map(\.z).max()!,cx=(minX+maxX)/2,cz=(minZ+maxZ)/2
        let floorTransform=matrix(x:cx,y:-plan.thickness/2,z:cz)
        objects.append(SceneObject(id:plan.floorID,kind:.floor,category:"floor",dimensions:[maxX-minX,plan.thickness,maxZ-minZ],transform:floorTransform))
        var floor=ManualPlanMesh(name:"Floor0",transform:floorTransform,material:"Floor")
        floor.prism(plan.vertices.map { SIMD2($0.x-cx,$0.z-cz) },bottom:-plan.thickness/2,top:plan.thickness/2,triangles:try plan.triangles());meshes.append(floor)
        var windowIndex=0
        for opening in plan.openings {
            let (a,b)=plan.edge(opening.wallID)!,l=plan.length(a.id),tx=(b.x-a.x)/l,tz=(b.z-a.z)/l,s=opening.position*l
            let sign=plan.signedArea>0 ? 1.0:-1.0
            let px=a.x+tx*s+tz*sign*plan.thickness/2,pz=a.z+tz*s-tx*sign*plan.thickness/2
            let transform=matrix(x:px,y:opening.sill+opening.height/2,z:pz,tx:tx,tz:tz)
            objects.append(SceneObject(id:opening.id,kind:opening.kind.objectKind,category:opening.kind.rawValue,dimensions:[opening.width,opening.height,plan.thickness],transform:transform))
            let start=s-opening.width/2,end=s+opening.width/2,kind:PlanSurface.Kind=opening.kind == .door ? .door:opening.kind == .window ? .window:.opening
            surfaces.append(PlanSurface(id:opening.id,kind:kind,startX:a.x+tx*start,startZ:a.z+tz*start,endX:a.x+tx*end,endZ:a.z+tz*end,width:opening.width,height:opening.height,confidence:"手动估算",curved:false))
            // Door and passage intentionally have no leaf; the hole is already in the wall mesh.
            if opening.fixture != nil {
                meshes += try OpeningFixtureBuilder.meshes(opening:opening,transform:transform,wallThickness:plan.thickness,interiorSign:sign,prefix:String(windowIndex))
                if opening.kind == .window { windowIndex += 1 }
            } else if opening.kind == .window {
                let half=opening.width/2,h=opening.height/2,bar=min(0.04,min(opening.width,opening.height)/8)
                var glass=ManualPlanMesh(name:"Window\(windowIndex)",transform:transform,material:"Glass")
                glass.prism([[-half+bar,-0.008],[half-bar,-0.008],[half-bar,0.008],[-half+bar,0.008]],bottom:-h+bar,top:h-bar);meshes.append(glass)
                var frame=ManualPlanMesh(name:"WindowFrame\(windowIndex)",transform:transform,material:"Frame")
                func barMesh(_ x0:Double,_ x1:Double,_ y0:Double,_ y1:Double) { frame.prism([[x0,-0.025],[x1,-0.025],[x1,0.025],[x0,0.025]],bottom:y0,top:y1) }
                barMesh(-half,-half+bar,-h,h);barMesh(half-bar,half,-h,h);barMesh(-half+bar,half-bar,-h,-h+bar);barMesh(-half+bar,half-bar,h-bar,h)
                meshes.append(frame);windowIndex += 1
            }
        }
        let interior=try InteriorWallBuilder.geometry(plan.partitions ?? [],wallOffset:plan.vertices.count,windowOffset:windowIndex)
        objects += interior.objects;surfaces += interior.surfaces;meshes += interior.meshes
        let ordered=SceneObjectKind.allCases.flatMap { kind in objects.filter { $0.kind==kind } }
        return Geometry(objects:ordered,surfaces:surfaces,meshes:meshes)
    }
    static func matches(plan:ManualRoomPlan,height:Double,catalog:SceneObjectCatalog,geometry:ScanGeometry)throws->Bool {
        let expected=try self.geometry(plan:plan,height:height)
        // Foundation JSON number bridging may differ by one Double ULP. Keep IDs and
        // topology exact, and allow only sub-micrometre arithmetic round-off here.
        func same(_ a:[Double],_ b:[Double])->Bool { a.count==b.count && zip(a,b).allSatisfy { abs($0-$1)<1e-8 } }
        guard catalog.objects.count==expected.objects.count,geometry.surfaces.count==expected.surfaces.count else { return false }
        for (a,b) in zip(catalog.objects,expected.objects) {
            guard a.id==b.id,a.kind==b.kind,a.category==b.category,same(a.dimensions,b.dimensions),same(a.transform,b.transform) else { return false }
        }
        for (a,b) in zip(geometry.surfaces,expected.surfaces) {
            guard a.id==b.id,a.kind==b.kind,a.curved==b.curved,a.confidence==b.confidence,
                  same([a.startX,a.startZ,a.endX,a.endZ,a.width,a.height],[b.startX,b.startZ,b.endX,b.endZ,b.width,b.height]) else { return false }
        };return true
    }
    static func build(plan:ManualRoomPlan,origin:SceneOrigin,in directory:URL)throws->SceneDocument {
        let value=try geometry(plan:plan,height:origin.height)
        try Task.checkCancellation();try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var usd="#usda 1.0\n(defaultPrim = \"Room\"\n metersPerUnit = 1\n upAxis = \"Y\")\ndef Xform \"Room\" {\n"
        usd += "def Scope \"Materials\" {\n"
        for (name,color,roughness,opacity) in [("Wall","(0.82,0.79,0.73)",0.85,1.0),("Floor","(0.45,0.32,0.21)",0.65,1.0),("Frame","(0.65,0.68,0.7)",0.4,1.0),("Glass","(0.6,0.8,0.9)",0.12,0.22)] + OpeningFixtureBuilder.materials {
            usd += "def Material \"\(name)\" { token outputs:surface.connect = </Room/Materials/\(name)/Shader.outputs:surface>\n def Shader \"Shader\" { uniform token info:id = \"UsdPreviewSurface\"\n color3f inputs:diffuseColor = \(color)\n float inputs:roughness = \(roughness)\n float inputs:opacity = \(opacity)\n token outputs:surface\n }\n }\n"
        }
        usd += "}\n"+value.meshes.map(\.usda).joined(separator:"\n")+"\n}\n"
        let file="manual-"+UUID().uuidString+".usdz",model=directory.appendingPathComponent(file),scan=directory.appendingPathComponent(file+".json")
        try USDZArchive.pack(Data(usd.utf8),name:"room.usda").write(to:model,options:.atomic)
        var raw:[String:Any]=["homeSceneSource":origin.kind]
        for (key,kind) in [("walls",SceneObjectKind.wall),("floors",.floor),("doors",.door),("windows",.window),("openings",.opening),("objects",.furniture)] {
            raw[key]=value.objects.filter { $0.kind==kind }.map { ["identifier":$0.id.uuidString,"category":[$0.category:[:]],"dimensions":$0.dimensions,"transform":$0.transform] as [String:Any] }
        }
        try JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys]).write(to:scan,options:.atomic)
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        var document=SceneDocument(schemaVersion:plan.hasOpeningFixtures ? 5:plan.hasInteriorEdits ? 4:3,modelFile:file,geometry:ScanGeometry(surfaces:value.surfaces),review:ScanReview())
        document.origin=origin;document.assets=assets
        document.catalog=try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:document.id,assets:assets)
        document.appearance=SceneAppearanceLayer(sceneID:document.id,scanDigest:assets.scan)
        try Task.checkCancellation();try JSONEncoder().encode(document.validated()).write(to:directory.appendingPathComponent("scene.json"),options:.atomic)
        return document
    }
}

/// Prevents an older new-room window from replacing a scene changed in another window or on disk.
struct ManualRoomSourceSnapshot {
    private let document:Data
    private let files:[String:String]
    static func fingerprint(_ document:SceneDocument)throws->Data { let e=JSONEncoder();e.outputFormatting = .sortedKeys;return try e.encode(document) }
    private static func files(_ document:SceneDocument,directory:URL)throws->[String:String] {
        var result:[String:String]=[:]
        for name in ["scene.json",document.modelFile,document.modelFile+".json"] {
            let url=directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath:url.path) {
                let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]);guard values.isRegularFile==true,values.isSymbolicLink != true else { throw SceneTransferError.invalidManifest }
                result[name]=try SceneAssetDigests.hash(url)
            } else { result[name]="missing" }
        };return result
    }
    init(document:SceneDocument,directory:URL)throws { self.document=try Self.fingerprint(document);files=try Self.files(document,directory:directory) }
    func validate(document:SceneDocument,directory:URL)throws {
        guard try Self.fingerprint(document)==self.document,try Self.files(document,directory:directory)==files else { throw Failure.changed }
    }
    enum Failure:LocalizedError { case changed;var errorDescription:String? { "当前房间已在别处改变，请关闭本页后重新新建；原场景已保留" } }
}

import Foundation
import simd

/// Two real capture coordinate systems, retained explicitly. Raw HEIC metadata
/// is never rewritten to pretend that a second capture belongs to the first.
struct NativeAreaCompositeArchive:Sendable {
    static let entry="HomeSceneAreaComposite.usda",key="homesceneAreaCompositeV1"
    struct Group:Codable,Sendable { let sessionID:UUID,toCanonical:[Double] }
    struct Record:Codable,Sendable {
        let version:Int,baseModelDigest:String,canonicalSessionID:UUID
        let groups:[Group],images:[NativeAreaSensorArchive.Image]
        let sharedFaces:Int
    }
    let record:Record,layer:Data,imagesDirectory:URL
    var digest:String { ScanReferenceFrame.hash(layer) }
    var cameraMappings:[UUID:[Double]] { Dictionary(uniqueKeysWithValues:record.groups.map { ($0.sessionID,$0.toCanonical) }) }
    var canonicalCameras:[NativeCameraAlignment.Camera] {
        record.images.filter { $0.info.sessionID==record.canonicalSessionID }.map { .init(name:$0.name,transform:$0.info.camera!) }
    }
    var viewpoints:NativeAreaViewpointSummary? {
        let summaries=record.groups.compactMap { group in NativeAreaViewpointSummary.make(record.images.filter { $0.info.sessionID==group.sessionID }.map(\.info)) }
        guard summaries.count==record.groups.count else { return nil }
        return .init(views:summaries.reduce(0) { $0+$1.views },downwardViews:summaries.reduce(0) { $0+$1.downwardViews },sideViews:summaries.reduce(0) { $0+$1.sideViews })
    }
    static let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    static func matrix(_ a:[Double])->simd_float4x4 {
        .init(columns:(SIMD4(a[0...3].map(Float.init)),SIMD4(a[4...7].map(Float.init)),SIMD4(a[8...11].map(Float.init)),SIMD4(a[12...15].map(Float.init))))
    }
    static func doubleMatrix(_ a:[Double])->simd_double4x4 {
        .init(columns:(SIMD4(a[0...3]),SIMD4(a[4...7]),SIMD4(a[8...11]),SIMD4(a[12...15])))
    }
    static func validMapping(_ a:[Double])->Bool {
        guard a.count==16,a.allSatisfy(\.isFinite),abs(a[3])+abs(a[7])+abs(a[11])<1e-8,abs(a[15]-1)<1e-8,
              (12...14).allSatisfy({ abs(a[$0])<100 }) else { return false }
        let scale=sqrt(a[0]*a[0]+a[1]*a[1]+a[2]*a[2])
        guard (0.25...4).contains(scale) else { return false }
        var rigid=a;for c in 0..<3 { for r in 0..<3 { rigid[c*4+r]/=scale } }
        return NativeCameraAlignment.rigid(rigid)
    }
    private static func validate(_ r:Record)throws {
        let images=r.images,ids=Set(r.groups.map(\.sessionID))
        guard r.version==1,SceneObjectCatalog.isDigest(r.baseModelDigest),r.groups.count==2,ids.count==2,ids.contains(r.canonicalSessionID),
              r.groups.allSatisfy({ validMapping($0.toCanonical) }),r.groups.first(where:{ $0.sessionID==r.canonicalSessionID })?.toCanonical==identity,
              (64...100_000).contains(r.sharedFaces),(12...128).contains(images.count),Set(images.map(\.name)).count==images.count,
              images.allSatisfy({ NativeAreaSensorArchive.imageName($0.name) && SceneObjectCatalog.isDigest($0.digest) && (1...NativeAreaSensorArchive.maximumImageBytes).contains($0.size) && $0.info.usable }),
              images.reduce(0,{ $0+$1.size })<=NativeAreaSensorArchive.maximumRawBytes,
              Set(images.compactMap { $0.info.sessionID })==ids,
              ids.allSatisfy({ id in images.filter { $0.info.sessionID==id }.count>=6 }) else { throw NativeRoomFailure.insufficient }
    }
    static func make(record:Record,images:URL)throws->Self {
        try validate(record)
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let bytes=try encoder.encode(record),layer=Data(("#usda 1.0\n( customLayerData = { string homesceneAreaCompositePayloadV1 = \""+bytes.base64EncodedString()+"\" } )\n").utf8)
        guard layer.count<=NativeAreaSensorArchive.maximumManifestBytes else { throw SolidScanMeshError.limit }
        let value=Self(record:record,layer:layer,imagesDirectory:images);try value.verifyFiles();return value
    }
    static func read(extracted:URL,root:Data)throws->Self? {
        guard let text=String(data:root.prefix(256000),encoding:.utf8),let a=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let b=text[a...].firstIndex(of:"\"") else { throw SolidScanMeshError.encoding }
        let file=extracted.appendingPathComponent(entry),attrs=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,(1...NativeAreaSensorArchive.maximumManifestBytes).contains(size) else { throw SolidScanMeshError.limit }
        let layer=try Data(contentsOf:file),prefix=Data("#usda 1.0\n( customLayerData = { string homesceneAreaCompositePayloadV1 = \"".utf8),suffix=Data("\" } )\n".utf8)
        guard ScanReferenceFrame.hash(layer)==String(text[a..<b]),layer.starts(with:prefix),layer.suffix(suffix.count)==suffix,
              let data=Data(base64Encoded:layer.dropFirst(prefix.count).dropLast(suffix.count)) else { throw SolidScanMeshError.encoding }
        let record=try PropertyListDecoder().decode(Record.self,from:data);try validate(record)
        let result=Self(record:record,layer:layer,imagesDirectory:extracted.appendingPathComponent(NativeAreaSensorArchive.imagePrefix))
        try result.verifyFiles();return result
    }
    func verifyFiles()throws {
        let a=try imagesDirectory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard a.isDirectory==true,a.isSymbolicLink != true,Set(try FileManager.default.contentsOfDirectory(atPath:imagesDirectory.path))==Set(record.images.map(\.name)) else { throw NativeRoomFailure.changed }
        for image in record.images {
            try Task.checkCancellation()
            let url=imagesDirectory.appendingPathComponent(image.name),a=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard a.isRegularFile==true,a.isSymbolicLink != true,a.fileSize==image.size,try SceneAssetDigests.hash(url)==image.digest else { throw NativeRoomFailure.changed }
        }
    }
    func archiveFiles(manifestAt url:URL)throws->[(name:String,url:URL)] {
        try verifyFiles();try layer.write(to:url,options:.atomic)
        return [(Self.entry,url)]+record.images.map { (NativeAreaSensorArchive.imagePrefix+$0.name,imagesDirectory.appendingPathComponent($0.name)) }
    }
}

/// Immutable joint input. Only the first session defines room coordinates.
struct NativeAreaSupplementInput:Sendable {
    let imagesDirectory:URL,images:[NativeAreaSensorArchive.Image],canonicalSessionID:UUID,baseModelDigest:String
    var canonicalCameras:[NativeCameraAlignment.Camera] { images.filter { $0.info.sessionID==canonicalSessionID }.map { .init(name:$0.name,transform:$0.info.camera!) } }
    static func retained(model:URL,digest:String,workspace:URL)throws->(URL,[NativeAreaSensorArchive.Image]) {
        guard try SceneAssetDigests.hash(model)==digest else { throw NativeRoomFailure.changed }
        let source=workspace.appendingPathComponent("base-source")
        _=try NativeRoomArchive.extract(model,to:source)
        let root=try Data(contentsOf:source.appendingPathComponent("SolidScan.usda"))
        if let payload=try NativeAreaSensorArchive.read(extracted:source,root:root) { return (payload.imagesDirectory,payload.record.images) }
        guard let payload=try NativeAreaCapturePayload.read(extracted:source,root:root) else { throw NativeRoomFailure.insufficient }
        let raw=workspace.appendingPathComponent("base-images");try payload.restore(to:raw)
        return (raw,payload.record.images.map { .init(name:$0.name,digest:$0.digest,size:$0.bytes.count,info:$0.info) })
    }
    static func prepare(baseModel:URL,digest:String,added:URL,workspace:URL,inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector())throws->Self {
        let (baseDirectory,base)=try autoreleasepool { try retained(model:baseModel,digest:digest,workspace:workspace) }
        let extra=try NativeAreaSensorArchive.prepare(images:added,inspector:inspector),all=base+extra.record.images
        let baseIDs=Set(base.compactMap { $0.info.sessionID }),extraIDs=Set(extra.record.images.compactMap { $0.info.sessionID })
        guard baseIDs.count==1,extraIDs.count==1,baseIDs != extraIDs,all.allSatisfy({ $0.info.usable }),all.count<=128,
              all.reduce(0,{ $0+$1.size })<=NativeAreaSensorArchive.maximumRawBytes,
              Set(all.map(\.digest)).count==all.count else { throw NativeRoomFailure.insufficient }
        let target=workspace.appendingPathComponent("combined-input");try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        var merged=[NativeAreaSensorArchive.Image]()
        for (prefix,folder,records) in [("a",baseDirectory,base),("b",added,extra.record.images)] {
            for (i,image) in records.enumerated() {
                try Task.checkCancellation()
                let name=String(format:"%@_%04d.%@",prefix,i,(image.name as NSString).pathExtension.lowercased()),url=target.appendingPathComponent(name)
                try FileManager.default.copyItem(at:folder.appendingPathComponent(image.name),to:url)
                guard try SceneAssetDigests.hash(url)==image.digest else { throw NativeRoomFailure.changed }
                merged.append(.init(name:name,digest:image.digest,size:image.size,info:image.info))
            }
        }
        guard try SceneAssetDigests.hash(baseModel)==digest else { throw NativeRoomFailure.changed }
        return .init(imagesDirectory:target,images:merged,canonicalSessionID:baseIDs.first!,baseModelDigest:digest)
    }
    /// Reconstructed poses must agree with BOTH real sensor coordinate systems;
    /// a shared observed patch is also required before publishing a candidate.
    func align(product:NativeRoomProduct,canonical:NativeCameraAlignment,inspectorViews:(@Sendable (URL)throws->NativeRoomTexture.View?)?=nil)throws->NativeAreaCompositeArchive {
        let canonicalMatrix=NativeAreaCompositeArchive.matrix(canonical.matrix)
        let ids=Set(images.compactMap { $0.info.sessionID })
        var groups=[NativeAreaCompositeArchive.Group]()
        for id in ids.sorted(by:{ $0.uuidString<$1.uuidString }) {
            try Task.checkCancellation()
            if id==canonicalSessionID { groups.append(.init(sessionID:id,toCanonical:NativeAreaCompositeArchive.identity));continue }
            let cameras=images.filter { $0.info.sessionID==id }.map { NativeCameraAlignment.Camera(name:$0.name,transform:$0.info.camera!) }
            let fit=try NativeCameraAlignment.solve(original:cameras,reconstructed:product.cameras)
            let result=NativeAreaCompositeArchive.doubleMatrix(canonical.matrix)*NativeAreaCompositeArchive.doubleMatrix(fit.matrix).inverse
            let values=(0..<4).flatMap { c in (0..<4).map { Double(result[c][$0]) } }
            guard NativeAreaCompositeArchive.validMapping(values) else { throw NativeRoomFailure.alignment }
            groups.append(.init(sessionID:id,toCanonical:values))
        }
        let mappings=Dictionary(uniqueKeysWithValues:groups.map { ($0.sessionID,$0.toCanonical) })
        let surface=try NativeRoomTexture.Surface.load(product.model,transform:canonicalMatrix)
        var views=[UUID:[NativeRoomTexture.View]]()
        for image in images {
            try Task.checkCancellation()
            guard let id=image.info.sessionID,let mapping=mappings[id],let v=try (inspectorViews ?? NativeRoomTexture.View.load)(imagesDirectory.appendingPathComponent(image.name)),v.sessionID==id else { throw NativeRoomFailure.alignment }
            views[id,default:[]].append(v.mapped(NativeAreaCompositeArchive.matrix(mapping)))
        }
        let shared=try Self.sharedFaces(surface:surface,groups:Array(views.values))
        return try NativeAreaCompositeArchive.make(record:.init(version:1,baseModelDigest:baseModelDigest,canonicalSessionID:canonicalSessionID,groups:groups,images:images,sharedFaces:shared),images:imagesDirectory)
    }
    static func sharedFaces(surface:NativeRoomTexture.Surface,groups:[[NativeRoomTexture.View]])throws->Int {
        guard groups.count==2,groups.allSatisfy({ $0.count>=6 && $0.count<=128 }),!surface.points.isEmpty,surface.points.count<=100_000,
              surface.indices.count%3==0,surface.indices.count<=300_000,surface.indices.allSatisfy({ Int($0)<surface.points.count }),
              surface.points.allSatisfy({ p in (0..<3).allSatisfy { p[$0].isFinite && abs(p[$0])<100 } }) else { throw NativeRoomFailure.alignment }
        var count=0,area:Float=0,low=SIMD3<Float>(repeating:.infinity),high=SIMD3<Float>(repeating:-.infinity)
        let began=Date()
        for face in 0..<surface.indices.count/3 {
            if face%128==0 { try Task.checkCancellation();if Date().timeIntervalSince(began)>10 { throw NativeRoomFailure.timedOut } }
            let p=(0..<3).map { surface.points[Int(surface.indices[face*3+$0])] },center=(p[0]+p[1]+p[2])/3
            let supported=groups.allSatisfy { views in views.contains { view in
                guard let q=view.project(center),view.supports(q) else { return false }
                return p.allSatisfy { view.project($0).map(view.supports) ?? false }
            } }
            if supported { count+=1;area+=simd_length(simd_cross(p[1]-p[0],p[2]-p[0]))/2;low=simd_min(low,center);high=simd_max(high,center) }
        }
        guard count>=64,area>=0.01,simd_length(high-low)>=0.15 else { throw NativeRoomFailure.alignment };return count
    }
}

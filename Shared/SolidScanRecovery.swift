import Foundation

/// Local, lossless inputs for retexturing a scan. Kept inside its USDZ, so every
/// existing copy/backup/transfer path carries them without a second file to lose.
/// An unreferenced USD layer is intentional: ordinary renderers never parse it.
struct SolidScanRecovery: Sendable {
    static let entryName="HomeSceneCapture.usda",metadataKey="homesceneCaptureV1"
    static let maximumPayloadBytes=60_000_000,maximumLayerBytes=80_001_000
    let snapshot:SolidScanSnapshot
    let references:[ScanReferenceFrame]
    let textures:[ScanReferenceFrame]
    let layer:Data
    var digest:String { ScanReferenceFrame.hash(layer) }

    private struct Payload:Codable {
        var version=1
        let chunks:[Chunk]
        let references:[ScanReferenceFrame]
        let textures:[ScanReferenceFrame]
    }
    /// Float bit patterns and sensor bytes are preserved; no geometry quantising,
    /// photo re-encoding, EXIF rotation or replacement depth is performed.
    private struct Chunk:Codable {
        let id:UUID,transform:Data,positions:Data,normals:Data,indices:Data,colours:Data,classes:Data
        init(_ chunk:SolidMeshChunk) {
            id=chunk.id;transform=Self.pack(chunk.transform.map(\.bitPattern))
            positions=Self.pack(chunk.positions.flatMap { $0.map(\.bitPattern) })
            normals=Self.pack(chunk.normals.flatMap { $0.map(\.bitPattern) })
            indices=Self.pack(chunk.indices);colours=Self.pack(chunk.faceColors);classes=Data(chunk.faceClassifications)
        }
        static func pack(_ values:[UInt32])->Data {
            var bytes=Data(capacity:values.count*4)
            for value in values { var little=value.littleEndian;withUnsafeBytes(of:&little) { bytes.append(contentsOf:$0) } }
            return bytes
        }
        static func unpack(_ bytes:Data,maximum:Int)throws->[UInt32] {
            guard bytes.count%4==0,bytes.count/4<=maximum else { throw SolidScanMeshError.limit }
            return bytes.withUnsafeBytes { raw in
                let b=raw.bindMemory(to:UInt8.self)
                return stride(from:0,to:b.count,by:4).map { UInt32(b[$0]) | UInt32(b[$0+1])<<8 | UInt32(b[$0+2])<<16 | UInt32(b[$0+3])<<24 }
            }
        }
        func mesh()throws->SolidMeshChunk {
            let t=try Self.unpack(transform,maximum:16),p=try Self.unpack(positions,maximum:SolidScanSnapshot.maxVertices*3)
            let n=try Self.unpack(normals,maximum:SolidScanSnapshot.maxVertices*3)
            guard t.count==16,p.count%3==0,n.count==0 || n.count==p.count,classes.count<=SolidScanSnapshot.maxTriangles else { throw SolidScanMeshError.invalidGeometry }
            func points(_ values:[UInt32])->[[Float]] { stride(from:0,to:values.count,by:3).map { i in (0..<3).map { Float(bitPattern:values[i+$0]) } } }
            return .init(id:id,transform:t.map(Float.init(bitPattern:)),positions:points(p),normals:points(n),
                indices:try Self.unpack(indices,maximum:SolidScanSnapshot.maxTriangles*3),
                faceColors:try Self.unpack(colours,maximum:SolidScanSnapshot.maxTriangles),faceClassifications:Array(classes))
        }
    }
    private static func validate(references:[ScanReferenceFrame],textures:[ScanReferenceFrame])throws {
        guard references.count<=20,textures.count<=ScanTextureBuffer.maximumFrames,
              references.reduce(0,{ $0+$1.jpeg.count })<=2_000_000,
              textures.reduce(0,{ $0+$1.jpeg.count })<=ScanTextureBuffer.maximumJPEGBytes else { throw SolidScanMeshError.limit }
        for frames in [references,textures] {
            guard Set(frames.map(\.id)).count==frames.count,
                  zip(frames,frames.dropFirst()).allSatisfy({ $0.timestamp<$1.timestamp }),frames.allSatisfy(\.isValid) else { throw SolidScanMeshError.invalidGeometry }
        }
        guard references.allSatisfy({ $0.textureKeyframe != true }),
              textures.allSatisfy({ $0.textureKeyframe==true && $0.depth != nil }) else { throw SolidScanMeshError.invalidGeometry }
    }
    static func prepare(snapshot:SolidScanSnapshot,references:[ScanReferenceFrame],textures:[ScanReferenceFrame])throws->Self? {
        guard !references.isEmpty || !textures.isEmpty else { return nil }
        try Task.checkCancellation();try validate(references:references,textures:textures)
        let snapshot=try snapshot.validated(),encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let payload=try encoder.encode(Payload(chunks:snapshot.chunks.map(Chunk.init),references:references,textures:textures))
        guard payload.count<=maximumPayloadBytes else { throw SolidScanMeshError.limit }
        let layer=Data(("#usda 1.0\n( customLayerData = { string homesceneCapturePayloadV1 = \""+payload.base64EncodedString()+"\" } )\n").utf8)
        guard layer.count<=maximumLayerBytes else { throw SolidScanMeshError.limit }
        try Task.checkCancellation()
        return .init(snapshot:snapshot,references:references,textures:textures,layer:layer)
    }
    func matches(_ other:SolidScanSnapshot)->Bool {
        // validated() may normalise an already normalised normal by one ULP.
        snapshot.chunks.count==other.chunks.count && zip(snapshot.chunks,other.chunks).allSatisfy { a,b in
            a.id==b.id && a.transform==b.transform && a.positions==b.positions && a.indices==b.indices
            && a.faceColors==b.faceColors && a.faceClassifications==b.faceClassifications
            && a.normals.count==b.normals.count && zip(a.normals,b.normals).allSatisfy { x,y in zip(x,y).allSatisfy { abs($0-$1)<0.000001 } }
        }
    }
    /// Missing input on old scans is different from damaged recoverable input.
    /// The root digest binds this payload to the rendered model's export.
    static func read(modelURL:URL)throws->Self? {
        let prefix=try SolidScanStoredArchive.rootLayerPrefix(modelURL,maximumBytes:256_000)
        guard let text=String(data:prefix,encoding:.utf8) else { throw SolidScanMeshError.encoding }
        let marker="string \(metadataKey) = \""
        guard let start=text.range(of:marker)?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\"") else { throw SolidScanMeshError.encoding }
        let digest=String(text[start..<end])
        guard SceneObjectCatalog.isDigest(digest),let layer=try SolidScanStoredArchive.entry(entryName,in:modelURL,maximumBytes:maximumLayerBytes),
              ScanReferenceFrame.hash(layer)==digest else { throw SolidScanMeshError.invalidGeometry }
        let opening=Data("#usda 1.0\n( customLayerData = { string homesceneCapturePayloadV1 = \"".utf8),closing=Data("\" } )\n".utf8)
        guard layer.starts(with:opening),layer.suffix(closing.count)==closing,
              let payload=Data(base64Encoded:layer.dropFirst(opening.count).dropLast(closing.count)),payload.count<=maximumPayloadBytes else { throw SolidScanMeshError.encoding }
        try Task.checkCancellation()
        let value=try PropertyListDecoder().decode(Payload.self,from:payload)
        guard value.version==1,!value.chunks.isEmpty,value.chunks.count<=SolidScanSnapshot.maxChunks,
              !value.references.isEmpty || !value.textures.isEmpty else { throw SolidScanMeshError.invalidGeometry }
        try validate(references:value.references,textures:value.textures)
        // Check aggregate limits before expanding packed vectors into arrays.
        guard value.chunks.reduce(0,{ $0+$1.positions.count/12 })<=SolidScanSnapshot.maxVertices,
              value.chunks.reduce(0,{ $0+$1.indices.count/12 })<=SolidScanSnapshot.maxTriangles else { throw SolidScanMeshError.limit }
        let snapshot=SolidScanSnapshot(chunks:try value.chunks.map { try $0.mesh() })
        let checked=try snapshot.validated()
        guard checked.statistics==snapshot.statistics else { throw SolidScanMeshError.invalidGeometry }
        try Task.checkCancellation()
        let result=Self(snapshot:snapshot,references:value.references,textures:value.textures,layer:layer)
        guard result.matches(checked) else { throw SolidScanMeshError.invalidGeometry }
        return result
    }
}

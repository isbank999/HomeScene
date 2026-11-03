import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
import simd

/// Local ARMeshAnchor coordinates and column-major anchor-to-room transform.
/// A colour is an observed, sRGB 0xRRGGBB face sample, not a semantic material.
struct SolidMeshChunk: Codable, Equatable, Sendable {
    let id: UUID
    let transform: [Float]
    let positions: [[Float]]
    var normals: [[Float]] = []
    let indices: [UInt32]
    var faceColors: [UInt32] = []
    /// ARMeshClassification raw values; absent or unrecognised values are Other.
    var faceClassifications: [UInt8] = []
}

struct SolidScanStatistics: Codable, Equatable, Sendable {
    let chunkCount: Int
    let vertexCount: Int
    let triangleCount: Int
    let colouredFaceCount: Int
}

struct SolidScanSnapshot: Codable, Equatable, Sendable {
    static let maxChunks = 256
    static let maxVertices = 300_000
    static let maxTriangles = 500_000
    static let maxArchiveBytes = 100_000_000
    /// Rendering retains its original budget. Recovery inputs have a separate
    /// allowance and must never be silently removed to fit a texture fallback.
    static let maxRecoverableArchiveBytes = SolidScanArchiveLimits.maximumBytes
    let chunks: [SolidMeshChunk]

    var statistics: SolidScanStatistics {
        .init(chunkCount: chunks.count,
              vertexCount: chunks.reduce(0) { $0 + $1.positions.count },
              triangleCount: chunks.reduce(0) { $0 + $1.indices.count / 3 },
              colouredFaceCount: chunks.reduce(0) { $0 + ($1.faceColors.count == $1.indices.count / 3 ? $1.faceColors.filter { $0 != UInt32.max }.count : 0) })
    }

    /// Reject excessive input before allocating derived geometry. Invalid faces
    /// are removed without moving vertices or inventing replacement surfaces.
    func validated() throws -> SolidScanSnapshot {
        guard chunks.count <= Self.maxChunks, Set(chunks.map(\.id)).count == chunks.count,
              chunks.reduce(0, { $0 + min($1.positions.count, Self.maxVertices + 1) }) <= Self.maxVertices,
              chunks.reduce(0, { $0 + min($1.indices.count / 3, Self.maxTriangles + 1) }) <= Self.maxTriangles else {
            throw SolidScanMeshError.limit
        }
        var result: [SolidMeshChunk] = []
        for chunk in chunks {
            try Task.checkCancellation()
            guard Self.validTransform(chunk.transform), chunk.indices.count % 3 == 0,
                  chunk.normals.isEmpty || chunk.normals.count == chunk.positions.count,
                  chunk.faceColors.isEmpty || chunk.faceColors.count == chunk.indices.count / 3,
                  chunk.faceClassifications.isEmpty || chunk.faceClassifications.count == chunk.indices.count / 3,
                  chunk.faceColors.allSatisfy({ $0 <= 0xffffff || $0 == UInt32.max }) else { throw SolidScanMeshError.invalidGeometry }
            let goodPoints = chunk.positions.map { $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) <= 10_000 } }
            let goodNormals = chunk.normals.isEmpty || chunk.normals.allSatisfy {
                $0.count == 3 && $0.allSatisfy(\.isFinite) && Self.lengthSquared($0) > 1e-12
            }
            var faces: [UInt32] = [], colours: [UInt32] = [], classifications: [UInt8] = [], used = Set<UInt32>()
            faces.reserveCapacity(chunk.indices.count); colours.reserveCapacity(chunk.faceColors.count)
            for face in 0..<(chunk.indices.count / 3) {
                if face % 2048 == 0 { try Task.checkCancellation() }
                let a = chunk.indices[face * 3], b = chunk.indices[face * 3 + 1], c = chunk.indices[face * 3 + 2]
                guard a != b, b != c, a != c,
                      a < chunk.positions.count, b < chunk.positions.count, c < chunk.positions.count,
                      goodPoints[Int(a)], goodPoints[Int(b)], goodPoints[Int(c)],
                      Self.areaSquared(chunk.positions[Int(a)], chunk.positions[Int(b)], chunk.positions[Int(c)]) > 1e-16 else { continue }
                faces.append(contentsOf: [a, b, c]); used.formUnion([a, b, c])
                if !chunk.faceColors.isEmpty { colours.append(chunk.faceColors[face]) }
                if !chunk.faceClassifications.isEmpty { classifications.append(chunk.faceClassifications[face]) }
            }
            guard !faces.isEmpty else { continue }
            let original = used.sorted(), lookup = Dictionary(uniqueKeysWithValues: original.enumerated().map { ($1, UInt32($0)) })
            let points = original.map { chunk.positions[Int($0)] }
            let normals: [[Float]] = chunk.normals.isEmpty || !goodNormals ? [] : original.map {
                let n = chunk.normals[Int($0)], length = sqrt(Self.lengthSquared(n))
                return n.map { $0 / length }
            }
            result.append(SolidMeshChunk(id: chunk.id, transform: chunk.transform, positions: points,
                                         normals: normals, indices: faces.map { lookup[$0]! }, faceColors: colours, faceClassifications: classifications))
        }
        guard !result.isEmpty else { throw SolidScanMeshError.empty }
        return .init(chunks: result)
    }

    /// The final destination changes once, after a complete valid archive exists.
    /// Scan data is never committed by this exporter; the caller owns that step.
    func exportUSDZ(to url: URL,partition:SolidScanObjectPartition? = nil,photoTextures:SolidScanPhotoTexturePlan? = nil,photoDetail:SolidScanPhotoDetailPlan? = nil,recovery:SolidScanRecovery? = nil,depthSurfaces:SolidScanDepthSurfaces? = nil,depthFilter:SolidScanDepthFilter? = nil) throws {
        guard url.isFileURL, !url.hasDirectoryPath, url.pathExtension.lowercased() == "usdz" else { throw SolidScanMeshError.destination }
        let raw = try validated()
        guard depthFilter?.matches(raw) ?? true else { throw SolidScanMeshError.invalidGeometry }
        let filtered=depthFilter?.filtered ?? raw
        guard depthSurfaces?.matches(filtered) ?? true else { throw SolidScanMeshError.invalidGeometry }
        let snapshot=depthSurfaces?.combined ?? filtered
        guard partition?.matches(snapshot) ?? true else { throw SolidScanMeshError.invalidGeometry }
        guard photoTextures?.matches(snapshot) ?? true else { throw SolidScanMeshError.invalidGeometry }
        guard photoDetail?.matches(snapshot) ?? true else { throw SolidScanMeshError.invalidGeometry }
        guard recovery?.matches(raw) ?? true else { throw SolidScanMeshError.invalidGeometry }
        if let photoDetail,let photoTextures {
            for (id,faces) in photoDetail.tiles {
                guard faces.keys.allSatisfy({ photoTextures.faces[id]?[$0].source == -1 }) else { throw SolidScanMeshError.invalidGeometry }
            }
        }
        try Task.checkCancellation()
        let manager = FileManager.default, parent = url.deletingLastPathComponent()
        if manager.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw SolidScanMeshError.destination }
        }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".SolidScan-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let atlas = staging.appendingPathComponent("colours.png"), layer = staging.appendingPathComponent("SolidScan.usda")
        let atlasSide = Int(ceil(sqrt(Double(snapshot.statistics.triangleCount))))
        try Self.writeAtlas(snapshot, side: atlasSide, to: atlas)
        try Self.writeLayer(snapshot, atlasSide: atlasSide,partition:partition,photoTextures:photoTextures,photoDetail:photoDetail,recovery:recovery,depthSurfaces:depthSurfaces,depthFilter:depthFilter, to: layer)
        var files=[(name:"SolidScan.usda",url:layer),(name:"colours.png",url:atlas)]
        if let photoDetail {
            let file=staging.appendingPathComponent("details.png");try photoDetail.writePNG(to:file)
            files.append((name:"details.png",url:file))
        }
        for index in photoTextures?.usedSources ?? [] {
            let name="reference-\(index).png",file=staging.appendingPathComponent(name)
            try SolidScanPhotoTextures.writePNG(photoTextures!.sources[index],to:file)
            files.append((name:name,url:file))
        }
        if let recovery {
            let file=staging.appendingPathComponent(SolidScanRecovery.entryName)
            try recovery.layer.write(to:file,options:.atomic)
            files.append((name:SolidScanRecovery.entryName,url:file))
        }
        let packed = staging.appendingPathComponent("completed.usdz")
        try SolidScanStoredArchive.write(files, to: packed)
        try Task.checkCancellation()
        guard rename(packed.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func lengthSquared(_ v: [Float]) -> Float { v[0] * v[0] + v[1] * v[1] + v[2] * v[2] }
    private static func areaSquared(_ a: [Float], _ b: [Float], _ c: [Float]) -> Double {
        let u = zip(b, a).map { Double($0) - Double($1) }, v = zip(c, a).map { Double($0) - Double($1) }
        let n = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
        return n.reduce(0) { $0 + $1 * $1 }
    }
    private static func validTransform(_ t: [Float]) -> Bool {
        guard t.count == 16, t.allSatisfy({ $0.isFinite && abs($0) <= 10_000 }),
              abs(t[3]) < 1e-5, abs(t[7]) < 1e-5, abs(t[11]) < 1e-5, abs(t[15] - 1) < 1e-5 else { return false }
        let determinant = Double(t[0]) * (Double(t[5]) * Double(t[10]) - Double(t[9]) * Double(t[6]))
            - Double(t[4]) * (Double(t[1]) * Double(t[10]) - Double(t[9]) * Double(t[2]))
            + Double(t[8]) * (Double(t[1]) * Double(t[6]) - Double(t[5]) * Double(t[2]))
        return determinant.isFinite && determinant > 1e-6
    }

    private static func writeAtlas(_ snapshot: SolidScanSnapshot, side: Int, to url: URL) throws {
        let width = side * 2, height = side * 2
        var pixels = [UInt8](repeating: 0, count: width * height * 4), face = 0
        for chunk in snapshot.chunks {
            for local in 0..<(chunk.indices.count / 3) {
                if face % 2048 == 0 { try Task.checkCancellation() }
                let sample = chunk.faceColors.isEmpty ? UInt32.max : chunk.faceColors[local]
                let colour = sample == UInt32.max ? UInt32(0x999999) : sample
                // ImageIO image row zero is the top; USD st origin is bottom-left.
                let x = (face % side) * 2, y = (side - 1 - face / side) * 2
                for dy in 0..<2 { for dx in 0..<2 {
                    let p = ((y + dy) * width + x + dx) * 4
                    pixels[p] = UInt8((colour >> 16) & 255); pixels[p + 1] = UInt8((colour >> 8) & 255)
                    pixels[p + 2] = UInt8(colour & 255); pixels[p + 3] = 255
                } }
                face += 1
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw SolidScanMeshError.encoding }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGsRGBIntent: 0]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SolidScanMeshError.encoding }
    }

    private static func writeLayer(_ snapshot: SolidScanSnapshot, atlasSide: Int,partition:SolidScanObjectPartition?,photoTextures:SolidScanPhotoTexturePlan?,photoDetail:SolidScanPhotoDetailPlan?,recovery:SolidScanRecovery?,depthSurfaces:SolidScanDepthSurfaces?,depthFilter:SolidScanDepthFilter?, to url: URL) throws {
        let writer = try SolidScanTextWriter(url: url)
        defer { try? writer.close() }
        var fields:[String]=[]
        if let depthFilter { fields.append("string \(SolidScanDepthFilterReport.key) = \"\(depthFilter.report.metadata)\"") }
        if let depthSurfaces { fields.append("string \(SolidScanDepthSurfaceReport.key) = \"\(depthSurfaces.report.metadata)\"") }
        if let recovery { fields.append("string \(SolidScanRecovery.metadataKey) = \"\(recovery.digest)\"") }
        if let partition { fields.append("string \(SolidScanObjectEvidence.metadataKey) = \"\(try partition.evidence.encodedMetadata())\"") }
        if let report=photoTextures?.report.metadata { fields.append("string \(SolidScanPhotoTextureReport.key) = \"\(report)\"") }
        if let photoDetail { fields.append("string \(SolidScanPhotoDetailPlan.metadataKey) = \"\(photoDetail.metadata)\"") }
        let metadata=fields.isEmpty ? "":"\n customLayerData = { "+fields.joined(separator:"\n ")+" }"
        try writer.append("""
        #usda 1.0
        (defaultPrim = "SolidScan"
         metersPerUnit = 1
         upAxis = "Y"\(metadata))
        def Xform "SolidScan" {
          def Scope "Materials" {
            def Material "ObservedColour" {
              token outputs:surface.connect = </SolidScan/Materials/ObservedColour/Surface.outputs:surface>
              def Shader "Surface" {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </SolidScan/Materials/ObservedColour/Texture.outputs:rgb>
                float inputs:roughness = 0.9
                float inputs:metallic = 0
                token outputs:surface
              }
              def Shader "Texture" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @colours.png@
                token inputs:sourceColorSpace = "sRGB"
                token inputs:wrapS = "clamp"
                token inputs:wrapT = "clamp"
                float2 inputs:st.connect = </SolidScan/Materials/ObservedColour/Primvar.outputs:result>
                float3 outputs:rgb
              }
              def Shader "Primvar" {
                uniform token info:id = "UsdPrimvarReader_float2"
                token inputs:varname = "st"
                float2 outputs:result
              }
            }
        """)
        for index in photoTextures?.usedSources ?? [] {
            try writer.append("""

            def Material "Reference_\(index)" {
              token outputs:surface.connect = </SolidScan/Materials/Reference_\(index)/Surface.outputs:surface>
              def Shader "Surface" {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </SolidScan/Materials/Reference_\(index)/Texture.outputs:rgb>
                float inputs:roughness = 0.9
                float inputs:metallic = 0
                token outputs:surface
              }
              def Shader "Texture" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @reference-\(index).png@
                token inputs:sourceColorSpace = "sRGB"
                token inputs:wrapS = "clamp"
                token inputs:wrapT = "clamp"
                float2 inputs:st.connect = </SolidScan/Materials/Reference_\(index)/Primvar.outputs:result>
                float3 outputs:rgb
              }
              def Shader "Primvar" {
                uniform token info:id = "UsdPrimvarReader_float2"
                token inputs:varname = "st"
                float2 outputs:result
              }
            }
            """)
        }
        if photoDetail != nil {
            try writer.append("""

            def Material "PhotoDetail" {
              token outputs:surface.connect = </SolidScan/Materials/PhotoDetail/Surface.outputs:surface>
              def Shader "Surface" {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </SolidScan/Materials/PhotoDetail/Texture.outputs:rgb>
                float inputs:roughness = 0.9
                float inputs:metallic = 0
                token outputs:surface
              }
              def Shader "Texture" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @details.png@
                token inputs:sourceColorSpace = "sRGB"
                token inputs:wrapS = "clamp"
                token inputs:wrapT = "clamp"
                float2 inputs:st.connect = </SolidScan/Materials/PhotoDetail/Primvar.outputs:result>
                float3 outputs:rgb
              }
              def Shader "Primvar" {
                uniform token info:id = "UsdPrimvarReader_float2"
                token inputs:varname = "st"
                float2 outputs:result
              }
            }
            """)
        }
        try writer.append("\n }\n") // Materials scope; no geometry is invented for a photograph.
        var firstFace = 0
        for chunk in snapshot.chunks {
            try Task.checkCancellation()
            let faces = chunk.indices.count / 3
            var groups: [String: [Int]] = [:]
            for face in 0..<faces {
                let classification = chunk.faceClassifications.isEmpty ? 0 : chunk.faceClassifications[face]
                let category = classification == 1 ? "Wall" : classification == 2 ? "Floor" : classification == 3 ? "Ceiling" : "Other"
                let object=partition?.assignments[chunk.id]?[face] ?? -1
                groups[object>=0 ? "Object_\(object)":category, default: []].append(face)
            }
            for group in groups.keys.sorted() {
                let selected=groups[group]!
                let objectIndex=group.hasPrefix("Object_") ? Int(group.dropFirst(7)):nil
                let category=objectIndex == nil ? group:"Other"
                if let objectIndex,let partition {
                    let object=partition.evidence.objects[objectIndex].id.uuidString.replacingOccurrences(of:"-",with:"_")
                    let chunkID=chunk.id.uuidString.replacingOccurrences(of:"-",with:"_")
                    try writer.append("\n def Xform \"HomeScene_Object_\(object)_\(chunkID)\" {\n")
                }
                let originalIndices = selected.flatMap { Array(chunk.indices[($0 * 3)..<($0 * 3 + 3)]) }
                let vertices = Set(originalIndices).sorted()
                let lookup = Dictionary(uniqueKeysWithValues: vertices.enumerated().map { ($1, $0) })
                let name = "HomeScene_Solid_" + category + "_" + chunk.id.uuidString.replacingOccurrences(of: "-", with: "_")
                try writer.append("\n def Mesh \"\(name)\" (prepend apiSchemas = [\"MaterialBindingAPI\"]) {\n")
                let rows = (0..<4).map { row in "(" + (0..<4).map { number(chunk.transform[row * 4 + $0]) }.joined(separator: ", ") + ")" }
                try writer.append("matrix4d xformOp:transform = (" + rows.joined(separator: ", ") + ")\nuniform token[] xformOpOrder = [\"xformOp:transform\"]\n")
                try writer.append("uniform token subdivisionScheme = \"none\"\nuniform token orientation = \"rightHanded\"\nbool doubleSided = true\nrel material:binding = </SolidScan/Materials/ObservedColour>\n")
                try writer.list("point3f[] points", count: vertices.count) { tuple(chunk.positions[Int(vertices[$0])]) }
                try writer.list("int[] faceVertexCounts", count: selected.count) { _ in "3" }
                try writer.list("int[] faceVertexIndices", count: originalIndices.count) { String(lookup[originalIndices[$0]]!) }
                if !chunk.normals.isEmpty {
                    try writer.list("normal3f[] normals", count: vertices.count, suffix: " (interpolation = \"vertex\")") { tuple(chunk.normals[Int(vertices[$0])]) }
                }
                if photoTextures != nil || photoDetail != nil {
                    let mapping=photoTextures?.faces[chunk.id]
                    try writer.list("texCoord2f[] primvars:st",count:originalIndices.count,suffix:" (interpolation = \"faceVarying\")") { index in
                        let local=selected[index/3],value=mapping?[local] ?? .init()
                        let uv:SIMD2<Float>
                        if let detail=photoDetail,let tile=detail.tiles[chunk.id]?[local] { uv=detail.uv(tile:tile,corner:index%3) }
                        else if value.source>=0 { uv=index%3==0 ? value.a:index%3==1 ? value.b:value.c }
                        else {
                            let face=firstFace+local
                            uv=SIMD2((Float(face%atlasSide)+0.5)/Float(atlasSide),(Float(face/atlasSide)+0.5)/Float(atlasSide))
                        }
                        return "("+number(uv.x)+", "+number(uv.y)+")"
                    }
                    var subsets:[Int:[Int]]=[:]
                    for (index,face) in selected.enumerated() {
                        let key=photoDetail?.tiles[chunk.id]?[face] == nil ? Int(mapping?[face].source ?? -1):20
                        subsets[key,default:[]].append(index)
                    }
                    try writer.append("uniform token subsetFamily:materialBind:familyType = \"partition\"\n")
                    for key in subsets.keys.sorted() {
                        let material=key==20 ? "PhotoDetail":key<0 ? "ObservedColour":"Reference_\(key)"
                        try writer.append("def GeomSubset \"Faces_\(key+1)\" (prepend apiSchemas = [\"MaterialBindingAPI\"]) {\nuniform token elementType = \"face\"\nuniform token familyName = \"materialBind\"\n")
                        let selectedFaces=subsets[key]!
                        try writer.list("int[] indices",count:selectedFaces.count) { String(selectedFaces[$0]) }
                        try writer.append("rel material:binding = </SolidScan/Materials/\(material)>\n}\n")
                    }
                } else {
                    try writer.list("texCoord2f[] primvars:st", count: selected.count, suffix: " (interpolation = \"faceVarying\")") { index in
                        let face = firstFace + selected[index]
                        return "(" + number((Float(face % atlasSide) + 0.5) / Float(atlasSide)) + ", " + number((Float(face / atlasSide) + 0.5) / Float(atlasSide)) + ")"
                    }
                    try writer.list("int[] primvars:st:indices", count: originalIndices.count) { String($0 / 3) }
                }
                try writer.append("}\n")
                if objectIndex != nil { try writer.append("}\n") }
            }
            firstFace += faces
        }
        try writer.append("}\n"); try writer.close()
    }
    private static func number(_ value: Float) -> String {
        String(format: "%.9g", locale: Locale(identifier: "en_US_POSIX"), value == 0 ? 0 : value)
    }
    private static func tuple(_ values: [Float]) -> String { "(" + values.map(number).joined(separator: ", ") + ")" }
}

enum SolidScanMeshError: LocalizedError {
    case limit, invalidGeometry, empty, destination, encoding
    var errorDescription: String? {
        switch self {
        case .limit: return "实体扫描超出本机模型预算，请缩小扫描范围后重试。原房间保留。"
        case .invalidGeometry: return "实体扫描的网格或颜色记录无效，未替换原房间。"
        case .empty: return "尚未获取可用的实体表面，请缓慢移动手机继续扫描。"
        case .destination: return "实体模型的保存位置不可用，原房间保留。"
        case .encoding: return "实体扫描颜色编码失败，原房间保留。"
        }
    }
}

private final class SolidScanTextWriter {
    private var handle: FileHandle?
    private var bytes = 0
    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SolidScanMeshError.destination }
        handle = try FileHandle(forWritingTo: url)
    }
    func append(_ string: String) throws {
        try Task.checkCancellation()
        let data = Data(string.utf8)
        guard bytes <= SolidScanSnapshot.maxArchiveBytes - data.count, let handle else { throw SolidScanMeshError.limit }
        try handle.write(contentsOf: data); bytes += data.count
    }
    func list(_ name: String, count: Int, suffix: String = "", value: (Int) -> String) throws {
        try append(name + " = [")
        var buffer = ""
        for index in 0..<count {
            if index > 0 { buffer += ", " }; buffer += value(index)
            if buffer.utf8.count >= 32_768 { try append(buffer); buffer.removeAll(keepingCapacity: true) }
        }
        try append(buffer + "]" + suffix + "\n")
    }
    func close() throws { try handle?.close(); handle = nil }
}

/// Stored ZIP with 64-byte aligned file data; streams both CRC and file bodies.
/// This exporter deliberately does not use the RoomPlan layer reader's 20 MB cap.
enum SolidScanStoredArchive {
    /// Read one fixed entry, bounded by the central directory and its matching
    /// local header. No extraction, path traversal or decompression is involved.
    static func entry(_ requested:String,in url:URL,maximumBytes:Int)throws->Data? {
        guard requested==SolidScanRecovery.entryName,(1...SolidScanRecovery.maximumLayerBytes).contains(maximumBytes) else { throw SolidScanMeshError.destination }
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true,let size=values.fileSize,
              size>=22,size<=SolidScanSnapshot.maxRecoverableArchiveBytes else { throw SolidScanMeshError.invalidGeometry }
        let input=try FileHandle(forReadingFrom:url);defer { try? input.close() }
        func read(_ offset:Int,_ count:Int)throws->Data {
            guard offset>=0,count>=0,offset<=size-count else { throw SolidScanMeshError.encoding }
            try input.seek(toOffset:UInt64(offset))
            guard let data=try input.read(upToCount:count),data.count==count else { throw SolidScanMeshError.encoding };return data
        }
        func uint(_ data:Data,_ p:Int,_ count:Int)->Int { (0..<count).reduce(0) { $0 | Int(data[p+$1])<<($1*8) } }
        let end=try read(size-22,22),count=uint(end,10,2),central=uint(end,16,4),length=uint(end,12,4)
        guard uint(end,0,4)==0x06054b50,uint(end,4,2)==0,uint(end,6,2)==0,
              (1...SolidScanArchiveLimits.maximumEntries).contains(count),uint(end,8,2)==count,uint(end,20,2)==0,
              length<=65_536,central>=0,central+length==size-22 else { throw SolidScanMeshError.encoding }
        var cursor=central,names=Set<String>(),expectedLocal=0,result:Data?
        for _ in 0..<count {
            try Task.checkCancellation()
            let header=try read(cursor,46),n=uint(header,28,2),e=uint(header,30,2),c=uint(header,32,2)
            guard uint(header,0,4)==0x02014b50,uint(header,8,2)==0,uint(header,10,2)==0,
                  uint(header,34,2)==0,(1...240).contains(n),cursor+46+n+e+c<=central+length else { throw SolidScanMeshError.encoding }
            guard let name=String(data:try read(cursor+46,n),encoding:.utf8),ScanStructureArchive.validName(name),names.insert(name).inserted else { throw SolidScanMeshError.encoding }
            let offset=uint(header,42,4),bytes=uint(header,20,4),checksum=uint(header,16,4),local=try read(offset,30)
            let extra=uint(local,28,2),start=offset+30+n+extra
            guard offset==expectedLocal,bytes>0,bytes==uint(header,24,4),start%64==0,start<=central-bytes,
                  uint(local,0,4)==0x04034b50,uint(local,6,2)==0,uint(local,8,2)==0,uint(local,14,4)==checksum,
                  uint(local,18,4)==bytes,uint(local,22,4)==bytes,uint(local,26,2)==n,
                  try read(offset+30,n)==Data(name.utf8) else { throw SolidScanMeshError.encoding }
            if name==requested {
                guard bytes<=maximumBytes else { throw SolidScanMeshError.limit }
                try input.seek(toOffset:UInt64(start))
                var data=Data(capacity:bytes),remaining=bytes,crc:UInt32=0
                while remaining>0 {
                    try Task.checkCancellation()
                    guard let block=try input.read(upToCount:min(1_048_576,remaining)),!block.isEmpty else { throw SolidScanMeshError.encoding }
                    data.append(block);remaining-=block.count
                    crc=ScanArchiveCRC32.update(crc,data:block)
                }
                guard Int(crc)==checksum else { throw SolidScanMeshError.encoding };result=data
            }
            expectedLocal=start+bytes;cursor+=46+n+e+c
        }
        guard cursor==central+length,expectedLocal==central else { throw SolidScanMeshError.encoding }
        return result
    }
    /// Bounded prefix of this exporter's root layer. Stream the whole root CRC
    /// before trusting metadata, without extracting files or retaining the layer.
    static func rootLayerPrefix(_ url:URL,maximumBytes:Int)throws->Data {
        guard url.isFileURL,(1...256_000).contains(maximumBytes) else { throw SolidScanMeshError.destination }
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true,let size=values.fileSize,
              size>=22,size<=SolidScanSnapshot.maxRecoverableArchiveBytes else { throw SolidScanMeshError.invalidGeometry }
        let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() }
        guard let header=try handle.read(upToCount:30),header.count==30 else { throw SolidScanMeshError.invalidGeometry }
        func uint(_ p:Int,_ count:Int)->UInt32 { (0..<count).reduce(0) { $0 | UInt32(header[p+$1])<<UInt32($1*8) } }
        let length=Int(uint(18,4)),nameLength=Int(uint(26,2)),extra=Int(uint(28,2)),start=30+nameLength+extra
        guard uint(0,4)==0x04034b50,uint(6,2)==0,uint(8,2)==0,length==Int(uint(22,4)),length>0,
              nameLength<=240,nameLength>0,start%64==0,start<=size-length-22,
              let name=try handle.read(upToCount:nameLength),String(data:name,encoding:.utf8)=="SolidScan.usda" else { throw SolidScanMeshError.invalidGeometry }
        try handle.seek(toOffset:UInt64(start))
        var remaining=length,prefix=Data(),checksum:UInt32=0
        while remaining>0 {
            try Task.checkCancellation()
            guard let block=try handle.read(upToCount:min(1_048_576,remaining)),!block.isEmpty else { throw SolidScanMeshError.invalidGeometry }
            if prefix.count<maximumBytes { prefix.append(block.prefix(maximumBytes-prefix.count)) }
            checksum=ScanArchiveCRC32.update(checksum,data:block)
            remaining-=block.count
        }
        guard checksum == uint(14,4) else { throw SolidScanMeshError.invalidGeometry }
        return prefix
    }
    static func write(_ files: [(name: String, url: URL)], to url: URL) throws {
        guard !files.isEmpty,files.count<=SolidScanArchiveLimits.maximumEntries,Set(files.map(\.name)).count==files.count,
              files.allSatisfy({ ScanStructureArchive.validName($0.name) }) else { throw SolidScanMeshError.encoding }
        let recoveryBytes=try SolidScanArchiveLimits.recoveryBytes(files.map { ($0.name,try $0.url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) })
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SolidScanMeshError.destination }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var position = 0, central = Data()
        func write(_ data: Data) throws {
            guard position <= SolidScanSnapshot.maxArchiveBytes + recoveryBytes - data.count else { throw SolidScanMeshError.limit }
            try output.write(contentsOf: data); position += data.count
        }
        for file in files {
            try Task.checkCancellation()
            let size = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size < SolidScanSnapshot.maxArchiveBytes else { throw SolidScanMeshError.limit }
            let checksum = try crc(file.url), offset = position, name = Data(file.name.utf8)
            var pad = (64 - (offset + 30 + name.count) % 64) % 64
            if pad > 0 && pad < 4 { pad += 64 }
            var local = Data()
            u32(0x04034b50, &local); u16(20, &local); u16(0, &local); u16(0, &local); u16(0, &local); u16(0x21, &local)
            u32(checksum, &local); u32(UInt32(size), &local); u32(UInt32(size), &local); u16(UInt16(name.count), &local); u16(UInt16(pad), &local); local.append(name)
            if pad > 0 { u16(0x1986, &local); u16(UInt16(pad - 4), &local); local.append(Data(repeating: 0, count: pad - 4)) }
            try write(local)
            let input = try FileHandle(forReadingFrom: file.url)
            do {
                var written = 0
                while true {
                    let count=try autoreleasepool { () throws -> Int in
                        guard let block=try input.read(upToCount:1_048_576),!block.isEmpty else { return 0 }
                        try Task.checkCancellation();try write(block);return block.count
                    }
                    if count==0 { break };written+=count
                }
                try input.close()
                guard written == size else { throw SolidScanMeshError.encoding }
            } catch { try? input.close(); throw error }
            u32(0x02014b50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0x21, &central)
            u32(checksum, &central); u32(UInt32(size), &central); u32(UInt32(size), &central); u16(UInt16(name.count), &central)
            u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central); u32(0, &central); u32(UInt32(offset), &central); central.append(name)
        }
        let centralOffset = position
        try write(central)
        var end = Data()
        u32(0x06054b50, &end); u16(0, &end); u16(0, &end); u16(UInt16(files.count), &end); u16(UInt16(files.count), &end)
        u32(UInt32(central.count), &end); u32(UInt32(centralOffset), &end); u16(0, &end)
        try write(end); try output.synchronize()
    }
    private static func crc(_ url: URL) throws -> UInt32 {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var result: UInt32 = 0
        while true {
            let count=try autoreleasepool { () throws -> Int in
                guard let data=try handle.read(upToCount:1_048_576),!data.isEmpty else { return 0 }
                try Task.checkCancellation();result=ScanArchiveCRC32.update(result,data:data);return data.count
            }
            if count==0 { break }
        }
        return result
    }
    private static func u16(_ value: UInt16, _ data: inout Data) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
    private static func u32(_ value: UInt32, _ data: inout Data) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
}

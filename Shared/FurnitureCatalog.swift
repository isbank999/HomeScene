import Foundation

/// Deliberately small, schematic models. The scan supplies size and placement;
/// these recipes supply a clean silhouette rather than an inferred replica.
enum FurnitureCatalogKind: String, Codable, CaseIterable {
    case chair, sofa, table, bed, cabinet, shelf
    case stool, coffeeTable, nightstand, desk, floorLamp, pendantLamp

    var title: String {
        switch self {
        case .chair: return "椅子"
        case .sofa: return "沙发"
        case .table: return "桌子"
        case .bed: return "床"
        case .cabinet: return "储物柜"
        case .shelf: return "开放书架"
        case .stool: return "凳子"
        case .coffeeTable: return "茶几"
        case .nightstand: return "床头柜"
        case .desk: return "书桌"
        case .floorLamp: return "落地灯"
        case .pendantLamp: return "吊灯"
        }
    }

    /// Convenient starting estimates for manual placement; never physical measurements.
    var defaultDimensions: [Double] {
        switch self {
        case .chair: return [0.48, 0.88, 0.52]
        case .sofa: return [2.0, 0.85, 0.9]
        case .table: return [1.4, 0.75, 0.8]
        case .bed: return [1.8, 1.0, 2.1]
        case .cabinet: return [0.9, 1.2, 0.4]
        case .shelf: return [0.9, 1.8, 0.32]
        case .stool: return [0.4, 0.45, 0.4]
        case .coffeeTable: return [1.1, 0.42, 0.6]
        case .nightstand: return [0.48, 0.55, 0.4]
        case .desk: return [1.2, 0.75, 0.6]
        case .floorLamp: return [0.4, 1.65, 0.4]
        case .pendantLamp: return [0.5, 0.45, 0.5]
        }
    }

    /// Appearance only: a catalog lamp neither illuminates the scene nor controls HomeKit.
    var isLight: Bool { self == .floorLamp || self == .pendantLamp }

    static func suggested(for category: String) -> FurnitureCatalogKind? {
        switch category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chair": return .chair
        case "sofa": return .sofa
        case "table": return .table
        case "bed": return .bed
        case "storage", "cabinet": return .cabinet
        case "shelf": return .shelf
        default: return nil
        }
    }
}

enum FurnitureCatalogPalette: String, Codable, CaseIterable {
    case warmNeutral, naturalWood, coolNeutral

    var title: String {
        switch self {
        case .warmNeutral: return "暖白米色"
        case .naturalWood: return "自然木色"
        case .coolNeutral: return "清浅灰蓝"
        }
    }

    /// Linear RGB values for an opaque, nonmetallic UsdPreviewSurface.
    fileprivate var colors: [(String, [Double])] {
        switch self {
        case .warmNeutral:
            return [("body", [0.72, 0.65, 0.55]), ("accent", [0.88, 0.83, 0.73]), ("wood", [0.33, 0.21, 0.12])]
        case .naturalWood:
            return [("body", [0.49, 0.32, 0.18]), ("accent", [0.79, 0.75, 0.64]), ("wood", [0.27, 0.16, 0.08])]
        case .coolNeutral:
            return [("body", [0.34, 0.43, 0.49]), ("accent", [0.72, 0.78, 0.79]), ("wood", [0.24, 0.27, 0.28])]
        }
    }
}

struct FurnitureCatalogPart: Equatable {
    let name: String
    let center: [Double]
    let dimensions: [Double]
    let material: String
    let cornerRadius: Double

    var minimum: [Double] { zip(center, dimensions).map { $0 - $1 / 2 } }
    var maximum: [Double] { zip(center, dimensions).map { $0 + $1 / 2 } }
}

struct FurnitureCatalogRecipe: Equatable {
    let kind: FurnitureCatalogKind
    let palette: FurnitureCatalogPalette
    /// X/Y/Z in meters: width, height, depth. Origin is on the floor, centered in X/Z.
    let dimensions: [Double]
    var silhouette: FurnitureCatalogSilhouette = .original
    /// A sampled sRGB reference; nil preserves the shipped catalog palette.
    var referenceColor: FurnitureSurfaceColor? = nil
    /// Independently observed portions of a bed; nil preserves existing bytes.
    var bedAppearance: BedAppearanceRecipe? = nil
    /// Independently photographed chair or desk portions; nil keeps old bytes.
    var seatingAppearance: SeatingAppearanceRecipe? = nil

    var isValid: Bool {
        dimensions.count == 3 && dimensions.allSatisfy { $0.isFinite && (0.05...20).contains($0) } && (referenceColor?.isValid ?? true)
            && (bedAppearance.map { kind == .bed && $0.isValid } ?? true)
            && (seatingAppearance.map { kind == $0.kind && $0.isValid && bedAppearance == nil } ?? true)
    }

    var parts: [FurnitureCatalogPart] {
        guard isValid else { return [] }
        let w = dimensions[0], h = dimensions[1], d = dimensions[2]
        var result: [FurnitureCatalogPart] = []
        func add(_ name: String, _ size: [Double], _ center: [Double], _ material: String) {
            let actual = [size[0] * w, size[1] * h, size[2] * d]
            result.append(FurnitureCatalogPart(name: name, center: [center[0] * w, center[1] * h, center[2] * d], dimensions: actual,
                                              material: material, cornerRadius: (actual.min() ?? 0) * 0.18))
        }
        func legs(height: Double, x: Double, z: Double, width: Double = 0.08, depth: Double = 0.08) {
            for (name, px, pz) in [("FrontLeft", -x, z), ("FrontRight", x, z), ("BackLeft", -x, -z), ("BackRight", x, -z)] {
                add("Leg" + name, [width, height, depth], [px, height / 2, pz], "wood")
            }
        }
        switch kind {
        case .chair:
            legs(height: 0.41, x: 0.39, z: 0.35)
            add("Seat", [1, 0.12, 0.84], [0, 0.47, 0.08], "accent")
            add("Back", [1, 0.47, 0.16], [0, 0.765, -0.42], "body")
        case .sofa:
            legs(height: 0.10, x: 0.40, z: 0.37, width: 0.07, depth: 0.10)
            add("Base", [1, 0.22, 1], [0, 0.21, 0], "body")
            add("Back", [1, 0.68, 0.18], [0, 0.66, -0.41], "body")
            add("ArmLeft", [0.12, 0.44, 0.82], [-0.44, 0.54, 0.09], "body")
            add("ArmRight", [0.12, 0.44, 0.82], [0.44, 0.54, 0.09], "body")
            for (name, x) in [("Left", -0.18), ("Right", 0.18)] {
                add("SeatCushion" + name, [0.35, 0.14, 0.74], [x, 0.39, 0.06], "accent")
                add("BackCushion" + name, [0.35, 0.48, 0.10], [x, 0.67, -0.27], "accent")
            }
        case .table:
            legs(height: 0.91, x: 0.40, z: 0.40)
            add("Top", [1, 0.09, 1], [0, 0.955, 0], "body")
            add("FrontRail", [0.88, 0.10, 0.05], [0, 0.85, 0.39], "wood")
            add("BackRail", [0.88, 0.10, 0.05], [0, 0.85, -0.39], "wood")
        case .bed:
            legs(height: 0.10, x: 0.40, z: 0.39, width: 0.10, depth: 0.08)
            add("Frame", [1, 0.24, 0.91], [0, 0.22, 0.045], "wood")
            add("Headboard", [1, 0.90, 0.09], [0, 0.55, -0.455], "body")
            add("Mattress", [0.96, 0.19, 0.84], [0, 0.435, 0.045], "accent")
            add("Cover", [0.97, 0.025, 0.56], [0, 0.5425, 0.17], "body")
            add("PillowLeft", [0.42, 0.08, 0.19], [-0.23, 0.57, -0.245], "accent")
            add("PillowRight", [0.42, 0.08, 0.19], [0.23, 0.57, -0.245], "accent")
        case .cabinet:
            add("Carcass", [1, 1, 0.92], [0, 0.5, -0.04], "body")
            add("DoorLeft", [0.475, 0.92, 0.04], [-0.2425, 0.5, 0.44], "accent")
            add("DoorRight", [0.475, 0.92, 0.04], [0.2425, 0.5, 0.44], "accent")
            add("HandleLeft", [0.025, 0.06, 0.04], [-0.045, 0.52, 0.48], "wood")
            add("HandleRight", [0.025, 0.06, 0.04], [0.045, 0.52, 0.48], "wood")
        case .shelf:
            add("SideLeft", [0.07, 1, 1], [-0.465, 0.5, 0], "wood")
            add("SideRight", [0.07, 1, 1], [0.465, 0.5, 0], "wood")
            add("Bottom", [0.86, 0.05, 1], [0, 0.025, 0], "body")
            add("Top", [0.86, 0.05, 1], [0, 0.975, 0], "body")
            add("BackPanel", [0.86, 0.90, 0.035], [0, 0.5, -0.4825], "accent")
            for (i, height) in [0.25, 0.5, 0.75].enumerated() {
                add("Shelf\(i)", [0.86, 0.035, 0.96], [0, height, 0], "body")
            }
        case .stool:
            legs(height: 0.86, x: 0.35, z: 0.35, width: 0.10, depth: 0.10)
            add("Seat", [1, 0.14, 1], [0, 0.93, 0], "accent")
        case .coffeeTable:
            legs(height: 0.82, x: 0.39, z: 0.36, width: 0.07, depth: 0.10)
            add("Top", [1, 0.18, 1], [0, 0.91, 0], "body")
            add("LowerShelf", [0.85, 0.06, 0.82], [0, 0.28, 0], "accent")
        case .nightstand:
            legs(height: 0.12, x: 0.38, z: 0.32, width: 0.10, depth: 0.10)
            add("Carcass", [1, 0.88, 0.90], [0, 0.56, -0.05], "body")
            for (name, y) in [("Lower", 0.35), ("Upper", 0.76)] {
                add("Drawer" + name, [0.90, 0.37, 0.06], [0, y, 0.43], "accent")
                add("Handle" + name, [0.25, 0.025, 0.04], [0, y, 0.48], "wood")
            }
        case .desk:
            legs(height: 0.91, x: 0.40, z: 0.40)
            add("Top", [1, 0.09, 1], [0, 0.955, 0], "body")
            add("BackPanel", [0.80, 0.35, 0.05], [0, 0.705, -0.39], "wood")
            add("DrawerBox", [0.28, 0.25, 0.72], [0.28, 0.785, 0.02], "body")
            add("DrawerFront", [0.25, 0.20, 0.03], [0.28, 0.78, 0.395], "accent")
            add("DrawerHandle", [0.09, 0.022, 0.025], [0.28, 0.79, 0.4225], "wood")
        case .floorLamp:
            add("Base", [0.78, 0.045, 0.78], [0, 0.0225, 0], "body")
            add("Stem", [0.06, 0.70, 0.06], [0, 0.395, 0], "wood")
            add("ShadeLeft", [0.04, 0.255, 1], [-0.48, 0.8375, 0], "accent")
            add("ShadeRight", [0.04, 0.255, 1], [0.48, 0.8375, 0], "accent")
            add("ShadeFront", [0.92, 0.255, 0.04], [0, 0.8375, 0.48], "accent")
            add("ShadeBack", [0.92, 0.255, 0.04], [0, 0.8375, -0.48], "accent")
            add("ShadeTop", [1, 0.035, 1], [0, 0.9825, 0], "accent")
            add("BulbProxy", [0.20, 0.08, 0.20], [0, 0.75, 0], "accent")
        case .pendantLamp:
            add("ShadeLeft", [0.04, 0.52, 1], [-0.48, 0.26, 0], "accent")
            add("ShadeRight", [0.04, 0.52, 1], [0.48, 0.26, 0], "accent")
            add("ShadeFront", [0.92, 0.52, 0.04], [0, 0.26, 0.48], "accent")
            add("ShadeBack", [0.92, 0.52, 0.04], [0, 0.26, -0.48], "accent")
            add("ShadeTop", [1, 0.04, 1], [0, 0.54, 0], "body")
            add("Cord", [0.025, 0.40, 0.025], [0, 0.76, 0], "wood")
            add("CeilingCanopy", [0.23, 0.04, 0.23], [0, 0.98, 0], "body")
            add("BulbProxy", [0.16, 0.13, 0.16], [0, 0.385, 0], "accent")
        }
        let baseShaped = silhouette.shaping(result, dimensions: dimensions)
        let shaped = seatingAppearance?.shaping(baseShaped, dimensions: dimensions) ?? baseShaped
        return shaped.map { part in
            FurnitureCatalogPart(name: part.name, center: part.center, dimensions: part.dimensions,
                                 material: seatingAppearance?.material(forPart:part.name,fallback:part.material)
                                    ?? bedAppearance?.material(forPart: part.name, fallback: part.material) ?? part.material, cornerRadius: part.cornerRadius)
        }
    }

    func writeUSDZ(to url: URL) throws {
        guard isValid, url.isFileURL, !url.hasDirectoryPath else {
            throw NSError(domain: "HomeScene.FurnitureCatalog", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "标准家具的长、宽、高须为 0.05–20 米，参考色须为有效的 #RRGGBB。"])
        }
        let source = makeUSD()
        let archive = FurnitureCatalogArchive.pack(Data(source.utf8), name: "furniture.usda")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try archive.write(to: url, options: .atomic)
    }

    /// Embed an existing catalog model in a room; preserve its material bindings.
    func roomFragment(name:String,transform:[Double],woodGrain:Bool=false)throws->String {
        guard isValid,transform.count==16,transform.allSatisfy(\.isFinite),
              !name.isEmpty,name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0==95 }) else { throw CocoaError(.coderInvalidValue) }
        let source=makeUSD(exactReference:true,woodGrain:woodGrain),marker="def Xform \"Furniture\" {"
        guard let range=source.range(of:marker) else { throw CocoaError(.coderInvalidValue) }
        let rows=(0..<4).map { row in "("+transform[(row*4)..<(row*4+4)].map(FurnitureCatalogUSD.number).joined(separator:",")+")" }.joined(separator:",")
        return String(source[range.lowerBound...])
            .replacingOccurrences(of:"/Furniture/",with:"/Room/\(name)/")
            .replacingOccurrences(of:marker,with:"def Xform \"\(name)\" {\n matrix4d xformOp:transform = (\(rows))\n uniform token[] xformOpOrder = [\"xformOp:transform\"]\n")
    }

    private func makeUSD(exactReference:Bool=false,woodGrain:Bool=false) -> String {
        func tuple(_ values: [Double]) -> String { "(" + values.map(FurnitureCatalogUSD.number).joined(separator: ", ") + ")" }
        var usd = """
        #usda 1.0
        (defaultPrim = "Furniture"
         metersPerUnit = 1
         upAxis = "Y")
        def Xform "Furniture" {
          def Scope "Materials" {
        """
        let baseColors = bedAppearance == nil && seatingAppearance == nil ? (referenceColor.flatMap { CartoonReferenceColor.palette($0.hex) } ?? palette.colors) : palette.colors
        // The offline room uses measured color without inventing warm wood legs.
        let measured:[(String,[Double])]? = exactReference ? referenceColor.flatMap { value in
            guard let n=UInt32(value.hex.dropFirst(),radix:16) else { return nil }
            let rgb=[16,8,0].map { shift -> Double in
                let c=Double((n >> shift)&255)/255
                return c<=0.04045 ? c/12.92:pow((c+0.055)/1.055,2.4)
            }
            return [("body",rgb),("accent",rgb.map{min(1,$0*0.92+0.035)}),("wood",rgb.map{$0*0.55})]
        }:nil
        let colors = (measured ?? baseColors) + (bedAppearance?.materialColors ?? []) + (seatingAppearance?.materialColors ?? [])
        for (name, color) in colors {
            let textured=woodGrain && ["body","accent","wood"].contains(name)
            let shaders=textured ? """

              def Shader "UV" {
                uniform token info:id = "UsdPrimvarReader_float2"
                token inputs:varname = "st"
                float2 outputs:result
              }
              def Shader "Grain" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @Library/grain-soft.png@
                token inputs:sourceColorSpace = "raw"
                token inputs:wrapS = "repeat"
                token inputs:wrapT = "repeat"
                float2 inputs:st.connect = </Furniture/Materials/\(name)/UV.outputs:result>
                float4 inputs:scale = (\(color.map(FurnitureCatalogUSD.number).joined(separator:",")),1)
                float3 outputs:rgb
              }
            """:""
            let diffuse=textured ? "color3f inputs:diffuseColor.connect = </Furniture/Materials/\(name)/Grain.outputs:rgb>":"color3f inputs:diffuseColor = \(tuple(color))"
            usd += """

            def Material "\(name)" {
              token outputs:surface.connect = </Furniture/Materials/\(name)/Surface.outputs:surface>\(shaders)
              def Shader "Surface" {
                uniform token info:id = "UsdPreviewSurface"
                \(diffuse)
                float inputs:roughness = 0.82
                float inputs:metallic = 0
                float inputs:opacity = 1
                token outputs:surface
              }
            }
            """
        }
        usd += "\n}\n"
        for part in (exactReference ? HomeMiniatureDetails.parts(self):parts) {
            let mesh: FurnitureCatalogUSD.Mesh
            if part.name == "Headboard", let profile = bedAppearance?.headboardMeshProfile {
                let headboard = BedHeadboardMesh.make(dimensions: part.dimensions, radius: part.cornerRadius, profile: profile)
                mesh = FurnitureCatalogUSD.Mesh(points: headboard.points, normals: headboard.normals, indices: headboard.indices)
            } else if exactReference,part.name.hasPrefix("Pillow") {
                mesh=HomeMiniatureDetails.pillow(part.dimensions)
            } else {
                mesh = FurnitureCatalogUSD.roundedBox(dimensions: part.dimensions, radius: part.cornerRadius)
            }
            let coordinates=woodGrain ? "\n texCoord2f[] primvars:st = ["+mesh.points.enumerated().map { i,p in
                let n=mesh.normals[i],u=abs(n[0])>0.5 ? p[2]:p[0],v=abs(n[1])>0.5 ? p[2]:p[1]
                return "(\(FurnitureCatalogUSD.number(u*2)),\(FurnitureCatalogUSD.number(v/1.8)))"
            }.joined(separator:",")+"] (interpolation = \"vertex\")":""
            usd += """

            def Mesh "\(part.name)" (prepend apiSchemas = ["MaterialBindingAPI"]) {
              double3 xformOp:translate = \(tuple(part.center))
              uniform token[] xformOpOrder = ["xformOp:translate"]
              uniform token subdivisionScheme = "none"
              uniform token orientation = "rightHanded"
              rel material:binding = </Furniture/Materials/\(part.material)>
              point3f[] points = [\(mesh.points.map(tuple).joined(separator: ", "))]
              int[] faceVertexCounts = [\(Array(repeating: "3", count: mesh.indices.count / 3).joined(separator: ", "))]
              int[] faceVertexIndices = [\(mesh.indices.map(String.init).joined(separator: ", "))]
              normal3f[] normals = [\(mesh.normals.map(tuple).joined(separator: ", "))] (interpolation = "vertex")\(coordinates)
            }
            """
        }
        return usd + "\n}\n"
    }
}

enum FurnitureCatalogUSD {
    /// Fixed POSIX formatting keeps decimal separators and exported bytes stable.
    static func number(_ value: Double) -> String {
        String(format: "%.9g", locale: Locale(identifier: "en_US_POSIX"), value == 0 ? 0 : value)
    }

    struct Mesh {
        var points: [[Double]] = []
        var normals: [[Double]] = []
        var indices: [Int] = []
    }

    /// Six beveled 3×3 face grids: 96 vertices / 108 triangles per part.
    /// Adjacent faces share the same analytic corner normal, so seams stay smooth.
    static func roundedBox(dimensions: [Double], radius: Double) -> Mesh {
        let half = dimensions.map { $0 / 2 }
        let inner = half.map { $0 - radius }
        var mesh = Mesh()
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            let us = [-half[u], -inner[u], inner[u], half[u]]
            let vs = [-half[v], -inner[v], inner[v], half[v]]
            for side in [-1.0, 1.0] {
                let base = mesh.points.count
                for j in 0..<4 {
                    for i in 0..<4 {
                        var point = [0.0, 0, 0]
                        point[axis] = side * half[axis]; point[u] = us[i]; point[v] = vs[j]
                        let nearest = (0..<3).map { max(-inner[$0], min(inner[$0], point[$0])) }
                        let delta = zip(point, nearest).map { $0 - $1 }
                        let length = sqrt(delta.reduce(0) { $0 + $1 * $1 })
                        let normal = delta.map { $0 / length }
                        mesh.points.append(zip(nearest, normal).map { $0 + $1 * radius })
                        mesh.normals.append(normal)
                    }
                }
                for j in 0..<3 {
                    for i in 0..<3 {
                        let a = base + j * 4 + i, b = a + 1, d = a + 4, c = d + 1
                        mesh.indices += side > 0 ? [a, b, c, a, c, d] : [a, c, b, a, d, c]
                    }
                }
            }
        }
        return mesh
    }
}

/// A single stored entry, with its data (not merely its header) 64-byte aligned.
private enum FurnitureCatalogArchive {
    static func pack(_ contents: Data, name: String) -> Data {
        let filename = Data(name.utf8)
        var crc: UInt32 = 0xffffffff
        for byte in contents {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        crc ^= 0xffffffff
        var data = Data()
        func u16(_ value: UInt16) { var n = value.littleEndian; withUnsafeBytes(of: &n) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var n = value.littleEndian; withUnsafeBytes(of: &n) { data.append(contentsOf: $0) } }
        var padding = (64 - (30 + filename.count) % 64) % 64
        if padding > 0 && padding < 4 { padding += 64 }
        u32(0x04034b50); u16(20); u16(0); u16(0); u16(0); u16(0x21)
        u32(crc); u32(UInt32(contents.count)); u32(UInt32(contents.count)); u16(UInt16(filename.count)); u16(UInt16(padding))
        data.append(filename)
        if padding > 0 { u16(0x1986); u16(UInt16(padding - 4)); data.append(Data(repeating: 0, count: padding - 4)) }
        data.append(contents)
        let centralOffset = data.count
        u32(0x02014b50); u16(20); u16(20); u16(0); u16(0); u16(0); u16(0x21)
        u32(crc); u32(UInt32(contents.count)); u32(UInt32(contents.count)); u16(UInt16(filename.count)); u16(0); u16(0); u16(0); u16(0)
        u32(0); u32(0); data.append(filename)
        let centralSize = data.count - centralOffset
        u32(0x06054b50); u16(0); u16(0); u16(1); u16(1); u32(UInt32(centralSize)); u32(UInt32(centralOffset)); u16(0)
        return data
    }
}

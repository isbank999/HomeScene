import XCTest
import CryptoKit

final class FurnitureCatalogTests: XCTestCase {
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("FurnitureCatalog-" + UUID().uuidString) }

    func testSuggestionsRecognizeOnlyExplicitSupportedCategories() {
        let expected: [String: FurnitureCatalogKind] = ["chair": .chair, "sofa": .sofa, "table": .table, "bed": .bed, "storage": .cabinet, "cabinet": .cabinet, "shelf": .shelf]
        for (category, kind) in expected { XCTAssertEqual(FurnitureCatalogKind.suggested(for: category), kind) }
        XCTAssertEqual(FurnitureCatalogKind.suggested(for: "  CHAIR\n"), .chair)
        for category in ["", "unknown", "sofaBed", "refrigerator", "television", "stove", "wall", "椅子", "table-extra", "light", "lamp", "floorLamp", "pendantLamp", "stool", "coffeeTable", "nightstand", "desk"] {
            XCTAssertNil(FurnitureCatalogKind.suggested(for: category), category)
        }
    }

    func testRecipesFitExactRequestedBoundsAndKeepPartsBounded() {
        for kind in FurnitureCatalogKind.allCases {
            for palette in FurnitureCatalogPalette.allCases {
                for dimensions in [[0.05, 0.05, 0.05], [2.4, 0.83, 0.9], [20, 0.05, 3.1]] {
                    let recipe = FurnitureCatalogRecipe(kind: kind, palette: palette, dimensions: dimensions)
                    XCTAssertTrue(recipe.isValid)
                    let parts = recipe.parts
                    XCTAssertTrue((5...16).contains(parts.count), kind.rawValue)
                    XCTAssertEqual(Set(parts.map(\.name)).count, parts.count)
                    let lower = (0..<3).map { axis in parts.map { $0.minimum[axis] }.min()! }
                    let upper = (0..<3).map { axis in parts.map { $0.maximum[axis] }.max()! }
                    for axis in 0..<3 {
                        XCTAssertEqual(lower[axis], axis == 1 ? 0 : -dimensions[axis] / 2, accuracy: 0.00000001, kind.rawValue)
                        XCTAssertEqual(upper[axis], axis == 1 ? dimensions[axis] : dimensions[axis] / 2, accuracy: 0.00000001, kind.rawValue)
                    }
                    for part in parts {
                        XCTAssertEqual(part.center.count, 3); XCTAssertEqual(part.dimensions.count, 3)
                        XCTAssertTrue(part.center.allSatisfy(\.isFinite))
                        XCTAssertTrue(part.dimensions.allSatisfy { $0 > 0 && $0.isFinite })
                        XCTAssertTrue(["body", "accent", "wood"].contains(part.material))
                        XCTAssertGreaterThan(part.cornerRadius, 0)
                        XCTAssertLessThan(part.cornerRadius, part.dimensions.min()! / 2)
                    }
                }
            }
        }
    }

    func testInvalidSizesCannotOverwriteExistingModel() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("existing.usdz"), sentinel = Data("keep-original".utf8)
        try sentinel.write(to: target)
        for kind in FurnitureCatalogKind.allCases {
            for dimensions in [[], [1], [1, 2], [1, 2, 3, 4], [0, 1, 1], [-1, 1, 1], [0.049, 1, 1], [20.01, 1, 1], [Double.nan, 1, 1], [1, Double.infinity, 1], [1, 1, -Double.infinity]] {
                let recipe = FurnitureCatalogRecipe(kind: kind, palette: .warmNeutral, dimensions: dimensions)
                XCTAssertFalse(recipe.isValid); XCTAssertTrue(recipe.parts.isEmpty)
                XCTAssertThrowsError(try recipe.writeUSDZ(to: target))
                XCTAssertEqual(try Data(contentsOf: target), sentinel)
            }
        }
        let valid = FurnitureCatalogRecipe(kind: .table, palette: .naturalWood, dimensions: [2, 0.75, 1])
        XCTAssertThrowsError(try valid.writeUSDZ(to: URL(string: "https://example.com/model.usdz")!))
        XCTAssertThrowsError(try valid.writeUSDZ(to: root.appendingPathComponent("folder", isDirectory: true)))
    }

    func testStoredUSDZIsAlignedDeterministicAndHasBoundMaterials() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        for kind in FurnitureCatalogKind.allCases {
          for palette in FurnitureCatalogPalette.allCases {
            let recipe = FurnitureCatalogRecipe(kind: kind, palette: palette, dimensions: [1.2, 0.9, 0.8])
            let basename = kind.rawValue + "-" + palette.rawValue
            let a = root.appendingPathComponent(basename + "-a.usdz"), b = root.appendingPathComponent(basename + "-b.usdz")
            try recipe.writeUSDZ(to: a); try recipe.writeUSDZ(to: b)
            let data = try Data(contentsOf: a), bytes = [UInt8](data)
            XCTAssertEqual(data, try Data(contentsOf: b)); XCTAssertLessThan(data.count, 500_000)
            func u16(_ p: Int) -> Int { Int(bytes[p]) | Int(bytes[p + 1]) << 8 }
            func u32(_ p: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[p + $1]) << (8 * $1) } }
            XCTAssertEqual(Array(bytes.prefix(4)), [0x50, 0x4b, 0x03, 0x04]); XCTAssertEqual(u16(8), 0)
            let offset = 30 + u16(26) + u16(28), length = u32(18)
            XCTAssertEqual(offset % 64, 0)
            XCTAssertEqual(Array(bytes[(offset + length)..<(offset + length + 4)]), [0x50, 0x4b, 0x01, 0x02])
            let usd = try XCTUnwrap(String(data: data.subdata(in: offset..<(offset + length)), encoding: .utf8))
            XCTAssertTrue(usd.hasPrefix("#usda 1.0")); XCTAssertTrue(usd.contains("metersPerUnit = 1")); XCTAssertTrue(usd.contains("upAxis = \"Y\""))
            XCTAssertFalse(usd.contains("@"))
            XCTAssertNil(usd.range(of:#"\b[+-]?(?:nan|inf(?:inity)?)\b"#,options:.regularExpression))
            XCTAssertEqual(usd.components(separatedBy: "def Mesh ").count - 1, recipe.parts.count)
            for name in ["body", "accent", "wood"] {
                XCTAssertTrue(usd.contains("def Material \"\(name)\""))
                XCTAssertTrue(usd.contains("</Furniture/Materials/\(name)/Surface.outputs:surface>"))
            }
            for part in recipe.parts { XCTAssertTrue(usd.contains("rel material:binding = </Furniture/Materials/\(part.material)>")) }
            if kind.isLight {
                XCTAssertNil(usd.range(of: #"\b(?:DistantLight|SphereLight|DiskLight|RectLight|CylinderLight|DomeLight|GeometryLight|LightAPI|ShapingAPI)\b"#, options: .regularExpression))
                XCTAssertFalse(usd.contains("inputs:emissiveColor"))
                XCTAssertFalse(usd.contains("inputs:intensity"))
                XCTAssertFalse(usd.contains("inputs:enableColorTemperature"))
            }
          }
        }
    }

    func testBeveledMeshHasFiniteUnitNormalsOutwardFacesAndExactSize() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let recipe = FurnitureCatalogRecipe(kind: .sofa, palette: .coolNeutral, dimensions: [2.1, 0.85, 0.9])
        let url = root.appendingPathComponent("mesh.usdz"); try recipe.writeUSDZ(to: url)
        let bytes = [UInt8](try Data(contentsOf: url))
        let offset = 30 + Int(bytes[26]) + Int(bytes[27]) * 256 + Int(bytes[28]) + Int(bytes[29]) * 256
        let length = (0..<4).reduce(0) { $0 | Int(bytes[18 + $1]) << (8 * $1) }
        let usd = String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
        let meshes = Array(usd.components(separatedBy: "def Mesh ").dropFirst())
        for (part, source) in zip(recipe.parts, meshes) {
            func numbers(_ attribute: String) throws -> [Double] {
                let text = try XCTUnwrap(source.range(of: attribute + " = ["))
                let end = try XCTUnwrap(source[text.upperBound...].firstIndex(of: "]"))
                return source[text.upperBound..<end].split { ", ()\n".contains($0) }.compactMap { Double($0) }
            }
            let points = try numbers("point3f[] points"), normals = try numbers("normal3f[] normals"), indices = try numbers("int[] faceVertexIndices").map(Int.init)
            XCTAssertEqual(points.count, 96 * 3); XCTAssertEqual(normals.count, points.count); XCTAssertEqual(indices.count, 108 * 3)
            XCTAssertTrue(points.allSatisfy(\.isFinite)); XCTAssertTrue(normals.allSatisfy(\.isFinite))
            for axis in 0..<3 {
                let coordinates = stride(from: axis, to: points.count, by: 3).map { points[$0] }
                XCTAssertEqual(coordinates.min()!, -part.dimensions[axis] / 2, accuracy: 0.00000001)
                XCTAssertEqual(coordinates.max()!, part.dimensions[axis] / 2, accuracy: 0.00000001)
            }
            for i in stride(from: 0, to: normals.count, by: 3) {
                XCTAssertEqual((0..<3).reduce(0) { $0 + normals[i + $1] * normals[i + $1] }, 1, accuracy: 0.00000001)
            }
            for t in stride(from: 0, to: indices.count, by: 3) {
                let a = indices[t] * 3, b = indices[t + 1] * 3, c = indices[t + 2] * 3
                XCTAssertTrue([a, b, c].allSatisfy { $0 >= 0 && $0 + 2 < points.count })
                let u = (0..<3).map { points[b + $0] - points[a + $0] }, v = (0..<3).map { points[c + $0] - points[a + $0] }
                let cross = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
                var facing = 0.0
                for axis in 0..<3 {
                    let normalSum = normals[a + axis] + normals[b + axis] + normals[c + axis]
                    facing += cross[axis] * normalSum
                }
                XCTAssertGreaterThan(facing, 0, part.name)
            }
        }
    }

    func testPaletteChangesOnlyMaterialsAndCasesRoundTrip() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        var exports: Set<Data> = []
        for palette in FurnitureCatalogPalette.allCases {
            let recipe = FurnitureCatalogRecipe(kind: .bed, palette: palette, dimensions: [1.8, 1, 2.1])
            XCTAssertEqual(recipe.parts, FurnitureCatalogRecipe(kind: .bed, palette: .warmNeutral, dimensions: recipe.dimensions).parts)
            let url = root.appendingPathComponent(palette.rawValue + ".usdz"); try recipe.writeUSDZ(to: url)
            exports.insert(try Data(contentsOf: url))
            XCTAssertEqual(try JSONDecoder().decode(FurnitureCatalogPalette.self, from: JSONEncoder().encode(palette)), palette)
        }
        XCTAssertEqual(exports.count, 3)
        for kind in FurnitureCatalogKind.allCases {
            XCTAssertEqual(try JSONDecoder().decode(FurnitureCatalogKind.self, from: JSONEncoder().encode(kind)), kind)
        }
    }

    func testManualDefaultsAndLampClassificationAreExplicitAndValid() throws {
        XCTAssertEqual(FurnitureCatalogKind.allCases.count, 12)
        let expected: [FurnitureCatalogKind: [Double]] = [
            .stool: [0.4, 0.45, 0.4], .coffeeTable: [1.1, 0.42, 0.6], .nightstand: [0.48, 0.55, 0.4],
            .desk: [1.2, 0.75, 0.6], .floorLamp: [0.4, 1.65, 0.4], .pendantLamp: [0.5, 0.45, 0.5]
        ]
        for kind in FurnitureCatalogKind.allCases {
            XCTAssertEqual(kind.isLight, kind == .floorLamp || kind == .pendantLamp)
            XCTAssertTrue(FurnitureCatalogRecipe(kind: kind, palette: .warmNeutral, dimensions: kind.defaultDimensions).isValid)
            XCTAssertFalse(kind.title.isEmpty)
            if let dimensions = expected[kind] { XCTAssertEqual(kind.defaultDimensions, dimensions) }
        }
        for raw in ["light", "lamp", "floor_lamp", "coffee_table", "unknown"] {
            XCTAssertThrowsError(try JSONDecoder().decode(FurnitureCatalogKind.self, from: JSONEncoder().encode(raw)))
        }
    }

    func testLegacySixCatalogUSDZBytesStayStable() throws {
        // Captured from the shipped six-type generator before adding manual variants.
        let expected: [FurnitureCatalogKind: String] = [
            .chair: "a040632ded59f671ebff3063b0ee27592c1502157001f276c66a9d9f24768231",
            .sofa: "7e011cf00cd69a0f8262894fc6d961ac66eba85ea2c9e74796d332add28338df",
            .table: "746aa4d153acb565d03a45c4509bf26953ee613196d7a1f6b05f9fffa8ee0755",
            .bed: "17d39d76432e828ba42e40316a6d87d7b56f53e6d422e6294ada80a7e5303b68",
            .cabinet: "4c874ecf8b38ff786942562315b78731bfdd150d07b519dfb0c63344affe9323",
            .shelf: "6f7941c8d661b9df42ddc8005722081a8465d426285059c1e5d07d1b1d480143"
        ]
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        for (kind, digest) in expected {
            let url = root.appendingPathComponent(kind.rawValue + ".usdz")
            try FurnitureCatalogRecipe(kind: kind, palette: .warmNeutral, dimensions: [1.8, 1, 0.9]).writeUSDZ(to: url)
            let actual = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(actual, digest, kind.rawValue)
        }
    }
}

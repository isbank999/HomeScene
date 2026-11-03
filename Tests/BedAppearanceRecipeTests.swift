import XCTest
import CryptoKit

final class BedAppearanceRecipeTests: XCTestCase {
    private let arch = [0.66, 0.72, 0.84, 0.96, 1.0, 0.94, 0.80, 0.69, 0.64]

    func testIndependentObservedColorsRoundTripAndKeepUnknownPortionsUnknown() throws {
        let recipe = BedAppearanceRecipe(headboardHex: "#8C4F28", beddingHex: "#65A8E3", frameHex: "#493522", topProfile: arch)
        XCTAssertTrue(recipe.isValid)
        XCTAssertEqual(try JSONDecoder().decode(BedAppearanceRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
        let colors = Dictionary(uniqueKeysWithValues: recipe.materialColors)
        XCTAssertEqual(Set(colors.keys), ["bedHeadboard", "bedBedding", "bedFrame"])
        for (name, hex) in [("bedHeadboard", "#8C4F28"), ("bedBedding", "#65A8E3"), ("bedFrame", "#493522")] {
            let softened = try XCTUnwrap(CartoonReferenceColor.softened(hex)), value = try XCTUnwrap(UInt32(softened.dropFirst(), radix: 16))
            let expected = [Double((value >> 16) & 255), Double((value >> 8) & 255), Double(value & 255)].map { component -> Double in
                let srgb = component / 255
                return srgb <= 0.04045 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
            }
            XCTAssertEqual(try XCTUnwrap(colors[name]), expected)
        }
        XCTAssertGreaterThan(try XCTUnwrap(colors["bedBedding"])[2], try XCTUnwrap(colors["bedBedding"])[0])
        XCTAssertGreaterThan(try XCTUnwrap(colors["bedHeadboard"])[0], try XCTUnwrap(colors["bedHeadboard"])[2])
        let headboardOnly = BedAppearanceRecipe(headboardHex: "#8C4F28")
        XCTAssertEqual(headboardOnly.materialColors.map(\.0), ["bedHeadboard"])
        XCTAssertEqual(headboardOnly.material(forPart: "Headboard", fallback: "body"), "bedHeadboard")
        for name in ["Mattress", "Cover", "PillowLeft", "PillowRight", "QuiltFold", "Frame", "LegBackLeft"] {
            XCTAssertEqual(headboardOnly.material(forPart: name, fallback: "unknown"), "unknown")
        }
    }

    func testRejectsNoEvidenceMalformedColorsAndUnboundedOrUnnormalizedProfiles() {
        XCTAssertFalse(BedAppearanceRecipe().isValid)
        for bad in ["red", "#GGFF00", "#123", "#12345678", "123456", "#12 456"] {
            XCTAssertFalse(BedAppearanceRecipe(headboardHex: bad).isValid)
        }
        let invalidProfiles: [[Double]] = [[], Array(repeating: 1.0, count: 8), Array(repeating: 1.0, count: 10), Array(repeating: 0.8, count: 9),
                                          [0.1] + Array(repeating: 1.0, count: 8), [1.01] + Array(repeating: 1.0, count: 8),
                                          [Double.nan] + Array(repeating: 1.0, count: 8), [Double.infinity] + Array(repeating: 1.0, count: 8)]
        for bad in invalidProfiles {
            XCTAssertFalse(BedAppearanceRecipe(topProfile: bad).isValid)
        }
        XCTAssertTrue(BedAppearanceRecipe(topProfile: Array(repeating: 1, count: 17)).isValid)
        XCTAssertTrue(BedAppearanceRecipe(headboardStyleHint: .arched).isValid)
        XCTAssertFalse(BedAppearanceRecipe(topProfile: arch, headboardStyleHint: .arched).isValid)
        XCTAssertFalse(FurnitureCatalogRecipe(kind: .chair, palette: .warmNeutral, dimensions: [1, 1, 1], bedAppearance: .init(beddingHex: "#FFFFFF")).isValid)
    }

    func testRecipeMapsEachBedPartToItsOwnRoleAndPreservesGeometryEnvelope() {
        let evidence = BedAppearanceRecipe(headboardHex: "#8C4F28", beddingHex: "#65A8E3", frameHex: "#493522", topProfile: arch)
        for silhouette in [FurnitureCatalogSilhouette.original, .soft, .slender] {
            let plain = FurnitureCatalogRecipe(kind: .bed, palette: .warmNeutral, dimensions: [1.8, 1, 2.1], silhouette: silhouette)
            let photo = FurnitureCatalogRecipe(kind: .bed, palette: .warmNeutral, dimensions: plain.dimensions, silhouette: silhouette, bedAppearance: evidence)
            XCTAssertEqual(plain.parts.count, photo.parts.count)
            for (old, new) in zip(plain.parts, photo.parts) {
                XCTAssertEqual(old.name, new.name); XCTAssertEqual(old.center, new.center); XCTAssertEqual(old.dimensions, new.dimensions)
                if new.name == "Headboard" { XCTAssertEqual(new.material, "bedHeadboard") }
                else if new.name == "Frame" || new.name.hasPrefix("Leg") { XCTAssertEqual(new.material, "bedFrame") }
                else { XCTAssertEqual(new.material, "bedBedding") }
            }
        }
    }

    func testProfileBecomesClosedBeveledNonBoxGeometryWithOutwardFacesAndBoundedCost() {
        for profile in [arch, [1, 0.8, 0.6, 0.4, 0.2, 0.4, 0.6, 0.8, 1], Array(repeating: 1, count: 17),BedHeadboardStyleHint.dipped.templateProfile] {
            for size in [[1.8, 0.9, 0.13], [20.0, 0.05, 3.0], [0.05, 20, 0.05]] {
                let mesh = BedHeadboardMesh.make(dimensions: size, radius: size.min()! * 0.42, profile: profile)
                XCTAssertEqual(mesh.points.count, profile.count * 8)
                XCTAssertEqual(mesh.points.count, mesh.normals.count)
                XCTAssertLessThan(mesh.indices.count / 3 + 11 * 108, 3000)
                for axis in 0..<3 {
                    XCTAssertEqual(mesh.points.map { $0[axis] }.min()!, -size[axis] / 2, accuracy: 0.000000001)
                    XCTAssertEqual(mesh.points.map { $0[axis] }.max()!, size[axis] / 2, accuracy: 0.000000001)
                }
                var edges: [String: Int] = [:]
                for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
                    let indices = Array(mesh.indices[triangle..<(triangle + 3)])
                    for index in indices { XCTAssertTrue(mesh.points.indices.contains(index)) }
                    for (a, b) in [(indices[0], indices[1]), (indices[1], indices[2]), (indices[2], indices[0])] {
                        edges["\(min(a,b)):\(max(a,b))", default: 0] += 1
                    }
                    let a = mesh.points[indices[0]], b = mesh.points[indices[1]], c = mesh.points[indices[2]]
                    let u = zip(b, a).map(-), v = zip(c, a).map(-)
                    let cross = [u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0]]
                    let facing = (0..<3).reduce(0.0) { sum, axis in
                        sum + cross[axis] * indices.reduce(0.0) { $0 + mesh.normals[$1][axis] }
                    }
                    XCTAssertGreaterThan(facing, 0)
                }
                XCTAssertTrue(edges.values.allSatisfy { $0 == 2 }, "Every edge belongs to exactly two triangles")
                for normal in mesh.normals {
                    XCTAssertTrue(normal.allSatisfy(\.isFinite))
                    XCTAssertEqual(normal.reduce(0) { $0 + $1*$1 }, 1, accuracy: 0.000000001)
                }
                let frontOuter = Array(mesh.points[(profile.count * 2)..<(profile.count * 4)])
                let top = Array(frontOuter.suffix(profile.count).reversed())
                for (point, sample) in zip(top, profile) { XCTAssertEqual(point[1], -size[1] / 2 + size[1] * sample, accuracy: 0.000000001) }
            }
        }
    }

    func testUSDZRetainsUnknownDefaultMaterialsAndOnlyHeadboardMeshChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BedAppearance-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = FurnitureCatalogRecipe(kind: .bed, palette: .warmNeutral, dimensions: [1.8, 1, 2.1], silhouette: .soft)
        var colored = base; colored.bedAppearance = .init(headboardHex: "#8C4F28", beddingHex: "#65A8E3")
        var shaped = colored; shaped.bedAppearance?.topProfile = arch
        func source(_ recipe: FurnitureCatalogRecipe, _ name: String) throws -> String {
            let target = root.appendingPathComponent(name + ".usdz"); try recipe.writeUSDZ(to: target)
            let bytes = [UInt8](try Data(contentsOf: target))
            let start = 30 + Int(bytes[26]) + Int(bytes[27]) * 256 + Int(bytes[28]) + Int(bytes[29]) * 256
            let length = (0..<4).reduce(0) { $0 | Int(bytes[18 + $1]) << (8 * $1) }
            return String(decoding: bytes[start..<(start + length)], as: UTF8.self)
        }
        let originalUSD = try source(base, "base"), coloredUSD = try source(colored, "colored"), shapedUSD = try source(shaped, "shaped")
        XCTAssertTrue(coloredUSD.contains("def Material \"bedHeadboard\"")); XCTAssertTrue(coloredUSD.contains("def Material \"bedBedding\""))
        XCTAssertFalse(coloredUSD.contains("def Material \"bedFrame\""))
        let colorMeshes = Array(coloredUSD.components(separatedBy: "def Mesh ").dropFirst())
        let shapeMeshes = Array(shapedUSD.components(separatedBy: "def Mesh ").dropFirst())
        for (old, new) in zip(colorMeshes, shapeMeshes) {
            if old.hasPrefix("\"Headboard\"") { XCTAssertNotEqual(old, new) }
            else { XCTAssertEqual(old, new) }
        }
        // A single whole-object sample must not leak into unknown bed roles.
        colored.referenceColor = .init(hex: "#FF0000")
        XCTAssertEqual(try source(colored, "color-with-unrelated-sample"), coloredUSD)
        let baseMaterials = originalUSD.components(separatedBy: "\n}\n")[0]
        XCTAssertTrue(coloredUSD.contains(baseMaterials))
    }

    func testMatchedStyleIsDistinctFromDirectlyObservedProfile() throws {
        let match = BedAppearanceRecipe(headboardStyleHint: .arched)
        XCTAssertNil(match.topProfile)
        XCTAssertEqual(match.headboardMeshProfile?.count, 17)
        XCTAssertEqual(match.headboardMeshProfile?.max(), 1)
        XCTAssertLessThan(match.headboardMeshProfile!.first!, match.headboardMeshProfile![8])
        let encoded = try JSONEncoder().encode(match)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["headboardStyleHint"] as? String, "arched")
        XCTAssertNil(object["topProfile"])
        XCTAssertEqual(try JSONDecoder().decode(BedAppearanceRecipe.self, from: encoded), match)
        XCTAssertEqual(BedAppearanceRecipe(headboardStyleHint: .straight).headboardMeshProfile, Array(repeating: 1, count: 9))
        let dipped=BedAppearanceRecipe(headboardStyleHint:.dipped)
        XCTAssertTrue(dipped.isValid);XCTAssertNil(dipped.topProfile)
        XCTAssertEqual(dipped.headboardMeshProfile?.first,1);XCTAssertEqual(dipped.headboardMeshProfile?.last,1)
        XCTAssertEqual(dipped.headboardMeshProfile?[8],0.88)
    }

    func testNilEvidenceRetainsShippedOriginalBedBytes() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("BedLegacy-" + UUID().uuidString + ".usdz")
        defer { try? FileManager.default.removeItem(at: target) }
        let recipe = FurnitureCatalogRecipe(kind: .bed, palette: .warmNeutral, dimensions: [1.8, 1, 0.9])
        try recipe.writeUSDZ(to: target)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: target)).map { String(format: "%02x", $0) }.joined(),
                       "17d39d76432e828ba42e40316a6d87d7b56f53e6d422e6294ada80a7e5303b68")
    }
}

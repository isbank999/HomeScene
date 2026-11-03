import XCTest
import CryptoKit

final class CartoonReferenceColorTests: XCTestCase {
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("CartoonReferenceColor-" + UUID().uuidString) }

    private func rgb(_ hex: String) -> [Double] {
        let n = UInt32(hex.dropFirst(), radix: 16)!
        return [Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255]
    }

    private func source(_ url: URL) throws -> String {
        let bytes = [UInt8](try Data(contentsOf: url))
        let offset = 30 + Int(bytes[26]) + Int(bytes[27]) * 256 + Int(bytes[28]) + Int(bytes[29]) * 256
        let count = (0..<4).reduce(0) { $0 | Int(bytes[18 + $1]) << (8 * $1) }
        return String(decoding: bytes[offset..<(offset + count)], as: UTF8.self)
    }

    func testSofteningKeepsBrightNeutralAndDarkReferencesDistinct() throws {
        XCTAssertEqual(CartoonReferenceColor.softened("#FFFFFF"), "#F0F0F0")
        XCTAssertEqual(CartoonReferenceColor.softened("#808080"), "#8A8A8A")
        XCTAssertEqual(CartoonReferenceColor.softened("#000000"), "#292929")
        let dark = rgb(try XCTUnwrap(CartoonReferenceColor.softened("#171E26")))
        XCTAssertLessThan(dark.max()!, 0.3)
        XCTAssertLessThan(dark[0], dark[2])
        let neutral = rgb(try XCTUnwrap(CartoonReferenceColor.softened("#E7E3DA")))
        XCTAssertGreaterThan(neutral.min()!, 0.8)
        XCTAssertLessThan(neutral.max()! - neutral.min()!, 0.05)
        XCTAssertEqual(CartoonReferenceColor.softened("#aabbcc"), CartoonReferenceColor.softened("#AABBCC"))
    }

    func testStrongReferenceHuesRemainRecognizableWithRestrainedSaturation() throws {
        for (input, channel) in [("#FF0000", 0), ("#00FF00", 1), ("#0000FF", 2)] {
            let result = rgb(try XCTUnwrap(CartoonReferenceColor.softened(input)))
            XCTAssertEqual(result.max(), result[channel])
            XCTAssertGreaterThan(result[channel] - result.min()!, 0.5)
            XCTAssertLessThan((result.max()! - result.min()!) / result.max()!, 0.63)
        }
    }

    func testPaletteConvertsSRGBToLinearAndKeepsRolesDistinct() throws {
        for hex in ["#FFFFFF", "#000000", "#808080", "#BB5143", "#274A7E", "#476C45", "#976D43"] {
            let palette = try XCTUnwrap(CartoonReferenceColor.palette(hex))
            XCTAssertEqual(palette.map(\.0), ["body", "accent", "wood"])
            let sRGB = rgb(try XCTUnwrap(CartoonReferenceColor.softened(hex)))
            for channel in 0..<3 {
                let encoded = sRGB[channel]
                let expected = encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
                // softened hex is rounded to a byte; USD retains full precision.
                XCTAssertEqual(palette[0].1[channel], expected, accuracy: 0.0045)
                XCTAssertGreaterThan(palette[1].1[channel], palette[0].1[channel])
            }
            XCTAssertNotEqual(palette[0].1, palette[2].1)
            XCTAssertNotEqual(palette[1].1, palette[2].1)
            XCTAssertTrue(palette.flatMap(\.1).allSatisfy { $0.isFinite && (0...1).contains($0) })
        }
        let gray = try XCTUnwrap(CartoonReferenceColor.palette("#808080"))[0].1[0]
        XCTAssertLessThan(gray, 0.3) // Writing the sRGB value directly would be > 0.5.
    }

    func testBrownReferencesUseRelatedDarkerWoodAndOtherHuesKeepWarmWood() throws {
        let brown = try XCTUnwrap(CartoonReferenceColor.palette("#976D43"))
        for channel in 0..<3 { XCTAssertLessThan(brown[2].1[channel], brown[0].1[channel]) }
        XCTAssertGreaterThan(brown[2].1[0], brown[2].1[1])
        XCTAssertGreaterThan(brown[2].1[1], brown[2].1[2])
        let blue = try XCTUnwrap(CartoonReferenceColor.palette("#274A7E"))
        let green = try XCTUnwrap(CartoonReferenceColor.palette("#476C45"))
        XCTAssertEqual(blue[2].1, green[2].1)
        XCTAssertGreaterThan(blue[2].1[0], blue[2].1[2])
    }

    func testInvalidHexIsRejectedWithoutCoercion() {
        for input in ["", "FFFFFF", "#fff", "#FFFFFFFF", "#GG0000", " #FFFFFF", "#FFFFFF\n", "#１２３４５６", "#00000💡"] {
            XCTAssertNil(CartoonReferenceColor.softened(input), input)
            XCTAssertNil(CartoonReferenceColor.palette(input), input)
        }
    }

    func testNilReferenceKeepsLegacyArchiveBytes() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let before = root.appendingPathComponent("legacy.usdz"), explicit = root.appendingPathComponent("explicit.usdz")
        let recipe = FurnitureCatalogRecipe(kind: .chair, palette: .warmNeutral, dimensions: [1.8, 1, 0.9])
        try recipe.writeUSDZ(to: before)
        var equivalent = recipe; equivalent.referenceColor = nil
        try equivalent.writeUSDZ(to: explicit)
        let bytes = try Data(contentsOf: before)
        XCTAssertEqual(bytes, try Data(contentsOf: explicit))
        XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), "a040632ded59f671ebff3063b0ee27592c1502157001f276c66a9d9f24768231")
        let usd = try source(before)
        XCTAssertTrue(usd.contains("color3f inputs:diffuseColor = (0.72, 0.65, 0.55)"))
        XCTAssertTrue(usd.contains("color3f inputs:diffuseColor = (0.88, 0.83, 0.73)"))
        XCTAssertTrue(usd.contains("color3f inputs:diffuseColor = (0.33, 0.21, 0.12)"))
    }

    func testReferenceChangesOnlyMaterialValuesAcrossEveryKindAndSilhouette() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        for kind in FurnitureCatalogKind.allCases {
            for silhouette in FurnitureCatalogSilhouette.allCases {
                let plain = FurnitureCatalogRecipe(kind: kind, palette: .coolNeutral, dimensions: kind.defaultDimensions, silhouette: silhouette)
                var colored = plain; colored.referenceColor = .init(hex: "#305B87")
                XCTAssertTrue(colored.isValid)
                XCTAssertEqual(colored.parts, plain.parts)
                let plainURL = root.appendingPathComponent("plain.usdz"), coloredURL = root.appendingPathComponent("colored.usdz")
                try plain.writeUSDZ(to: plainURL); try colored.writeUSDZ(to: coloredURL)
                let original = try source(plainURL), result = try source(coloredURL)
                XCTAssertNotEqual(original, result)
                XCTAssertEqual(Array(original.components(separatedBy: "def Mesh ").dropFirst()), Array(result.components(separatedBy: "def Mesh ").dropFirst()))
                for name in ["body", "accent", "wood"] {
                    XCTAssertTrue(result.contains("def Material \"\(name)\""))
                }
                XCTAssertEqual(result.components(separatedBy: "color3f inputs:diffuseColor = ").count - 1, 3)
            }
        }
    }

    func testInvalidReferenceCannotOverwriteAnExistingModel() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("existing.usdz"), sentinel = Data("original".utf8)
        try sentinel.write(to: url)
        var recipe = FurnitureCatalogRecipe(kind: .cabinet, palette: .warmNeutral, dimensions: [1, 1, 1])
        recipe.referenceColor = .init(hex: "#123")
        XCTAssertFalse(recipe.isValid)
        XCTAssertTrue(recipe.parts.isEmpty)
        XCTAssertThrowsError(try recipe.writeUSDZ(to: url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("参考色"))
        }
        XCTAssertEqual(try Data(contentsOf: url), sentinel)
    }
}

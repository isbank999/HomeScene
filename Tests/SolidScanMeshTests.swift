import XCTest
import CoreGraphics
import ImageIO
#if canImport(RealityKit)
import RealityKit
#endif

final class SolidScanMeshTests: XCTestCase {
    private let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("SolidScan-" + UUID().uuidString) }
    private func sample() -> SolidScanSnapshot {
        var transform = identity; transform[12] = 2; transform[13] = 0.5; transform[14] = -3
        return SolidScanSnapshot(chunks: [SolidMeshChunk(id: UUID(uuidString: "D6088458-A39C-4E2C-9E77-8FA9FE030218")!,
            transform: transform, positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0], [1, 1, 0]],
            normals: [[0, 0, 2], [0, 0, 2], [0, 0, 2], [0, 0, 2]], indices: [0, 1, 2, 1, 3, 2],
            faceColors: [0xd6321a, 0x147ad4], faceClassifications: [1, 3])])
    }

    func testValidationRemovesOnlyInvalidFacesAndKeepsCoordinatesColoursAndClassifications() throws {
        let chunk = SolidMeshChunk(id: UUID(), transform: identity,
            positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0], [.nan, 1, 0], [88, 99, 77]],
            normals: [], indices: [0, 1, 2, 0, 0, 2, 0, 1, 30, 0, 1, 3],
            faceColors: [0, 0xff0000, 0x00ff00, UInt32.max], faceClassifications: [2, 1, 3, 7])
        let result = try SolidScanSnapshot(chunks: [chunk]).validated()
        XCTAssertEqual(result.chunks.count, 1)
        XCTAssertEqual(result.chunks[0].id, chunk.id)
        XCTAssertEqual(result.chunks[0].transform, identity)
        XCTAssertEqual(result.chunks[0].positions, [[0, 0, 0], [1, 0, 0], [0, 1, 0]])
        XCTAssertEqual(result.chunks[0].indices, [0, 1, 2])
        XCTAssertEqual(result.chunks[0].faceColors, [0])
        XCTAssertEqual(result.chunks[0].faceClassifications, [2])
        XCTAssertEqual(result.statistics, .init(chunkCount: 1, vertexCount: 3, triangleCount: 1, colouredFaceCount: 1))
        XCTAssertEqual(try result.validated(), result)
    }

    func testLimitsAndMalformedRecordsFailWithoutTouchingDestination() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let output = root.appendingPathComponent("existing.usdz"), original = Data("original-scene".utf8)
        try original.write(to: output)
        let good = sample().chunks[0]
        var transform = identity; transform[15] = .nan
        let invalidTransform = SolidMeshChunk(id: UUID(), transform: transform, positions: good.positions, indices: good.indices)
        let invalidColour = SolidMeshChunk(id: UUID(), transform: identity, positions: good.positions, indices: good.indices, faceColors: [0x1ffffff, 0])
        let mismatchedClasses = SolidMeshChunk(id: UUID(), transform: identity, positions: good.positions, indices: good.indices, faceClassifications: [1])
        let incompleteTriangle = SolidMeshChunk(id: UUID(), transform: identity, positions: good.positions, indices: [0, 1, 2, 3])
        let tooManyVertices = SolidMeshChunk(id: UUID(), transform: identity,
            positions: Array(repeating: [0, 0, 0], count: SolidScanSnapshot.maxVertices + 1), indices: [0, 1, 2])
        for snapshot in [SolidScanSnapshot(chunks: []), .init(chunks: [good, good]),
                         .init(chunks: [invalidTransform]), .init(chunks: [invalidColour]),
                         .init(chunks: [mismatchedClasses]), .init(chunks: [incompleteTriangle]), .init(chunks: [tooManyVertices])] {
            XCTAssertThrowsError(try snapshot.exportUSDZ(to: output))
            XCTAssertEqual(try Data(contentsOf: output), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["existing.usdz"])
        }
        XCTAssertThrowsError(try sample().exportUSDZ(to: URL(string: "https://example.com/model.usdz")!))
        XCTAssertThrowsError(try sample().exportUSDZ(to: root.appendingPathComponent("wrong.json")))
        let link = root.appendingPathComponent("link.usdz")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        XCTAssertThrowsError(try sample().exportUSDZ(to: link))
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testStoredArchiveHasSRGBFaceTilesGeometryTransformAndNoGuessedSurfaces() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("room.usdz"), second = root.appendingPathComponent("same.usdz")
        let snapshot = sample()
        try snapshot.exportUSDZ(to: output); try snapshot.exportUSDZ(to: second)
        let data = try Data(contentsOf: output)
        XCTAssertEqual(data, try Data(contentsOf: second))
        // The independent strict reader verifies every local/central CRC and alignment.
        let entries = try ScanStructureArchive.read(data)
        XCTAssertEqual(entries.map(\.name), ["SolidScan.usda", "colours.png"])
        let source = try XCTUnwrap(String(data: entries[0].data, encoding: .utf8))
        XCTAssertTrue(source.contains("metersPerUnit = 1")); XCTAssertTrue(source.contains("upAxis = \"Y\""))
        XCTAssertTrue(source.contains("(2, 0.5, -3, 1)"))
        XCTAssertTrue(source.contains("HomeScene_Solid_Wall_")); XCTAssertTrue(source.contains("HomeScene_Solid_Ceiling_"))
        XCTAssertFalse(source.contains("HomeScene_Solid_Floor_"))
        XCTAssertEqual(source.components(separatedBy: "def Mesh ").count - 1, 2)
        XCTAssertEqual(source.components(separatedBy: "int[] faceVertexCounts = [3]").count - 1, 2)
        XCTAssertTrue(source.contains("inputs:sourceColorSpace = \"sRGB\""))
        XCTAssertTrue(source.contains("inputs:diffuseColor.connect"))
        XCTAssertTrue(source.contains("texCoord2f[] primvars:st = [(0.25, 0.25)]"))
        XCTAssertTrue(source.contains("texCoord2f[] primvars:st = [(0.75, 0.25)]"))
        XCTAssertTrue(source.contains("int[] primvars:st:indices = [0, 0, 0]"))
        XCTAssertFalse(source.contains("subLayers")); XCTAssertFalse(source.contains("payload"))
        let pixels = try atlasPixels(entries[1].data)
        XCTAssertEqual(pixels.width, 4); XCTAssertEqual(pixels.height, 4)
        XCTAssertEqual(Array(pixels.rgba[(2 * 4 * 4)..<(2 * 4 * 4 + 4)]), [0xd6, 0x32, 0x1a, 255])
        XCTAssertEqual(Array(pixels.rgba[(2 * 4 * 4 + 8)..<(2 * 4 * 4 + 12)]), [0x14, 0x7a, 0xd4, 255])
    }

    func testUnobservedFaceIsNeutralAndNotCountedAsObservedBlackIsPreserved() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let good = sample().chunks[0]
        let mixed = SolidMeshChunk(id: good.id, transform: identity, positions: good.positions,
            indices: good.indices, faceColors: [0, UInt32.max])
        let snapshot = try SolidScanSnapshot(chunks: [mixed]).validated()
        XCTAssertEqual(snapshot.statistics.colouredFaceCount, 1)
        let target = root.appendingPathComponent("unknown.usdz"); try snapshot.exportUSDZ(to: target)
        let entries = try ScanStructureArchive.read(Data(contentsOf: target)), pixels = try atlasPixels(entries[1].data)
        XCTAssertEqual(Array(pixels.rgba[32..<36]), [0, 0, 0, 255])
        XCTAssertEqual(Array(pixels.rgba[40..<44]), [153, 153, 153, 255])
        let withoutColour = SolidMeshChunk(id: good.id, transform: identity, positions: good.positions, indices: good.indices)
        XCTAssertEqual(try SolidScanSnapshot(chunks: [withoutColour]).validated().statistics.colouredFaceCount, 0)
        XCTAssertEqual(try JSONDecoder().decode(SolidScanSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }

    func testCancelledExportLeavesExistingFileAndNoStagingDirectory() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("keep.usdz"), original = Data("keep".utf8), snapshot = sample()
        try original.write(to: url)
        let cancelled = await Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { try snapshot.exportUSDZ(to: url); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["keep.usdz"])
    }

    #if canImport(RealityKit)
    @MainActor func testRealityKitDecodesActualTexturedMeshAndAnchorTranslation() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("fixture.usdz"); try sample().exportUSDZ(to: target)
        let model = try Entity.load(contentsOf: target)
        var nodes: [Entity] = []
        func visit(_ entity: Entity) {
            if entity.components[ModelComponent.self] != nil { nodes.append(entity) }
            for child in entity.children { visit(child) }
        }
        visit(model)
        XCTAssertEqual(nodes.count, 2)
        XCTAssertTrue(nodes.contains { $0.name.hasPrefix("HomeScene_Solid_Wall_") })
        XCTAssertTrue(nodes.contains { $0.name.hasPrefix("HomeScene_Solid_Ceiling_") })
        XCTAssertTrue(nodes.allSatisfy { !($0.components[ModelComponent.self]?.materials.isEmpty ?? true) })
        for material in nodes.flatMap({ $0.components[ModelComponent.self]!.materials }) {
            XCTAssertNotNil((material as? PhysicallyBasedMaterial)?.baseColor.texture)
        }
        let bounds = model.visualBounds(relativeTo: nil)
        XCTAssertEqual(bounds.min.x, 2, accuracy: 0.0001); XCTAssertEqual(bounds.max.x, 3, accuracy: 0.0001)
        XCTAssertEqual(bounds.min.y, 0.5, accuracy: 0.0001); XCTAssertEqual(bounds.max.y, 1.5, accuracy: 0.0001)
        XCTAssertEqual(bounds.min.z, -3, accuracy: 0.0001)
    }
    #endif

    private func atlasPixels(_ data: Data) throws -> (width: Int, height: Int, rgba: [UInt8]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let okay = rgba.withUnsafeMutableBytes { pointer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: pointer.baseAddress,
                width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        XCTAssertTrue(okay)
        return (image.width, image.height, rgba)
    }
}

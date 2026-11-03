import XCTest

final class FurnitureCatalogSilhouetteTests:XCTestCase {
    func testAllSilhouettesKeepExactEnvelopeAndBottomCenterForEveryKind() {
        for kind in FurnitureCatalogKind.allCases { for style in FurnitureCatalogSilhouette.allCases {
            for dims in [kind.defaultDimensions,[0.05,20,0.05],[20,0.05,4]] {
                let recipe=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:dims,silhouette:style)
                let original=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:dims)
                // Soft recipes may add one large readable layer; existing part
                // names and their material roles must remain addressable.
                XCTAssertEqual(Array(recipe.parts.prefix(original.parts.count)).map(\.name),original.parts.map(\.name))
                XCTAssertEqual(Array(recipe.parts.prefix(original.parts.count)).map(\.material),original.parts.map(\.material))
                if style != .soft { XCTAssertEqual(recipe.parts.count,original.parts.count) }
                XCTAssertEqual(Set(recipe.parts.map(\.name)).count,recipe.parts.count)
                XCTAssertTrue(recipe.parts.allSatisfy { ["body","accent","wood"].contains($0.material) })
                for axis in 0..<3 {
                    XCTAssertEqual(recipe.parts.map { $0.minimum[axis] }.min()!,axis==1 ? 0:-dims[axis]/2,accuracy:1e-9)
                    XCTAssertEqual(recipe.parts.map { $0.maximum[axis] }.max()!,axis==1 ? dims[axis]:dims[axis]/2,accuracy:1e-9)
                }
                for part in recipe.parts {
                    XCTAssertTrue(part.center.allSatisfy(\.isFinite));XCTAssertTrue(part.dimensions.allSatisfy { $0>0 && $0.isFinite })
                    XCTAssertGreaterThan(part.cornerRadius,0);XCTAssertLessThan(part.cornerRadius,part.dimensions.min()!/2)
                }
                if style != .original { XCTAssertNotEqual(recipe.parts,original.parts) }
            }
        } }
    }
    func testSoftBedKeepsQuiltAndFoldVisibleAboveMattress() throws {
        let parts=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:[1.8,1,2.1],silhouette:.soft).parts
        func get(_ name:String)throws->FurnitureCatalogPart { try XCTUnwrap(parts.first { $0.name==name }) }
        let mattress=try get("Mattress"),quilt=try get("Cover"),fold=try get("QuiltFold")
        XCTAssertGreaterThan(quilt.maximum[1],mattress.maximum[1]+0.05)
        XCTAssertLessThan(quilt.minimum[1],mattress.maximum[1])
        XCTAssertGreaterThan(fold.maximum[1],quilt.maximum[1]+0.02)
        XCTAssertLessThan(fold.minimum[1],quilt.maximum[1])
        XCTAssertEqual(fold.minimum[2],quilt.minimum[2],accuracy:1e-9)
        XCTAssertEqual(fold.material,"accent")
        for name in ["PillowLeft","PillowRight"] {
            let pillow=try get(name)
            XCTAssertGreaterThan(pillow.minimum[1],mattress.maximum[1]-0.01)
            XCTAssertGreaterThan(pillow.cornerRadius,0.04)
        }
    }
    func testSoftChairAndStorageHaveJoinedReadableLayers() throws {
        let chair=FurnitureCatalogRecipe(kind:.chair,palette:.coolNeutral,dimensions:[1,1,1],silhouette:.soft).parts
        let seat=try XCTUnwrap(chair.first { $0.name=="Seat" })
        let back=try XCTUnwrap(chair.first { $0.name=="Back" })
        let inset=try XCTUnwrap(chair.first { $0.name=="BackCushionInset" })
        XCTAssertGreaterThan(seat.maximum[1],back.minimum[1])
        XCTAssertLessThan(inset.minimum[2],back.maximum[2])
        XCTAssertGreaterThan(inset.maximum[2],back.maximum[2])
        for kind in [FurnitureCatalogKind.cabinet,.nightstand] {
            let parts=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:[1,1,1],silhouette:.soft).parts
            let shell=try XCTUnwrap(parts.first { $0.name=="Carcass" })
            let cap=try XCTUnwrap(parts.first { $0.name=="TopCap" })
            XCTAssertGreaterThan(cap.maximum[1],shell.maximum[1])
            XCTAssertLessThan(cap.minimum[1],shell.maximum[1])
            XCTAssertLessThan(shell.cornerRadius,shell.dimensions.min()!*0.2)
        }
    }
    func testSoftModelGeometryBudgetStaysSmallForEveryKind() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for kind in FurnitureCatalogKind.allCases {
            let recipe=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:kind.defaultDimensions,silhouette:.soft)
            XCTAssertLessThanOrEqual(recipe.parts.count,12,kind.rawValue)
            let url=root.appendingPathComponent(kind.rawValue+".usdz")
            try recipe.writeUSDZ(to:url)
            let bytes=[UInt8](try Data(contentsOf:url))
            let start=30+Int(bytes[26])+Int(bytes[27])*256+Int(bytes[28])+Int(bytes[29])*256
            let length=(0..<4).reduce(0) { $0 | Int(bytes[18+$1]) << (8*$1) }
            let meshes=String(decoding:bytes[start..<(start+length)],as:UTF8.self).components(separatedBy:"def Mesh ").dropFirst()
            XCTAssertEqual(meshes.count,recipe.parts.count)
            var vertices=0,triangles=0
            for mesh in meshes {
                func values(_ name:String)throws->[Double] {
                    let begin=try XCTUnwrap(mesh.range(of:name+" = [")),end=try XCTUnwrap(mesh[begin.upperBound...].firstIndex(of:"]"))
                    return mesh[begin.upperBound..<end].split { ", ()\n".contains($0) }.compactMap { Double($0) }
                }
                vertices += try values("point3f[] points").count/3
                triangles += try values("int[] faceVertexIndices").count/3
            }
            XCTAssertLessThanOrEqual(vertices,1152,kind.rawValue)
            XCTAssertLessThanOrEqual(triangles,1296,kind.rawValue)
        }
    }
    func testAllStyledAssetsAreDistinctDeterministicBoundedAndWithoutExternalAssetsOrLights() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for kind in FurnitureCatalogKind.allCases {
            var exports:Set<Data>=[]
            for style in FurnitureCatalogSilhouette.allCases {
                let recipe=FurnitureCatalogRecipe(kind:kind,palette:.naturalWood,dimensions:kind.defaultDimensions,silhouette:style)
                let a=root.appendingPathComponent("a.usdz"),b=root.appendingPathComponent("b.usdz")
                try recipe.writeUSDZ(to:a);try recipe.writeUSDZ(to:b)
                let data=try Data(contentsOf:a);XCTAssertEqual(data,try Data(contentsOf:b));XCTAssertLessThan(data.count,500_000)
                try FurnitureModelFiles.validate(a);exports.insert(data)
                let bytes=[UInt8](data),start=30+Int(bytes[26])+Int(bytes[27])*256+Int(bytes[28])+Int(bytes[29])*256
                let length=(0..<4).reduce(0) { $0 | Int(bytes[18+$1]) << (8*$1) }
                let usd=String(decoding:bytes[start..<(start+length)],as:UTF8.self)
                XCTAssertEqual(start%64,0);XCTAssertFalse(usd.contains("@"));XCTAssertFalse(usd.contains("inputs:emissiveColor"))
                XCTAssertNil(usd.range(of:#"\b(?:nan|inf|SphereLight|DistantLight|DomeLight|LightAPI)\b"#,options:.regularExpression))
            }
            XCTAssertEqual(exports.count,3,kind.rawValue)
        }
    }
    func testStyledMeshNormalsAndTriangleWindingRemainValidAtThinDimensions() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for style in [FurnitureCatalogSilhouette.soft,.slender] {
            let recipe=FurnitureCatalogRecipe(kind:.sofa,palette:.coolNeutral,dimensions:[2,0.05,0.7],silhouette:style)
            let url=root.appendingPathComponent("mesh.usdz");try recipe.writeUSDZ(to:url)
            let bytes=[UInt8](try Data(contentsOf:url)),start=30+Int(bytes[26])+Int(bytes[27])*256+Int(bytes[28])+Int(bytes[29])*256
            let length=(0..<4).reduce(0) { $0 | Int(bytes[18+$1]) << (8*$1) }
            let meshes=String(decoding:bytes[start..<(start+length)],as:UTF8.self).components(separatedBy:"def Mesh ").dropFirst()
            for mesh in meshes {
                func values(_ name:String)throws->[Double] {
                    let start=try XCTUnwrap(mesh.range(of:name+" = [")),end=try XCTUnwrap(mesh[start.upperBound...].firstIndex(of:"]"))
                    return mesh[start.upperBound..<end].split { ", ()\n".contains($0) }.compactMap { Double($0) }
                }
                let points=try values("point3f[] points"),normals=try values("normal3f[] normals"),indices=try values("int[] faceVertexIndices").map(Int.init)
                for i in stride(from:0,to:normals.count,by:3) { XCTAssertEqual((0..<3).reduce(0) { $0+normals[i+$1]*normals[i+$1] },1,accuracy:1e-8) }
                for i in stride(from:0,to:indices.count,by:3) {
                    let a=indices[i]*3,b=indices[i+1]*3,c=indices[i+2]*3
                    let u=(0..<3).map { points[b+$0]-points[a+$0] },v=(0..<3).map { points[c+$0]-points[a+$0] }
                    let cross=[u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]]
                    var facing:Double=0
                    for axis in 0..<3 {
                        let normalSum:Double=normals[a+axis]+normals[b+axis]+normals[c+axis]
                        facing += cross[axis]*normalSum
                    }
                    XCTAssertGreaterThan(facing,0)
                }
            }
        }
    }
}

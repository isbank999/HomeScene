import XCTest
import simd

final class OpeningFixtureTests:XCTestCase {
    private func opening(_ kind:ManualOpeningKind = .window,_ style:OpeningFixtureStyle = .windowSill)->ManualPlanOpening {
        var value=ManualPlanOpening(wallID:UUID(),kind:kind,width:1.2,height:1.3,sill:kind == .window ? 0.8:0)
        value.fixture = .init(style:style)
        return value
    }
    private func meshes(_ opening:ManualPlanOpening,sign:Double=1,transform:[Double]?=nil)throws->[ManualPlanMesh] {
        try OpeningFixtureBuilder.meshes(opening:opening,transform:transform ?? ManualPlanBuilder.matrix(x:0,y:opening.sill+opening.height/2,z:0),wallThickness:0.1,interiorSign:sign,prefix:"7")
    }
    private func part(_ part:String,in meshes:[ManualPlanMesh])throws->ManualPlanMesh {
        try XCTUnwrap(meshes.first { $0.name.hasSuffix("_"+part) })
    }
    private func world(_ p:SIMD3<Double>,_ t:[Double])->SIMD3<Double> {
        [t[0]*p.x+t[4]*p.y+t[8]*p.z+t[12],t[1]*p.x+t[5]*p.y+t[9]*p.z+t[13],t[2]*p.x+t[6]*p.y+t[10]*p.z+t[14]]
    }
    func testStylesRestrictKindAndSillDoesNotInventFloorWindowShelf() {
        XCTAssertEqual(OpeningFixtureStyle.styles(for:.opening),[.doorFrame])
        XCTAssertEqual(OpeningFixtureStyle.styles(for:.door),[.doorFrame,.doorPanel])
        XCTAssertEqual(OpeningFixtureStyle.styles(for:.window).count,4)
        for kind in ManualOpeningKind.allCases {
            for style in OpeningFixtureStyle.allCases {
                let o=opening(kind,style)
                XCTAssertEqual(o.fixture!.isValid(for:o),OpeningFixtureStyle.styles(for:kind).contains(style))
            }
        }
        var floorWindow=opening();floorWindow.sill=0.14
        XCTAssertFalse(floorWindow.fixture!.isValid(for:floorWindow))
        floorWindow.sill=0.15;XCTAssertTrue(floorWindow.fixture!.isValid(for:floorWindow))
    }
    func testFiniteRangesRejectInvalidFixtureSettings() {
        let original=opening()
        for value in [Double.nan,.infinity,-.infinity,0,0.049,1.201] {
            var o=original;o.fixture!.projection=value;XCTAssertFalse(o.fixture!.isValid(for:o))
        }
        for value in [Double.nan,.infinity,-.infinity,-110.01,110.01] {
            var o=original;o.fixture!.doorAngle=value;XCTAssertFalse(o.fixture!.isValid(for:o))
        }
        for projection in [0.05,1.2] { for angle in [-110.0,110] {
            var o=original;o.fixture!.projection=projection;o.fixture!.doorAngle=angle;XCTAssertTrue(o.fixture!.isValid(for:o))
        } }
    }
    func testFixtureCodableRoundTripAndUnknownStyleRejects()throws {
        var o=opening(.door,.doorPanel);o.fixture!.palette = .wood;o.fixture!.doorAngle = -32.5
        let data=try JSONEncoder().encode(o)
        XCTAssertEqual(try JSONDecoder().decode(ManualPlanOpening.self,from:data),o)
        let invalid=Data("{\"style\":\"invented\",\"palette\":\"white\",\"projection\":0.3,\"doorAngle\":45}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(OpeningFixture.self,from:invalid))
    }
    func testAbsentFixtureReturnsNoMeshesAndLegacyJSONDecodes()throws {
        var o=opening(.door,.doorPanel);o.fixture=nil
        XCTAssertTrue(try meshes(o).isEmpty)
        let data=try JSONEncoder().encode(o),decoded=try JSONDecoder().decode(ManualPlanOpening.self,from:data)
        XCTAssertNil(decoded.fixture)
        var p=ManualRoomPlan.rectangle();o.wallID=p.vertices[0].id;p.openings=[o]
        let g=try ManualPlanBuilder.geometry(plan:p,height:2.8)
        XCTAssertFalse(g.meshes.contains { OpeningFixtureBuilder.objectID(in:$0.name) != nil })
        XCTAssertFalse(g.meshes.contains { $0.name.hasPrefix("Door") })
    }
    func testEveryStyleHasFiniteClosedMeshesWithConsistentWinding()throws {
        for style in OpeningFixtureStyle.allCases {
            let o=opening(style == .doorFrame || style == .doorPanel ? .door:.window,style)
            let parts=try meshes(o)
            XCTAssertFalse(parts.isEmpty)
            XCTAssertEqual(Set(parts.map(\.name)).count,parts.count)
            for mesh in parts {
                XCTAssertFalse(mesh.name.contains("-"),"USD prim names must be identifiers")
                XCTAssertFalse(mesh.points.isEmpty)
                XCTAssertEqual(mesh.points.count,mesh.normals.count)
                XCTAssertEqual(mesh.points.count,mesh.uv.count)
                XCTAssertEqual(mesh.points.count%3,0)
                XCTAssertTrue(mesh.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
                XCTAssertTrue(mesh.uv.allSatisfy { $0.x.isFinite && $0.y.isFinite })
                var volume=0.0
                for i in stride(from:0,to:mesh.points.count,by:3) {
                    let a=mesh.points[i],b=mesh.points[i+1],c=mesh.points[i+2],normal=simd_normalize(simd_cross(b-a,c-a))
                    XCTAssertEqual(simd_dot(normal,mesh.normals[i]),1,accuracy:1e-9)
                    XCTAssertEqual(simd_length(mesh.normals[i]),1,accuracy:1e-9)
                    volume += simd_dot(a,simd_cross(b,c))/6
                }
                XCTAssertGreaterThan(volume,0,"\(style) / \(mesh.name)")
            }
        }
    }
    func testWindowHasOneMatchableGlassMeshAndUnchangedPose()throws {
        let pose=ManualPlanBuilder.matrix(x:2,y:1.45,z:-1,tx:0,tz:1)
        for style in OpeningFixtureStyle.styles(for:.window) {
            let o=opening(.window,style),parts=try meshes(o,transform:pose)
            XCTAssertEqual(parts.filter { $0.name=="Window7" }.count,1)
            XCTAssertEqual(parts.filter { $0.material=="Glass" }.count,1)
            XCTAssertTrue(parts.allSatisfy { $0.transform==pose })
            XCTAssertTrue(parts.filter { $0.name != "Window7" }.allSatisfy { OpeningFixtureBuilder.objectID(in:$0.name)==o.id })
        }
    }
    func testMarkerParserRejectsUnrelatedMalformedAndAmbiguousNames() {
        let id=UUID(),prefix="HSFixture_\(id.uuidString)"
        XCTAssertEqual(OpeningFixtureBuilder.objectID(in:prefix+"_Sill"),id)
        XCTAssertEqual(OpeningFixtureBuilder.objectID(in:"HSFixture_"+id.uuidString.replacingOccurrences(of:"-",with:"")+"_Sill"),id)
        for name in ["Window7","Door1",prefix,prefix+"_",prefix+"_Frame_extra","HSFixture_invalid_Frame","Other_\(id.uuidString)_Sill"] {
            XCTAssertNil(OpeningFixtureBuilder.objectID(in:name),name)
        }
    }
    func testWindowStylesProduceDistinctGlassAndFrameGeometry()throws {
        var glass:[Int]=[],frames:[Int]=[]
        for style in OpeningFixtureStyle.styles(for:.window) {
            let parts=try meshes(opening(.window,style))
            glass.append(try XCTUnwrap(parts.first { $0.material=="Glass" }).points.count)
            frames.append(try part("Frame",in:parts).points.count)
        }
        XCTAssertEqual(glass,[36,144,72,72])
        XCTAssertEqual(frames,[144,252,216,180])
        let sliding=try XCTUnwrap(meshes(opening(.window,.windowSliding)).first { $0.material=="Glass" })
        XCTAssertLessThan(sliding.points.map(\.z).min()!,0)
        XCTAssertGreaterThan(sliding.points.map(\.z).max()!,0)
    }
    func testShelfTopMeetsOpeningBottomAndProjectsOnChosenSide()throws {
        let o=opening()
        for sign in [-1.0,1] {
            let shelf=try part("Sill",in:meshes(o,sign:sign)),points=shelf.points.map { world($0,shelf.transform) }
            XCTAssertEqual(points.map(\.y).max()!,o.sill,accuracy:1e-10)
            XCTAssertEqual(points.map(\.y).min()!,o.sill-0.08,accuracy:1e-10)
            XCTAssertEqual(points.map(\.x).max()!-points.map(\.x).min()!,o.width+0.08,accuracy:1e-10)
            XCTAssertEqual(shelf.points.map { $0.z*sign }.max()!,0.35,accuracy:1e-10)
            XCTAssertEqual(shelf.points.map { $0.z*sign }.min()!,-0.05,accuracy:1e-10)
        }
    }
    func testOutlineWindingMakesShelfProjectIntoRoom()throws {
        for reversed in [false,true] {
            var p=ManualRoomPlan.rectangle()
            if reversed { p.vertices.reverse() }
            var o=opening();o.wallID=p.vertices[0].id;p.openings=[o]
            let g=try ManualPlanBuilder.geometry(plan:p,height:2.79),shelf=try part("Sill",in:g.meshes)
            let sign=p.signedArea>0 ? 1.0:-1.0,front=try XCTUnwrap(shelf.points.max { $0.z*sign < $1.z*sign }),position=world(front,shelf.transform)
            XCTAssertTrue(p.contains(x:position.x,z:position.z))
            XCTAssertEqual(position.y,o.sill,accuracy:0.081)
        }
    }
    func testDoorFrameHasNoThresholdOrCatalogDoorLeafName()throws {
        let o=opening(.door,.doorFrame),parts=try meshes(o),frame=try part("Frame",in:parts)
        XCTAssertEqual(parts.count,1)
        XCTAssertFalse(parts.contains { $0.name.hasPrefix("Door") })
        XCTAssertFalse(frame.points.contains { abs($0.x)<o.width/4 && $0.y < -o.height/2+0.1 })
    }
    func testDoorHingeStaysFixedAndAngleSwingsBothWays()throws {
        let original=opening(.door,.doorPanel),bar=0.045,hinge = -original.width/2+bar+0.008
        for angle in [-90.0,0,90] { for sign in [-1.0,1] {
            var o=original;o.fixture!.doorAngle=angle
            let leaf=try part("Leaf",in:meshes(o,sign:sign)),centerZ=leaf.points.map(\.z).reduce(0,+)/Double(leaf.points.count)
            if angle==0 { XCTAssertEqual(centerZ,0,accuracy:1e-10) }
            else { XCTAssertGreaterThan(centerZ*sign*(angle>0 ? 1:-1),0.4) }
            if abs(angle)==90 {
                XCTAssertEqual(leaf.points.map(\.x).min()!,hinge-0.018,accuracy:1e-10)
                XCTAssertEqual(leaf.points.map(\.x).max()!,hinge+0.018,accuracy:1e-10)
            }
        } }
    }
    func testPaletteSelectsOpaqueMaterialAndGlassStaysGlass()throws {
        let materials=OpeningFixtureBuilder.materials
        XCTAssertEqual(Set(materials.map { $0.0 }),["FixtureWhite","FixtureDark","FixtureWood"])
        XCTAssertTrue(materials.allSatisfy { (0...1).contains($0.2) && $0.3==1 })
        for palette in OpeningFixturePalette.allCases {
            var o=opening();o.fixture!.palette=palette
            let parts=try meshes(o),opaque=parts.filter { $0.material != "Glass" }
            XCTAssertEqual(Set(opaque.map(\.material)).count,1)
            XCTAssertTrue(opaque.allSatisfy { material in materials.contains { $0.0==material.material } })
            XCTAssertEqual(parts.filter { $0.material=="Glass" }.count,1)
        }
    }
    func testBuilderRejectsMalformedGeometryInputs()throws {
        let o=opening(),pose=ManualPlanBuilder.matrix(x:0,y:1,z:0)
        for sign in [Double.nan,0,2] {
            XCTAssertThrowsError(try OpeningFixtureBuilder.meshes(opening:o,transform:pose,wallThickness:0.1,interiorSign:sign,prefix:"1"))
        }
        XCTAssertThrowsError(try OpeningFixtureBuilder.meshes(opening:o,transform:Array(repeating:0,count:15),wallThickness:0.1,interiorSign:1,prefix:"1"))
        XCTAssertThrowsError(try OpeningFixtureBuilder.meshes(opening:o,transform:pose,wallThickness:0.1,interiorSign:1,prefix:"bad"))
        var invalid=o;invalid.fixture!.style = .doorPanel
        XCTAssertThrowsError(try meshes(invalid))
    }
}

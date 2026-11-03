import XCTest
import RealityKit
import CryptoKit

final class SolidScanObjectEvidenceTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func directory()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("SolidEvidence-"+UUID().uuidString) }
    private func object(_ kind:SceneObjectKind = .furniture,_ category:String="table",x:Double=0,y:Double=0.5,z:Double=0,dimensions:[Double]=[1,1,1],yaw:Double=0)->SceneObject {
        var t=identity;t[0]=cos(yaw);t[2] = -sin(yaw);t[8]=sin(yaw);t[10]=cos(yaw);t[12]=x;t[13]=y;t[14]=z
        return .init(id:UUID(),kind:kind,category:category,dimensions:dimensions,transform:t)
    }
    private func catalog(_ objects:[SceneObject])->SceneObjectCatalog {
        .init(sceneID:UUID(),modelDigest:String(repeating:"1",count:64),scanDigest:String(repeating:"2",count:64),objects:[object(.wall,"wall",z:-2,dimensions:[4,3,0]),object(.floor,"floor",y:0,dimensions:[4,0,4])]+objects)
    }
    private func quad(_ p:[[Float]],colors:[UInt32]=[0x765742,0x765742],kind:UInt8=0,transform:[Float]?=nil)->SolidMeshChunk {
        .init(id:UUID(),transform:transform ?? identity.map(Float.init),positions:p,indices:[0,1,2,0,2,3],faceColors:colors,faceClassifications:[kind,kind])
    }
    private func fixture()->(SolidScanSnapshot,SceneObjectCatalog) {
        let table=object(),chair=object(.furniture,"chair",x:1.3,y:0.6,dimensions:[0.6,1.2,0.6])
        return (.init(chunks:[
            quad([[-2,0,-2],[2,0,-2],[2,0,2],[-2,0,2]],colors:[0x777777,0x777777],kind:2),
            quad([[-0.45,0.75,-0.45],[0.45,0.75,-0.45],[0.45,0.75,0.45],[-0.45,0.75,0.45]]),
            quad([[1.05,0.4,-0.25],[1.55,0.4,-0.25],[1.55,0.4,0.25],[1.05,0.4,0.25]],colors:[0xA76A40,0xA76A40],kind:5),
            quad([[1.05,0.4,0.25],[1.55,0.4,0.25],[1.55,1.1,0.25],[1.05,1.1,0.25]],colors:[0xA76A40,0xA76A40],kind:5)
        ]),catalog([table,chair]))
    }
    private func semantic(_ catalog:SceneObjectCatalog)throws->Data {
        var raw:[String:Any]=["walls":[],"floors":[],"objects":[],"doors":[],"windows":[],"openings":[]]
        for o in catalog.objects {
            let key:[SceneObjectKind:String]=[.wall:"walls",.floor:"floors",.furniture:"objects",.door:"doors",.window:"windows",.opening:"openings"]
            var a=raw[key[o.kind]!] as! [[String:Any]]
            a.append(["identifier":o.id.uuidString,"dimensions":o.dimensions,"transform":o.transform,"category":[o.category:[:]]]);raw[key[o.kind]!]=a
        }
        return try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys)
    }
    func testUniqueFurnitureReceivesActualFacesAndDominantColorsWithoutTouchingStructures() throws {
        let (snapshot,catalog)=fixture(),plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog))
        XCTAssertTrue(plan.matches(snapshot));XCTAssertTrue(plan.evidence.matches(catalog));XCTAssertEqual(plan.evidence.assignedTriangleCount,6)
        let table=try XCTUnwrap(plan.evidence.objects.first { $0.category=="table" }),chair=try XCTUnwrap(plan.evidence.objects.first { $0.category=="chair" })
        XCTAssertEqual(table.triangleCount,2);XCTAssertEqual(table.dominantRGB,0x765742)
        XCTAssertEqual(chair.triangleCount,4);XCTAssertEqual(chair.dominantRGB,0xA76A40)
        XCTAssertEqual(table.colorCoverage,1);XCTAssertEqual(plan.assignments[snapshot.chunks[0].id],[-1,-1])
    }
    func testOverlapsNeverGuessAnOwnerAndLargeCrossBoundaryTrianglesStayOriginal() throws {
        let (snapshot,old)=fixture(),table=old.objects.first { $0.category=="table" }!
        let duplicate=object(.furniture,"sofa")
        let catalog=catalog([table,duplicate]),plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog))
        XCTAssertEqual(plan.evidence.ambiguousTriangleCount,2);XCTAssertEqual(plan.evidence.assignedTriangleCount,0)
        XCTAssertTrue(plan.evidence.objects.allSatisfy { $0.triangleCount==0 && $0.ambiguousTriangleCount==2 && $0.dominantRGB==nil })
        let partiallyOverlapping=object(.furniture,"chair",x:0.9)
        let overlap=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:self.catalog([table,partiallyOverlapping])))
        XCTAssertEqual(overlap.evidence.ambiguousTriangleCount,2)
        XCTAssertEqual(overlap.assignments[snapshot.chunks[1].id],[-1,-1])
        let crossing=SolidScanSnapshot(chunks:[quad([[-0.7,0.75,-0.1],[0.7,0.75,-0.1],[0.7,0.75,0.1],[-0.7,0.75,0.1]])])
        let partial=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:crossing,catalog:self.catalog([table])))
        XCTAssertEqual(partial.evidence.assignedTriangleCount,0)
    }
    func testUnclassifiedFloorAndWindowAreNotBorrowedByFurnitureButLegsCanMeetTheFloor() throws {
        let table=object(),window=object(.window,"window",y:0.75,z:0.3,dimensions:[0.8,0.5,0])
        let floor=quad([[-0.4,0,-0.4],[0.4,0,-0.4],[0.4,0,0.4],[-0.4,0,0.4]])
        let glass=quad([[-0.3,0.6,0.3],[0.3,0.6,0.3],[0.3,0.9,0.3],[-0.3,0.9,0.3]])
        let leg=quad([[-0.4,0,0],[-0.3,0,0],[-0.3,0.7,0],[-0.4,0.7,0]])
        let snapshot=SolidScanSnapshot(chunks:[floor,glass,leg]),plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog([table,window])))
        XCTAssertEqual(plan.assignments[floor.id],[-1,-1]);XCTAssertEqual(plan.assignments[glass.id],[-1,-1])
        XCTAssertEqual(plan.evidence.assignedTriangleCount,2);XCTAssertEqual(plan.evidence.ambiguousTriangleCount,4)
    }
    func testRotatedObjectAndAnchorShareRoomCoordinatesRatherThanAxisAlignedBoxes() throws {
        let yaw=0.7,table=object(.furniture,"table",x:2,y:0.5,z:1,dimensions:[1,1,0.5],yaw:yaw)
        var t=table.transform;t[13]=0
        let chunk=quad([[-0.45,0.75,-0.2],[0.45,0.75,-0.2],[0.45,0.75,0.2],[-0.45,0.75,0.2]],transform:t.map(Float.init))
        let plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:.init(chunks:[chunk]),catalog:catalog([table])))
        XCTAssertEqual(plan.evidence.assignedTriangleCount,2)
        let b=try XCTUnwrap(plan.evidence.objects[0].localBounds);XCTAssertEqual(b[0],-0.45,accuracy:0.00001);XCTAssertEqual(b[1],0.25,accuracy:0.00001)
    }
    func testUnknownColorIsNotCoverageAndBlackIsAValidObservedPrimaryColor() throws {
        let chunk=quad([[-0.4,0.75,-0.4],[0.4,0.75,-0.4],[0.4,0.75,0.4],[-0.4,0.75,0.4]],colors:[0,UInt32.max])
        let evidence=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:.init(chunks:[chunk]),catalog:catalog([object()]))).evidence
        XCTAssertEqual(evidence.objects[0].observedColorTriangleCount,1);XCTAssertEqual(evidence.objects[0].colorCoverage,0.5,accuracy:1e-8)
        XCTAssertEqual(evidence.objects[0].dominantRGB,0)
    }
    func testNoSemanticsOrExcessiveObjectsUsesUnchangedLocalMeshAndCancellationStopsAnalysis() async throws {
        let (snapshot,_)=fixture()
        XCTAssertNil(try SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog([])))
        XCTAssertNil(try SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog((0..<129).map { _ in object() })))
        XCTAssertNil(try SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog([object()]),maximumCandidateChecks:0))
        let source=catalog([object()])
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:source);return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    @MainActor func testExportKeepsSemanticBytesAndAllTexturedWorldTrianglesAndSurvivesScenePackage() async throws {
        guard #available(macOS 15,*) else { throw XCTSkip("Mesh inspection requires macOS 15") }
        let root=directory();defer { try? FileManager.default.removeItem(at:root) }
        let (snapshot,catalog)=fixture(),raw=try semantic(catalog),staged=try SolidScanExport.prepare(snapshot:snapshot,semanticJSON:raw,directory:root)
        XCTAssertTrue(staged.hasSemanticRoom);XCTAssertEqual(try Data(contentsOf:staged.scanURL),raw)
        let store=SceneStore(directory:root);try store.installScan(modelFile:staged.modelFile,captureRepresentation:.solidMesh)
        let installed=try XCTUnwrap(store.document.catalog),evidence=try XCTUnwrap(SolidScanObjectEvidence.read(modelURL:staged.modelURL,catalog:installed))
        XCTAssertEqual(evidence.assignedTriangleCount,6)
        let original=root.appendingPathComponent("raw.usdz");try snapshot.exportUSDZ(to:original)
        let a=try ScanStructureArchive.read(Data(contentsOf:original)),b=try ScanStructureArchive.read(Data(contentsOf:staged.modelURL))
        XCTAssertEqual(a.first { $0.name=="colours.png" }?.data,b.first { $0.name=="colours.png" }?.data)
        var model:Entity?,source:Entity?
        for try await e in Entity.loadAsync(contentsOf:staged.modelURL).values { model=e;break }
        for try await e in Entity.loadAsync(contentsOf:original).values { source=e;break }
        let decoded=try XCTUnwrap(model),baseline=try XCTUnwrap(source)
        func triangles(_ root:Entity)->[String] {
            var result:[String]=[]
            func visit(_ node:Entity) {
                let matrix=node.transformMatrix(relativeTo:root)
                if let model=node.components[ModelComponent.self] { for mesh in model.mesh.contents.models { for part in mesh.parts {
                    let p=Array(part.positions),i=Array(part.triangleIndices!)
                    let uv=Array(part.textureCoordinates!)
                    for f in stride(from:0,to:i.count,by:3) {
                        let vertices=(0..<3).map { offset -> String in
                            let v=matrix*SIMD4(p[Int(i[f+offset])],1)
                            return String(format:"%.5f,%.5f,%.5f",v.x,v.y,v.z)
                        }
                        let st=uv[Int(i[f])]
                        result.append(vertices.sorted().joined(separator:";")+String(format:"|%.7f,%.7f",st.x,st.y))
                    }
                    XCTAssertNotNil((model.materials.first as? PhysicallyBasedMaterial)?.baseColor.texture)
                } } }
                for child in node.children { visit(child) }
            };visit(root);return result.sorted()
        }
        XCTAssertEqual(triangles(decoded),triangles(baseline));XCTAssertEqual(triangles(decoded).count,snapshot.statistics.triangleCount)
        let file=root.appendingPathComponent("transfer.homescene");try ScenePackage.create(document:store.document,directory:root,output:file)
        let target=SceneStore(directory:root.appendingPathComponent("import"));await target.prepareSceneInput([file])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:XCTUnwrap(target.modelURL),catalog:XCTUnwrap(target.document.catalog)),evidence)
        XCTAssertTrue(target.document.points.isEmpty)
        let project=WholeHomeStore(directory:root.appendingPathComponent("whole"))
        XCTAssertTrue(project.collect(store,name:"实景对象"),project.error ?? "")
        let whole=root.appendingPathComponent("whole.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("whole-import"))
        await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let reopened=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:XCTUnwrap(reopened.modelURL),catalog:XCTUnwrap(reopened.document.catalog)),evidence)
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_EVIDENCE_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            let project=WholeHomeStore(directory:URL(fileURLWithPath:path))
            XCTAssertTrue(project.collect(store,name:"实景对象对应验证"),project.error ?? "")
            XCTAssertTrue(project.savePresentation(style:.toonShaded,lighting:.day,expectedRevision:project.document.revision))
        }
    }
    func testMetadataRejectsStaleSemanticsAndCorruptedRootCRC() throws {
        let root=directory();defer { try? FileManager.default.removeItem(at:root) }
        let (snapshot,catalog)=fixture(),plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:snapshot,catalog:catalog)),url=root.appendingPathComponent("model.usdz")
        try snapshot.exportUSDZ(to:url,partition:plan)
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:url,catalog:catalog),plan.evidence)
        let stale=SceneObjectCatalog(sceneID:catalog.sceneID,modelDigest:catalog.modelDigest,scanDigest:String(repeating:"3",count:64),objects:catalog.objects)
        XCTAssertThrowsError(try SolidScanObjectEvidence.read(modelURL:url,catalog:stale))
        var data=try Data(contentsOf:url);let location=try XCTUnwrap(data.range(of:Data("upAxis".utf8)));data[location.lowerBound]=88
        let broken=root.appendingPathComponent("broken.usdz");try data.write(to:broken)
        XCTAssertThrowsError(try SolidScanObjectEvidence.read(modelURL:broken,catalog:catalog))
        let legacy=root.appendingPathComponent("legacy.usdz");try snapshot.exportUSDZ(to:legacy)
        XCTAssertNil(try SolidScanObjectEvidence.read(modelURL:legacy,catalog:catalog))
    }
}

import XCTest
import CryptoKit

final class SolidScanFurnitureCandidateTests:XCTestCase {
    private let identity:[Double]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func fixture(family:SolidFurnitureFamily = .slender,kind:FurnitureCatalogKind = .table,yaw:Double=0,boxOnly:Bool=false,topOnly:Bool=false)throws->(SolidScanSnapshot,SceneObjectCatalog) {
        let dimensions=kind == .chair ? [0.5,0.9,0.55]:[1.2,0.75,0.8]
        let recipe=try XCTUnwrap(family.recipe(kind:kind,dimensions:dimensions))
        let parts=boxOnly ? [FurnitureCatalogPart(name:"Solid",center:[0,dimensions[1]/2,0],dimensions:dimensions,material:"wood",cornerRadius:0)]:recipe.parts.filter { !topOnly || $0.name=="Top" }
        var positions:[[Float]]=[],indices:[UInt32]=[]
        for part in parts {
            if !boxOnly {
                // Use the shipped asset's actual beveled triangles, not boxes
                // that merely share the same outside dimensions.
                let mesh=FurnitureCatalogUSD.roundedBox(dimensions:part.dimensions,radius:part.cornerRadius)
                let start=UInt32(positions.count)
                positions += mesh.points.map { p in [Float(p[0]+part.center[0]),Float(p[1]+part.center[1]-dimensions[1]/2),Float(p[2]+part.center[2])] }
                indices += mesh.indices.map { start+UInt32($0) }
                continue
            }
            let a=part.minimum,b=part.maximum
            let corners=[[a[0],a[1],a[2]],[b[0],a[1],a[2]],[b[0],b[1],a[2]],[a[0],b[1],a[2]],
                         [a[0],a[1],b[2]],[b[0],a[1],b[2]],[b[0],b[1],b[2]],[a[0],b[1],b[2]]]
            let start=UInt32(positions.count)
            positions += corners.map { [Float($0[0]),Float($0[1]-dimensions[1]/2),Float($0[2])] }
            indices += [0,2,1,0,3,2,4,5,6,4,6,7,0,1,5,0,5,4,3,7,6,3,6,2,0,4,7,0,7,3,1,2,6,1,6,5].map { start+UInt32($0) }
        }
        var transform=identity;transform[0]=cos(yaw);transform[2] = -sin(yaw);transform[8]=sin(yaw);transform[10]=cos(yaw);transform[13]=dimensions[1]/2
        let object=SceneObject(id:UUID(),kind:.furniture,category:kind.rawValue,dimensions:dimensions,transform:transform)
        var wallTransform=identity;wallTransform[14] = -3
        let wall=SceneObject(id:UUID(),kind:.wall,category:"wall",dimensions:[4,3,0],transform:wallTransform)
        let catalog=SceneObjectCatalog(sceneID:UUID(),modelDigest:String(repeating:"1",count:64),scanDigest:String(repeating:"2",count:64),objects:[wall,object])
        let chunk=SolidMeshChunk(id:UUID(),transform:transform.map(Float.init),positions:positions,indices:indices,
            faceColors:Array(repeating:0x765742,count:indices.count/3))
        return (try SolidScanSnapshot(chunks:[chunk]).validated(),catalog)
    }
    private func match(_ value:(SolidScanSnapshot,SceneObjectCatalog))throws->SolidScanObjectPartition {
        let plan=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:value.0,catalog:value.1))
        return try SolidScanFurnitureMatcher.enrich(snapshot:value.0,partition:plan,catalog:value.1)
    }
    func testActualGeometryCanDistinguishCatalogFamiliesWithIdenticalCategoryAndBounds() throws {
        let slender=try match(fixture(family:.slender)),soft=try match(fixture(family:.soft))
        let a=try XCTUnwrap(slender.evidence.objects[0].shapeMatch),b=try XCTUnwrap(soft.evidence.objects[0].shapeMatch)
        XCTAssertFalse(a.candidates.isEmpty,"\(a)");XCTAssertFalse(b.candidates.isEmpty,"\(b)")
        XCTAssertEqual(a.candidates.first?.family,.slender,"\(a)")
        XCTAssertEqual(b.candidates.first?.family,.soft,"\(b)")
        XCTAssertTrue(a.requiresReview);XCTAssertTrue(b.requiresReview)
        XCTAssertGreaterThanOrEqual(a.sampledCells,24);XCTAssertGreaterThanOrEqual(a.normalAxes,2)
    }
    func testOnlyTopSurfaceCannotJustifyLegsOrAnAutomaticStyle() throws {
        let result=try match(fixture(topOnly:true)),shape=try XCTUnwrap(result.evidence.objects[0].shapeMatch)
        XCTAssertEqual(shape.status,.insufficientGeometry);XCTAssertTrue(shape.candidates.isEmpty)
    }
    func testChairCandidateUsesSeenSeatBackAndLowerGeometry() throws {
        let result=try match(fixture(kind:.chair)),shape=try XCTUnwrap(result.evidence.objects[0].shapeMatch)
        XCTAssertEqual(shape.candidates.first?.family,.slender,"\(shape)")
        XCTAssertTrue(shape.requiresReview)
    }
    func testSideCabinetGeometryProducesAProvisionalPedestalFamilyRatherThanAPlainTable() throws {
        let result=try match(fixture(family:.leftPedestal)),shape=try XCTUnwrap(result.evidence.objects[0].shapeMatch)
        XCTAssertTrue(shape.candidates.contains { $0.family == .leftPedestal || $0.family == .rightPedestal },"\(shape)")
        XCTAssertTrue(shape.requiresReview)
    }
    func testSolidBoxWithTableLabelIsNotMatchedFromItsDimensionsAlone() throws {
        let result=try match(fixture(boxOnly:true)),shape=try XCTUnwrap(result.evidence.objects[0].shapeMatch)
        XCTAssertEqual(shape.status,.noSimilarAsset,"\(shape)");XCTAssertTrue(shape.candidates.isEmpty)
    }
    func testRotationDoesNotChangeShapeFamilyOrMoveTheScan() throws {
        let source=try fixture(yaw:0.73),before=source.0
        let result=try match(source),shape=try XCTUnwrap(result.evidence.objects[0].shapeMatch)
        XCTAssertEqual(shape.candidates.first?.family,.slender,"\(shape)")
        XCTAssertEqual(source.0,before)
        XCTAssertTrue(result.matches(source.0));XCTAssertEqual(result.evidence.objects[0].dominantRGB,0x765742)
    }
    func testBudgetAndCancellationKeepTheBaseEvidence() async throws {
        let source=try fixture(),base=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:source.0,catalog:source.1))
        let skipped=try SolidScanFurnitureMatcher.enrich(snapshot:source.0,partition:base,catalog:source.1,maximumDistanceChecks:0)
        XCTAssertEqual(skipped.evidence,base.evidence);XCTAssertEqual(skipped.assignments,base.assignments)
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanFurnitureMatcher.enrich(snapshot:source.0,partition:base,catalog:source.1);return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    @MainActor func testCandidatesSurviveModelAndScenePackageWithoutChangingObservedGeometryOrColors() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("SolidCandidate-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try fixture(),plan=try match(source),file=root.appendingPathComponent("scan.usdz")
        try source.0.exportUSDZ(to:file,partition:plan)
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:file,catalog:source.1),plan.evidence)
        let raw=root.appendingPathComponent("raw.usdz");try source.0.exportUSDZ(to:raw)
        let a=try ScanStructureArchive.read(Data(contentsOf:raw)),b=try ScanStructureArchive.read(Data(contentsOf:file))
        XCTAssertEqual(a.first { $0.name=="colours.png" }?.data,b.first { $0.name=="colours.png" }?.data)
        var json:[String:Any]=["walls":[],"objects":[],"doors":[],"windows":[],"openings":[]]
        for o in source.1.objects {
            let key=o.kind == .wall ? "walls":"objects"
            var array=json[key] as! [[String:Any]]
            array.append(["identifier":o.id.uuidString,"category":[o.category:[:]],"dimensions":o.dimensions,"transform":o.transform]);json[key]=array
        }
        let bytes=try JSONSerialization.data(withJSONObject:json,options:.sortedKeys)
        let staged=try SolidScanExport.prepare(snapshot:source.0,semanticJSON:bytes,directory:root.appendingPathComponent("staged"))
        let store=SceneStore(directory:staged.directory);try store.installScan(modelFile:staged.modelFile,captureRepresentation:.solidMesh)
        let evidence=try XCTUnwrap(SolidScanObjectEvidence.read(modelURL:staged.modelURL,catalog:XCTUnwrap(store.document.catalog)))
        XCTAssertFalse(evidence.objects[0].shapeMatch?.candidates.isEmpty ?? true)
        let package=root.appendingPathComponent("candidate.homescene");try ScenePackage.create(document:store.document,directory:store.directory,output:package)
        let target=SceneStore(directory:root.appendingPathComponent("target"));await target.prepareSceneInput([package])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try SolidScanObjectEvidence.read(modelURL:XCTUnwrap(target.modelURL),catalog:XCTUnwrap(target.document.catalog)),evidence)
        XCTAssertEqual(try Data(contentsOf:staged.scanURL),bytes)
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_CANDIDATE_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            let project=WholeHomeStore(directory:URL(fileURLWithPath:path));XCTAssertTrue(project.collect(store,name:"款式候选验证"),project.error ?? "")
            XCTAssertTrue(project.savePresentation(style:.toonShaded,lighting:.day,expectedRevision:project.document.revision))
        }
    }
    func testLegacyMetadataHasNoCandidatesAndMalformedMetricsAreRejected() throws {
        let source=try fixture(),base=try XCTUnwrap(SolidScanObjectPartition.prepare(snapshot:source.0,catalog:source.1))
        XCTAssertNil(base.evidence.objects[0].shapeMatch)
        let encoder=JSONEncoder(),bytes=try encoder.encode(base.evidence)
        XCTAssertEqual(try JSONDecoder().decode(SolidScanObjectEvidence.self,from:bytes),base.evidence)
        let invalid=SolidFurnitureCandidate(category:"table",family:.slender,headingDegrees:90,medianDistanceMeters:0.01,percentile90DistanceMeters:0.02,supportedSampleShare:0.9)
        XCTAssertFalse(invalid.isValid)
        let fake=SolidFurnitureShapeMatch(version:1,sampledCells:0,normalAxes:0,lowSurfaceCells:0,status:.candidates,candidates:[invalid])
        XCTAssertFalse(fake.isValid)
    }
}

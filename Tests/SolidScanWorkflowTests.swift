import XCTest
import RealityKit

final class SolidScanWorkflowTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func fixture()->SolidScanSnapshot {
        func face(_ p:[[Float]],_ color:UInt32,_ classification:UInt8)->SolidMeshChunk {
            .init(id:UUID(),transform:identity,positions:p,indices:[0,1,2,0,2,3],faceColors:[color,color],faceClassifications:[classification,classification])
        }
        return .init(chunks:[
            face([[0,0,0],[0,0,4],[4,0,4],[4,0,0]],0x805137,2),
            face([[0,2.6,0],[4,2.6,0],[4,2.6,4],[0,2.6,4]],0xEEE7D8,3),
            face([[0,0,0],[4,0,0],[4,2.6,0],[0,2.6,0]],0xEEE7D8,1),
            face([[4,0,4],[0,0,4],[0,2.6,4],[4,2.6,4]],0xEEE7D8,1),
            face([[0,0,4],[0,0,0],[0,2.6,0],[0,2.6,4]],0xEEE7D8,1),
            face([[4,0,0],[4,0,4],[4,2.6,4],[4,2.6,0]],0xEEE7D8,1),
            face([[0.4,0.75,0.3],[1.8,0.75,0.3],[1.8,0.75,1],[0.4,0.75,1]],0x74412D,0),
            face([[0.8,0.45,1.1],[1.4,0.45,1.1],[1.4,0.45,1.7],[0.8,0.45,1.7]],0xB57444,5),
            face([[0.8,0.45,1.7],[1.4,0.45,1.7],[1.4,1.1,1.7],[0.8,1.1,1.7]],0xB57444,5)
        ])
    }
    @MainActor func testSolidGeometryKeepsColorsAcrossSavePackageReloadWithoutTemplateReplacement() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("SolidWorkflow-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let directory=root.appendingPathComponent("scene")
        _=try ManualRoomDefinition(name:"实体网格验证",width:4,depth:4,height:2.6).buildDraft(in:directory)
        let scene=SceneStore(directory:directory),model=directory.appendingPathComponent(scene.document.modelFile)
        let snapshot=fixture();try snapshot.exportUSDZ(to:model)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry,captureRepresentation:.solidMesh)
        XCTAssertEqual(scene.document.schemaVersion,6)
        let original=try Data(contentsOf:model)
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(project.collect(scene,name:"实体扫描验证"),project.error ?? "")
        let room=try XCTUnwrap(project.document.rooms.first)
        XCTAssertTrue(CuteHomePlan.prepare(scene:scene.document,room:room).selections.isEmpty)
        let references=CuteHomeReferencePlan.prepare(scene:scene.document,room:room,estimates:[])
        XCTAssertTrue(references.selections.isEmpty);XCTAssertNil(references.appearance)
        XCTAssertTrue(project.savePresentation(style:.toonShaded,lighting:.day,expectedRevision:project.document.revision))
        let file=root.appendingPathComponent("solid.homescene")
        try WholeHomePackage.create(document:project.document,directory:project.directory,output:file)
        let target=root.appendingPathComponent("extracted"),header=try WholeHomePackage.extract(file,to:target)
        XCTAssertEqual(header.version,23)
        let imported=WholeHomeStore(directory:root.appendingPathComponent("imported"))
        await imported.prepareProjectPackage(file)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let source=SceneStore(directory:imported.roomDirectory(try XCTUnwrap(imported.document.rooms.first)))
        XCTAssertEqual(source.document.captureRepresentation,.solidMesh)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(source.modelURL)),original)
        let entity=try Entity.load(contentsOf:XCTUnwrap(source.modelURL))
        let display=SolidScanDisplayRenderer();display.capture(entity);display.apply(style:.toonShaded,camera:[7,4,7],cutaway:true)
        XCTAssertGreaterThanOrEqual(display.hiddenCount,2)
        display.restore();XCTAssertEqual(display.hiddenCount,0)
        // The opt-in path is for this run's isolated GPU fixture only, never live data.
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_SOLID_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            try FileManager.default.copyItem(at:project.directory,to:URL(fileURLWithPath:path))
        }
    }
}

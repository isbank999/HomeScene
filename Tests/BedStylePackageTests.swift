import XCTest
import CryptoKit

/// A new silhouette must advertise its format even though its stored mesh is
/// still checked against the exact procedural recipe.
final class BedStylePackageTests:XCTestCase {
    private let dimensions=[1.8,0.6,2.2]
    private func root()->URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BedStylePackageTests-"+UUID().uuidString)
    }
    private func appearance(_ style:BedHeadboardStyleHint?)->BedAppearanceRecipe {
        .init(headboardHex:"#352C2A",beddingHex:"#C2B998",headboardStyleHint:style)
    }
    @MainActor private func project(_ root:URL,appearance:BedAppearanceRecipe?)throws->(WholeHomeStore,FurnitureModelRecord) {
        let source=root.appendingPathComponent("source")
        _=try ManualRoomDefinition(name:"床头款式").buildDraft(in:source)
        let scene=SceneStore(directory:source)
        let scan=source.appendingPathComponent(scene.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        let objectID=UUID()
        raw["objects"]=[["identifier":objectID.uuidString,"category":["bed":[:]],"dimensions":dimensions,
                         "transform":[1,0,0,0,0,1,0,0,0,0,1,0,0,0.3,0,1]]]
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
        let store=WholeHomeStore(directory:root.appendingPathComponent("project"))
        XCTAssertTrue(store.collect(scene,name:"床头款式"),store.error ?? "")
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions,
                                          silhouette:.soft,bedAppearance:appearance)
        let asset=root.appendingPathComponent("bed.usdz")
        try recipe.writeUSDZ(to:asset)
        let record=FurnitureModelRecord(id:UUID(),objectID:objectID,
            sourceScanDigest:try XCTUnwrap(scene.document.assets?.scan),title:"床 · 参考实景",issue:.shape,
            digest:try SceneAssetDigests.hash(asset),sourceDimensions:dimensions,imageCount:appearance == nil ? 0:4,
            createdAt:Date(timeIntervalSince1970:1),imported:true,photoAppearance:appearance)
        XCTAssertTrue(store.saveFurnitureModel(record,from:asset,roomID:store.document.rooms[0].id),store.error ?? "")
        return (store,record)
    }
    private func rewriteHeader(_ bytes:Data,version:Int?=nil,mutate:((inout WholeHomeDocument)->Void)?=nil)throws->Data {
        let length=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element)<<($1.offset*8)) }
        let header=try JSONDecoder().decode(WholeHomePackage.Header.self,from:bytes[44..<44+length])
        var document=header.project
        mutate?(&document)
        let raw=try JSONEncoder().encode(WholeHomePackage.Header(version:version ?? header.version,project:document,entries:header.entries))
        var output=WholeHomePackage.magic
        output.append(contentsOf:(0..<4).map { UInt8((raw.count>>($0*8))&255) })
        output.append(Data(SHA256.hash(data:raw)))
        output.append(raw)
        output.append(bytes.subdata(in:(44+length)..<bytes.count))
        return output
    }
    @MainActor func testDippedBedUsesV21AndRoundTripsTheRecognizedRecipe() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,record)=try project(root,appearance:appearance(.dipped))
        let before=try Data(contentsOf:store.furnitureURL(record))
        let package=root.appendingPathComponent("dipped.homescene")
        try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let header=try WholeHomePackage.extract(package,to:root.appendingPathComponent("extracted"))
        XCTAssertEqual(header.version,21)
        XCTAssertEqual(header.project.furnitureModels,[record])
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"))
        await target.prepareProjectPackage(package)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)),target.error ?? "")
        XCTAssertEqual(target.document.furnitureModels,[record])
        XCTAssertEqual(try Data(contentsOf:target.furnitureURL(record)),before)
        let recognized=try CatalogModelRecognition.recognizedRecipe(record:record,url:target.furnitureURL(record))
        XCTAssertEqual(recognized?.bedAppearance,appearance(.dipped))
        XCTAssertEqual(try Data(contentsOf:store.furnitureURL(record)),before)
    }
    @MainActor func testOldHeadersCannotCarryDippedEvenWithValidEntryHashes() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,_)=try project(root,appearance:appearance(.dipped))
        let package=root.appendingPathComponent("dipped.homescene")
        try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let bytes=try Data(contentsOf:package)
        for version in [2,19,20] {
            let downgraded=root.appendingPathComponent("v\(version).homescene")
            try rewriteHeader(bytes,version:version).write(to:downgraded)
            let destination=root.appendingPathComponent("v\(version)-rejected")
            XCTAssertThrowsError(try WholeHomePackage.extract(downgraded,to:destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
        }
        XCTAssertEqual(try Data(contentsOf:package),bytes)
    }
    @MainActor func testRemovingDippedReturnsToV20AndEarlierRecipesKeepTheirVersions() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,record)=try project(root.appendingPathComponent("dipped"),appearance:appearance(.dipped))
        var plain=try XCTUnwrap(record.photoAppearance)
        plain.headboardStyleHint=nil
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions,silhouette:.soft,bedAppearance:plain)
        // Regenerate only the isolated fixture's baked mesh: metadata alone may
        // never claim a different style for unchanged bytes.
        try recipe.writeUSDZ(to:store.furnitureURL(record))
        let cleared=FurnitureModelRecord(id:record.id,objectID:record.objectID,sourceScanDigest:record.sourceScanDigest,
            title:record.title,issue:record.issue,digest:try SceneAssetDigests.hash(store.furnitureURL(record)),
            sourceDimensions:record.sourceDimensions,imageCount:record.imageCount,createdAt:record.createdAt,
            imported:record.imported,photoAppearance:plain)
        var document=store.document
        document.rooms[0].furnitureModels=[cleared]
        let clearedPackage=root.appendingPathComponent("cleared.homescene")
        try WholeHomePackage.create(document:document,directory:store.directory,output:clearedPackage)
        XCTAssertEqual(try WholeHomePackage.extract(clearedPackage,to:root.appendingPathComponent("cleared-extracted")).version,20)
        for style in [BedHeadboardStyleHint.arched,.straight] {
            let (prior,_)=try project(root.appendingPathComponent(style.rawValue),appearance:appearance(style))
            let package=root.appendingPathComponent(style.rawValue+".homescene")
            try WholeHomePackage.create(document:prior.document,directory:prior.directory,output:package)
            XCTAssertEqual(try WholeHomePackage.extract(package,to:root.appendingPathComponent(style.rawValue+"-extracted")).version,20)
        }
        let (legacy,old)=try project(root.appendingPathComponent("legacy"),appearance:nil)
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(old)) as? [String:Any])
        XCTAssertNil(json["photoAppearance"])
        let legacyPackage=root.appendingPathComponent("legacy.homescene")
        try WholeHomePackage.create(document:legacy.document,directory:legacy.directory,output:legacyPackage)
        XCTAssertLessThan(try WholeHomePackage.extract(legacyPackage,to:root.appendingPathComponent("legacy-extracted")).version,20)
    }
    @MainActor func testStyleMetadataCannotDisagreeWithItsBakedMesh() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,_)=try project(root,appearance:appearance(.dipped))
        let package=root.appendingPathComponent("dipped.homescene")
        try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let bytes=try Data(contentsOf:package)
        let forged=root.appendingPathComponent("forged.homescene")
        try rewriteHeader(bytes,mutate:{ $0.rooms[0].furnitureModels?[0].photoAppearance?.headboardStyleHint = .arched }).write(to:forged)
        let destination=root.appendingPathComponent("forged-rejected")
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
        var invalid=store.document
        invalid.rooms[0].furnitureModels?[0].photoAppearance?.headboardStyleHint = .straight
        XCTAssertTrue(invalid.isValid)
        XCTAssertThrowsError(try WholeHomePackage.create(document:invalid,directory:store.directory,output:root.appendingPathComponent("invalid-export.homescene")))
        XCTAssertEqual(try Data(contentsOf:package),bytes)
    }
}

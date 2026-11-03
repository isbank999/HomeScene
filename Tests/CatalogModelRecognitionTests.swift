import XCTest
import CryptoKit

final class CatalogModelRecognitionTests:XCTestCase {
    private let dimensions=[1.8876956,0.59830105,2.1648443]
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("CatalogRecognitionTests-"+UUID().uuidString) }
    private func record(_ recipe:FurnitureCatalogRecipe,url:URL,title:String="精扫导入")throws->FurnitureModelRecord {
        .init(id:UUID(),objectID:UUID(),sourceScanDigest:String(repeating:"a",count:64),title:title,issue:.shape,
              digest:try SceneAssetDigests.hash(url),sourceDimensions:recipe.dimensions,imageCount:recipe.bedAppearance == nil ? 0:4,
              createdAt:Date(timeIntervalSince1970:1),imported:true,photoAppearance:recipe.bedAppearance)
    }
    private func appearance()->BedAppearanceRecipe {
        .init(headboardHex:"#B5947F",beddingHex:"#7394B8",frameHex:"#584532",
              topProfile:[0.7,0.8,0.9,0.97,1,0.97,0.9,0.8,0.7])
    }
    func testLegacyExactArchiveRecognitionDoesNotDependOnTitleOrFilename() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for (palette,silhouette) in [(FurnitureCatalogPalette.warmNeutral,FurnitureCatalogSilhouette.original),(.naturalWood,.slender),(.coolNeutral,.soft)] {
            let recipe=FurnitureCatalogRecipe(kind:.bed,palette:palette,dimensions:dimensions,silhouette:silhouette)
            let url=root.appendingPathComponent(UUID().uuidString+".bin")
            try recipe.writeUSDZ(to:url)
            let model=try record(recipe,url:url),bytes=try Data(contentsOf:url)
            XCTAssertEqual(try CatalogModelRecognition.recognizedRecipe(record:model,url:url),recipe)
            XCTAssertEqual(try Data(contentsOf:url),bytes)
        }
    }
    func testNamedImportedAndSampledColorModelsAreNotLegacyStandardProof() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let url=root.appendingPathComponent("bed.usdz")
        let chair=FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:dimensions)
        try chair.writeUSDZ(to:url)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:record(chair,url:url,title:"标准床（示意）"),url:url))
        var sampled=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions)
        sampled.referenceColor = .init(hex:"#557799")
        try sampled.writeUSDZ(to:url)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:record(sampled,url:url,title:"标准床（示意）"),url:url))
        // Keeping every known mesh name while changing the archive is not proof.
        var bytes=try Data(contentsOf:url);bytes.append(0)
        try bytes.write(to:url)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:record(sampled,url:url),url:url))
    }
    func testDigestDimensionsFlagsAndSymlinksMustAllPassBeforeRecognition() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions)
        let url=root.appendingPathComponent("bed.usdz");try recipe.writeUSDZ(to:url)
        let good=try record(recipe,url:url)
        let wrong=FurnitureModelRecord(id:good.id,objectID:good.objectID,sourceScanDigest:good.sourceScanDigest,title:good.title,issue:good.issue,
                                       digest:String(repeating:"b",count:64),sourceDimensions:dimensions,imageCount:0,createdAt:good.createdAt,imported:true)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:wrong,url:url))
        let otherSize=FurnitureModelRecord(id:good.id,objectID:good.objectID,sourceScanDigest:good.sourceScanDigest,title:good.title,issue:good.issue,
                                           digest:good.digest,sourceDimensions:[1.8,0.6,2.1],imageCount:0,createdAt:good.createdAt,imported:true)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:otherSize,url:url))
        var scanned=good;scanned.imported=nil
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:scanned,url:url))
        let link=root.appendingPathComponent("link.usdz");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:good,url:link))
    }
    func testPhotoRecipeClaimRequiresExactGeneratedBytesAndIsRepeatablyRecognized() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let url=root.appendingPathComponent("photo.usdz")
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions,silhouette:.soft,bedAppearance:appearance())
        try recipe.writeUSDZ(to:url)
        let model=try record(recipe,url:url)
        XCTAssertEqual(try CatalogModelRecognition.recognizedRecipe(record:model,url:url),recipe)
        var falseClaim=model;falseClaim.photoAppearance?.beddingHex="#F2B9B9"
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:falseClaim,url:url))
        var invalid=model;invalid.photoAppearance?.headboardHex="brown"
        XCTAssertFalse(invalid.isValid)
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:invalid,url:url))
    }
    func testCancellationStopsBeforeAnyModelRecognition() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions)
        let url=root.appendingPathComponent("bed.usdz");try recipe.writeUSDZ(to:url)
        let model=try record(recipe,url:url)
        let task=Task { ()throws->FurnitureCatalogRecipe? in
            withUnsafeCurrentTask { $0?.cancel() }
            return try CatalogModelRecognition.recognizedRecipe(record:model,url:url)
        }
        do { _=try await task.value;XCTFail("A cancelled task must not recognize a model") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }

    @MainActor private func project(_ root:URL,photo:Bool)throws->(WholeHomeStore,SceneStore,FurnitureModelRecord) {
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"照片床").buildDraft(in:source)
        let scene=SceneStore(directory:source),scan=source.appendingPathComponent(scene.document.modelFile+".json")
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        let objectID=UUID()
        raw["objects"]=[["identifier":objectID.uuidString,"category":["bed":[:]],"dimensions":dimensions,
                          "transform":[1,0,0,0,0,1,0,0,0,0,1,0,0,0.3,0,1]]]
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
        let store=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(store.collect(scene,name:"照片床"))
        let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:dimensions,silhouette:.soft,bedAppearance:photo ? appearance():nil)
        let asset=root.appendingPathComponent("bed.usdz");try recipe.writeUSDZ(to:asset)
        let model=FurnitureModelRecord(id:UUID(),objectID:objectID,sourceScanDigest:try XCTUnwrap(scene.document.assets?.scan),title:"卡通床",issue:.shape,
                                        digest:try SceneAssetDigests.hash(asset),sourceDimensions:dimensions,imageCount:photo ? 4:0,createdAt:Date(),imported:true,photoAppearance:recipe.bedAppearance)
        XCTAssertTrue(store.saveFurnitureModel(model,from:asset,roomID:store.document.rooms[0].id),store.error ?? "")
        return (store,scene,model)
    }
    private func rewriteHeader(_ bytes:Data,version:Int?=nil,mutate:((inout WholeHomeDocument)->Void)?=nil)throws->Data {
        let length=bytes[8..<12].enumerated().reduce(0) { $0 | (Int($1.element)<<($1.offset*8)) }
        let header=try JSONDecoder().decode(WholeHomePackage.Header.self,from:bytes[44..<44+length])
        var document=header.project;mutate?(&document)
        let raw=try JSONEncoder().encode(WholeHomePackage.Header(version:version ?? header.version,project:document,entries:header.entries))
        return WholeHomePackage.magic+Data((0..<4).map { UInt8((raw.count>>($0*8))&255) })+Data(SHA256.hash(data:raw))+raw+bytes.subdata(in:44+length..<bytes.count)
    }
    @MainActor func testV20RoundTripPreservesSourceRecipeAndLegacyNilStaysOldVersion() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,scene,model)=try project(root.appendingPathComponent("photo"),photo:true)
        let sourceBefore=try Data(contentsOf:store.roomDirectory(store.document.rooms[0]).appendingPathComponent("scene.json"))
        let package=root.appendingPathComponent("photo.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let header=try WholeHomePackage.extract(package,to:root.appendingPathComponent("extracted"))
        XCTAssertEqual(header.version,20);XCTAssertEqual(header.project.furnitureModels,[model])
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(package)
        XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        XCTAssertEqual(target.document.furnitureModels,[model])
        XCTAssertEqual(try CatalogModelRecognition.recognizedRecipe(record:model,url:target.furnitureURL(model))?.bedAppearance,appearance())
        XCTAssertEqual(try Data(contentsOf:store.roomDirectory(store.document.rooms[0]).appendingPathComponent("scene.json")),sourceBefore)
        XCTAssertEqual(target.document.rooms[0].sceneID,scene.document.id)
        let (legacy,_,old)=try project(root.appendingPathComponent("legacy"),photo:false)
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(old)) as? [String:Any]);XCTAssertNil(json["photoAppearance"])
        XCTAssertNil(try JSONDecoder().decode(FurnitureModelRecord.self,from:JSONEncoder().encode(old)).photoAppearance)
        let oldPackage=root.appendingPathComponent("legacy.homescene");try WholeHomePackage.create(document:legacy.document,directory:legacy.directory,output:oldPackage)
        XCTAssertLessThan(try WholeHomePackage.extract(oldPackage,to:root.appendingPathComponent("legacy-extracted")).version,20)
    }
    @MainActor func testOldHeaderCannotCarryPhotoRecipeAndFalseClaimsNeverImportOrExport() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let (store,_,_)=try project(root,photo:true)
        let package=root.appendingPathComponent("good.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let bytes=try Data(contentsOf:package)
        for version in [2,19] {
            let downgraded=root.appendingPathComponent("v\(version).homescene");try rewriteHeader(bytes,version:version).write(to:downgraded)
            let destination=root.appendingPathComponent("v\(version)-rejected")
            XCTAssertThrowsError(try WholeHomePackage.extract(downgraded,to:destination));XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
        }
        let forged=root.appendingPathComponent("forged.homescene")
        try rewriteHeader(bytes,mutate:{ $0.rooms[0].furnitureModels?[0].photoAppearance?.beddingHex="#EAA9B9" }).write(to:forged)
        let rejected=root.appendingPathComponent("forged-rejected")
        XCTAssertThrowsError(try WholeHomePackage.extract(forged,to:rejected));XCTAssertFalse(FileManager.default.fileExists(atPath:rejected.path))
        var invalid=store.document;invalid.rooms[0].furnitureModels?[0].photoAppearance?.beddingHex="#EAA9B9"
        XCTAssertTrue(invalid.isValid)
        XCTAssertThrowsError(try WholeHomePackage.create(document:invalid,directory:store.directory,output:root.appendingPathComponent("invalid-export.homescene")))
        XCTAssertEqual(try Data(contentsOf:package),bytes)
    }
    func testChairAndTableRecognitionRequiresExplicitSemanticKindAndExactBytes() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        for kind in [FurnitureCatalogKind.chair,.table,.desk] {
            let recipe=FurnitureCatalogRecipe(kind:kind,palette:.warmNeutral,dimensions:[0.8,1,0.7],silhouette:.soft)
            let url=root.appendingPathComponent(kind.rawValue+".usdz");try recipe.writeUSDZ(to:url)
            let model=try record(recipe,url:url)
            XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:model,url:url))
            XCTAssertEqual(try CatalogModelRecognition.recognizedRecipe(record:model,url:url,kind:kind),recipe)
            XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:model,url:url,kind:.bed))
            var changed=try Data(contentsOf:url);changed.append(0);try changed.write(to:url)
            XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:model,url:url,kind:kind))
        }
    }
    @MainActor func testV22ChairRoundTripBindsRecipeToBytesAndOldHeadersRejectIt() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=root.appendingPathComponent("source");_=try ManualRoomDefinition(name:"参考椅").buildDraft(in:source)
        let scene=SceneStore(directory:source),scan=source.appendingPathComponent(scene.document.modelFile+".json"),objectID=UUID(),dims=[0.7,1.1,0.7]
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:scan)) as? [String:Any])
        raw["objects"]=[["identifier":objectID.uuidString,"category":["chair":[:]],"dimensions":dims,
                         "transform":[1,0,0,0,0,1,0,0,0,0,1,0,0,0.55,0,1]]]
        try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys).write(to:scan)
        try scene.installScan(modelFile:scene.document.modelFile,geometry:scene.document.geometry)
        let store=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(store.collect(scene,name:"参考椅"))
        let appearance=SeatingAppearanceRecipe(kind:.chair,seatHex:"#A76635",backHex:"#AA703E",chairStyle:.paddedBack)
        let recipe=FurnitureCatalogRecipe(kind:.chair,palette:.warmNeutral,dimensions:dims,silhouette:.soft,seatingAppearance:appearance)
        let asset=root.appendingPathComponent("chair.usdz");try recipe.writeUSDZ(to:asset)
        let model=FurnitureModelRecord(id:UUID(),objectID:objectID,sourceScanDigest:scene.document.assets!.scan,title:"实景椅子",issue:.shape,
            digest:try SceneAssetDigests.hash(asset),sourceDimensions:dims,imageCount:2,createdAt:Date(),imported:true,seatingAppearance:appearance)
        XCTAssertTrue(store.saveFurnitureModel(model,from:asset,roomID:store.document.rooms[0].id),store.error ?? "")
        let package=root.appendingPathComponent("chair.homescene");try WholeHomePackage.create(document:store.document,directory:store.directory,output:package)
        let header=try WholeHomePackage.extract(package,to:root.appendingPathComponent("extracted"))
        XCTAssertEqual(header.version,22);XCTAssertEqual(header.project.furnitureModels.first?.seatingAppearance,appearance)
        let bytes=try Data(contentsOf:package),downgraded=root.appendingPathComponent("v21.homescene")
        try rewriteHeader(bytes,version:21).write(to:downgraded)
        XCTAssertThrowsError(try WholeHomePackage.extract(downgraded,to:root.appendingPathComponent("rejected-old")))
        var falseClaim=model;falseClaim.seatingAppearance?.backHex="#FFFFFF"
        XCTAssertNil(try CatalogModelRecognition.recognizedRecipe(record:falseClaim,url:asset))
        var forged=store.document;forged.rooms[0].furnitureModels?[0].seatingAppearance?.backHex="#FFFFFF"
        XCTAssertThrowsError(try WholeHomePackage.create(document:forged,directory:store.directory,output:root.appendingPathComponent("false.homescene")))
        var mixed=model;mixed.photoAppearance = .init(headboardHex:"#FFFFFF");XCTAssertFalse(mixed.isValid)
        XCTAssertEqual(try Data(contentsOf:package),bytes)
    }

}

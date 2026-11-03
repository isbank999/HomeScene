import Foundation
import CryptoKit
import ImageIO

struct PreparedHomeProjectImport:Identifiable {
    let id=UUID()
    let directory:URL
    let document:WholeHomeDocument
    let expectedID:UUID
    let expectedRevision:Int
}
enum WholeHomePackage {
    static let magic=Data("HSHOME01".utf8)
    struct Entry:Codable { let kind:String;let id:UUID;let size:Int;let digest:String }
    struct Header:Codable { let version:Int;let project:WholeHomeDocument;let entries:[Entry] }
    static func isProject(_ url:URL)->Bool {
        guard let source=try? FileHandle(forReadingFrom:url) else { return false }
        defer { try? source.close() };return (try? source.read(upToCount:8)) == magic
    }
    static func validPhoto(_ url:URL,digest:String)throws {
        guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,(1...8_000_000).contains(size),try SceneAssetDigests.hash(url) == digest,
              let source=CGImageSourceCreateWithURL(url as CFURL,nil),CGImageSourceGetType(source) as String? == "public.jpeg",
              let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=props[kCGImagePropertyPixelWidth] as? Int,let height=props[kCGImagePropertyPixelHeight] as? Int,
              (1...3072).contains(width),(1...3072).contains(height) else { throw ScenePackage.Failure.invalid }
    }
    static func create(document:WholeHomeDocument,directory:URL,output:URL)throws {
        guard document.isValid,!document.rooms.isEmpty,document.rooms.count <= 100,document.rooms.flatMap(\.photos).count <= 1000 else { throw ScenePackage.Failure.invalid }
        let stage=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:stage) }
        var entries:[Entry]=[],files:[URL]=[]
        var hasSceneV2=false
        var hasSceneV3=false
        var hasSceneV4=false
        var hasSceneV5=false
        var hasSceneV6=false
        var hasSceneV7=false
        for room in document.rooms {
            let source=directory.appendingPathComponent("rooms").appendingPathComponent(room.folder.uuidString)
            let manifest=source.appendingPathComponent("scene.json")
            guard (try manifest.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= 5_000_000 else { throw ScenePackage.Failure.invalid }
            let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
            hasSceneV2 = hasSceneV2 || scene.schemaVersion >= 2
            hasSceneV3 = hasSceneV3 || scene.schemaVersion >= 3
            hasSceneV4 = hasSceneV4 || scene.schemaVersion >= 4
            hasSceneV5 = hasSceneV5 || scene.schemaVersion >= 5
            hasSceneV6 = hasSceneV6 || scene.schemaVersion >= 6
            hasSceneV7 = hasSceneV7 || scene.schemaVersion >= 7
            guard scene.id == room.sceneID,room.validAddedObjects(in:scene),room.validLampBindings(in:scene),room.validCartoonAppearance(in:scene) else { throw ScenePackage.Failure.invalid }
            let packaged=stage.appendingPathComponent(room.id.uuidString+".homescene")
            try ScenePackage.create(document:scene,directory:source,output:packaged)
            files.append(packaged);entries.append(Entry(kind:"room",id:room.id,size:try packaged.resourceValues(forKeys:[.fileSizeKey]).fileSize!,digest:try SceneAssetDigests.hash(packaged)))
            for photo in room.photos {
                let file=directory.appendingPathComponent("photos").appendingPathComponent(photo.filename)
                try validPhoto(file,digest:photo.digest)
                files.append(file);entries.append(Entry(kind:"photo",id:photo.id,size:try file.resourceValues(forKeys:[.fileSizeKey]).fileSize!,digest:photo.digest))
            }
            for model in room.furnitureModels ?? [] {
                let file=directory.appendingPathComponent("furniture").appendingPathComponent(model.filename)
                try FurnitureModelFiles.validate(file,digest:model.digest)
                if model.photoAppearance != nil || model.seatingAppearance != nil {
                    guard try CatalogModelRecognition.recognizedRecipe(record:model,url:file) != nil else { throw ScenePackage.Failure.invalid }
                }
                files.append(file);entries.append(Entry(kind:"furniture",id:model.id,size:try file.resourceValues(forKeys:[.fileSizeKey]).fileSize!,digest:model.digest))
            }
        }
        guard entries.reduce(0,{ $0+$1.size }) <= 505_000_000 else { throw ScenePackage.Failure.invalid }
        let needsV4=document.renderStyle != nil || document.rooms.contains { ($0.furniturePlacements ?? []).contains { $0.shapeCorrection != nil } }
        let needsV5=document.rooms.contains { ($0.furniturePlacements ?? []).contains { $0.meshCleanup != nil } }
        let needsV6=document.rooms.contains { ($0.furniturePlacements ?? []).contains { $0.meshCleanup?.boundaryMode != nil } }
        let needsV7=document.renderStyle == .flatCartoon || document.rooms.contains { ($0.furniturePlacements ?? []).contains { $0.surfaceColor != nil || $0.meshCleanup?.localDeformations != nil } }
        let needsV8=document.rooms.contains { ($0.furniturePlacements ?? []).contains { $0.partColors != nil } }
        let needsV9=document.renderStyle == .toonShaded || document.renderStyle == .toonOutlined
        let needsV10=hasSceneV2 || document.rooms.contains { !($0.scanReferences ?? []).isEmpty }
        let needsV11=document.rooms.contains { !($0.addedObjects ?? []).isEmpty }
        let needsV13=document.furnitureModels.contains { $0.importOrientation != nil }
        let needsV15=document.rooms.contains { !($0.lampBindings ?? []).isEmpty }
        let needsV16=document.rooms.contains { ($0.lampBindings ?? []).contains { $0.circuitApprovals != nil } }
        let needsV21=document.furnitureModels.contains { $0.photoAppearance?.headboardStyleHint == .dipped }
        let needsV22=document.furnitureModels.contains { $0.seatingAppearance != nil }
        let version=hasSceneV7 ? 24 : hasSceneV6 ? 23 : needsV22 ? 22 : needsV21 ? 21 : document.furnitureModels.contains { $0.photoAppearance != nil } ? 20 : document.rooms.contains { $0.cartoonAppearance != nil } ? 19 : hasSceneV5 ? 18 : hasSceneV4 ? 17 : needsV16 ? 16 : needsV15 ? 15 : hasSceneV3 ? 14 : needsV13 ? 13 : document.presentationLighting != nil ? 12 : needsV11 ? 11 : needsV10 ? 10 : needsV9 ? 9 : needsV8 ? 8 : needsV7 ? 7 : needsV6 ? 6 : (needsV5 ? 5 : (needsV4 ? 4 : (document.rooms.contains { !($0.furniturePlacements ?? []).isEmpty } ? 3 : (document.furnitureModels.isEmpty ? 1 : 2))))
        let header=try JSONEncoder().encode(Header(version:version,project:document,entries:entries))
        guard header.count <= 1_000_000,44+header.count+entries.reduce(0,{ $0+$1.size }) <= 506_000_000 else { throw ScenePackage.Failure.invalid }
        try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
        let temp=output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".partial")
        defer { try? FileManager.default.removeItem(at:temp) }
        guard FileManager.default.createFile(atPath:temp.path,contents:nil) else { throw ScenePackage.Failure.invalid }
        let target=try FileHandle(forWritingTo:temp);defer { try? target.close() }
        try target.write(contentsOf:magic)
        try target.write(contentsOf:Data((0..<4).map { UInt8((header.count >> ($0*8)) & 255) }))
        try target.write(contentsOf:Data(SHA256.hash(data:header)));try target.write(contentsOf:header)
        for (file,entry) in zip(files,entries) {
            let source=try FileHandle(forReadingFrom:file);defer { try? source.close() }
            guard try ScenePackage.transfer(source,to:target,count:entry.size) == entry.digest,(try source.read(upToCount:1))?.isEmpty != false else { throw ScenePackage.Failure.changed }
        }
        try target.synchronize();try target.close();try FileManager.default.moveItem(at:temp,to:output)
    }
    static func extract(_ input:URL,to directory:URL)throws->Header {
        let values=try input.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,let total=values.fileSize,total <= 506_000_000 else { throw ScenePackage.Failure.invalid }
        let source=try FileHandle(forReadingFrom:input);defer { try? source.close() }
        guard try ScenePackage.read(source,count:8) == magic else { throw ScenePackage.Failure.invalid }
        let length=try ScenePackage.read(source,count:4).enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
        guard (1...1_000_000).contains(length) else { throw ScenePackage.Failure.invalid }
        let digest=try ScenePackage.read(source,count:32),raw=try ScenePackage.read(source,count:length)
        guard digest == Data(SHA256.hash(data:raw)) else { throw ScenePackage.Failure.invalid }
        let header=try JSONDecoder().decode(Header.self,from:raw)
        let photos=header.project.rooms.flatMap(\.photos)
        let furniture=header.project.furnitureModels
        guard (1...24).contains(header.version),
              (header.version >= 22 || furniture.allSatisfy { $0.seatingAppearance == nil }),
              (header.version >= 21 || furniture.allSatisfy { $0.photoAppearance?.headboardStyleHint != .dipped }),
              (header.version >= 20 || furniture.allSatisfy { $0.photoAppearance == nil }),
              (header.version >= 19 || header.project.rooms.allSatisfy { $0.cartoonAppearance == nil }),
              (header.version >= 16 || header.project.rooms.allSatisfy { ($0.lampBindings ?? []).allSatisfy { $0.circuitApprovals == nil } }),
              (header.version >= 15 || header.project.rooms.allSatisfy { ($0.lampBindings ?? []).isEmpty }),(header.version >= 2 || furniture.isEmpty),(header.version >= 3 || header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).isEmpty }),
              (header.version >= 13 || furniture.allSatisfy { $0.importOrientation == nil }),
              (header.version >= 12 || header.project.presentationLighting == nil),
              (header.version >= 11 || header.project.rooms.allSatisfy { ($0.addedObjects ?? []).isEmpty }),
              (header.version >= 10 || header.project.rooms.allSatisfy { ($0.scanReferences ?? []).isEmpty }),
              (header.version >= 9 || (header.project.renderStyle != .toonShaded && header.project.renderStyle != .toonOutlined)),
              (header.version >= 8 || header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).allSatisfy { $0.partColors == nil } }),
              (header.version >= 7 || (header.project.renderStyle != .flatCartoon && header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).allSatisfy { $0.surfaceColor == nil && $0.meshCleanup?.localDeformations == nil } })),
              (header.version >= 6 || header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).allSatisfy { $0.meshCleanup?.boundaryMode == nil } }),
              (header.version >= 5 || header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).allSatisfy { $0.meshCleanup == nil } }),
              (header.version >= 4 || (header.project.renderStyle == nil && header.project.rooms.allSatisfy { ($0.furniturePlacements ?? []).allSatisfy { $0.shapeCorrection == nil } })),
              header.project.isValid,!header.project.rooms.isEmpty,header.project.rooms.count <= 100,photos.count <= 1000,
              header.entries.count == header.project.rooms.count+photos.count+furniture.count,
              header.entries.allSatisfy({ ["room","photo","furniture"].contains($0.kind) && (1...506_000_000).contains($0.size) && ($0.kind != "furniture" || $0.size <= FurnitureModelFiles.maximumSize) && SceneObjectCatalog.isDigest($0.digest) }),
              Set(header.entries.filter { $0.kind == "room" }.map(\.id)) == Set(header.project.rooms.map(\.id)),
              Set(header.entries.filter { $0.kind == "photo" }.map(\.id)) == Set(photos.map(\.id)),
              Set(header.entries.filter { $0.kind == "furniture" }.map(\.id)) == Set(furniture.map(\.id)),
              total == 44+length+header.entries.reduce(0,{ $0+$1.size }) else { throw ScenePackage.Failure.invalid }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        var success=false;defer { if !success { try? FileManager.default.removeItem(at:directory) } }
        for entry in header.entries {
            let file=directory.appendingPathComponent(entry.kind+"-"+entry.id.uuidString)
            guard FileManager.default.createFile(atPath:file.path,contents:nil) else { throw ScenePackage.Failure.invalid }
            let target=try FileHandle(forWritingTo:file);defer { try? target.close() }
            guard try ScenePackage.transfer(source,to:target,count:entry.size) == entry.digest else { throw ScenePackage.Failure.invalid }
            try target.close()
            if entry.kind == "room" {
                let scene=try ScenePackage.manifest(in:file)
                guard let room=header.project.rooms.first(where: { $0.id == entry.id }),scene.id == room.sceneID,
                      room.validAddedObjects(in:scene),room.validLampBindings(in:scene),room.validCartoonAppearance(in:scene),
                      (header.version >= 10 || scene.schemaVersion == 1),
                      (header.version >= 14 || scene.schemaVersion < 3),
                      (header.version >= 17 || scene.schemaVersion < 4),
                      (header.version >= 18 || scene.schemaVersion < 5),
                      (header.version >= 23 || scene.schemaVersion < 6),
                      (header.version >= 24 || scene.schemaVersion < 7) else { throw ScenePackage.Failure.invalid }
            }
            if entry.kind == "photo" {
                guard photos.first(where: { $0.id == entry.id })?.digest == entry.digest else { throw ScenePackage.Failure.invalid }
                try validPhoto(file,digest:entry.digest)
            }
            if entry.kind == "furniture" {
                guard let model=furniture.first(where: { $0.id == entry.id }),model.digest == entry.digest else { throw ScenePackage.Failure.invalid }
                try FurnitureModelFiles.validate(file,digest:entry.digest)
                if model.photoAppearance != nil || model.seatingAppearance != nil {
                    guard try CatalogModelRecognition.recognizedRecipe(record:model,url:file) != nil else { throw ScenePackage.Failure.invalid }
                }
            }
        }
        guard (try source.read(upToCount:1))?.isEmpty != false else { throw ScenePackage.Failure.invalid }
        success=true;return header
    }
}

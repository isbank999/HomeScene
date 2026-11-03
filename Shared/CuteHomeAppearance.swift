import Foundation

/// Display-only finishes derived from scan photographs. Original scene assets stay immutable.
enum CuteHomeAppearance {
    static func fingerprint<T:Encodable>(_ value:T)throws->String {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        return ScanReferenceFrame.hash(try encoder.encode(value))
    }
    static func valid(_ layer:SceneAppearanceLayer,in scene:SceneDocument,allowHistorical:Bool=false)->Bool {
        guard layer.isValid,layer.sceneID == scene.id,let assets=scene.assets,let catalog=scene.catalog,
              catalog.isValid,catalog.sceneID == scene.id,catalog.scanDigest == assets.scan,catalog.modelDigest == assets.model else { return false }
        if layer.scanDigest != assets.scan { return allowHistorical }
        return Set(layer.overrides.map(\.objectID)).isSubset(of:Set(catalog.objects.map(\.id)))
    }
    static func merged(base:SceneAppearanceLayer?,automatic:SceneAppearanceLayer?,scene:SceneDocument)->SceneAppearanceLayer? {
        guard let automatic,valid(automatic,in:scene) else { return base }
        var result=base ?? SceneAppearanceLayer(sceneID:scene.id,scanDigest:automatic.scanDigest)
        guard valid(result,in:scene) else { return base }
        for value in automatic.overrides {
            if let index=result.overrides.firstIndex(where:{ $0.objectID == value.objectID }) {
                var original=result.overrides[index]
                if let tint=value.tintHex { original.tintHex=tint }
                if let material=value.material { original.material=material }
                if let roughness=value.roughness { original.roughness=roughness }
                if let metallic=value.metallic { original.metallic=metallic }
                if let texture=value.texture { original.texture=texture }
                result.overrides[index]=original
            } else { result.overrides.append(value) }
        }
        return result
    }
    /// This also validates colors before any owned model files are copied into the project.
    static func applying(_ appearance:SceneAppearanceLayer?,furnitureColors:[UUID:String],to room:HomeRoomRecord,in scene:SceneDocument)throws->HomeRoomRecord {
        guard room.sceneID == scene.id,appearance.map({ valid($0,in:scene) }) ?? true,
              furnitureColors.values.allSatisfy({ FurnitureSurfaceColor(hex:$0).isValid }) else { throw Failure.invalid }
        let placements=room.furniturePlacements ?? [],models=room.furnitureModels ?? []
        for objectID in furnitureColors.keys {
            guard let placement=placements.first(where:{ $0.objectID == objectID }),
                  placement.sourceScanDigest == scene.assets?.scan,
                  let model=models.first(where:{ $0.id == placement.modelID }),room.matches(model:model,in:scene) else { throw Failure.invalid }
        }
        var next=room
        if let appearance { next.cartoonAppearance=appearance }
        if !furnitureColors.isEmpty {
            next.furniturePlacements=placements.map { placement in
                var value=placement
                if let color=furnitureColors[placement.objectID] { value.surfaceColor=FurnitureSurfaceColor(hex:color) }
                return value
            }
        }
        return next
    }
    /// Full source identity prevents accepting a proposal made before a binding or finish edit.
    static func validateSource(_ expected:SceneDocument,room:HomeRoomRecord,roomDirectory:URL,projectDirectory:URL)throws {
        for folder in [projectDirectory,roomDirectory] {
            let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isDirectory == true,values.isSymbolicLink != true else { throw Failure.changed }
        }
        let manifest=roomDirectory.appendingPathComponent("scene.json")
        let manifestValues=try manifest.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard manifestValues.isRegularFile == true,manifestValues.isSymbolicLink != true,
              let size=manifestValues.fileSize,(1...5_000_000).contains(size) else { throw Failure.changed }
        let scene=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:manifest)).validated()
        guard room.sceneID == scene.id,try fingerprint(scene) == fingerprint(expected),let assets=scene.assets,
              let catalog=scene.catalog,room.validAddedObjects(in:scene) else { throw Failure.changed }
        let model=roomDirectory.appendingPathComponent(scene.modelFile),scan=roomDirectory.appendingPathComponent(scene.modelFile+".json")
        for file in [model,scan] {
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true,values.isSymbolicLink != true else { throw Failure.changed }
        }
        let actual=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard actual.model == assets.model,actual.scan == assets.scan,
              try SceneObjectCatalog.read(Data(contentsOf:scan),sceneID:scene.id,assets:actual).objects == catalog.objects else { throw Failure.changed }
        // Validate active current-scan replacements, retaining historical model records untouched.
        for placement in room.furniturePlacements ?? [] where placement.sourceScanDigest == assets.scan {
            guard let record=room.furnitureModels?.first(where:{ $0.id == placement.modelID }),room.matches(model:record,in:scene) else { throw Failure.changed }
            try FurnitureModelFiles.validate(projectDirectory.appendingPathComponent("furniture").appendingPathComponent(record.filename),digest:record.digest)
        }
    }
    enum Failure:LocalizedError {
        case invalid,changed
        var errorDescription:String? {
            switch self {
            case .invalid:return "实景配色与当前房间不匹配，请重新生成预览；原资料已保留"
            case .changed:return "房间或项目已变化，请关闭后重新生成预览；原资料已保留"
            }
        }
    }
}

extension HomeRoomRecord {
    /// Historical layers may travel with a room, but are dormant after its scan changes.
    func validCartoonAppearance(in scene:SceneDocument)->Bool {
        sceneID == scene.id && (cartoonAppearance.map { CuteHomeAppearance.valid($0,in:scene,allowHistorical:true) } ?? true)
    }
    func displayAppearance(in scene:SceneDocument)->SceneAppearanceLayer? {
        guard sceneID == scene.id else { return scene.appearance }
        return CuteHomeAppearance.merged(base:scene.appearance,automatic:cartoonAppearance,scene:scene)
    }
}

extension WholeHomeStore {
    func displayAppearance(for scene:SceneDocument)->SceneAppearanceLayer? {
        document.rooms.first { $0.sceneID == scene.id }?.displayAppearance(in:scene) ?? scene.appearance
    }
    func validateCuteHomeProjectSnapshot()throws {
        let file=directory.appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath:file.path) else {
            if document.revision == 0 { return }
            throw CuteHomeAppearance.Failure.changed
        }
        let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,
              let size=values.fileSize,(1...5_000_000).contains(size) else { throw CuteHomeAppearance.Failure.changed }
        let disk=try JSONDecoder().decode(WholeHomeDocument.self,from:Data(contentsOf:file))
        guard disk.isValid,try CuteHomeAppearance.fingerprint(disk) == CuteHomeAppearance.fingerprint(document) else { throw CuteHomeAppearance.Failure.changed }
    }
    @discardableResult func saveCuteHomeAppearance(scene:SceneDocument,roomID:UUID,expectedRevision:Int,appearance:SceneAppearanceLayer,furnitureColors:[UUID:String],style:SceneRenderStyle,lighting:ScenePresentationLighting)->Bool {
        do {
            guard document.revision == expectedRevision,let index=document.rooms.firstIndex(where:{ $0.id == roomID }) else { throw CuteHomeAppearance.Failure.changed }
            try validateCuteHomeProjectSnapshot()
            let room=document.rooms[index]
            try CuteHomeAppearance.validateSource(scene,room:room,roomDirectory:roomDirectory(room),projectDirectory:directory)
            var next=document
            next.rooms[index]=try CuteHomeAppearance.applying(appearance,furnitureColors:furnitureColors,to:room,in:scene)
            next.renderStyle=style == .original ? nil:style
            next.presentationLighting=lighting == .original ? nil:lighting
            try validateCuteHomeProjectSnapshot()
            return commit(next)
        } catch { self.error="卡通小屋未保存：\(error.localizedDescription)";return false }
    }
}

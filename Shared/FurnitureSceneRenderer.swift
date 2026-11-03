import Foundation
import RealityKit

/// Each viewer owns this display layer. Loaded originals and cached model templates are never edited.
@MainActor final class FurnitureSceneRenderer {
    typealias Loader=(FurnitureRenderItem,@escaping(Result<Entity,Error>)->Void)->Void
    private let loader:Loader
    private var entities:[String:Entity]=[:]
    private var enabled:[String:Bool]=[:]
    private var nodes:[SceneRenderNode]=[]
    private var hidden:Set<String>=[]
    private var wrappers:[Entity]=[]
    private var templates:[String:Entity]=[:]
    private var materialSlotCache:[String:[FurnitureMaterialSlot]]=[:]
    private var cleaned:[String:(FurnitureMeshCleanup,FurnitureMeshProcessor.Prepared)]=[:]
    private var cleanupJobs:[Task<Void,Never>]=[]
    private var requested:[FurnitureRenderItem]?
    private var catalogKey:String?
    private var renderStyle:SceneRenderStyle = .original
    private var presentationLighting:ScenePresentationLighting = .original
    private var generation=UUID()
    private var onState:((Bool,String?)->Void)?
    private(set) var displayEntities:[UUID:Entity]=[:]
    private(set) var activeCount=0
    private(set) var cleanupReports:[UUID:FurnitureCleanupReport]=[:]
    private(set) var cropFrames:[UUID:FurnitureCropFrame]=[:]
    private(set) var visibleGeometry:[UUID:FurnitureVisibleGeometry]=[:]
    init(loader:Loader?=nil) {
        self.loader=loader ?? { item,completion in
            Task { @MainActor in
                do {
                    try await Task.detached(priority:.userInitiated) { try FurnitureModelFiles.validate(item.url,digest:item.record.digest) }.value
                    RoomModelCache.shared.load(item.url,completion:completion)
                } catch { completion(.failure(error)) }
            }
        }
    }
    func capture(_ root:Entity) {
        cancelCleanup();restore();generation=UUID();entities=[:];enabled=[:];nodes=[];templates=[:];materialSlotCache=[:];cleaned=[:];requested=nil;catalogKey=nil;onState=nil
        func visit(_ node:Entity) {
            guard !SceneToonOutlines.isOutline(node) else { return }
            if node.components[ModelComponent.self] != nil {
                let key=UUID().uuidString,matrix=node.transformMatrix(relativeTo:root)
                entities[key]=node;enabled[key]=node.isEnabled
                nodes.append(SceneRenderNode(key:key,name:node.name,transform:(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } }))
            }
            for child in node.children { visit(child) }
        }
        visit(root)
    }
    private func restore() {
        for key in hidden { entities[key]?.isEnabled=enabled[key] ?? true }
        hidden=[];wrappers.forEach { $0.removeFromParent() };wrappers=[];displayEntities=[:];activeCount=0;cleanupReports=[:];cropFrames=[:];visibleGeometry=[:]
    }
    private func cancelCleanup() { cleanupJobs.forEach { $0.cancel() };cleanupJobs=[] }
    func clear() { generation=UUID();cancelCleanup();restore();requested=nil;onState=nil;cleaned=[:] }
    static func bounds(of model:Entity)->FurnitureModelBounds? {
        let raw=model.visualBounds(relativeTo:model.parent)
        let result=FurnitureModelBounds(min:[Double(raw.min.x),Double(raw.min.y),Double(raw.min.z)],max:[Double(raw.max.x),Double(raw.max.y),Double(raw.max.z)])
        return result.isValid ? result : nil
    }
    func apply(_ items:[FurnitureRenderItem],catalog:SceneObjectCatalog?,to root:Entity,style:SceneRenderStyle = .original,lighting:ScenePresentationLighting = .original,onState:@escaping(Bool,String?)->Void) {
        self.onState=onState
        let key=catalog.map { "\($0.sceneID):\($0.modelDigest):\($0.scanDigest)" }
        guard requested != items || catalogKey != key || renderStyle != style || presentationLighting != lighting else { return }
        requested=items;catalogKey=key;renderStyle=style;presentationLighting=lighting;generation=UUID();let ticket=generation;cancelCleanup();restore()
        guard !items.isEmpty else { onState(false,nil);return }
        guard let catalog,items.count <= 100,
              Set(items.map { $0.record.objectID }).count == items.count,
              Set(items.map { $0.record.id }).count == items.count else { onState(false,"家具来源缺失或重复，已保留原模型");return }
        let matches=SceneMaterialMatching.match(objects:catalog.objects,nodes:nodes)
        onState(true,nil)
        var remaining=items.count,errors:[String]=[]
        func finish(_ message:String?) {
            guard generation == ticket else { return }
            if let message { errors.append(message) };remaining -= 1
            if remaining == 0 { self.onState?(false,errors.first) }
        }
        for item in items {
            let placement=item.placement
            let templateKey=item.record.id.uuidString+":"+item.record.digest+":"+item.url.standardizedFileURL.path
            guard item.record.isValid,placement.isValid,item.record.id == placement.modelID,
                  item.record.objectID == placement.objectID,item.record.sourceScanDigest == placement.sourceScanDigest,
                  placement.sourceScanDigest == catalog.scanDigest else {
                finish("家具无法唯一对应当前扫描，已保留原模型");continue
            }
            let originalKey:String?,original:Entity?
            if let added=item.addedObject {
                guard AddedRoomObject(object:added,sourceScanDigest:placement.sourceScanDigest).isValid,
                      added.id == placement.objectID,added.dimensions == item.record.sourceDimensions,
                      !catalog.objects.contains(where: { $0.id == added.id }) else {
                    finish("新增家具来源无效，已保留原模型");continue
                }
                originalKey=nil;original=nil
            } else {
                guard catalog.objects.contains(where: { $0.id == placement.objectID && $0.kind == .furniture }),
                      let key=matches[placement.objectID],let node=entities[key],node.children.allSatisfy({ SceneToonOutlines.isOutline($0) }) else {
                    finish("家具无法唯一对应当前扫描，已保留原模型");continue
                }
                originalKey=key;original=node
            }
            func install(_ template:Entity,cleanedModel:Entity?=nil) {
                let model=template.clone(recursive:true)
                FurnitureStaticDisplay.stripInteraction(model)
                let colorSlots:[FurnitureMaterialSlot]
                if (placement.partColors ?? []).isEmpty { colorSlots=[] }
                else if let cached=materialSlotCache[templateKey] { colorSlots=cached }
                else { colorSlots=FurnitureSurfaceMaterials.slots(in:template);materialSlotCache[templateKey]=colorSlots }
                guard let bounds=Self.bounds(of:model) else {
                    finish("家具模型尺寸无效，已保留原模型");return
                }
                let correction=placement.shapeCorrection ?? FurnitureShapeCorrection()
                let centered=Entity();centered.addChild(model)
                centered.position=SIMD3<Float>((0..<3).map { Float(-(bounds.min[$0]+bounds.max[$0])/2) })
                let tilt=Entity();tilt.addChild(centered)
                tilt.orientation=simd_quatf(vector:SIMD4<Float>(correction.rotation.vector))
                let stretch=Entity();stretch.addChild(tilt);stretch.scale=[Float(correction.width),Float(correction.height),Float(correction.depth)]
                guard let adjusted=Self.bounds(of:stretch),adjusted.size.allSatisfy({ $0*placement.scale <= 1000 && $0*placement.scale > 0.00001 }) else {
                    finish("修正后的家具尺寸无效，已保留原模型");return
                }
                let normalized=Entity();normalized.addChild(stretch)
                normalized.position=[Float(-(adjusted.min[0]+adjusted.max[0])/2),Float(-adjusted.min[1]),Float(-(adjusted.min[2]+adjusted.max[2])/2)]
                // Determine the pivot from the uncleaned model, so cropping never moves the kept surfaces.
                if let cleanedModel { model.removeFromParent();let replacement=cleanedModel.clone(recursive:true);FurnitureStaticDisplay.stripInteraction(replacement);centered.addChild(replacement);FurnitureSurfaceMaterials.apply(placement.surfaceColor,to:replacement,partColors:placement.partColors ?? [],sourceSlots:colorSlots);SceneStyleMaterials.apply(style,to:replacement,lighting:lighting) }
                else { FurnitureSurfaceMaterials.apply(placement.surfaceColor,to:model,partColors:placement.partColors ?? [],sourceSlots:colorSlots);SceneStyleMaterials.apply(style,to:model,lighting:lighting) }
                let wrapper=Entity();wrapper.name="HomeSceneFurniture-"+item.record.id.uuidString
                wrapper.addChild(normalized);wrapper.scale=SIMD3<Float>(repeating:Float(placement.scale))
                wrapper.position=SIMD3<Float>(Float(placement.x),Float(placement.y),Float(placement.z))
                wrapper.orientation=simd_quatf(angle:Float(-placement.heading*Double.pi/180),axis:[0,1,0])
                // Measure only the installed display hierarchy, in wrapper axes before overall placement.
                // A flat/degenerate result can still render; it simply has no safe 3D fitting action.
                let rawVisible=normalized.visualBounds(relativeTo:wrapper)
                let local=FurnitureModelBounds(min:[Double(rawVisible.min.x),Double(rawVisible.min.y),Double(rawVisible.min.z)],max:[Double(rawVisible.max.x),Double(rawVisible.max.y),Double(rawVisible.max.z)])
                let geometry=FurnitureVisibleGeometry(modelID:item.record.id,digest:item.record.digest,placement:placement,localBounds:local,uncleanedBounds:adjusted)
                if geometry.isValid { visibleGeometry[item.record.id]=geometry }
                SceneToonOutlines.apply(style,to:normalized)
                root.addChild(wrapper);wrappers.append(wrapper);displayEntities[item.record.id]=wrapper
                if let originalKey,let original { hidden.insert(originalKey);original.isEnabled=false }
                activeCount += 1
                let matrix=centered.transformMatrix(relativeTo:nil)
                cropFrames[item.record.id]=FurnitureCropFrame(bounds:bounds,toWorld:simd_double4x4(columns:(SIMD4<Double>(matrix.columns.0),SIMD4<Double>(matrix.columns.1),SIMD4<Double>(matrix.columns.2),SIMD4<Double>(matrix.columns.3))))
                finish(nil)
            }
            func prepare(_ template:Entity) {
                guard let options=placement.meshCleanup,!options.isIdentity else { install(template);return }
                if let cached=cleaned[templateKey],cached.0 == options {
                    cleanupReports[item.record.id]=cached.1.report;install(template,cleanedModel:cached.1.model);return
                }
                let job=Task { @MainActor [weak self,weak root] in
                    do {
                        let result=try await FurnitureMeshProcessor.process(template,options:options)
                        guard let self,root != nil,self.generation == ticket,!Task.isCancelled else { return }
                        self.cleaned[templateKey]=(options,result);self.cleanupReports[item.record.id]=result.report
                        install(template,cleanedModel:result.model)
                    } catch {
                        guard let self,self.generation == ticket,!Task.isCancelled else { return }
                        finish("家具清理未应用：\(error.localizedDescription)；原家具保留")
                    }
                }
                cleanupJobs.append(job)
            }
            if let template=templates[templateKey] { prepare(template) }
            else {
                loader(item) { [weak self,weak root] result in
                    guard let self,root != nil,self.generation == ticket else { return }
                    switch result {
                    case .success(let model):self.templates[templateKey]=model;prepare(model)
                    case .failure(let error):finish("家具模型加载失败：\(error.localizedDescription)；已保留原模型")
                    }
                }
            }
        }
    }
}

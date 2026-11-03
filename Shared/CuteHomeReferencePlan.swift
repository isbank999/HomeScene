import Foundation

/// One automatic proposal, tied to the original object identities. Geometry and
/// photographs remain untouched; only reliable observations enter the preview.
struct CuteHomeReferencePlan {
    let models:CuteHomePlan
    let selections:[FurnitureQuickModelSelection]
    let appearance:SceneAppearanceLayer?
    let furnitureColors:[UUID:String]
    let wallCount:Int
    let furnitureCount:Int
    let floorCount:Int
    let estimates:[ScanObjectColorEstimate]
    let bedEvidence:[BedPhotoEvidence]
    let allowReplacing:Set<UUID>
    var photoBedCount:Int { bedEvidence.count }
    var updatedBedCount:Int { allowReplacing.intersection(Set(bedEvidence.map(\.objectID))).count }
    var seatingEvidence:[SeatingPhotoEvidence]=[]
    var paletteWallCount:Int=0
    var photoSeatingCount:Int { seatingEvidence.count }
    var updatedSeatingCount:Int { allowReplacing.intersection(Set(seatingEvidence.map(\.objectID))).count }

    static func prepare(scene:SceneDocument,room:HomeRoomRecord,estimates:[ScanObjectColorEstimate],bedEvidence:[BedPhotoEvidence]=[],recognizedBeds:[UUID:FurnitureCatalogRecipe]=[:],seatingEvidence:[SeatingPhotoEvidence]=[],recognizedSeating:[UUID:FurnitureCatalogRecipe]=[:])->Self {
        let plan=CuteHomePlan.prepare(scene:scene,room:room)
        if scene.captureRepresentation == .solidMesh { return .init(models:plan,selections:[],appearance:nil,furnitureColors:[:],wallCount:0,furnitureCount:0,floorCount:0,estimates:[],bedEvidence:[],allowReplacing:[]) }
        let objects=scene.catalog?.objects ?? []
        guard (try? scene.validated()) != nil,room.sceneID==scene.id,let assets=scene.assets,let catalog=scene.catalog,
              catalog.isValid,catalog.sceneID==scene.id,catalog.scanDigest==assets.scan,catalog.modelDigest==assets.model else {
            return .init(models:plan,selections:plan.selections,appearance:nil,furnitureColors:[:],wallCount:0,furnitureCount:0,floorCount:0,estimates:[],bedEvidence:[],allowReplacing:[])
        }
        let valid=estimates.filter { estimate in
            estimate.confidence.isFinite && (0.55...1).contains(estimate.confidence) && estimate.frameCount>0 && estimate.sampleCount>0
                && CartoonReferenceColor.softened(estimate.hex) != nil
                && objects.contains { $0.id==estimate.objectID && [.wall,.floor,.furniture].contains($0.kind) }
        }
        var colors:[UUID:String]=[:]
        // A duplicate estimate cannot silently choose whichever happened to be last.
        for group in Dictionary(grouping:valid,by:\.objectID).values where group.count==1 {
            let value=group[0]
            colors[value.objectID]=value.cartoonHex.flatMap { FurnitureSurfaceColor(hex:$0).isValid ? $0:nil } ?? CartoonReferenceColor.softened(value.hex)
        }
        let originals=Dictionary(uniqueKeysWithValues:valid.filter { colors[$0.objectID] != nil }.map { ($0.objectID,$0.hex) })
        var selections=plan.selections.map { selection -> FurnitureQuickModelSelection in
            var recipe=selection.recipe
            if let hex=originals[selection.objectID] { recipe.referenceColor = .init(hex:hex) }
            return .init(objectID:selection.objectID,recipe:recipe,surfaceColor:selection.surfaceColor)
        }
        let frames=Set(scene.scanCapture?.frames.map(\.id) ?? [])
        var accepted:[BedPhotoEvidence]=[],replacements=Set<UUID>()
        for group in Dictionary(grouping:bedEvidence,by:\.objectID).values where group.count==1 {
            let evidence=group[0]
            guard evidence.sourceScanDigest==assets.scan,evidence.confidence.isFinite,(0.55...1).contains(evidence.confidence),
                  evidence.frameIDs.count>=2,evidence.frameIDs.count<=20,Set(evidence.frameIDs).count==evidence.frameIDs.count,
                  Set(evidence.frameIDs).isSubset(of:frames),[-1,1].contains(evidence.headboardEnd),
                  let object=objects.first(where:{ $0.id==evidence.objectID && $0.kind == .furniture && $0.category=="bed" }) else { continue }
            func roleValid(_ ids:[UUID],_ score:Double?)->Bool {
                ids.count>=2 && Set(ids).count==ids.count && Set(ids).isSubset(of:Set(evidence.frameIDs))
                    && score.map { $0.isFinite && (0.55...1).contains($0) }==true
            }
            let head=evidence.headboardEnd == -1 && roleValid(evidence.headboardFrameIDs,evidence.headboardConfidence)
            let bedding=roleValid(evidence.beddingFrameIDs,evidence.beddingConfidence)
            let style=evidence.headboardStyle.flatMap { value -> BedHeadboardStyleHint? in
                guard head,evidence.topProfile==nil,value.confidence.isFinite,(0.7...1).contains(value.confidence),
                      value.frameIDs.count>=2,Set(value.frameIDs).count==value.frameIDs.count,
                      Set(value.frameIDs).isSubset(of:Set(evidence.headboardFrameIDs)),
                      value.observations.count==value.frameIDs.count,Set(value.observations.map(\.frameID))==Set(value.frameIDs),
                      value.observations.allSatisfy({ observation in
                          observation.end == -1 && scene.scanCapture?.frames.contains(where:{ $0.id==observation.frameID && $0.cameraTransform==observation.cameraTransform })==true
                      }),let confirmed=BedHeadboardStyle.consensus(value.observations),confirmed.style==value.style,
                      Set(confirmed.frameIDs)==Set(value.frameIDs) else { return nil }
                return value.style
            }
            let parts=BedAppearanceRecipe(headboardHex:head ? evidence.headboardHex:nil,
                                          beddingHex:bedding ? evidence.beddingHex:nil,
                                          frameHex:nil,topProfile:head ? evidence.topProfile:nil,headboardStyleHint:style)
            guard parts.isValid else { continue }
            let recipe=FurnitureCatalogRecipe(kind:.bed,palette:.warmNeutral,dimensions:object.dimensions,silhouette:.soft,bedAppearance:parts)
            guard recipe.isValid else { continue }
            if let index=selections.firstIndex(where:{ $0.objectID==object.id }) {
                selections[index] = .init(objectID:object.id,recipe:recipe,referenceFrameIDs:evidence.frameIDs)
                accepted.append(evidence)
            } else if let placement=room.furniturePlacements?.first(where:{ $0.objectID==object.id && $0.sourceScanDigest==assets.scan }),
                      placement.isValid,placement.shapeCorrection==nil,placement.meshCleanup==nil,(placement.partColors ?? []).isEmpty,
                      let record=room.furnitureModels?.first(where:{ $0.id==placement.modelID }),record.isValid,
                      room.matches(model:record,in:scene),let recognized=recognizedBeds[object.id],recognized.isValid,
                      recognized.kind == .bed,recognized.palette == .warmNeutral,recognized.dimensions==object.dimensions {
                accepted.append(evidence)
                if record.photoAppearance != parts {
                    selections.append(.init(objectID:object.id,recipe:recipe,referenceFrameIDs:evidence.frameIDs))
                    replacements.insert(object.id)
                }
            }
        }
        var acceptedSeating:[SeatingPhotoEvidence]=[]
        for group in Dictionary(grouping:seatingEvidence,by:\.objectID).values where group.count==1 {
            let evidence=group[0],parts=evidence.recipe
            guard evidence.sourceScanDigest==assets.scan,evidence.confidence.isFinite,(0.55...1).contains(evidence.confidence),parts.isValid,
                  evidence.frameIDs.count>=2,evidence.frameIDs.count<=20,Set(evidence.frameIDs).count==evidence.frameIDs.count,
                  Set(evidence.frameIDs).isSubset(of:frames),
                  let object=objects.first(where:{ $0.id==evidence.objectID && $0.kind == .furniture }),
                  FurnitureCatalogKind.suggested(for:object.category)==parts.kind else { continue }
            let observed=Set(evidence.frameIDs)
            let roles=[("top",parts.topHex),("frame",parts.frameHex),("seat",parts.seatHex),("back",parts.backHex)]
            guard roles.allSatisfy({ role,hex in
                guard hex != nil else { return true }
                guard let ids=evidence.partFrameIDs[role] else { return false }
                // A partially hidden seat may have one observation corroborated by
                // the same upholstered back in multiple other views. Never invent IDs.
                let minimum=role=="seat" && parts.backHex != nil && (evidence.partFrameIDs["back"]?.count ?? 0)>=2 ? 1:2
                return ids.count>=minimum && Set(ids).count==ids.count && Set(ids).isSubset(of:observed)
            }) else { continue }
            let recipe=FurnitureCatalogRecipe(kind:parts.kind,palette:.warmNeutral,dimensions:object.dimensions,silhouette:.soft,seatingAppearance:parts)
            guard recipe.isValid else { continue }
            if let index=selections.firstIndex(where:{ $0.objectID==object.id }) {
                selections[index] = .init(objectID:object.id,recipe:recipe,referenceFrameIDs:evidence.frameIDs)
                acceptedSeating.append(evidence)
            } else if let placement=room.furniturePlacements?.first(where:{ $0.objectID==object.id && $0.sourceScanDigest==assets.scan }),
                      placement.isValid,placement.shapeCorrection==nil,placement.meshCleanup==nil,(placement.partColors ?? []).isEmpty,
                      let record=room.furnitureModels?.first(where:{ $0.id==placement.modelID }),record.isValid,
                      room.matches(model:record,in:scene),let recognized=recognizedSeating[object.id],recognized.isValid,
                      recognized.kind==parts.kind,recognized.palette == .warmNeutral,recognized.dimensions==object.dimensions {
                acceptedSeating.append(evidence)
                if record.seatingAppearance != parts {
                    selections.append(.init(objectID:object.id,recipe:recipe,referenceFrameIDs:evidence.frameIDs))
                    replacements.insert(object.id)
                }
            }
        }
        selections.sort { $0.objectID.uuidString < $1.objectID.uuidString }
        let photoIDs=Set(accepted.map(\.objectID)).union(acceptedSeating.map(\.objectID)).union((room.furnitureModels ?? []).filter { $0.sourceScanDigest==assets.scan && ($0.photoAppearance?.isValid==true || $0.seatingAppearance?.isValid==true) }.map(\.objectID))
        let prior=room.cartoonAppearance.flatMap { $0.sceneID==scene.id && $0.scanDigest==scene.assets?.scan && $0.isValid ? $0:nil }
        var layer=prior ?? SceneAppearanceLayer(sceneID:scene.id,scanDigest:scene.assets?.scan ?? "")
        let base=room.displayAppearance(in:scene)
        var paletteWalls=0
        let hasPhotos=(scene.scanCapture?.frames.count ?? 0)>=2
        for object in objects {
            let measured=valid.first { $0.objectID==object.id && colors[object.id] != nil }
            let manual=scene.appearance?.overrides.first { $0.objectID==object.id }
            let manualFinish=manual.map { $0.tintHex != nil || $0.material != nil || $0.texture != nil } ?? false
            if hasPhotos,manualFinish,[SceneObjectKind.wall,.floor].contains(object.kind) { colors.removeValue(forKey:object.id);continue }
            if object.kind == .wall,hasPhotos,!manualFinish,measured?.cartoonHex==nil {
                // An unlit/occluded gray proxy is not reliable wall paint. The
                // cartoon theme uses a cream base, separately from measured evidence.
                colors[object.id]="#F2EDE8";paletteWalls += 1
            }
            if measured?.source == .roomPalette,manualFinish { colors.removeValue(forKey:object.id);continue }
            guard let hex=colors[object.id] else { continue }
            var value=base?.overrides.first { $0.objectID==object.id } ?? SceneObjectAppearance(objectID:object.id)
            value.tintHex=hex
            if object.kind == .floor,measured?.textureHint == .woodPlanks,manual?.texture==nil {
                value.texture = .init(pattern:.woodPlanks,repeatMeters:0.40)
                if value.material==nil || value.material == .original { value.material = .oak }
                value.roughness=value.roughness ?? 0.75
            }
            layer.overrides.removeAll { $0.objectID==object.id };layer.overrides.append(value)
        }
        let placed=Set((room.furniturePlacements ?? []).filter { $0.sourceScanDigest==scene.assets?.scan }.map(\.objectID))
        let furniture=colors.filter { id,_ in placed.contains(id) && !photoIDs.contains(id) && objects.contains { $0.id==id && $0.kind == .furniture } }
        let combined=CuteHomePlan(selections:selections,skippedCount:plan.skippedCount,existingCount:max(0,plan.existingCount-replacements.count))
        return .init(models:combined,selections:selections,appearance:layer.overrides.isEmpty ? nil:layer,
                     furnitureColors:furniture,
                     wallCount:objects.filter { $0.kind == .wall && colors[$0.id] != nil }.count,
                     furnitureCount:objects.filter { $0.kind == .furniture && (colors[$0.id] != nil || photoIDs.contains($0.id)) }.count,
                     floorCount:objects.filter { $0.kind == .floor && colors[$0.id] != nil }.count,
                     estimates:valid.filter { colors[$0.objectID] != nil },bedEvidence:accepted,allowReplacing:replacements,
                     seatingEvidence:acceptedSeating,paletteWallCount:paletteWalls)
    }
    func preview(_ existing:[FurnitureRenderItem])->[FurnitureRenderItem] {
        existing.map { item in
            guard let hex=furnitureColors[item.record.objectID] else { return item }
            var placement=item.placement;placement.surfaceColor = .init(hex:hex)
            return .init(record:item.record,placement:placement,url:item.url,addedObject:item.addedObject)
        }
    }
}

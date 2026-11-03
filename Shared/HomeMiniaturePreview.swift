import Foundation

enum HomeMiniaturePreviewContract {
    static let mode="experimental-miniature-scene"
    static let version="miniature-preview-v1"
    static let referenceVersion="miniature-reference-v2"
    static let readableReferenceVersions=["miniature-reference-v1",referenceVersion]
}

/// Source/version integrity for an AI scene image, not a spatial quality score.
struct HomeMiniaturePreviewDesign:Decodable {
    struct Blueprint:Decodable {
        let version:String;let generationUnit:String;let presentation:String;let roomIDs:[UUID]
        let spatialFidelity:String;let requiresSeparateFurnitureMeshes:Bool;let requiresOneToOneDimensions:Bool;let requiresHumanReview:Bool
    }
    let version:Int;let generationMode:String;let layout:HomeFloorPlan
    let layoutDigest:String;let photosDigest:String;let styleDigest:String
    let scenePreviewVersion:String;let sceneReferenceVersion:String;let blueprint:Blueprint
    let referencePhotoIDs:[UUID];let selectedPhotoIDs:[UUID];let previewImageDigest:String;let provider:String
    let requiresHumanReview:Bool;let threeDGenerated:Bool;let spatialQualityVerified:Bool
    static func validate(_ data:Data,imageDigest:String,snapshot:HomeDesignSubmission,estimate:HomeDesignEstimate?,width:Int,height:Int)throws {
        let m=try JSONDecoder().decode(Self.self,from:data),rooms=Set(snapshot.layout.rooms.map(\.id)),photos=Set(snapshot.photos.map(\.id))
        guard let estimate,estimate.generationMode==HomeMiniaturePreviewContract.mode,estimate.maximumProviderCalls==1,
              estimate.scenePreviewVersion==m.scenePreviewVersion,estimate.sceneReferenceVersion==m.sceneReferenceVersion,
              m.version==1,m.generationMode==HomeMiniaturePreviewContract.mode,m.layout==snapshot.layout,
              m.layoutDigest==snapshot.inputs.layoutDigest,m.photosDigest==snapshot.inputs.photosDigest,m.styleDigest==snapshot.inputs.styleDigest,
              m.scenePreviewVersion==HomeMiniaturePreviewContract.version,HomeMiniaturePreviewContract.readableReferenceVersions.contains(m.sceneReferenceVersion),
              m.provider=="openai",m.previewImageDigest==imageDigest,(256...4096).contains(width),(256...4096).contains(height),
              m.requiresHumanReview,!m.threeDGenerated,!m.spatialQualityVerified,
              m.blueprint.version==HomeMiniaturePreviewContract.version,m.blueprint.generationUnit==(rooms.count==1 ? "room":"home"),
              m.blueprint.presentation=="oblique-cutaway",Set(m.blueprint.roomIDs)==rooms,m.blueprint.roomIDs.count==rooms.count,
              m.blueprint.spatialFidelity=="approximate-miniature",!m.blueprint.requiresSeparateFurnitureMeshes,!m.blueprint.requiresOneToOneDimensions,m.blueprint.requiresHumanReview,
              Set(m.referencePhotoIDs)==photos,m.referencePhotoIDs.count==photos.count,
              !m.selectedPhotoIDs.isEmpty,m.selectedPhotoIDs.count<=8,Set(m.selectedPhotoIDs).count==m.selectedPhotoIDs.count,
              Set(m.selectedPhotoIDs).isSubset(of:photos) else { throw HomeDesignServiceFailure.invalid }
    }
}

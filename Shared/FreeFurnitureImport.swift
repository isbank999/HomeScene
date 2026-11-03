import Foundation
import RealityKit

enum FurnitureImportOrientation:String,Codable,CaseIterable {
    case asLoaded,zUp,minusZUp,xUp
    var title:String {
        switch self { case .asLoaded:return "保持载入方向";case .zUp:return "向前扶正90°";case .minusZUp:return "向后扶正90°";case .xUp:return "向左扶正90°" }
    }
    var correction:FurnitureShapeCorrection? {
        switch self { case .asLoaded:return nil;case .zUp:return .init(tiltX:-90);case .minusZUp:return .init(tiltX:90);case .xUp:return .init(tiltZ:90) }
    }
    func bounds(_ native:FurnitureModelBounds)->FurnitureModelBounds? { correction?.bounds(of:native) ?? (native.isValid ? native:nil) }
}

/// An owned staging copy; the source URL is only accessed while the caller holds its scope.
struct FurnitureImportAsset {
    let url:URL
    let digest:String
    private let directory:URL
    static func stage(_ source:URL,parent:URL=FileManager.default.temporaryDirectory)throws->Self {
        try Task.checkCancellation();try FurnitureModelFiles.validate(source)
        let digest=try SceneAssetDigests.hash(source),folder=parent.appendingPathComponent("HomeSceneFreeImport-"+UUID().uuidString,isDirectory:true)
        let target=folder.appendingPathComponent("source.usdz")
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try FileManager.default.copyItem(at:source,to:target)
            try Task.checkCancellation();try FurnitureModelFiles.validate(target,digest:digest)
            guard try SceneAssetDigests.hash(source)==digest else { throw Failure.changed }
            return Self(url:target,digest:digest,directory:folder)
        } catch { try? FileManager.default.removeItem(at:folder);throw error }
    }
    func discard() { try? FileManager.default.removeItem(at:directory) }
    @MainActor func inspect()async throws->FurnitureImportInspection {
        try FurnitureModelFiles.validate(url,digest:digest)
        let model:Entity=try await withCheckedThrowingContinuation { continuation in
            RoomModelCache.shared.load(url) { continuation.resume(with:$0) }
        }
        try Task.checkCancellation()
        let result=try FurnitureImportInspection.inspect(model)
        try FurnitureModelFiles.validate(url,digest:digest)
        return result
    }
    enum Failure:LocalizedError {
        case changed,unsupported,complex,dimensions
        var errorDescription:String? {
            switch self {
            case .changed:return "模型文件在导入过程中发生变化，请重新选择"
            case .unsupported:return "请使用只含静态家具的USDZ；相机、光源、动画与骨骼模型暂不支持"
            case .complex:return "模型较复杂，当前支持最多20万个三角面、60万个顶点和256个网格部件"
            case .dimensions:return "模型外框或比例无效，请检查方向与单位；目标各边须为0.001–20米"
            }
        }
    }
}

struct FurnitureImportInspection {
    let nativeBounds:FurnitureModelBounds
    let parts:Int
    let vertices:Int
    let triangles:Int
    @MainActor static func inspect(_ root:Entity)throws->Self {
        var nodes=0,parts=0,vertices=0,triangles=0
        func visit(_ node:Entity,depth:Int)throws {
            nodes += 1
            guard nodes<=2048,depth<=64 else { throw FurnitureImportAsset.Failure.complex }
            guard node.availableAnimations.isEmpty,
                  node.components[PointLightComponent.self]==nil,node.components[SpotLightComponent.self]==nil,
                  node.components[DirectionalLightComponent.self]==nil,node.components[PerspectiveCameraComponent.self]==nil else { throw FurnitureImportAsset.Failure.unsupported }
            if let body=node.components[PhysicsBodyComponent.self],body.mode != .static { throw FurnitureImportAsset.Failure.unsupported }
            if #available(iOS 18,macOS 15,macCatalyst 18,*) {
                guard node.components[OrthographicCameraComponent.self]==nil else { throw FurnitureImportAsset.Failure.unsupported }
            }
            if let model=node.components[ModelComponent.self] {
                guard !model.materials.isEmpty,model.materials.count<=256 else { throw FurnitureImportAsset.Failure.unsupported }
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard model.mesh.contents.skeletons.isEmpty else { throw FurnitureImportAsset.Failure.unsupported } }
                for mesh in model.mesh.contents.models { for part in mesh.parts {
                    guard let indices=part.triangleIndices,indices.count>0,indices.count%3==0 else { throw FurnitureImportAsset.Failure.unsupported }
                    if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID==nil,part.blendShapeNames.isEmpty else { throw FurnitureImportAsset.Failure.unsupported } }
                    parts += 1;vertices += part.positions.count;triangles += indices.count/3
                    guard parts<=256,vertices<=600_000,triangles<=200_000 else { throw FurnitureImportAsset.Failure.complex }
                } }
            }
            for child in node.children { try visit(child,depth:depth+1) }
        }
        try visit(root,depth:0)
        guard parts>0,let bounds=FurnitureSceneRenderer.bounds(of:root) else { throw FurnitureImportAsset.Failure.dimensions }
        return Self(nativeBounds:bounds,parts:parts,vertices:vertices,triangles:triangles)
    }
    func dimensions(orientation:FurnitureImportOrientation,scale:Double)->[Double]? {
        guard scale.isFinite,(0.0001...1000).contains(scale),let bounds=orientation.bounds(nativeBounds) else { return nil }
        let dimensions=bounds.size.map { $0*scale }
        return dimensions.allSatisfy { $0.isFinite && (0.001...20).contains($0) } ? dimensions:nil
    }
}

/// Imported assets remain static display objects even when their authored entities include physics.
@MainActor enum FurnitureStaticDisplay {
    static func stripInteraction(_ node:Entity) {
        node.components.remove(CollisionComponent.self);node.components.remove(PhysicsBodyComponent.self)
        node.components.remove(PhysicsMotionComponent.self)
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { node.components.remove(InputTargetComponent.self) }
        for child in node.children { stripInteraction(child) }
    }
}

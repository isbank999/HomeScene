import Foundation
import RealityKit
import Combine

/// Bound memory across all room viewers, acquiring before any mesh arrays are copied.
@MainActor final class FurnitureCleanupGate {
    private(set) var owner:UUID?
    private var waiting:[(UUID,CheckedContinuation<UUID,Error>)]=[]
    var waitingCount:Int { waiting.count }
    func acquire() async throws->UUID {
        try Task.checkCancellation();let ticket=UUID()
        if owner == nil { owner=ticket;return ticket }
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing:CancellationError()) }
                else { waiting.append((ticket,continuation)) }
            }
        },onCancel:{
            Task { @MainActor in
                if let index=self.waiting.firstIndex(where:{ $0.0==ticket }) { self.waiting.remove(at:index).1.resume(throwing:CancellationError()) }
            }
        })
    }
    func release(_ ticket:UUID) {
        guard owner==ticket else { return }
        if waiting.isEmpty { owner=nil }
        else { let next=waiting.removeFirst();owner=next.0;next.1.resume(returning:next.0) }
    }
}

@MainActor enum FurnitureMeshProcessor {
    private static let gate=FurnitureCleanupGate()
    struct Prepared {
        let model:Entity
        let report:FurnitureCleanupReport
    }
    private static func modelNodes(_ root:Entity)->[Entity] {
        var nodes:[Entity]=[]
        func visit(_ node:Entity) { if node.components[ModelComponent.self] != nil { nodes.append(node) };for child in node.children { visit(child) } }
        visit(root);return nodes
    }
    static func process(_ template:Entity,options:FurnitureMeshCleanup) async throws->Prepared {
        let ticket=try await gate.acquire();defer { gate.release(ticket) }
        try Task.checkCancellation()
        let started=Date()
        guard options.isValid,let bounds=FurnitureSceneRenderer.bounds(of:template) else { throw FurnitureCleanupFailure.invalid }
        let nodes=modelNodes(template)
        guard !nodes.isEmpty,nodes.count<=FurnitureCleanupEngine.maximumParts else { throw FurnitureCleanupFailure.tooComplex }
        var input:[FurnitureMeshPartData]=[],vertexCount=0,triangleCount=0
        let allowed:Set<MeshBuffers.Identifier>=[.positions,.normals,.tangents,.bitangents,.textureCoordinates,.triangleIndices]
        // RealityKit adds these derived mesh/provenance buffers even to generateBox().
        // Regenerating the mesh rebuilds them; other unknown rendering attributes stay unsupported.
        let derived:Set<String>=["simplifiedFaceVertices","originalModelFaceIndex","simplifiedVertexPositions"]
        // MeshResource.generate emits these UInt32 vertex-provenance maps on descriptor meshes.
        // They are regenerated bookkeeping, not an extra appearance attribute.
        let vertexProvenance:Set<String>=["originalModelVertexIndex","originalPartVertexIndex"]
        for (index,node) in nodes.enumerated() {
            try Task.checkCancellation()
            guard node.availableAnimations.isEmpty,let model=node.components[ModelComponent.self] else { throw FurnitureCleanupFailure.unsupported }
            let content=model.mesh.contents,meshModels=Array(model.mesh.contents.models)
            guard meshModels.count==1,content.instances.count<=1 else { throw FurnitureCleanupFailure.unsupported }
            if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard content.skeletons.isEmpty else { throw FurnitureCleanupFailure.unsupported } }
            for instance in content.instances {
                guard instance.model==meshModels[0].id else { throw FurnitureCleanupFailure.unsupported }
                for c in 0..<4 { for r in 0..<4 { guard abs(instance.transform[c][r]-(c==r ? 1:0))<0.000001 else { throw FurnitureCleanupFailure.unsupported } } }
            }
            let matrix=node.transformMatrix(relativeTo:template.parent)
            guard (0..<4).allSatisfy({ c in (0..<4).allSatisfy { matrix[c][$0].isFinite } }),abs(simd_determinant(matrix))>1e-12 else { throw FurnitureCleanupFailure.invalid }
            for mesh in meshModels { for part in mesh.parts {
                guard input.count<FurnitureCleanupEngine.maximumParts,let triangles=part.triangleIndices,
                      part.materialIndex>=0,part.materialIndex<model.materials.count,part.positions.rate == .vertex,
                      part.buffers.allSatisfy({ entry in
                          let (key,buffer)=entry
                          if allowed.contains(key) || derived.contains(key.name) { return true }
                          // USD imports can retain source aliases alongside canonical render buffers.
                          // Accept only exact vertex-for-vertex duplicates, never arbitrary attributes.
                          if key.name=="points",buffer.rate == .vertex,let copy=buffer.get(SIMD3<Float>.self) {
                              return copy.elementsEqual(part.positions)
                          }
                          if key.name=="normals",buffer.rate == .vertex,let copy=buffer.get(SIMD3<Float>.self),let normals=part.normals {
                              return copy.elementsEqual(normals)
                          }
                          return vertexProvenance.contains(key.name) && buffer.rate == .vertex && buffer.count==part.positions.count && buffer.elementType == .uInt32
                      }) else { throw FurnitureCleanupFailure.unsupported }
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID == nil,part.blendShapeNames.isEmpty else { throw FurnitureCleanupFailure.unsupported } }
                vertexCount += part.positions.count;triangleCount += triangles.count/3
                guard vertexCount<=FurnitureCleanupEngine.maximumVertices,triangleCount<=FurnitureCleanupEngine.maximumTriangles else { throw FurnitureCleanupFailure.tooComplex }
                for buffer in [part.normals,part.tangents,part.bitangents].compactMap({ $0 }) {
                    guard buffer.count==part.positions.count,buffer.rate == .vertex else { throw FurnitureCleanupFailure.unsupported }
                }
                if let uv=part.textureCoordinates { guard uv.count==part.positions.count,uv.rate == .vertex else { throw FurnitureCleanupFailure.unsupported } }
                let positions=Array(part.positions),normals=part.normals.map(Array.init),tangents=part.tangents.map(Array.init),bitangents=part.bitangents.map(Array.init),uv=part.textureCoordinates.map(Array.init)
                let vertices=positions.enumerated().map { i,p in
                    let transformed=matrix*SIMD4<Float>(p,1)
                    return FurnitureMeshVertex(position:p,reference:SIMD3<Double>(Double(transformed.x),Double(transformed.y),Double(transformed.z)),normal:normals?[i],tangent:tangents?[i],bitangent:bitangents?[i],uv:uv?[i])
                }
                input.append(FurnitureMeshPartData(node:index,material:part.materialIndex,vertices:vertices,indices:Array(triangles),localFromReference:simd_double3x3(columns:(SIMD3<Double>(Double(matrix.columns.0.x),Double(matrix.columns.0.y),Double(matrix.columns.0.z)),SIMD3<Double>(Double(matrix.columns.1.x),Double(matrix.columns.1.y),Double(matrix.columns.1.z)),SIMD3<Double>(Double(matrix.columns.2.x),Double(matrix.columns.2.y),Double(matrix.columns.2.z)))).inverse))
            } }
        }
        let captured=input
        let job=Task.detached(priority:.userInitiated) { try FurnitureCleanupEngine.process(captured,bounds:bounds,options:options) }
        let result=try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
        try Task.checkCancellation()
        let clone=template.clone(recursive:true),targets=modelNodes(clone)
        guard targets.count==nodes.count else { throw FurnitureCleanupFailure.unsupported }
        for (index,node) in targets.enumerated() {
            try Task.checkCancellation()
            guard Date().timeIntervalSince(started)<30 else { throw FurnitureCleanupFailure.timeout }
            let parts=result.parts.filter { $0.node==index }
            guard !parts.isEmpty else { node.components.remove(ModelComponent.self);continue }
            let descriptors=parts.enumerated().map { pi,part ->MeshDescriptor in
                var descriptor=MeshDescriptor(name:"HomeScene-Cleanup-\(index)-\(pi)")
                descriptor.positions=MeshBuffer(part.vertices.map(\.position));descriptor.primitives = .triangles(part.indices)
                descriptor.materials = .allFaces(UInt32(part.material))
                if part.vertices.first?.normal != nil { descriptor.normals=MeshBuffer(part.vertices.map { $0.normal! }) }
                if part.vertices.first?.tangent != nil { descriptor.tangents=MeshBuffer(part.vertices.map { $0.tangent! }) }
                if part.vertices.first?.bitangent != nil { descriptor.bitangents=MeshBuffer(part.vertices.map { $0.bitangent! }) }
                if part.vertices.first?.uv != nil { descriptor.textureCoordinates=MeshBuffer(part.vertices.map { $0.uv! }) }
                return descriptor
            }
            // Publisher path also supports the app's iOS 17 / macOS 14 minimum targets.
            let remaining=max(0.001,30-Date().timeIntervalSince(started))
            let request=MeshResource.generateAsync(from:descriptors).timeout(.milliseconds(Int(remaining*1000)),scheduler:DispatchQueue.main,customError:{ FurnitureCleanupFailure.timeout })
            var generated:MeshResource?
            for try await mesh in request.values { generated=mesh;break }
            try Task.checkCancellation()
            guard let generated,var component=node.components[ModelComponent.self] else { throw FurnitureCleanupFailure.invalid }
            component.mesh=generated;node.components.set(component)
        }
        return Prepared(model:clone,report:result.report)
    }
}

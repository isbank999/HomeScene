import Foundation
import RealityKit
import Combine
import simd

struct SolidScanRefinementReport: Component, Sendable {
    var movedVertices=0
    var processedParts=0
    var skippedParts=0
}

/// Derives a display resource from the cached raw scan. Neither the cached
/// entity nor the saved USDZ is modified. Unsupported models remain unchanged.
@MainActor enum SolidScanRefinementRenderer {
    private static let gate=FurnitureCleanupGate()
    private struct Part: Sendable {
        let positions:[SIMD3<Float>],normals:[SIMD3<Float>]?,tangents:[SIMD3<Float>]?,bitangents:[SIMD3<Float>]?,uv:[SIMD2<Float>]?,indices:[UInt32]
        let material:UInt32
    }
    private static func isScanNode(_ name:String)->Bool {
        for kind in ["Wall","Floor","Ceiling","Other"] {
            let prefix="HomeScene_Solid_"+kind+"_"
            if name.hasPrefix(prefix),UUID(uuidString:String(name.dropFirst(prefix.count)).replacingOccurrences(of:"_",with:"-")) != nil { return true }
        }
        return false
    }
    static func prepare(_ source:Entity) async throws -> Entity {
        let ticket=try await gate.acquire();defer { gate.release(ticket) }
        try Task.checkCancellation()
        let result=source.clone(recursive:true)
        var nodes:[Entity]=[]
        func visit(_ node:Entity) {
            if isScanNode(node.name),node.components[ModelComponent.self] != nil { nodes.append(node) }
            for child in node.children { visit(child) }
        }
        visit(result)
        var report=SolidScanRefinementReport(),totalVertices=0,totalTriangles=0
        // Preflight the entire scene before copying any geometry. Imported USD
        // may expand every triangle into three vertices for per-face colours.
        for node in nodes {
            guard let model=node.components[ModelComponent.self] else { continue }
            for mesh in model.mesh.contents.models { for part in mesh.parts {
                totalVertices += part.positions.count;totalTriangles += (part.triangleIndices?.count ?? 0)/3
            } }
        }
        guard totalVertices<=SolidScanRefinement.maximumVertices,totalTriangles<=SolidScanRefinement.maximumTriangles,nodes.count<=1536 else {
            report.skippedParts=nodes.count;result.components.set(report);return result
        }
        for node in nodes {
            try Task.checkCancellation()
            guard var model=node.components[ModelComponent.self],node.availableAnimations.isEmpty else { report.skippedParts += 1;continue }
            do {
                let parts=try capture(model,node:node,root:result)
                let matrix=node.transformMatrix(relativeTo:result),inverse=matrix.inverse
                let worker=Task.detached(priority:.utility) { () throws -> ([SolidScanRefinement.Result],Int) in
                    var output:[SolidScanRefinement.Result]=[],moved=0
                    let linear=simd_float3x3(columns:(SIMD3(matrix.columns.0.x,matrix.columns.0.y,matrix.columns.0.z),SIMD3(matrix.columns.1.x,matrix.columns.1.y,matrix.columns.1.z),SIMD3(matrix.columns.2.x,matrix.columns.2.y,matrix.columns.2.z)))
                    let normalMatrix=linear.inverse.transpose
                    for part in parts {
                        try Task.checkCancellation()
                        let world=part.positions.map { p -> SIMD3<Float> in let q=matrix*SIMD4<Float>(p,1);return SIMD3(q.x,q.y,q.z) }
                        let normals=part.normals?.map { simd_normalize(normalMatrix*$0) }
                        let cleaned=try SolidScanRefinement.process(positions:world,normals:normals,indices:part.indices)
                        let local=cleaned.positions.enumerated().map { i,p -> SIMD3<Float> in
                            if p==world[i] { return part.positions[i] }
                            let q=inverse*SIMD4<Float>(p,1);return SIMD3(q.x,q.y,q.z)
                        }
                        let localNormals=cleaned.normals?.map { simd_normalize(linear.transpose*$0) }
                        output.append(.init(positions:local,normals:localNormals,movedVertices:cleaned.movedVertices));moved += cleaned.movedVertices
                    }
                    return (output,moved)
                }
                let (processed,moved)=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation()
                // Avoid regenerating unmodified resources (common in small fixtures).
                if moved>0 {
                    let descriptors=parts.enumerated().map { i,part -> MeshDescriptor in
                        var d=MeshDescriptor(name:"HomeScene-Solid-Refined-\(i)")
                        d.positions=MeshBuffer(processed[i].positions);d.primitives = .triangles(part.indices);d.materials = .allFaces(part.material)
                        if let normals=processed[i].normals { d.normals=MeshBuffer(normals) }
                        if let tangents=part.tangents { d.tangents=MeshBuffer(tangents) }
                        if let bitangents=part.bitangents { d.bitangents=MeshBuffer(bitangents) }
                        if let uv=part.uv { d.textureCoordinates=MeshBuffer(uv) }
                        return d
                    }
                    var resource:MeshResource?
                    for try await mesh in MeshResource.generateAsync(from:descriptors).timeout(.seconds(15),scheduler:DispatchQueue.main).values { resource=mesh;break }
                    try Task.checkCancellation()
                    guard let resource else { throw SolidScanRefinement.Failure.unsupported }
                    model.mesh=resource;node.components.set(model)
                }
                report.movedVertices += moved;report.processedParts += parts.count
            } catch is CancellationError { throw CancellationError() }
            catch { report.skippedParts += 1 }
        }
        try Task.checkCancellation()
        result.components.set(report);return result
    }
    private static func capture(_ model:ModelComponent,node:Entity,root:Entity) throws -> [Part] {
        let content=model.mesh.contents,models=Array(content.models),matrix=node.transformMatrix(relativeTo:root)
        guard models.count==1,content.instances.count<=1,abs(simd_determinant(matrix))>1e-8,
              (0..<4).allSatisfy({ c in (0..<4).allSatisfy { matrix[c][$0].isFinite } }) else { throw SolidScanRefinement.Failure.unsupported }
        for instance in content.instances {
            guard instance.model==models[0].id,(0..<4).allSatisfy({ c in (0..<4).allSatisfy { abs(instance.transform[c][$0]-(c==$0 ? 1:0))<1e-6 } }) else { throw SolidScanRefinement.Failure.unsupported }
        }
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard content.skeletons.isEmpty else { throw SolidScanRefinement.Failure.unsupported } }
        let allowed:Set<MeshBuffers.Identifier>=[.positions,.normals,.tangents,.bitangents,.textureCoordinates,.triangleIndices]
        let provenance:Set<String>=["simplifiedFaceVertices","originalModelFaceIndex","simplifiedVertexPositions","originalModelVertexIndex","originalPartVertexIndex"]
        return try models[0].parts.map { part in
            guard let indices=part.triangleIndices,part.positions.rate == .vertex,
                  part.materialIndex>=0,part.materialIndex<model.materials.count,
                  part.buffers.allSatisfy({ key,buffer in
                      if allowed.contains(key) || provenance.contains(key.name) { return true }
                      if key.name=="points",buffer.rate == .vertex,let copy=buffer.get(SIMD3<Float>.self) { return copy.elementsEqual(part.positions) }
                      if ["UV0","st","primvars:st"].contains(key.name),buffer.rate == .vertex,
                         let uv=part.textureCoordinates,let copy=buffer.get(SIMD2<Float>.self) { return copy.elementsEqual(uv) }
                      if key.name=="normals",buffer.rate == .vertex,let normals=part.normals,
                         let copy=buffer.get(SIMD3<Float>.self) { return copy.elementsEqual(normals) }
                      return false
                  }) else { throw SolidScanRefinement.Failure.unsupported }
            if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID == nil,part.blendShapeNames.isEmpty else { throw SolidScanRefinement.Failure.unsupported } }
            if let n=part.normals { guard n.rate == .vertex,n.count==part.positions.count else { throw SolidScanRefinement.Failure.unsupported } }
            for buffer in [part.tangents,part.bitangents].compactMap({ $0 }) { guard buffer.rate == .vertex,buffer.count==part.positions.count else { throw SolidScanRefinement.Failure.unsupported } }
            if let uv=part.textureCoordinates { guard uv.rate == .vertex,uv.count==part.positions.count else { throw SolidScanRefinement.Failure.unsupported } }
            return Part(positions:Array(part.positions),normals:part.normals.map(Array.init),tangents:part.tangents.map(Array.init),bitangents:part.bitangents.map(Array.init),uv:part.textureCoordinates.map(Array.init),indices:Array(indices),material:UInt32(part.materialIndex))
        }
    }
}

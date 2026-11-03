import Foundation
import RealityKit
import CryptoKit

struct FurnitureSurfaceColor:Codable,Equatable {
    var hex:String
    var isValid:Bool { hex.count==7 && hex.first=="#" && hex.dropFirst().allSatisfy { "0123456789abcdefABCDEF".contains($0) } }
}
struct FurniturePartColor:Codable,Equatable,Identifiable {
    let nodePath:[Int]
    let materialIndex:Int
    let signature:String
    var color:FurnitureSurfaceColor
    var id:String { Self.key(nodePath,materialIndex) }
    static func key(_ path:[Int],_ material:Int)->String { path.map(String.init).joined(separator:"/")+"#\(material)" }
    var isValid:Bool { nodePath.count<=64 && nodePath.allSatisfy { (0...10000).contains($0) } && (0...255).contains(materialIndex) && SceneObjectCatalog.isDigest(signature) && color.isValid }
    static func valid(_ values:[Self])->Bool { values.count<=128 && values.allSatisfy(\.isValid) && Set(values.map(\.id)).count==values.count }
}
struct FurnitureMaterialSlot:Identifiable,Equatable {
    let nodePath:[Int]
    let materialIndex:Int
    let title:String
    let signature:String
    var id:String { FurniturePartColor.key(nodePath,materialIndex) }
}
@MainActor enum FurnitureSurfaceMaterials {
    static func slots(in root:Entity)->[FurnitureMaterialSlot] {
        var vertexCount=0,triangleCount=0,tooLarge=false
        func preflight(_ node:Entity,_ depth:Int) {
            guard !tooLarge else { return }
            if depth>64 { tooLarge=true;return }
            if let model=node.components[ModelComponent.self] {
                for mesh in model.mesh.contents.models { for part in mesh.parts {
                    vertexCount += part.positions.count;triangleCount += (part.triangleIndices?.count ?? 0)/3
                    if vertexCount>FurnitureCleanupEngine.maximumVertices || triangleCount>FurnitureCleanupEngine.maximumTriangles { tooLarge=true;return }
                } }
            }
            for child in node.children { preflight(child,depth+1) }
        }
        preflight(root,0);guard !tooLarge else { return [] }
        var result:[FurnitureMaterialSlot]=[]
        func visit(_ node:Entity,_ path:[Int]) {
            guard path.count<=64,result.count<128 else { return }
            if let model=node.components[ModelComponent.self] {
                var geometry=SHA256()
                for mesh in model.mesh.contents.models { for part in mesh.parts {
                    // SIMD3 has a padding lane: hash canonical XYZ bits, never uninitialized padding.
                    var coordinates:[UInt32]=[];coordinates.reserveCapacity(part.positions.count*3)
                    for p in part.positions {
                        for component in [p.x,p.y,p.z] { coordinates.append((component==0 ? UInt32(0) : component.bitPattern).littleEndian) }
                    }
                    let indices=part.triangleIndices.map { $0.map { $0.littleEndian } } ?? []
                    coordinates.withUnsafeBytes { geometry.update(data:Data($0)) };indices.withUnsafeBytes { geometry.update(data:Data($0)) }
                    geometry.update(data:Data("\(part.positions.count):\(indices.count):\(part.materialIndex);".utf8))
                } }
                let geometryDigest=geometry.finalize().map { String(format:"%02x",$0) }.joined()
                let matrix=node.transformMatrix(relativeTo:root)
                let values:[String]=(0..<4).flatMap { c in (0..<4).map { matrix[c][$0]==0 ? "0" : String(matrix[c][$0]) } }
                for (index,material) in model.materials.prefix(256).enumerated() where material is PhysicallyBasedMaterial || material is SimpleMaterial || material is UnlitMaterial {
                    guard result.count<128 else { break }
                    let nodeTitle=node.name.isEmpty ? "模型节点 \(path.map { String($0+1) }.joined(separator:"."))" : String(node.name.prefix(60))
                    var fields=[node.name,String(model.materials.count),String(index),geometryDigest]
                    fields += path.map(String.init);fields += values
                    let raw=(try? JSONEncoder().encode(fields)) ?? Data()
                    let signature=SHA256.hash(data:raw).map { String(format:"%02x",$0) }.joined()
                    result.append(.init(nodePath:path,materialIndex:index,title:"分组 \(result.count+1) · "+nodeTitle+" · 材质 \(index+1)",signature:signature))
                }
            }
            for (index,child) in node.children.enumerated() { visit(child,path+[index]) }
        }
        visit(root,[]);return result
    }
    /// Apply the whole-object tint first, then exact node-path/material overrides. Never guess a missing target.
    static func apply(_ tint:FurnitureSurfaceColor?,to root:Entity,partColors:[FurniturePartColor]=[],sourceSlots:[FurnitureMaterialSlot]?=nil) {
        guard (tint?.isValid ?? true),FurniturePartColor.valid(partColors) else { return }
        let slots=partColors.isEmpty ? [] : (sourceSlots ?? self.slots(in:root))
        let signatures=Dictionary(uniqueKeysWithValues:slots.map { ($0.id,$0.signature) })
        let overrides=Dictionary(uniqueKeysWithValues:partColors.filter { signatures[$0.id]==$0.signature }.map { ($0.id,$0.color) })
        func recolored(_ material:any Material,_ tint:FurnitureSurfaceColor)->any Material {
            guard let value=UInt32(tint.hex.dropFirst(),radix:16) else { return material }
            func color(_ source:SceneRenderColor)->SceneRenderColor {
                return SceneRenderColor(red:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,blue:CGFloat(value&255)/255,alpha:source.cgColor.alpha)
            }
            if var pbr=material as? PhysicallyBasedMaterial { pbr.baseColor.tint=color(pbr.baseColor.tint);return pbr }
            if var simple=material as? SimpleMaterial { simple.color.tint=color(simple.color.tint);return simple }
            if var unlit=material as? UnlitMaterial { unlit.color.tint=color(unlit.color.tint);return unlit }
            return material
        }
        func visit(_ node:Entity,_ path:[Int]) {
            guard path.count<=64 else { return }
            if var model=node.components[ModelComponent.self] {
                model.materials=model.materials.enumerated().map { index,material in
                    if let target=overrides[FurniturePartColor.key(path,index)] ?? tint { return recolored(material,target) };return material
                };node.components.set(model)
            }
            for (index,child) in node.children.enumerated() { visit(child,path+[index]) }
        }
        visit(root,[])
    }
}

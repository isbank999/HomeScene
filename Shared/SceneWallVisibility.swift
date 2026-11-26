import Foundation
import RealityKit

/// Display heuristic for arbitrary scan wall segments; never changes mesh, scan or control positions.
enum SceneCutawayGeometry {
    static func hiddenObjects(catalog:SceneObjectCatalog?,camera:[Double],previous:Set<UUID>=[],eligibleWalls:Set<UUID>?=nil)->Set<UUID> {
        guard let catalog,camera.count==3,camera.allSatisfy(\.isFinite) else { return [] }
        let walls=catalog.objects.filter { $0.kind == .wall && $0.isValid && $0.dimensions[0]>0.01 }
        let total=walls.reduce(0.0) { $0+$1.dimensions[0] }
        guard total>0 else { return [] }
        let centerX=walls.reduce(0.0) { $0+$1.transform[12]*$1.dimensions[0] }/total
        let centerZ=walls.reduce(0.0) { $0+$1.transform[14]*$1.dimensions[0] }/total
        let dx=camera[0]-centerX,dz=camera[2]-centerZ,length=hypot(dx,dz)
        guard length>0.0001 else { return [] }
        var hidden:Set<UUID>=[]
        for wall in walls where eligibleWalls?.contains(wall.id) != false {
            var nx=wall.transform[8],nz=wall.transform[10]
            let magnitude=hypot(nx,nz);guard magnitude>0.0001 else { continue };nx/=magnitude;nz/=magnitude
            let outward=nx*(wall.transform[12]-centerX)+nz*(wall.transform[14]-centerZ)
            // Interior/ambiguous segments near the room centre are retained.
            guard abs(outward)>0.025 else { continue }
            if outward<0 { nx = -nx;nz = -nz }
            let facing=(nx*dx+nz*dz)/length
            let outside=nx*(camera[0]-wall.transform[12])+nz*(camera[2]-wall.transform[14])
            let wasHidden=previous.contains(wall.id)
            guard facing>(wasHidden ? 0.08:0.20),outside>(wasHidden ? 0.03:0.10) else { continue }
            hidden.insert(wall.id)
            // Hide panes in the same wall plane too; door/opening proxies have their own display layer.
            for window in catalog.objects where [.window,.door,.opening].contains(window.kind) && window.isValid {
                let wx=window.transform[12]-wall.transform[12],wz=window.transform[14]-wall.transform[14]
                let wn=hypot(window.transform[8],window.transform[10]);guard wn>0.0001 else { continue }
                let parallel=abs((nx*window.transform[8]+nz*window.transform[10])/wn)
                let plane=abs(nx*wx+nz*wz)
                let along=abs(wall.transform[0]*wx+wall.transform[2]*wz)/max(hypot(wall.transform[0],wall.transform[2]),0.0001)
                if parallel>0.98,plane<max(0.15,wall.dimensions[2]/2+0.05),along<=wall.dimensions[0]/2+0.05 { hidden.insert(window.id) }
            }
        }
        return hidden
    }
}

@MainActor final class SceneWallVisibilityRenderer {
    private var nodes:[String:Entity]=[:]
    private var enabled:[String:Bool]=[:]
    private var renderNodes:[SceneRenderNode]=[]
    private var matches:[UUID:String]=[:]
    private var matchKey:String?
    private var hiddenKeys:Set<String>=[]
    private var hiddenIDs:Set<UUID>=[]
    private(set) var hiddenCount=0
    func capture(_ root:Entity) {
        restore();nodes=[:];enabled=[:];renderNodes=[];matches=[:];matchKey=nil
        func visit(_ node:Entity) {
            guard !SceneToonOutlines.isOutline(node) else { return }
            if node.components[ModelComponent.self] != nil || node.name.hasPrefix("HSWall_") {
                let key=UUID().uuidString,matrix=node.transformMatrix(relativeTo:root)
                nodes[key]=node;enabled[key]=node.isEnabled
                renderNodes.append(.init(key:key,name:node.name,transform:(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } }))
            }
            for child in node.children { visit(child) }
        }
        visit(root)
    }
    func restore() {
        for key in hiddenKeys { nodes[key]?.isEnabled=enabled[key] ?? true }
        hiddenKeys=[];hiddenIDs=[];hiddenCount=0
    }
    func apply(catalog:SceneObjectCatalog?,camera:[Double],cutaway:Bool,names:[UUID:String]?=nil) {
        guard cutaway,let catalog else { restore();return }
        let key="\(catalog.sceneID):\(catalog.scanDigest):\(catalog.modelDigest):\(names?.sorted{$0.key.uuidString<$1.key.uuidString}.map{"\($0.key):\($0.value)"}.joined(separator:",") ?? "")"
        if matchKey != key {
            restore();matchKey=key
            if let names {
                matches=[:]
                for wall in catalog.objects where wall.kind == .wall {
                    guard let name=names[wall.id] else { continue }
                    let candidates=renderNodes.filter{$0.name==name}
                    if candidates.count==1 { matches[wall.id]=candidates[0].key }
                }
                matches=matches.filter { item in matches.values.filter{$0==item.value}.count==1 }
            } else { matches=SceneMaterialMatching.match(objects:catalog.objects,nodes:renderNodes) }
        }
        let ids=SceneCutawayGeometry.hiddenObjects(catalog:catalog,camera:camera,previous:hiddenIDs,eligibleWalls:Set(matches.keys))
        let fixtureKeys=renderNodes.filter { node in OpeningFixtureBuilder.objectID(in:node.name).map { ids.contains($0) } ?? false }.map(\.key)
        let desired=Set(ids.compactMap { matches[$0] }).union(fixtureKeys)
        for key in hiddenKeys.subtracting(desired) { nodes[key]?.isEnabled=enabled[key] ?? true }
        for key in desired.subtracting(hiddenKeys) { nodes[key]?.isEnabled=false }
        hiddenKeys=desired;hiddenIDs=ids;hiddenCount=desired.count
    }
}

import Foundation
import RealityKit

/// Display-only wall cuts and proxy visibility on loaded clones; source USDZ is never edited.
@MainActor final class SceneDoorwayRenderer {
    private var entities:[String:Entity]=[:]
    private var enabled:[String:Bool]=[:]
    private var originals:[String:ModelComponent]=[:]
    private var cuts:[String:MeshResource]=[:]
    private var hidden:Set<String>=[]
    private var lastKey:String?
    private(set) var cutWallCount=0
    func capture(_ root:Entity) {
        entities=[:];enabled=[:];originals=[:];hidden=[];cuts=[:];lastKey=nil;cutWallCount=0
        func visit(_ node:Entity) {
            if let model=node.components[ModelComponent.self] {
                let key=UUID().uuidString;entities[key]=node;enabled[key]=node.isEnabled;originals[key]=model
            }
            for child in node.children { visit(child) }
        }
        visit(root)
    }
    @discardableResult func apply(catalog:SceneObjectCatalog?,to root:Entity,asOpenings:Bool=true,windowsAsOpenings:Bool=false)->Int {
        let key=(catalog.map { "\($0.sceneID):\($0.modelDigest):\($0.scanDigest)" } ?? "none")+":\(asOpenings):\(windowsAsOpenings)"
        if key != lastKey {
            lastKey=key
            for key in hidden { entities[key]?.isEnabled=enabled[key] ?? true };hidden=[]
            for (key,_) in cuts { if var model=entities[key]?.components[ModelComponent.self],let original=originals[key] { model.mesh=original.mesh;entities[key]?.components.set(model) } }
            cuts=[:];cutWallCount=0
            if asOpenings || windowsAsOpenings,let catalog {
                let nodes=entities.map { key,node ->SceneRenderNode in
                    let matrix=node.transformMatrix(relativeTo:root)
                    return SceneRenderNode(key:key,name:node.name,transform:(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } })
                }
                let matches=SceneMaterialMatching.match(objects:catalog.objects,nodes:nodes)
                let openings=catalog.objects.filter { (asOpenings && ($0.kind == .door || $0.kind == .opening)) || (windowsAsOpenings && $0.kind == .window) }
                hidden=Set(openings.compactMap { matches[$0.id] })
                for key in hidden { entities[key]?.isEnabled=false }
                for wall in catalog.objects where wall.kind == .wall {
                    guard let key=matches[wall.id],let node=entities[key],let original=originals[key],
                          let mesh=wallMesh(node:node,original:original,openings:openings.filter { matches[$0.id] != nil },root:root) else { continue }
                    cuts[key]=mesh
                }
                cutWallCount=cuts.count
            }
        }
        // Material changes can restore an original ModelComponent; reapply cached geometry only.
        for (key,mesh) in cuts {
            if var model=entities[key]?.components[ModelComponent.self],model.mesh !== mesh { model.mesh=mesh;entities[key]?.components.set(model) }
        }
        refreshProxyVisibility()
        return hidden.count
    }
    /// Cutaway may restore a previously hidden proxy; keep display-owned openings hidden.
    func refreshProxyVisibility() { for key in hidden { entities[key]?.isEnabled=false } }
    private func wallMesh(node:Entity,original:ModelComponent,openings:[SceneObject],root:Entity)->MeshResource? {
        let bounds=original.mesh.bounds,lo=bounds.min,hi=bounds.max
        guard hi.x-lo.x > 0.0001,hi.y-lo.y > 0.0001,hi.z-lo.z > 0.000001 else { return nil }
        // Only replace rectangular box walls. Preserve pre-cut, curved or custom geometry.
        var vertexCount=0
        let content=original.mesh.contents
        guard content.models.count == 1,content.instances.count <= 1 else { return nil }
        // Mesh bounds and vertex coordinates must share the same space.
        for instance in content.instances {
            for column in 0..<4 { for row in 0..<4 {
                guard abs(instance.transform[column][row] - (column == row ? 1 : 0)) < 0.000001 else { return nil }
            } }
        }
        for mesh in content.models { for part in mesh.parts { for p in part.positions {
            vertexCount += 1
            guard abs(p.x-lo.x)<0.0001 || abs(p.x-hi.x)<0.0001,
                  abs(p.y-lo.y)<0.0001 || abs(p.y-hi.y)<0.0001,
                  abs(p.z-lo.z)<0.0001 || abs(p.z-hi.z)<0.0001 else { return nil }
        } } }
        guard vertexCount > 0 else { return nil }
        let world=node.transformMatrix(relativeTo:root),inverse=simd_inverse(world)
        guard simd_determinant(world).isFinite,abs(simd_determinant(world)) > 0.00000001 else { return nil }
        let normal=normalize(SIMD3<Float>(world.columns.2.x,world.columns.2.y,world.columns.2.z))
        let thickness=length(SIMD3<Float>(world.columns.2.x,world.columns.2.y,world.columns.2.z))*(hi.z-lo.z)
        let localPlane=(lo.z+hi.z)/2
        var holes:[DoorwayRect]=[]
        for opening in openings {
            let raw=opening.transform
            let doorNormal=normalize(SIMD3<Float>(Float(raw[8]),Float(raw[9]),Float(raw[10])))
            guard abs(dot(normal,doorNormal)) > cos(10*Float.pi/180) else { continue }
            let center=SIMD4<Float>(Float(raw[12]),Float(raw[13]),Float(raw[14]),1),localCenter=inverse*center
            let wallPlane=world*SIMD4<Float>(localCenter.x,localCenter.y,localPlane,1)
            guard length(SIMD3<Float>(center.x-wallPlane.x,center.y-wallPlane.y,center.z-wallPlane.z)) <= max(0.05,thickness/2+0.03) else { continue }
            var points:[SIMD4<Float>]=[]
            for x in [-opening.dimensions[0]/2,opening.dimensions[0]/2] { for y in [-opening.dimensions[1]/2,opening.dimensions[1]/2] {
                let point=SIMD4<Float>(Float(raw[12]+raw[0]*x+raw[4]*y),Float(raw[13]+raw[1]*x+raw[5]*y),Float(raw[14]+raw[2]*x+raw[6]*y),1)
                points.append(inverse*point)
            } }
            holes.append(DoorwayRect(minX:Double(points.map(\.x).min()!),minY:Double(points.map(\.y).min()!),maxX:Double(points.map(\.x).max()!),maxY:Double(points.map(\.y).max()!)))
        }
        let rect=DoorwayRect(minX:Double(lo.x),minY:Double(lo.y),maxX:Double(hi.x),maxY:Double(hi.y))
        guard let cells=DoorwayWallCut.cells(wall:rect,holes:holes) else { return nil }
        return try? makeMesh(cells,zMin:lo.z,zMax:hi.z,wall:rect)
    }
    private func makeMesh(_ cells:[DoorwayRect],zMin:Float,zMax:Float,wall:DoorwayRect)throws->MeshResource {
        var positions:[SIMD3<Float>]=[],normals:[SIMD3<Float>]=[],uv:[SIMD2<Float>]=[],indices:[UInt32]=[]
        func face(_ corners:[SIMD3<Float>],_ normal:SIMD3<Float>) {
            let base=UInt32(positions.count);positions += corners;normals += Array(repeating:normal,count:4)
            uv += corners.map { SIMD2<Float>(Float((Double($0.x)-wall.minX)/(wall.maxX-wall.minX)),Float((Double($0.y)-wall.minY)/(wall.maxY-wall.minY))) }
            indices += [base,base+1,base+2,base,base+2,base+3]
        }
        for cell in cells {
            let x0=Float(cell.minX),x1=Float(cell.maxX),y0=Float(cell.minY),y1=Float(cell.maxY)
            face([[x0,y0,zMax],[x1,y0,zMax],[x1,y1,zMax],[x0,y1,zMax]],[0,0,1])
            face([[x1,y0,zMin],[x0,y0,zMin],[x0,y1,zMin],[x1,y1,zMin]],[0,0,-1])
            face([[x0,y0,zMin],[x0,y0,zMax],[x0,y1,zMax],[x0,y1,zMin]],[-1,0,0])
            face([[x1,y0,zMax],[x1,y0,zMin],[x1,y1,zMin],[x1,y1,zMax]],[1,0,0])
            face([[x0,y1,zMax],[x1,y1,zMax],[x1,y1,zMin],[x0,y1,zMin]],[0,1,0])
            face([[x0,y0,zMin],[x1,y0,zMin],[x1,y0,zMax],[x0,y0,zMax]],[0,-1,0])
        }
        // A door covering an entire box wall leaves no faces; keep an empty mesh representation.
        if positions.isEmpty { positions=[[0,0,0],[0,0,0],[0,0,0]];normals=Array(repeating:[0,0,1],count:3);uv=Array(repeating:[0,0],count:3);indices=[0,1,2] }
        var descriptor=MeshDescriptor(name:"HomeScene-DoorwayWall")
        descriptor.positions=MeshBuffer(positions);descriptor.normals=MeshBuffer(normals);descriptor.textureCoordinates=MeshBuffer(uv);descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from:[descriptor])
    }
}

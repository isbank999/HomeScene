import Foundation
import CoreGraphics
import RealityKit
import simd

/// A display footprint comes from the floor's real triangles, never its bounding rectangle.
/// Keeping those triangles also keeps concave corners, disconnected pieces and stair openings.
enum MiniatureStageGeometry {
    struct Footprint {
        let vertices:[SIMD3<Float>]
        let indices:[UInt32]
        let boundary:[SIMD2<UInt32>]
        let bottomY:Float
        let area:Float
        var floorY:Float { vertices[0].y }
        var min:SIMD2<Float> { vertices.reduce(SIMD2<Float>(repeating:.infinity)) { simd_min($0,[$1.x,$1.z]) } }
        var max:SIMD2<Float> { vertices.reduce(SIMD2<Float>(repeating:-.infinity)) { simd_max($0,[$1.x,$1.z]) } }
        func contains(_ point:SIMD2<Double>)->Bool {
            for i in stride(from:0,to:indices.count,by:3) {
                let p=(0..<3).map { vertices[Int(indices[i+$0])] }
                func cross(_ a:SIMD3<Float>,_ b:SIMD3<Float>)->Double { (Double(b.x)-Double(a.x))*(point.y-Double(a.z))-(Double(b.z)-Double(a.z))*(point.x-Double(a.x)) }
                let sides=[cross(p[0],p[1]),cross(p[1],p[2]),cross(p[2],p[0])]
                if sides.allSatisfy({ $0 >= -1e-7 }) || sides.allSatisfy({ $0 <= 1e-7 }) { return true }
            };return false
        }
    }
    private struct VertexKey:Hashable { let x:Int64;let z:Int64 }
    private struct EdgeKey:Hashable { let a:UInt32;let b:UInt32;init(_ a:UInt32,_ b:UInt32) { self.a=Swift.min(a,b);self.b=Swift.max(a,b) } }
    /// Accept only bounded, almost horizontal, manifold floor tops. Box side/bottom faces are ignored.
    static func footprint(vertices:[SIMD3<Float>],indices:[UInt32])->Footprint? {
        guard !vertices.isEmpty,vertices.count<=40_000,!indices.isEmpty,indices.count%3==0,indices.count<=60_000,
              vertices.allSatisfy({ p in p.x.isFinite && p.y.isFinite && p.z.isFinite && abs(p.x)<=1000 && abs(p.y)<=1000 && abs(p.z)<=1000 }),
              indices.allSatisfy({ Int($0)<vertices.count }) else { return nil }
        var horizontal:[[SIMD3<Float>]]=[]
        for i in stride(from:0,to:indices.count,by:3) {
            let p=(0..<3).map { vertices[Int(indices[i+$0])] },n=simd_cross(p[1]-p[0],p[2]-p[0]),m=simd_length(n)
            if m>1e-8,abs(n.y)/m>0.9999 { horizontal.append(p) }
        }
        guard let top=horizontal.map({ ($0[0].y+$0[1].y+$0[2].y)/3 }).max(),let bottom=vertices.map(\.y).min(),top-bottom<=0.8 else { return nil }
        var points:[SIMD3<Float>]=[],faces:[UInt32]=[],weld:[VertexKey:UInt32]=[:],triangles:Set<[UInt32]>=[],area:Float=0
        for raw in horizontal where raw.allSatisfy({ abs($0.y-top)<0.004 }) {
            var p=raw
            if simd_cross(p[1]-p[0],p[2]-p[0]).y<0 { p.swapAt(1,2) }
            var face:[UInt32]=[]
            for v in p {
                let key=VertexKey(x:Int64((Double(v.x)*100_000).rounded()),z:Int64((Double(v.z)*100_000).rounded()))
                if let index=weld[key] { face.append(index) }
                else { let index=UInt32(points.count);weld[key]=index;points.append([v.x,top,v.z]);face.append(index) }
            }
            guard Set(face).count==3 else { continue }
            if triangles.insert(face.sorted()).inserted {
                area += abs(simd_cross(p[1]-p[0],p[2]-p[0]).y)/2;faces += face
            }
        }
        guard points.count>=3,faces.count>=3,area>=0.15,area<=10_000 else { return nil }
        var edges:[EdgeKey:[SIMD2<UInt32>]]=[:]
        for i in stride(from:0,to:faces.count,by:3) { for j in 0..<3 {
            let a=faces[i+j],b=faces[i+(j+1)%3];edges[EdgeKey(a,b),default:[]].append([a,b])
        } }
        guard edges.values.allSatisfy({ $0.count<=2 && ($0.count==1 || $0[0].x==$0[1].y && $0[0].y==$0[1].x) }) else { return nil }
        var boundary:[SIMD2<UInt32>]=[]
        for values in edges.values where values.count==1 { boundary.append(values[0]) }
        boundary.sort { (a:SIMD2<UInt32>,b:SIMD2<UInt32>)->Bool in a.x == b.x ? a.y<b.y:a.x<b.x }
        var starts=Set<UInt32>(),ends=Set<UInt32>()
        for edge in boundary {
            guard starts.insert(edge.x).inserted,ends.insert(edge.y).inserted else { return nil }
        }
        guard boundary.count>=3,starts==ends else { return nil }
        let result=Footprint(vertices:points,indices:faces,boundary:boundary,bottomY:bottom,area:area)
        guard (result.max-result.min).x<=100,(result.max-result.min).y<=100 else { return nil }
        return result
    }
    struct Contact:Equatable {
        let id:UUID
        let center:SIMD2<Double>
        let radii:SIMD2<Double>
        let heading:Double
        let opacity:Double
    }
    static func contacts(catalog:SceneObjectCatalog?,visibleGeometry:[UUID:FurnitureVisibleGeometry],floor:Footprint)->[Contact] {
        let replacements=Set(visibleGeometry.values.filter(\.isValid).map { $0.placement.objectID })
        var candidates:[Contact]=[]
        func add(id:UUID,center:SIMD2<Double>,width:Double,depth:Double,bottom:Double,heading:Double) {
            let gap=bottom-Double(floor.floorY)
            guard width.isFinite,depth.isFinite,bottom.isFinite,heading.isFinite,width>0.08,depth>0.08,width<12,depth<12,
                  gap >= -0.2,gap<=0.22,floor.contains(center) else { return }
            candidates.append(.init(id:id,center:center,radii:[min(4.5,width*0.58+0.10),min(4.5,depth*0.58+0.10)],heading:heading,opacity:0.28*(1-max(0,gap)/0.35)))
        }
        for object in catalog?.objects ?? [] where object.kind == .furniture && object.isValid && !replacements.contains(object.id) {
            let t=object.transform
            guard abs(t[5])>0.95 else { continue }
            add(id:object.id,center:[t[12],t[14]],width:object.dimensions[0],depth:object.dimensions[2],bottom:t[13]-object.dimensions[1]/2,heading:atan2(t[2],t[0]))
        }
        for value in visibleGeometry.values where value.isValid {
            let center=value.worldCenter,p=value.placement
            add(id:p.objectID,center:[center.x,center.z],width:value.dimensions[0],depth:value.dimensions[2],bottom:p.y+value.localBounds.min[1]*p.scale,heading:p.heading*Double.pi/180)
        }
        return Array(candidates.sorted { a,b in let aa=a.radii.x*a.radii.y,bb=b.radii.x*b.radii.y;return aa == bb ? a.id.uuidString<b.id.uuidString:aa>bb }.prefix(32))
    }
    static func opacity(at point:SIMD2<Double>,contacts:[Contact])->Double {
        var transmission=1.0
        for value in contacts {
            let d=point-value.center,c=cos(value.heading),s=sin(value.heading)
            let x=(c*d.x+s*d.y)/value.radii.x,z=(-s*d.x+c*d.y)/value.radii.y,r2=x*x+z*z
            if r2<5 { transmission *= 1-value.opacity*exp(-r2*1.65) }
        };return min(0.29,max(0,1-transmission))
    }
}

/// Entirely viewer-owned siblings. Neither framing nor the room's control raycaster visits these nodes.
@MainActor final class MiniatureStageRenderer {
    private struct Floor { let footprint:MiniatureStageGeometry.Footprint;let stage:MeshResource;let shadow:MeshResource }
    private var floors:[Floor]=[]
    private var catalog:SceneObjectCatalog?
    private var container:Entity?
    private var lastContacts:[[MiniatureStageGeometry.Contact]]?
    private var lastLighting:ScenePresentationLighting?
    private(set) var isEnabled=false
    private(set) var floorCount=0
    private(set) var shadowCount=0
    func clear() { hide();floors=[];catalog=nil;floorCount=0 }
    private func hide() { container?.removeFromParent();container=nil;lastContacts=nil;lastLighting=nil;isEnabled=false;shadowCount=0 }
    func capture(_ room:Entity,catalog:SceneObjectCatalog?) {
        clear();self.catalog=catalog
        guard let catalog else { return }
        var nodes:[String:Entity]=[:],descriptors:[SceneRenderNode]=[],count=0
        func visit(_ node:Entity,depth:Int) {
            guard depth<=64,count<4096,!SceneToonOutlines.isOutline(node) else { return };count += 1
            if node.components[ModelComponent.self] != nil {
                let key=String(count),matrix=node.transformMatrix(relativeTo:room);nodes[key]=node
                descriptors.append(.init(key:key,name:node.name,transform:(0..<4).flatMap { c in (0..<4).map { Double(matrix[c][$0]) } }))
            }
            for child in node.children { visit(child,depth:depth+1) }
        };visit(room,depth:0)
        guard count<4096 else { return }
        let matches=SceneMaterialMatching.match(objects:catalog.objects,nodes:descriptors)
        for object in catalog.objects.filter({ $0.kind == .floor }).prefix(8) {
            guard let key=matches[object.id],let node=nodes[key],let component=node.components[ModelComponent.self],
                  let geometry=read(component.mesh,transform:node.transformMatrix(relativeTo:room)),
                  let footprint=MiniatureStageGeometry.footprint(vertices:geometry.0,indices:geometry.1),
                  let meshes=try? makeMeshes(footprint) else { continue }
            floors.append(.init(footprint:footprint,stage:meshes.0,shadow:meshes.1))
        };floorCount=floors.count
    }
    func apply(style:SceneRenderStyle,to room:Entity,displayParent:Entity,visibleGeometry:[UUID:FurnitureVisibleGeometry]=[:],lighting:ScenePresentationLighting = .day,force:Bool=false) {
        guard (style.usesToonShader || force),!floors.isEmpty else { hide();return }
        let contacts=floors.map { MiniatureStageGeometry.contacts(catalog:catalog,visibleGeometry:visibleGeometry,floor:$0.footprint) }
        if let container,lastContacts==contacts,lastLighting==lighting {
            container.setTransformMatrix(room.transformMatrix(relativeTo:displayParent),relativeTo:displayParent);return
        }
        hide();let group=Entity();group.name="HomeScene-MiniatureStage"
        let tone:CGFloat=lighting == .night ? 0.38:lighting == .original ? 0.76:0.86
        let color=SceneRenderColor(red:tone,green:tone*0.96,blue:tone*0.9,alpha:1)
        var material=SimpleMaterial(color:color,isMetallic:false);material.roughness = .float(0.95)
        for (index,floor) in floors.enumerated() {
            let base=ModelEntity(mesh:floor.stage,materials:[material]);base.name="HomeScene-MiniaturePlinth";group.addChild(base)
            guard !contacts[index].isEmpty,let image=shadowImage(floor.footprint,contacts:contacts[index]),
                  let texture=try? TextureResource.generate(from:image,withName:"HomeScene-Contact-\(UUID())",options:.init(semantic:.color)) else { continue }
            var shadow=UnlitMaterial();shadow.color = .init(tint:.white,texture:.init(texture));shadow.blending = .transparent(opacity:.init(floatLiteral:1))
            let layer=ModelEntity(mesh:floor.shadow,materials:[shadow]);layer.name="HomeScene-MiniatureContact";group.addChild(layer);shadowCount += contacts[index].count
        }
        displayParent.addChild(group);group.setTransformMatrix(room.transformMatrix(relativeTo:displayParent),relativeTo:displayParent)
        container=group;lastContacts=contacts;lastLighting=lighting;isEnabled=true
    }
    private func read(_ mesh:MeshResource,transform:simd_float4x4)->([SIMD3<Float>],[UInt32])? {
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard mesh.contents.skeletons.isEmpty else { return nil } }
        let models=Array(mesh.contents.models),instances=Array(mesh.contents.instances)
        guard !models.isEmpty,models.count<=16,instances.count<=16 else { return nil }
        let copies=instances.isEmpty ? models.map { ($0.id,matrix_identity_float4x4) }:instances.map { ($0.model,$0.transform) }
        var vertices:[SIMD3<Float>]=[],indices:[UInt32]=[]
        for (id,instance) in copies {
            guard let model=models.first(where:{ $0.id==id }),model.parts.count<=64 else { return nil }
            let matrix=transform*instance,det=simd_determinant(matrix)
            guard det.isFinite,abs(det)>1e-12 else { return nil }
            for part in model.parts {
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID==nil,part.blendShapeNames.isEmpty else { return nil } }
                guard part.positions.rate == .vertex,let faces=part.triangleIndices,faces.count%3==0,
                      vertices.count+part.positions.count<=40_000,indices.count+faces.count<=60_000 else { return nil }
                let base=UInt32(vertices.count),points=Array(part.positions)
                guard faces.allSatisfy({ Int($0)<points.count }) else { return nil }
                vertices += points.map { let p=matrix*SIMD4<Float>($0,1);return SIMD3(p.x,p.y,p.z) }
                indices += faces.map { $0+base }
            }
        };return (vertices,indices)
    }
    private func makeMeshes(_ floor:MiniatureStageGeometry.Footprint)throws->(MeshResource,MeshResource) {
        let top=floor.bottomY-0.002,bottom=top-0.13
        var positions=floor.vertices.map { SIMD3($0.x,top,$0.z) },normals=Array(repeating:SIMD3<Float>(0,1,0),count:floor.vertices.count),indices=floor.indices
        var edgeNormals:[UInt32:SIMD3<Float>]=[:]
        for edge in floor.boundary {
            let a=floor.vertices[Int(edge.x)],b=floor.vertices[Int(edge.y)],n=simd_normalize(SIMD3(a.z-b.z,0,b.x-a.x))
            edgeNormals[edge.x,default:.zero] += n;edgeNormals[edge.y,default:.zero] += n
        }
        for edge in floor.boundary {
            let a=floor.vertices[Int(edge.x)],b=floor.vertices[Int(edge.y)],base=UInt32(positions.count)
            let fallback=simd_normalize(SIMD3(a.z-b.z,0,b.x-a.x))
            let aSum=edgeNormals[edge.x]!,bSum=edgeNormals[edge.y]!
            let na=simd_length(aSum)>0.00001 ? simd_normalize(aSum):fallback,nb=simd_length(bSum)>0.00001 ? simd_normalize(bSum):fallback
            // Smooth side normals make the tiny rim read as a rounded miniature base.
            positions += [[a.x,top,a.z],[b.x,top,b.z],[b.x,bottom,b.z],[a.x,bottom,a.z]]
            normals += [na,nb,nb,na];indices += [base,base+2,base+1,base,base+3,base+2]
        }
        var base=MeshDescriptor(name:"HomeScene-MiniaturePlinth");base.positions=MeshBuffer(positions);base.normals=MeshBuffer(normals);base.primitives = .triangles(indices)
        let lo=floor.min,extent=floor.max-lo
        var shadow=MeshDescriptor(name:"HomeScene-MiniatureContact");shadow.positions=MeshBuffer(floor.vertices.map { SIMD3<Float>($0.x,floor.floorY+0.003,$0.z) });shadow.normals=MeshBuffer(Array(repeating:SIMD3<Float>(0,1,0),count:floor.vertices.count));shadow.textureCoordinates=MeshBuffer(floor.vertices.map { SIMD2(($0.x-lo.x)/extent.x,1-($0.z-lo.y)/extent.y) });shadow.primitives = .triangles(floor.indices)
        return (try MeshResource.generate(from:[base]),try MeshResource.generate(from:[shadow]))
    }
    private func shadowImage(_ floor:MiniatureStageGeometry.Footprint,contacts:[MiniatureStageGeometry.Contact])->CGImage? {
        let side=256,lo=floor.min,extent=floor.max-lo
        var bytes=[UInt8](repeating:0,count:side*side*4)
        for y in 0..<side { for x in 0..<side {
            let point=SIMD2(Double(lo.x+extent.x*Float(x)/Float(side-1)),Double(lo.y+extent.y*Float(y)/Float(side-1)))
            let alpha=MiniatureStageGeometry.opacity(at:point,contacts:contacts),i=(y*side+x)*4
            bytes[i]=65;bytes[i+1]=53;bytes[i+2]=44;bytes[i+3]=UInt8((alpha*255).rounded())
        } }
        guard let provider=CGDataProvider(data:Data(bytes) as CFData) else { return nil }
        return CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

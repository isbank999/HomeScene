import Foundation
import RealityKit
import simd

/// Display-only lamp fixtures with HomeKit-derived states. Commands stay in
/// HomeStore. Only confirmed on states emit light; the studio is fixed.
@MainActor final class HomeRefinedLampRenderer {
    private(set) var fixtures:[UUID:Entity]=[:]
    private(set) var states:[UUID:FurnitureLampState]=[:]
    private var previous:[Entry]=[]
    private var rootID:ObjectIdentifier?
    private var targets:[UUID:FurnitureLampTarget]=[:]
    private var lamps:[UUID:HomeRefinedLamp]=[:]
    private var lastGuide:HomeRefinedLampGuide?
    private lazy var sphere=Self.sphereMesh()
    private var boxes:[[Float]:MeshResource]=[:]
    // Display exposure uses a bright neutral IBL. This calibrated gain makes
    // local light readable without changing the environment when power changes.
    // It is a miniature presentation value, not the accessory's measured lumen.
    private static let displayLightGain:Float=24
    let raycaster=FurnitureLampRaycaster()
    private struct Entry:Equatable { let lamp:HomeRefinedLamp;let state:FurnitureLampState }
    func clear(resetRaycaster:Bool=true) { fixtures.values.forEach{$0.removeFromParent()};fixtures=[:];states=[:];targets=[:];lamps=[:];previous=[];rootID=nil;lastGuide=nil;if resetRaycaster { raycaster.clear() } }
    func apply(_ lamps:[HomeRefinedLamp],controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,errors:[ControlID:String],policy:FurnitureLampPolicy?,to root:Entity,guide:HomeRefinedLampGuide?=nil) {
        guard let policy,!lamps.isEmpty else { clear();return }
        let entries=lamps.sorted{$0.id.uuidString<$1.id.uuidString}.map { lamp in
            Entry(lamp:lamp,state:.evaluate(control:controls.first{$0.id==lamp.control},authorized:authorized,busy:busy.contains{$0.sameService(as:lamp.control)},error:errors[lamp.control],policy:policy,circuitConfirmed:lamp.circuitConfirmed))
        }
        guard entries != previous || rootID != ObjectIdentifier(root) || guide != lastGuide else { return }
        let sameRoot=rootID==ObjectIdentifier(root)
        clear(resetRaycaster:!sameRoot);previous=entries;rootID=ObjectIdentifier(root);lastGuide=guide
        // Give each on fixture one source first. Spare sources sample strips
        // along their length rather than shining only from their first corner.
        let lit=entries.filter{$0.state.status == .on},budget=HomeMiniatureStudio.fixtureLightBudget
        var allocations:[UUID:Int]=[:],remaining=budget
        for entry in lit.prefix(budget) { allocations[entry.lamp.id]=1;remaining-=1 }
        for _ in 0..<2 {
            for entry in lit where remaining>0 && entry.lamp.kind == .strip && allocations[entry.lamp.id] != nil {
                allocations[entry.lamp.id,default:0]+=1;remaining-=1
            }
        }
        for entry in entries {
            let lamp=entry.lamp,state=entry.state,node=Entity();node.name="HomeScene-RefinedLamp-"+lamp.id.uuidString
            node.position=SIMD3(lamp.position.map(Float.init));states[lamp.id]=state;targets[lamp.id]=lamp.target;self.lamps[lamp.id]=lamp
            let body=SimpleMaterial(color:.init(white:0.86,alpha:1),roughness:0.65,isMetallic:false)
            let on=state.status == .on
            var emission=PhysicallyBasedMaterial()
            let warm=SceneRenderColor(red:1,green:0.91,blue:0.70,alpha:1)
            emission.baseColor = .init(tint:warm);emission.roughness = .init(floatLiteral:1)
            emission.emissiveColor = .init(color:warm);emission.emissiveIntensity=6
            let diffuser:any Material=on ? emission:SimpleMaterial(color:.init(white:0.72,alpha:1),isMetallic:false)
            var softShade=emission;softShade.emissiveIntensity=1.2
            let shade:any Material=on ? softShade:body
            @discardableResult func part(_ size:SIMD3<Float>,_ at:SIMD3<Float>,_ material:any Material,_ rounded:Bool=false)->ModelEntity {
                let key=[size.x,size.y,size.z,rounded ? 1:0],mesh:MeshResource
                if let cached=boxes[key] { mesh=cached }
                else { mesh = .generateBox(size:size,cornerRadius:rounded ? min(size.x,size.y,size.z)*0.45:0);if boxes.count<256 { boxes[key]=mesh } }
                let model=ModelEntity(mesh:mesh,materials:[material]);model.position=at;node.addChild(model);return model
            }
            switch lamp.kind {
            case .ceiling:
                let rim=ModelEntity(mesh:sphere,materials:[shade]);rim.scale=[0.16,0.0352,0.16];node.addChild(rim)
                let face=ModelEntity(mesh:sphere,materials:[diffuser]);face.scale=[0.14,0.0196,0.14];face.position.y = -0.025;node.addChild(face)
            case .pendant:
                part([0.018,0.35,0.018],[0,0.175,0],body)
                part([0.28,0.13,0.28],[0,0,0],shade,true);part([0.24,0.018,0.24],[0,-0.065,0],diffuser,true)
            case .table:
                part([0.16,0.025,0.16],[0,-0.23,0],body,true);part([0.02,0.23,0.02],[0,-0.11,0],body)
                part([0.24,0.15,0.24],[0,0,0],shade,true);part([0.22,0.016,0.22],[0,-0.075,0],diffuser,true)
            case .strip:
                let path=lamp.path.map{SIMD3<Float>($0.map(Float.init))-node.position}
                // An open-roof miniature has no ceiling to hide a solid channel.
                // Show only a translucent light trace; keep the saved path intact.
                var glow=PhysicallyBasedMaterial()
                let warm=SceneRenderColor(red:1,green:0.91,blue:0.70,alpha:1)
                glow.baseColor = .init(tint:warm)
                glow.roughness = .init(floatLiteral:1)
                glow.specular = .init(floatLiteral:0)
                glow.blending = .transparent(opacity:.init(floatLiteral:on ? 0.62:0.16))
                glow.emissiveColor = .init(color:warm)
                glow.emissiveIntensity = on ? 2.1:0
                @discardableResult func trace(_ size:SIMD3<Float>,_ at:SIMD3<Float>)->ModelEntity {
                    let model=part(size,at,glow)
                    if #available(iOS 18.0,macCatalyst 18.0,macOS 15.0,*) {
                        model.components.set(DynamicLightShadowComponent(castsShadow:false))
                    }
                    return model
                }
                for (a,b) in zip(path,path.dropFirst()) {
                    let delta=b-a,length=simd_length(delta),angle = -atan2(delta.z,delta.x)
                    guard length>0.001 else { continue }
                    let face=trace([length,0.003,0.010],(a+b)/2)
                    face.orientation=simd_quatf(angle:angle,axis:[0,1,0])
                }
                for point in path {
                    trace([0.010,0.003,0.010],point)
                }
            }
            if ![.on,.off].contains(state.status) {
                let color:SceneRenderColor=state.status == .busy ? .systemOrange:state.status == .failed ? .systemRed:.gray
                part([0.07,0.07,0.07],[0.21,0.03,0],UnlitMaterial(color:color),true)
            }
            let sourceCount=allocations[lamp.id] ?? 0
            for offset in Self.lightOffsets(for:lamp,count:sourceCount) {
                let light=SpotLight();light.name="HomeScene-RefinedLampLight"
                light.position=offset;light.orientation=simd_quatf(angle:-.pi/2,axis:[1,0,0])
                light.light.color = .init(red:1,green:0.91,blue:0.74,alpha:1)
                let intensity:Float
                switch lamp.kind { case .ceiling:intensity=1800;case .pendant:intensity=1200;case .table:intensity=300;case .strip:intensity=1200/Float(max(1,sourceCount)) }
                light.light.intensity=intensity*Self.displayLightGain
                light.light.innerAngleInDegrees=30;light.light.outerAngleInDegrees=60
                light.light.attenuationRadius=lamp.kind == .table ? 2.5:6
                light.shadow = .init()
                node.addChild(light)
            }
            if let guide,guide.lampID==lamp.id,guide.floorY.isFinite {
                let blue=UnlitMaterial(color:.systemBlue),base=Float(guide.floorY)-node.position.y+0.025
                for p in lamp.path {
                    let local=SIMD3<Float>(p.map(Float.init))-node.position
                    let handle=ModelEntity(mesh:sphere,materials:[blue]);handle.position=local;handle.scale=[0.045,0.045,0.045];node.addChild(handle)
                    let height=max(0.01,local.y-base)
                    part([0.008,height,0.008],[local.x,base+height/2,local.z],blue)
                    for i in 0..<20 {
                        let angle=Float(i)*2*Float.pi/20
                        let marker=part([0.045,0.008,0.012],[local.x+cos(angle)*0.14,base,local.z+sin(angle)*0.14],blue)
                        marker.orientation=simd_quatf(angle:-angle-Float.pi/2,axis:[0,1,0])
                    }
                }
                if lamp.kind == .strip {
                    let path=lamp.path.map{SIMD3<Float>($0.map(Float.init))-node.position}
                    for (a,b) in zip(path,path.dropFirst()) {
                        let delta=b-a,length=simd_length(delta)
                        guard length>0.001 else { continue }
                        let line=part([length,0.006,0.012],(a+b)/2+[0,0.02,0],blue)
                        line.orientation=simd_quatf(angle:-atan2(delta.z,delta.x),axis:[0,1,0])
                    }
                }
            }
            root.addChild(node);fixtures[lamp.id]=node
        }
    }
    /// Arc-length sampling keeps sources on a bent strip, with no light in the
    /// empty middle of an L shape. Coordinates remain local to the saved anchor.
    static func lightOffsets(for lamp:HomeRefinedLamp,count:Int)->[SIMD3<Float>] {
        guard count>0 else { return [] }
        guard lamp.kind == .strip else { return [[0,-0.09,0]] }
        let origin=SIMD3<Float>(lamp.position.map(Float.init)),path=lamp.path.map{SIMD3<Float>($0.map(Float.init))}
        var segments:[(a:SIMD3<Float>,b:SIMD3<Float>,length:Float)]=[],total:Float=0
        for (a,b) in zip(path,path.dropFirst()) {
            let length=simd_distance(a,b)
            if length>0.001 { segments.append((a,b,length));total+=length }
        }
        guard total>0 else { return [] }
        return (0..<count).compactMap { index in
            var distance=total*(Float(index)+0.5)/Float(count)
            for segment in segments {
                if distance<=segment.length { return segment.a+(segment.b-segment.a)*(distance/segment.length)-origin+[0,-0.09,0] }
                distance-=segment.length
            }
            return segments.last.map{$0.b-origin+[0,-0.09,0]}
        }
    }
    func tapped(ray:FurnitureLampRay,root:Entity)throws->FurnitureLampTarget? {
        guard let id=try raycaster.hit(ray:ray,root:root,models:fixtures,excluding:[])?.modelID,states[id]?.canToggle==true else { return nil }
        return targets[id]
    }
    /// Padding is measured in screen points, independent of zoom. We validate
    /// visibility with a ray through the fixture itself, never an enlarged mesh
    /// that could penetrate a wall or hide another nearby control.
    func tapped(at point:SIMD2<Double>,root:Entity,project:(SIMD3<Float>)->SIMD2<Double>?,ray:(SIMD2<Double>)->FurnitureLampRay?)throws->FurnitureLampTarget? {
        if let direct=ray(point),let id=try raycaster.hit(ray:direct,root:root,models:fixtures,excluding:[])?.modelID {
            return states[id]?.canToggle==true ? targets[id]:nil
        }
        var candidates:[(id:UUID,point:SIMD2<Double>,distance:Double)]=[]
        let transform=root.transformMatrix(relativeTo:nil)
        func world(_ p:[Double])->SIMD3<Float> { let v=transform*SIMD4<Float>(Float(p[0]),Float(p[1]),Float(p[2]),1);return .init(v.x,v.y,v.z) }
        for (id,lamp) in lamps where states[id]?.canToggle==true {
            let path=lamp.path.map(world)
            var points=path.compactMap(project)
            if lamp.kind == .strip {
                for (a,b) in zip(path,path.dropFirst()) {
                    guard let pa=project(a),let pb=project(b) else { continue }
                    let direction=pb-pa,length=simd_dot(direction,direction)
                    guard length>1e-8 else { continue }
                    let fraction=max(0,min(1,simd_dot(point-pa,direction)/length))
                    var lo:Float=0,hi:Float=1
                    // Perspective-correct screen fraction along a 3D segment.
                    for _ in 0..<12 {
                        let mid=(lo+hi)/2
                        guard let projected=project(a+(b-a)*mid) else { break }
                        if simd_dot(projected-pa,direction)/length<fraction { lo=mid } else { hi=mid }
                    }
                    if let projected=project(a+(b-a)*((lo+hi)/2)) { points.append(projected) }
                }
            }
            if let nearest=points.min(by:{simd_distance($0,point)<simd_distance($1,point)}) {
                let distance=simd_distance(nearest,point)
                if distance<=24 { candidates.append((id,nearest,distance)) }
            }
        }
        candidates.sort{$0.distance<$1.distance}
        var visible:[(target:FurnitureLampTarget,distance:Double)]=[]
        for item in candidates.prefix(8) {
            if let first=visible.first,targets[item.id]?.control==first.target.control { continue }
            guard let aimed=ray(item.point),let hit=try raycaster.hit(ray:aimed,root:root,models:fixtures,excluding:[])?.modelID,hit==item.id,let target=targets[hit] else { continue }
            visible.append((target,item.distance))
        }
        guard let first=visible.first else { return nil }
        if visible.dropFirst().contains(where:{$0.target.control != first.target.control && abs($0.distance-first.distance)<4}) { throw HitFailure.ambiguous }
        return first.target
    }
    enum HitFailure:LocalizedError {
        case ambiguous
        var errorDescription:String? { "附近有多盏灯，请从设备列表选择。" }
    }
    private static func sphereMesh()->MeshResource {
        var positions:[SIMD3<Float>]=[],indices:[UInt32]=[]
        let rows=16,columns=32
        for row in 0...rows {
            let phi=Float(row)*Float.pi/Float(rows)
            for column in 0...columns {
                let theta=Float(column)*2*Float.pi/Float(columns)
                positions.append([sin(phi)*cos(theta),cos(phi),sin(phi)*sin(theta)])
            }
        }
        for row in 0..<rows { for column in 0..<columns {
            let a=UInt32(row*(columns+1)+column),b=a+1,c=a+UInt32(columns+1),d=c+1
            if row>0 { indices += [a,b,c] }
            if row<rows-1 { indices += [b,d,c] }
        } }
        var descriptor=MeshDescriptor(name:"HomeScene-SmallLampSurface")
        descriptor.positions = .init(positions);descriptor.normals = .init(positions);descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from:[descriptor])) ?? .generateSphere(radius:1)
    }
}

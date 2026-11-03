import Foundation
import RealityKit
import simd

/// Viewer-only status frames and bounded illustrative lights; original furniture materials stay intact.
@MainActor final class FurnitureLampRenderer {
    private var decorations:[UUID:Entity]=[:]
    private(set) var states:[UUID:FurnitureLampState]=[:]
    private(set) var activeLights:Set<ControlID>=[]
    private var targets:[UUID:FurnitureLampTarget]=[:]
    private struct Entry:Equatable { let target:FurnitureLampTarget;let state:FurnitureLampState;let geometry:FurnitureVisibleGeometry }
    private var previous:[Entry]=[]
    private var rootID:ObjectIdentifier?
    let raycaster=FurnitureLampRaycaster()
    var excludedEntities:Set<ObjectIdentifier> { Set(decorations.values.map(ObjectIdentifier.init)) }
    func clear() { decorations.values.forEach { $0.removeFromParent() };decorations=[:];states=[:];targets=[:];activeLights=[];previous=[];rootID=nil;raycaster.clear() }
    func apply(targets:[FurnitureLampTarget],controls:[DeviceControl],authorized:Bool,busy:Set<ControlID>,errors:[ControlID:String],policy:FurnitureLampPolicy?,furniture:FurnitureSceneRenderer,to root:Entity) {
        var entries:[Entry]=[]
        if let policy,Set(targets.map(\.modelID)).count==targets.count {
            for target in targets.sorted(by:{ $0.objectID.uuidString<$1.objectID.uuidString }) {
                guard furniture.displayEntities[target.modelID] != nil,let geometry=furniture.visibleGeometry[target.modelID],geometry.placement.objectID==target.objectID else { continue }
                let state=FurnitureLampState.evaluate(control:controls.first { $0.id==target.control },authorized:authorized,busy:busy.contains(where:{ $0.sameService(as:target.control) }),error:errors[target.control],policy:policy,circuitConfirmed:target.circuitConfirmed)
                entries.append(.init(target:target,state:state,geometry:geometry))
            }
        }
        guard entries != previous || rootID != ObjectIdentifier(root) else { return }
        previous=entries;rootID=ObjectIdentifier(root)
        decorations.values.forEach { $0.removeFromParent() };decorations=[:];states=[:];self.targets=[:];activeLights=[]
        for entry in entries {
            let target=entry.target,state=entry.state,geometry=entry.geometry
            states[target.modelID]=state;self.targets[target.modelID]=target
            let color:SceneRenderColor
            switch state.status { case .on:color = .systemYellow;case .off:color = .systemBlue;case .busy:color = .systemOrange;case .failed:color = .systemRed;default:color = .gray }
            let pose=geometry.placement,bounds=geometry.localBounds,s=pose.scale
            let node=Entity();node.name="HomeScene-LampStatus";node.position=[Float(pose.x),Float(pose.y),Float(pose.z)];node.orientation=simd_quatf(angle:Float(-pose.heading*Double.pi/180),axis:[0,1,0])
            let x=Float((bounds.min[0]+bounds.max[0])/2*s),z=Float((bounds.min[2]+bounds.max[2])/2*s),y=Float(bounds.min[1]*s+0.015),w=Float(bounds.size[0]*s+0.08),d=Float(bounds.size[2]*s+0.08)
            for (size,position) in [(SIMD3<Float>(w,0.018,0.025),SIMD3<Float>(x,y,z-d/2)),(SIMD3<Float>(w,0.018,0.025),SIMD3<Float>(x,y,z+d/2)),(SIMD3<Float>(0.025,0.018,d),SIMD3<Float>(x-w/2,y,z)),(SIMD3<Float>(0.025,0.018,d),SIMD3<Float>(x+w/2,y,z))] {
                let bar=ModelEntity(mesh:.generateBox(size:size),materials:[UnlitMaterial(color:color)]);bar.position=position;node.addChild(bar)
            }
            if state.status == .on,activeLights.count<4,!activeLights.contains(target.control) {
                let light=PointLight();light.position=[x,Float((bounds.min[1]+bounds.size[1]*0.75)*s),z];light.light.intensity=350;light.light.attenuationRadius=3;node.addChild(light);activeLights.insert(target.control)
            }
            root.addChild(node);decorations[target.modelID]=node
        }
    }
    func control(for modelID:UUID)->ControlID? { states[modelID]?.canToggle==true ? targets[modelID]?.control:nil }
    func tapped(ray:FurnitureLampRay,root:Entity,furniture:FurnitureSceneRenderer)throws->ControlID? {
        guard !targets.isEmpty else { return nil }
        guard let hit=try raycaster.hit(ray:ray,root:root,models:furniture.displayEntities,excluding:excludedEntities),let modelID=hit.modelID else { return nil }
        return control(for:modelID)
    }
}

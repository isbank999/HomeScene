import Foundation
import simd

/// Standard window components around source-bound openings. No floor or wall is moved.
enum HomeWindowMeshes {
    struct Geometry { let meshes:[ManualPlanMesh];let colors:[String:String];let glass:Set<String>;let metal:Set<String> }
    static func make(anchor:HomeWindowDetails.Anchor,record:HomeWindowDetails.Record?,room:HomeFloorRoom)throws->Geometry {
        let id=anchor.id.uuidString.replacingOccurrences(of:"-",with:""),prefix="HSFixture_"+id+"_"
        let materialPrefix="Window"+id,w=anchor.width,h=anchor.height,t=anchor.transform
        let frame=materialPrefix+"Frame",glass=materialPrefix+"Glass",sill=materialPrefix+"Sill",fabric=materialPrefix+"Fabric",rod=materialPrefix+"Rod"
        var meshes=[ManualPlanMesh](),colors=[frame:"#C8CBCA",glass:"#B7CED5",sill:"#DDDAD3",rod:"#726D65"]
        func box(_ name:String,_ x0:Double,_ x1:Double,_ y0:Double,_ y1:Double,_ z0:Double,_ z1:Double,_ material:String) {
            guard x1>x0,y1>y0,z1>z0 else { return }
            var mesh=ManualPlanMesh(name:prefix+name,transform:t,material:material)
            mesh.prism([[x0,z0],[x1,z0],[x1,z1],[x0,z1]],bottom:y0,top:y1);meshes.append(mesh)
        }
        let bar=min(0.038,min(w,h)/10)
        box("FrameLeft",-w/2,-w/2+bar,-h/2,h/2,-0.035,0.035,frame)
        box("FrameRight",w/2-bar,w/2,-h/2,h/2,-0.035,0.035,frame)
        box("FrameBottom",-w/2+bar,w/2-bar,-h/2,-h/2+bar,-0.035,0.035,frame)
        box("FrameTop",-w/2+bar,w/2-bar,h/2-bar,h/2,-0.035,0.035,frame)
        box("Mullion",-bar/2,bar/2,-h/2+bar,h/2-bar,-0.022,0.022,frame)
        box("GlassLeft",-w/2+bar,-bar/2,-h/2+bar,h/2-bar,-0.006,0.006,glass)
        box("GlassRight",bar/2,w/2-bar,-h/2+bar,h/2-bar,-0.006,0.006,glass)
        if let record,record.sillDepth>0,let sign=anchor.inwardSign {
            if let polygon=record.sillPolygon,polygon.count==4,polygon.allSatisfy({$0.count==2 && $0.allSatisfy(\.isFinite)}) {
                var ledge=ManualPlanMesh(name:prefix+"Sill",transform:t,material:sill)
                ledge.prism(polygon.map{SIMD2($0[0],$0[1])},bottom:-h/2-0.055,top:-h/2);meshes.append(ledge)
            } else {
                box("Sill",-w/2,w/2,-h/2-0.055,-h/2,min(-0.03,record.sillDepth*sign),max(0.03,record.sillDepth*sign),sill)
            }
        }
        if let curtain=record?.curtain,let sign=anchor.inwardSign,let floor=HomeDesignGeometry.floorElevation(room),FurnitureSurfaceColor(hex:curtain.hex).isValid {
            colors[fabric]=curtain.hex
            let top=floor+room.height-t[13]-0.12,bottom=floor+0.08-t[13],panelWidth=min(0.42,max(0.15,w*0.21))
            guard top>bottom else { throw HomeDesignServiceFailure.invalid }
            box("CurtainRail",-w/2-0.04,w/2+0.04,top,top+0.035,min(sign*0.10,sign*0.15),max(sign*0.10,sign*0.15),rod)
            for (index,side) in [-1.0,1.0].enumerated() {
                let lo=side<0 ? -w/2:-w/2+w-panelWidth
                var mesh=ManualPlanMesh(name:prefix+"Curtain\(index)",transform:t,material:fabric)
                func point(_ u:Double,_ v:Double)->SIMD3<Double> {
                    let waves=u*Double.pi*8,amplitude=min(0.028,panelWidth/7)
                    return [lo+u*panelWidth,bottom+v*(top-bottom)+sin(waves)*0.008*(1-v),sign*(0.13+amplitude*cos(waves)+0.012*sin(v*Double.pi))]
                }
                for x in 0..<40 { for y in 0..<12 {
                    let u=Double(x)/40,v=Double(y)/12,a=point(u,v),b=point(u+1/40,v),c=point(u,v+1/12),d=point(u+1/40,v+1/12)
                    mesh.triangle(a,b,c);mesh.triangle(b,d,c);mesh.triangle(c,b,a);mesh.triangle(c,d,b)
                } }
                meshes.append(mesh)
            }
        }
        return .init(meshes:meshes,colors:colors,glass:[glass],metal:[frame,rod])
    }
}

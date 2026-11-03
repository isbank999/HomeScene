import Foundation

/// Visual templates; source footprint and source transforms remain authoritative.
enum HomeMiniatureDetails {
    static func parts(_ recipe:FurnitureCatalogRecipe)->[FurnitureCatalogPart] {
        let d=recipe.dimensions,w=d[0],h=d[1],z=d[2]
        var parts=recipe.parts
        if recipe.kind == .cabinet,w>1.4,h>1.5 {
            parts=parts.filter{!$0.name.hasPrefix("Door") && !$0.name.hasPrefix("Handle")}
            let count=max(3,min(10,Int((w/0.6).rounded()))),doorWidth=w/Double(count)
            for i in 0..<count {
                let x = -w/2+doorWidth*(Double(i)+0.5)
                parts.append(.init(name:"WardrobeDoor\(i)",center:[x,h*0.51,z*0.445],dimensions:[doorWidth-0.012,h*0.91,z*0.035],material:"accent",cornerRadius:0.003))
                parts.append(.init(name:"WardrobePull\(i)",center:[x+doorWidth*0.32,h*0.48,z*0.48],dimensions:[0.012,min(0.23,h*0.12),0.025],material:"wood",cornerRadius:0.004))
            }
            parts.append(.init(name:"ToeRecess",center:[0,h*0.025,z*0.40],dimensions:[w*0.98,h*0.05,0.018],material:"wood",cornerRadius:0.002))
        }
        if recipe.kind == .bed {
            parts.append(.init(name:"QuiltFold",center:[0,h*0.565,z*0.015],dimensions:[w*0.97,h*0.045,z*0.11],material:recipe.bedAppearance?.beddingHex == nil ? "accent":"bedBedding",cornerRadius:min(0.018,h*0.015)))
        }
        return parts
    }
    /// RoomPlan's bed box usually stops at the mattress. The catalog template's
    /// mattress reaches 53% of overall height; extend the headboard instead of flattening the bed.
    static func displayDimensions(_ object:SceneObject)->[Double] {
        guard object.category=="bed" else { return object.dimensions }
        return [object.dimensions[0],max(object.dimensions[1],min(1.45,object.dimensions[1]/0.53)),object.dimensions[2]]
    }
    static func pillow(_ dimensions:[Double])->FurnitureCatalogUSD.Mesh {
        let a=dimensions[0]/2,b=dimensions[1]/2,c=dimensions[2]/2,e1=0.6,e2=0.35
        var mesh=FurnitureCatalogUSD.Mesh()
        func power(_ v:Double,_ p:Double)->Double { (v<0 ? -1:1)*pow(abs(v),p) }
        for j in 0...16 {
            let lat = -Double.pi/2+Double(j)*Double.pi/16
            for i in 0...32 {
                let lon=Double(i)*2*Double.pi/32
                let x=power(cos(lat),e1)*power(cos(lon),e2),y=power(sin(lat),e1),z=power(cos(lat),e1)*power(sin(lon),e2)
                let sum=max(1e-12,pow(abs(x),2/e2)+pow(abs(z),2/e2)),factor=pow(sum,e2/e1-1)
                var normal=[factor*power(x,2/e2-1)/a,power(y,2/e1-1)/b,factor*power(z,2/e2-1)/c]
                let length=sqrt(normal.reduce(0){$0+$1*$1});normal=normal.map{$0/max(1e-12,length)}
                mesh.points.append([a*x,b*y,c*z]);mesh.normals.append(normal)
            }
        }
        func triangle(_ a:Int,_ b:Int,_ c:Int) {
            let p=mesh.points[a],q=mesh.points[b],r=mesh.points[c],u=zip(q,p).map(-),v=zip(r,p).map(-)
            let n=[u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]]
            guard n.reduce(0,{$0+$1*$1})>1e-20 else { return }
            mesh.indices += zip(n,p).reduce(0,{$0+$1.0*$1.1})>=0 ? [a,b,c]:[a,c,b]
        }
        for j in 0..<16 { for i in 0..<32 { let a=j*33+i,b=a+1,c=a+33,d=c+1;triangle(a,c,b);triangle(b,c,d) } }
        return mesh
    }
}

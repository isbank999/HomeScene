import Foundation

/// User-selected construction cues, never inferred from a photograph.
enum FurnitureCatalogSilhouette:String,CaseIterable {
    case original,soft,slender
    var title:String {
        switch self { case .original:return "原款轮廓";case .soft:return "柔和厚实";case .slender:return "轻巧细框" }
    }
    var detail:String {
        switch self {
        case .original:return "保留标准款的比例与圆角"
        case .soft:return "加厚坐垫、扶手与背板，圆角更柔和"
        case .slender:return "细腿、薄面板、小圆角，减少厚重感"
        }
    }
    var symbol:String {
        switch self { case .original:return "square";case .soft:return "square.fill";case .slender:return "square.dashed" }
    }
    func shaping(_ parts:[FurnitureCatalogPart],dimensions:[Double])->[FurnitureCatalogPart] {
        // Preserve every previously generated default recipe byte for byte.
        guard self != .original,!parts.isEmpty else { return parts }
        var changed=parts.map { part->FurnitureCatalogPart in
            var size=part.dimensions
            let name=part.name
            if name.hasPrefix("Leg") || name=="Stem" || name=="Cord" {
                size[0] *= self == .soft ? 1.20:0.60;size[2] *= self == .soft ? 1.20:0.60
            } else if name.hasPrefix("Handle") || name=="DrawerHandle" {
                size[1] *= self == .soft ? 1.15:0.65;size[2] *= self == .soft ? 1.15:0.65
            } else if name=="Seat" || name.contains("Cushion") || name.hasPrefix("Pillow") || name=="Mattress" {
                size[1] *= self == .soft ? 1.35:0.72
            } else if name.hasPrefix("Arm") || name.hasPrefix("Side") || name=="ShadeLeft" || name=="ShadeRight" {
                size[0] *= self == .soft ? 1.25:0.65
            } else if name.contains("Back") || name=="Headboard" || name.hasPrefix("Door") || name.hasPrefix("Drawer") || name=="ShadeFront" {
                size[2] *= self == .soft ? 1.25:0.65
            } else if name.contains("Top") || name=="Bottom" || name.hasPrefix("Shelf") || name=="LowerShelf" || name=="Frame" || name=="Base" {
                size[1] *= self == .soft ? 1.15:0.65
            }
            return .init(name:name,center:part.center,dimensions:size,material:part.material,cornerRadius:part.cornerRadius)
        }
        if self == .soft { changed=miniatureLayers(changed,dimensions:dimensions) }
        // Changes in thickness must not change the requested outside envelope or pivot.
        let lower=(0..<3).map { axis in changed.map { $0.minimum[axis] }.min()! }
        let upper=(0..<3).map { axis in changed.map { $0.maximum[axis] }.max()! }
        let scale=(0..<3).map { dimensions[$0]/(upper[$0]-lower[$0]) }
        var result:[FurnitureCatalogPart]=[]
        for part in changed {
            var size:[Double]=[],center:[Double]=[]
            for axis in 0..<3 {
                size.append(part.dimensions[axis]*scale[axis])
                let offset:Double=axis==1 ? 0:dimensions[axis]/2
                center.append((part.center[axis]-lower[axis])*scale[axis]-offset)
            }
            // Large cupboard shells need gentler corners than cushions, otherwise
            // their doors appear to float beyond the rounded shell at the edges.
            let softness:Double=self == .soft ? (part.name=="Carcass" ? 0.13:0.42):0.045
            let radius:Double=(size.min() ?? 0)*softness
            result.append(FurnitureCatalogPart(name:part.name,center:center,dimensions:size,material:part.material,cornerRadius:radius))
        }
        return result
    }

    /// Broad, readable layers for a small overhead view. These details belong to
    /// new soft recipes only; existing USDZs and the other silhouettes stay intact.
    private func miniatureLayers(_ parts:[FurnitureCatalogPart],dimensions:[Double])->[FurnitureCatalogPart] {
        let names=Set(parts.map(\.name))
        var result=parts
        func part(_ name:String,_ size:[Double],_ center:[Double],_ material:String)->FurnitureCatalogPart {
            .init(name:name,center:zip(center,dimensions).map(*),dimensions:zip(size,dimensions).map(*),
                  material:material,cornerRadius:0)
        }
        func replace(_ name:String,_ size:[Double],_ center:[Double]) {
            guard let index=result.firstIndex(where:{ $0.name==name }) else { return }
            result[index]=part(name,size,center,result[index].material)
        }
        if names.contains("Mattress") {
            // The original thin cover gets swallowed when the mattress is made
            // thicker. Stack a plump quilt and a single folded cuff above it.
            replace("Frame",[1,0.24,0.91],[0,0.22,0.045])
            replace("Headboard",[1,0.90,0.13],[0,0.55,-0.435])
            replace("Mattress",[0.94,0.23,0.83],[0,0.445,0.045])
            replace("Cover",[0.955,0.115,0.58],[0,0.59,0.18])
            replace("PillowLeft",[0.42,0.12,0.20],[-0.225,0.615,-0.245])
            replace("PillowRight",[0.42,0.12,0.20],[0.225,0.615,-0.245])
            result.append(part("QuiltFold",[0.955,0.045,0.09],[0,0.655,-0.065],"accent"))
        } else if names.contains("Seat"),names.contains("Back") {
            replace("Seat",[1,0.18,0.86],[0,0.48,0.07])
            replace("Back",[0.96,0.46,0.22],[0,0.77,-0.39])
            result.append(part("BackCushionInset",[0.78,0.30,0.045],[0,0.77,-0.26],"accent"))
        } else if names.contains("DoorLeft"),names.contains("Carcass") {
            replace("Carcass",[1,0.96,0.91],[0,0.48,-0.045])
            replace("DoorLeft",[0.455,0.85,0.085],[-0.2425,0.485,0.4325])
            replace("DoorRight",[0.455,0.85,0.085],[0.2425,0.485,0.4325])
            replace("HandleLeft",[0.035,0.07,0.045],[-0.045,0.51,0.4775])
            replace("HandleRight",[0.035,0.07,0.045],[0.045,0.51,0.4775])
            result.append(part("TopCap",[1,0.08,0.96],[0,0.96,-0.02],"body"))
        } else if names.contains("DrawerLower"),names.contains("DrawerUpper") {
            replace("Carcass",[1,0.82,0.90],[0,0.53,-0.05])
            replace("DrawerLower",[0.90,0.355,0.08],[0,0.35,0.43])
            replace("DrawerUpper",[0.90,0.355,0.08],[0,0.76,0.43])
            replace("HandleLower",[0.25,0.032,0.045],[0,0.35,0.4775])
            replace("HandleUpper",[0.25,0.032,0.045],[0,0.76,0.4775])
            result.append(part("TopCap",[1,0.08,0.94],[0,0.96,-0.03],"body"))
        } else if names.contains("Top"),names.contains("LegFrontLeft"),!names.contains("Base") {
            let coffeeTable=names.contains("LowerShelf")
            replace("Top",[1,coffeeTable ? 0.22:0.13,1],[0,coffeeTable ? 0.89:0.935,0])
        } else if names.contains("Seat"),!names.contains("Back") {
            replace("Seat",[1,0.20,1],[0,0.90,0])
        }
        return result
    }
}

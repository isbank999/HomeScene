import Foundation
import simd

enum OpeningFixtureStyle:String,Codable,CaseIterable {
    case doorFrame,doorPanel,windowSingle,windowCross,windowSliding,windowSill
    var title:String {
        switch self {
        case .doorFrame:return "仅门框"
        case .doorPanel:return "门框与门扇"
        case .windowSingle:return "整片窗"
        case .windowCross:return "十字分格窗"
        case .windowSliding:return "双扇推拉窗"
        case .windowSill:return "窗与室内窗台"
        }
    }
    static func styles(for kind:ManualOpeningKind)->[Self] {
        switch kind {
        case .door:return [.doorFrame,.doorPanel]
        case .opening:return [.doorFrame]
        case .window:return [.windowSingle,.windowCross,.windowSliding,.windowSill]
        }
    }
}

enum OpeningFixturePalette:String,Codable,CaseIterable {
    case white,dark,wood
    var title:String {
        switch self { case .white:return "白色";case .dark:return "深灰";case .wood:return "木色" }
    }
    fileprivate var material:String {
        switch self { case .white:return "FixtureWhite";case .dark:return "FixtureDark";case .wood:return "FixtureWood" }
    }
}

/// An optional authored component. Absence keeps the original hole/window rendering.
struct OpeningFixture:Codable,Equatable,Hashable {
    var style:OpeningFixtureStyle
    var palette:OpeningFixturePalette = .white
    var projection:Double=0.3
    /// Positive swings toward the chosen interior side, negative toward the other side.
    var doorAngle:Double=45
    func isValid(for opening:ManualPlanOpening)->Bool {
        OpeningFixtureStyle.styles(for:opening.kind).contains(style)
            && projection.isFinite && (0.05...1.2).contains(projection)
            && doorAngle.isFinite && (-110...110).contains(doorAngle)
            && (style != .windowSill || opening.sill.isFinite && opening.sill>=0.15)
    }
}

enum OpeningFixtureBuilder {
    static var materials:[(String,String,Double,Double)] {
        [("FixtureWhite","(0.9,0.89,0.85)",0.55,1),
         ("FixtureDark","(0.09,0.105,0.12)",0.38,1),
         ("FixtureWood","(0.48,0.29,0.14)",0.65,1)]
    }
    /// Marker names let cutaway and material code find all parts of the same opening.
    static func objectID(in name:String)->UUID? {
        let parts=name.split(separator:"_",omittingEmptySubsequences:false)
        guard parts.count==3,parts[0]=="HSFixture",!parts[2].isEmpty else { return nil }
        let raw=String(parts[1])
        if raw.count==32,raw.allSatisfy({ $0.isHexDigit }) {
            let chars=Array(raw)
            let formatted=[String(chars[0..<8]),String(chars[8..<12]),String(chars[12..<16]),String(chars[16..<20]),String(chars[20..<32])].joined(separator:"-")
            return UUID(uuidString:formatted)
        }
        return UUID(uuidString:raw)
    }
    static func meshes(opening:ManualPlanOpening,transform:[Double],wallThickness:Double,interiorSign:Double,prefix:String)throws->[ManualPlanMesh] {
        guard let fixture=opening.fixture else { return [] }
        guard fixture.isValid(for:opening),opening.width.isFinite,opening.height.isFinite,
              opening.width>=0.3,opening.height>=0.3,transform.count==16,transform.allSatisfy(\.isFinite),
              wallThickness.isFinite,(0.05...0.3).contains(wallThickness),abs(interiorSign)==1,
              opening.kind != .window || !prefix.isEmpty && prefix.allSatisfy(\.isNumber) else { throw Failure.invalid }
        let half=opening.width/2,h=opening.height/2,bar=min(0.045,min(opening.width,opening.height)/8)
        let depth=wallThickness/2+0.008,material=fixture.palette.material
        func mesh(_ part:String)->ManualPlanMesh { .init(name:"HSFixture_\(opening.id.uuidString.replacingOccurrences(of:"-",with:""))_\(part)",transform:transform,material:material) }
        func box(_ target:inout ManualPlanMesh,_ x0:Double,_ x1:Double,_ y0:Double,_ y1:Double,_ z0:Double,_ z1:Double) {
            target.prism([[x0,z0],[x1,z0],[x1,z1],[x0,z1]],bottom:y0,top:y1)
        }
        var frame=mesh("Frame")
        box(&frame,-half,-half+bar,-h,h,-depth,depth)
        box(&frame,half-bar,half,-h,h,-depth,depth)
        box(&frame,-half+bar,half-bar,h-bar,h,-depth,depth)
        var result:[ManualPlanMesh]=[]
        if opening.kind != .window {
            result.append(frame)
            if fixture.style == .doorPanel {
                // Rotate the slab's vertices around its left hinge, retaining the
                // opening transform for exact catalog / scan correspondence.
                let hinge = -half+bar+0.008,width=opening.width-2*bar-0.016
                let angle=fixture.doorAngle*Double.pi/180,c=cos(angle),s=sin(angle)*interiorSign
                var leaf=mesh("Leaf")
                func point(_ x:Double,_ z:Double)->SIMD2<Double> { [hinge+x*c-z*s,x*s+z*c] }
                leaf.prism([point(0,-0.018),point(width,-0.018),point(width,0.018),point(0,0.018)],bottom:-h+0.015,top:h-bar-0.008)
                result.append(leaf)
            }
            return result
        }
        box(&frame,-half+bar,half-bar,-h,-h+bar,-depth,depth)
        let x0 = -half+bar,x1=half-bar,y0 = -h+bar,y1=h-bar
        var glass=ManualPlanMesh(name:"Window\(prefix)",transform:transform,material:"Glass")
        switch fixture.style {
        case .windowSingle:
            box(&glass,x0,x1,y0,y1,-0.008,0.008)
        case .windowCross:
            box(&frame,-bar/2,bar/2,y0,y1,-depth,depth)
            box(&frame,x0,-bar/2,-bar/2,bar/2,-depth,depth)
            box(&frame,bar/2,x1,-bar/2,bar/2,-depth,depth)
            for (left,right) in [(x0,-bar/2),(bar/2,x1)] {
                for (bottom,top) in [(y0,-bar/2),(bar/2,y1)] { box(&glass,left,right,bottom,top,-0.008,0.008) }
            }
        case .windowSliding:
            // Two separate tracks and paired center uprights make the style
            // distinguishable from a single fixed pane, without moving the hole.
            box(&frame,-bar,0,y0,y1,-depth,-0.002)
            box(&frame,0,bar,y0,y1,0.002,depth)
            box(&glass,x0,0,y0,y1,-0.023,-0.011)
            box(&glass,0,x1,y0,y1,0.011,0.023)
        case .windowSill:
            box(&frame,-bar/2,bar/2,y0,y1,-depth,depth)
            box(&glass,x0,-bar/2,y0,y1,-0.008,0.008)
            box(&glass,bar/2,x1,y0,y1,-0.008,0.008)
        case .doorFrame,.doorPanel:throw Failure.invalid
        }
        result += [glass,frame]
        if fixture.style == .windowSill {
            // The plan already describes the bay recess. This is an indoor shelf
            // only: its top meets the opening bottom, its projection follows the
            // outline winding (or the explicit interior-wall side).
            var sill=mesh("Sill")
            let far=interiorSign*(wallThickness/2+fixture.projection)
            box(&sill,-half-0.04,half+0.04,-h-0.08,-h,min(-wallThickness/2,far),max(wallThickness/2,far))
            result.append(sill)
        }
        return result
    }
    enum Failure:LocalizedError {
        case invalid
        var errorDescription:String? { "门窗样式与洞口不匹配，或窗台伸出、开门角度超出范围；原洞口已保留" }
    }
}

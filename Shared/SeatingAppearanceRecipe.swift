import Foundation

/// A photo-supported style family; it is not a claim of an exact reconstruction.
enum SeatingChairStyle: String, Codable, Equatable { case paddedBack }
enum SeatingTableStyle: String, Codable, Equatable { case rightPedestal, leftPedestal }

/// Raw photograph colours, independently assigned to their visible portions.
/// Missing portions keep the existing catalogue material rather than borrowing
/// the colour of a laptop, a bag, or a nearby wall.
struct SeatingAppearanceRecipe: Codable, Equatable {
    var kind: FurnitureCatalogKind
    var topHex: String? = nil
    var frameHex: String? = nil
    var seatHex: String? = nil
    var backHex: String? = nil
    var chairStyle: SeatingChairStyle? = nil
    var tableStyle: SeatingTableStyle? = nil

    var isValid: Bool {
        guard [.chair, .sofa, .table, .desk].contains(kind),
              topHex != nil || frameHex != nil || seatHex != nil || backHex != nil || chairStyle != nil || tableStyle != nil,
              [topHex, frameHex, seatHex, backHex].compactMap({ $0 }).allSatisfy({ Self.linearColor($0) != nil }) else { return false }
        if kind == .chair || kind == .sofa { return topHex == nil && tableStyle == nil }
        return seatHex == nil && backHex == nil && chairStyle == nil
    }

    var materialColors: [(String, [Double])] {
        guard isValid else { return [] }
        return [("seatingTop",topHex),("seatingFrame",frameHex),("seatingSeat",seatHex),("seatingBack",backHex)].compactMap { name, hex in
            guard let hex,let color=Self.linearColor(hex) else { return nil }; return (name,color)
        }
    }

    func material(forPart name: String, fallback: String) -> String {
        guard isValid else { return fallback }
        if kind == .chair || kind == .sofa {
            if name == "Seat" || name.hasPrefix("SeatCushion") || name.hasPrefix("Arm") || (kind == .sofa && name == "Base") { return seatHex == nil ? fallback : "seatingSeat" }
            if name == "Back" || name.hasPrefix("BackCushion") { return backHex == nil ? fallback : "seatingBack" }
        } else if name == "Top" { return topHex == nil ? fallback : "seatingTop" }
        return frameHex == nil ? fallback : "seatingFrame"
    }

    /// Styles deliberately use a few readable, rounded pieces. The scan still
    /// supplies the overall size and orientation; no extra editing UI is needed.
    func shaping(_ parts: [FurnitureCatalogPart], dimensions: [Double]) -> [FurnitureCatalogPart] {
        guard isValid else { return parts }
        func part(_ name: String,_ size: [Double],_ center: [Double],_ material: String,_ softness: Double = 0.35) -> FurnitureCatalogPart {
            let actual=zip(size,dimensions).map(*)
            return .init(name:name,center:zip(center,dimensions).map(*),dimensions:actual,material:material,
                         cornerRadius:(actual.min() ?? 0)*softness)
        }
        if (kind == .chair || kind == .sofa),chairStyle == .paddedBack {
            var result=parts.filter { !["Seat","Back","BackCushionInset"].contains($0.name) && !$0.name.hasPrefix("SeatCushion") && !$0.name.hasPrefix("BackCushion") }
            result.append(part("Seat",[kind == .sofa ? 0.76:1,0.17,0.85],[0,0.47,0.075],"accent",0.46))
            result.append(part("Back",[0.91,0.47,0.20],[0,0.765,-0.39],"body",0.46))
            // The inset reads as a soft continuous back instead of the old thick
            // rectangular dining-chair slab, without inventing tufting details.
            result.append(part("BackCushionInset",[0.81,0.37,0.055],[0,0.77,-0.275],"body",0.46))
            return result
        }
        guard let tableStyle,kind != .chair else { return parts }
        let sign: Double=tableStyle == .rightPedestal ? 1:-1
        var result=parts.filter { part in
            if ["DrawerBox","DrawerFront","DrawerHandle","BackPanel"].contains(part.name) { return false }
            if part.name.hasPrefix("Leg"),part.center[0]*sign > 0 { return false }
            return true
        }
        result.append(part("Pedestal",[0.30,0.82,0.88],[sign*0.35,0.41,0],"wood",0.10))
        for (index,y) in [0.145,0.405,0.665].enumerated() {
            result.append(part("PedestalDrawer\(index)",[0.265,0.235,0.035],[sign*0.35,y,0.4575],"wood",0.12))
            result.append(part("PedestalHandle\(index)",[0.14,0.018,0.022],[sign*0.35,y+0.06,0.486],"wood",0.25))
        }
        return result
    }

    private static func linearColor(_ hex: String) -> [Double]? {
        guard let softened=CartoonReferenceColor.softened(hex),let value=UInt32(softened.dropFirst(),radix:16) else { return nil }
        return [Double((value>>16)&255),Double((value>>8)&255),Double(value&255)].map { channel in
            let v=channel/255;return v <= 0.04045 ? v/12.92:pow((v+0.055)/1.055,2.4)
        }
    }
}

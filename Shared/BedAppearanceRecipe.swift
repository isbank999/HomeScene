import Foundation

/// A standard silhouette matched from a partially visible photograph. This is
/// deliberately separate from the directly observed, full-width topProfile.
enum BedHeadboardStyleHint: String, Codable, Equatable {
    case arched, straight, dipped

    var templateProfile: [Double] {
        switch self {
        case .arched:
            return (0..<17).map { index in
                let x = Double(index) / 16 * 2 - 1
                return 0.69 + 0.31 * sqrt(max(0, 1 - x * x))
            }
        case .straight: return Array(repeating: 1, count: 9)
        case .dipped:
            return (0..<17).map { index in
                let x=Double(index)/16*2-1
                return 0.88+0.12*x*x
            }
        }
    }
}

/// The observed portions of a bed, before the miniature's one color softening
/// pass. A missing portion is unknown, rather than a license to recolor it from
/// another part. The profile follows the headboard's local X axis, left to right.
struct BedAppearanceRecipe: Codable, Equatable {
    var headboardHex: String? = nil
    var beddingHex: String? = nil
    var frameHex: String? = nil
    var topProfile: [Double]? = nil
    var headboardStyleHint: BedHeadboardStyleHint? = nil

    var isValid: Bool {
        guard headboardHex != nil || beddingHex != nil || frameHex != nil || topProfile != nil || headboardStyleHint != nil,
              topProfile == nil || headboardStyleHint == nil,
              [headboardHex, beddingHex, frameHex].compactMap({ $0 }).allSatisfy({ Self.linearColor($0) != nil }) else { return false }
        guard let profile = topProfile else { return true }
        return [9, 17].contains(profile.count) && profile.allSatisfy { $0.isFinite && (0.2...1).contains($0) }
            && abs((profile.max() ?? 0) - 1) <= 0.000001
    }

    var headboardMeshProfile: [Double]? { topProfile ?? headboardStyleHint?.templateProfile }

    /// Every observed role gets its own material. In particular a brown wooden
    /// headboard cannot accidentally turn the quilt and pillows brown.
    var materialColors: [(String, [Double])] {
        guard isValid else { return [] }
        return [("bedHeadboard", headboardHex), ("bedBedding", beddingHex), ("bedFrame", frameHex)].compactMap { name, hex in
            guard let hex, let rgb = Self.linearColor(hex) else { return nil }
            return (name, rgb)
        }
    }

    func material(forPart name: String, fallback: String) -> String {
        guard isValid else { return fallback }
        if name == "Headboard", headboardHex != nil { return "bedHeadboard" }
        if name == "Mattress" || name == "Cover" || name.hasPrefix("Pillow") || name == "QuiltFold" {
            return beddingHex == nil ? fallback : "bedBedding"
        }
        if name == "Frame" || name.hasPrefix("Leg") { return frameHex == nil ? fallback : "bedFrame" }
        return fallback
    }

    private static func linearColor(_ hex: String) -> [Double]? {
        // softened returns sRGB, so transfer to linear only after this single
        // softening. Reusing the catalog's generated palette would mix roles.
        guard let softened = CartoonReferenceColor.softened(hex), let value = UInt32(softened.dropFirst(), radix: 16) else { return nil }
        let rgb = [Double((value >> 16) & 255), Double((value >> 8) & 255), Double(value & 255)].map { $0 / 255 }
        return rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    }
}

/// A closed, shallow, beveled extrusion of an observed top contour. The face
/// strips share each sample's X coordinate so even asymmetric or concave
/// profiles remain triangulatable, without flattening the evidence into a box.
struct BedHeadboardMesh {
    var points: [[Double]] = []
    var normals: [[Double]] = []
    var indices: [Int] = []

    static func make(dimensions: [Double], radius: Double, profile: [Double]) -> BedHeadboardMesh {
        guard dimensions.count == 3, dimensions.allSatisfy({ $0.isFinite && $0 > 0 }), radius.isFinite, radius > 0,
              BedAppearanceRecipe(topProfile: profile).isValid else { return BedHeadboardMesh() }
        let w = dimensions[0], h = dimensions[1], d = dimensions[2], count = profile.count
        var bevel = min(radius, w * 0.2, d * 0.45, h * (profile.min() ?? 0.2) * 0.2)
        let outerX = (0..<count).map { -w / 2 + w * Double($0) / Double(count - 1) }
        let top = profile.map { -h / 2 + h * $0 }
        // Counterclockwise in XY: bottom left→right, then top right→left.
        let outer = outerX.map { [$0, -h / 2] } + zip(outerX, top).reversed().map { [$0.0, $0.1] }
        let ringCount = count * 2
        func unit(_ vector: [Double]) -> [Double] {
            let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            return vector.map { $0 / max(length, 0.000000000001) }
        }
        var outward: [[Double]] = []
        var miterDistances: [Double] = []
        for i in 0..<ringCount {
            let previous = outer[(i + ringCount - 1) % ringCount], here = outer[i], next = outer[(i + 1) % ringCount]
            let a = unit([here[1] - previous[1], previous[0] - here[0]])
            let b = unit([next[1] - here[1], here[0] - next[0]])
            let normal = unit(zip(a, b).map(+))
            outward.append(normal)
            miterDistances.append(1 / max(0.000000000001, normal[0] * a[0] + normal[1] * a[1]))
        }
        // Offset the actual contour, rather than scaling its X coordinates: X
        // scaling can put a bevel above a steep concave top. Narrow or unusually
        // tall scans receive a smaller bevel until every face strip stays valid.
        var inner: [[Double]] = []
        for _ in 0..<40 {
            inner.removeAll(keepingCapacity:true)
            for i in 0..<ringCount {
                let offset=bevel*miterDistances[i]
                let x=outer[i][0]-outward[i][0]*offset
                let y=outer[i][1]-outward[i][1]*offset
                inner.append([x,y])
            }
            let innerTop = Array(inner.suffix(count).reversed())
            let monotone = zip(innerTop, innerTop.dropFirst()).allSatisfy { $0[0] < $1[0] }
            let aboveBottom = innerTop.allSatisfy { $0[1] > -h / 2 + bevel }
            if monotone && aboveBottom {
                // Give the flat bottom the same column positions as its top;
                // this triangulates every cap as positive-area vertical strips.
                for i in 0..<count { inner[i] = [innerTop[i][0], -h / 2 + bevel] }
                break
            }
            bevel *= 0.5
        }
        var mesh = BedHeadboardMesh()
        for ring in 0..<4 {
            let contour = ring == 0 || ring == 3 ? inner : outer
            let z = [d / 2, d / 2 - bevel, -d / 2 + bevel, -d / 2][ring]
            for i in 0..<ringCount {
                mesh.points.append([contour[i][0], contour[i][1], z])
                mesh.normals.append(ring == 0 ? [0, 0, 1] : ring == 3 ? [0, 0, -1] : [outward[i][0], outward[i][1], 0])
            }
        }
        for ring in 0..<3 {
            for i in 0..<ringCount {
                let a = ring * ringCount + i, b = ring * ringCount + (i + 1) % ringCount
                let c = a + ringCount, e = b + ringCount
                mesh.indices += [a, c, b, b, c, e]
            }
        }
        for i in 0..<(count - 1) {
            let lowerLeft = i, lowerRight = i + 1
            let upperLeft = ringCount - 1 - i, upperRight = ringCount - 2 - i
            mesh.indices += [lowerLeft, lowerRight, upperRight, lowerLeft, upperRight, upperLeft]
            let back = ringCount * 3
            mesh.indices += [back + lowerLeft, back + upperRight, back + lowerRight,
                             back + lowerLeft, back + upperLeft, back + upperRight]
        }
        return mesh
    }
}

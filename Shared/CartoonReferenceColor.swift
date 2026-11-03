import Foundation

/// Reference pixels are sRGB. Keep their hue and relative lightness, while gently
/// reducing saturation for the miniature's matte, softly lit surfaces.
enum CartoonReferenceColor {
    static func softened(_ hex: String) -> String? {
        guard let color = base(hex) else { return nil }
        return "#" + color.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }

    /// USD diffuse colors are linear RGB. The body follows the reference; the
    /// cushions/doors stay nearby but lighter, and legs/handles remain warm wood.
    /// Brown references use a darker shade of their own hue for the wood role.
    /// Material assignments and geometry are deliberately left untouched.
    static func palette(_ hex: String) -> [(String, [Double])]? {
        guard let body = base(hex), let original = parse(hex) else { return nil }
        let hsv = toHSV(original)
        let accent = body.map { $0 + (0.97 - $0) * 0.22 }
        let isBrown = (0.045...0.14).contains(hsv.h) && hsv.s >= 0.16 && hsv.v > 0.12
        let wood = isBrown ? body.map { $0 * 0.65 } : [128.0 / 255, 92.0 / 255, 58.0 / 255]
        return [("body", body.map(linear)), ("accent", accent.map(linear)), ("wood", wood.map(linear))]
    }

    private static func base(_ hex: String) -> [Double]? {
        guard let source = parse(hex) else { return nil }
        let hsv = toHSV(source)
        // Saturated blue/green furniture remains blue/green; dark cabinets stay
        // dark. This bounded value mapping avoids bleaching every room beige.
        return fromHSV(h: hsv.h, s: min(0.62, hsv.s * 0.76), v: max(0.16, min(0.94, hsv.v * 0.84 + 0.12)))
    }

    private static func parse(_ hex: String) -> [Double]? {
        guard hex.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy({ "0123456789abcdefABCDEF".contains($0) }),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return [Double((value >> 16) & 255) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255]
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func toHSV(_ rgb: [Double]) -> (h: Double, s: Double, v: Double) {
        let maximum = rgb.max()!, minimum = rgb.min()!, delta = maximum - minimum
        guard delta > 0 else { return (0, 0, maximum) }
        var hue: Double
        if maximum == rgb[0] { hue = (rgb[1] - rgb[2]) / delta }
        else if maximum == rgb[1] { hue = (rgb[2] - rgb[0]) / delta + 2 }
        else { hue = (rgb[0] - rgb[1]) / delta + 4 }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, maximum == 0 ? 0 : delta / maximum, maximum)
    }

    private static func fromHSV(h: Double, s: Double, v: Double) -> [Double] {
        let sector = h * 6, i = Int(floor(sector)), fraction = sector - Double(i)
        let p = v * (1 - s), q = v * (1 - s * fraction), t = v * (1 - s * (1 - fraction))
        switch i % 6 {
        case 0: return [v, t, p]
        case 1: return [q, v, p]
        case 2: return [p, v, t]
        case 3: return [p, q, v]
        case 4: return [t, p, v]
        default: return [v, p, q]
        }
    }
}

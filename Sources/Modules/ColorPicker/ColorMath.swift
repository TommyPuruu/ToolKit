import AppKit
import Foundation

/// A colour in sRGB (0…1, gamma-encoded) with every derived representation.
struct ColorValue: Equatable, Hashable, Sendable {
    var r: Double, g: Double, b: Double, a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r.clamped01; self.g = g.clamped01; self.b = b.clamped01; self.a = a.clamped01
    }

    // MARK: HSB / HSL / HWB

    init(h: Double, s: Double, v: Double, a: Double = 1) {
        let h = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let c = v * s, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        self.init(r: r + m, g: g + m, b: b + m, a: a)
    }

    init(h: Double, s: Double, l: Double, a: Double = 1) {
        let v = l + s * min(l, 1 - l)
        self.init(h: h, s: v == 0 ? 0 : 2 * (1 - l / v), v: v, a: a)
    }

    /// Hue in degrees (nil for greys), saturation and value 0…1.
    var hsb: (h: Double?, s: Double, v: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), d = maxC - minC
        return (hue(maxC, d), maxC == 0 ? 0 : d / maxC, maxC)
    }

    var hsl: (h: Double?, s: Double, l: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), d = maxC - minC, l = (maxC + minC) / 2
        return (hue(maxC, d), (l == 0 || l == 1) ? 0 : d / (1 - abs(2 * l - 1)), l)
    }

    var hwb: (h: Double?, w: Double, b: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b)
        return (hue(maxC, maxC - minC), minC, 1 - maxC)
    }

    private func hue(_ maxC: Double, _ d: Double) -> Double? {
        guard d > 1e-9 else { return nil }
        var h: Double
        if maxC == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if maxC == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    // MARK: CMYK (device-independent approximation, as in most design tools)

    var cmyk: (c: Double, m: Double, y: Double, k: Double) {
        let k = 1 - max(r, g, b)
        guard k < 1 else { return (0, 0, 0, 1) }
        return ((1 - r - k) / (1 - k), (1 - g - k) / (1 - k), (1 - b - k) / (1 - k), k)
    }

    init(c: Double, m: Double, y: Double, k: Double, a: Double = 1) {
        self.init(r: (1 - c) * (1 - k), g: (1 - m) * (1 - k), b: (1 - y) * (1 - k), a: a)
    }

    // MARK: Hex

    var hex: String { String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b)) }
    var hexWithAlpha: String { hex + String(format: "%02X", byte(a)) }
    var rgb255: (Int, Int, Int) { (byte(r), byte(g), byte(b)) }
    private func byte(_ x: Double) -> Int { Int((x * 255).rounded()) }

    /// Accepts #RGB, #RGBA, #RRGGBB, #RRGGBBAA, with or without '#', and rgb()/rgba() text.
    init?(text: String) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let m = s.wholeMatch(of: /rgba?\(\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})(?:[\s,\/]+([\d.]+)(%?))?\s*\)/) {
            let alpha = m.4.flatMap { Double($0) }.map { m.5 == "%" ? $0 / 100 : $0 } ?? 1
            self.init(r: Double(m.1)! / 255, g: Double(m.2)! / 255, b: Double(m.3)! / 255, a: alpha)
            return
        }
        var hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard hex.allSatisfy(\.isHexDigit), [3, 4, 6, 8].contains(hex.count) else { return nil }
        if hex.count <= 4 { hex = hex.map { "\($0)\($0)" }.joined() }
        let v = UInt64(hex, radix: 16)!
        if hex.count == 8 {
            self.init(r: Double(v >> 24 & 0xFF) / 255, g: Double(v >> 16 & 0xFF) / 255, b: Double(v >> 8 & 0xFF) / 255, a: Double(v & 0xFF) / 255)
        } else {
            self.init(r: Double(v >> 16 & 0xFF) / 255, g: Double(v >> 8 & 0xFF) / 255, b: Double(v & 0xFF) / 255)
        }
    }

    // MARK: Linear light, XYZ, Lab, LCH, OKLab, OKLCH

    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func encode(_ c: Double) -> Double { c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }
    var linearRGB: (Double, Double, Double) { (Self.linear(r), Self.linear(g), Self.linear(b)) }

    /// CIE XYZ, D65.
    var xyz: (x: Double, y: Double, z: Double) {
        let (lr, lg, lb) = linearRGB
        return (0.4123908 * lr + 0.3575843 * lg + 0.1804808 * lb,
                0.2126390 * lr + 0.7151687 * lg + 0.0721923 * lb,
                0.0193308 * lr + 0.1191948 * lg + 0.9505322 * lb)
    }

    /// CIE Lab with a D50 white, as CSS `lab()` and Photoshop use (Bradford adaptation from D65).
    var lab: (l: Double, a: Double, b: Double) {
        let (x, y, z) = xyz
        let x50 = 1.0479298 * x + 0.0229468 * y - 0.0501922 * z
        let y50 = 0.0296278 * x + 0.9904344 * y - 0.0170738 * z
        let z50 = -0.0092430 * x + 0.0150552 * y + 0.7518743 * z
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x50 / 0.96422), fy = f(y50), fz = f(z50 / 0.82521)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    var lch: (l: Double, c: Double, h: Double) { Self.polar(lab.l, lab.a, lab.b) }

    var oklab: (l: Double, a: Double, b: Double) {
        let (lr, lg, lb) = linearRGB
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    var oklch: (l: Double, c: Double, h: Double) { Self.polar(oklab.l, oklab.a, oklab.b) }

    private static func polar(_ l: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        var h = atan2(b, a) * 180 / .pi
        if h < 0 { h += 360 }
        return (l, (a * a + b * b).squareRoot(), h)
    }

    /// Display P3 components of the same colour (what wide-gamut Mac and iPhone screens use).
    var displayP3: (Double, Double, Double) {
        let c = nsColor.usingColorSpace(.displayP3) ?? nsColor
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    // MARK: Perception

    /// WCAG relative luminance.
    var luminance: Double { let (lr, lg, lb) = linearRGB; return 0.2126 * lr + 0.7152 * lg + 0.0722 * lb }

    func contrast(with other: ColorValue) -> Double {
        let (l1, l2) = (luminance, other.luminance)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    var prefersDarkText: Bool { contrast(with: .black) >= contrast(with: .white) }

    /// Correlated colour temperature (McCamy); only meaningful for whitish colours.
    var temperature: Int? {
        let (x, y, z) = xyz, sum = x + y + z
        guard sum > 0, hsb.s < 0.35 else { return nil }
        let n = (x / sum - 0.3320) / (0.1858 - y / sum)
        let cct = 449 * pow(n, 3) + 3525 * pow(n, 2) + 6823.3 * n + 5520.33
        return (1000...25000).contains(cct) ? Int(cct.rounded()) : nil
    }

    /// Perceptual distance (ΔE in OKLab ×100).
    func distance(to other: ColorValue) -> Double {
        let (a, b) = (oklab, other.oklab)
        return ((a.l - b.l) * (a.l - b.l) + (a.a - b.a) * (a.a - b.a) + (a.b - b.b) * (a.b - b.b)).squareRoot() * 100
    }

    var nearestName: (name: String, distance: Double) {
        CSSColorNames.all.map { ($0.0, distance(to: $0.1)) }.min { $0.1 < $1.1 }!
    }

    // MARK: Platform

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.extendedSRGB) ?? .black
        self.init(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
    }

    static let white = ColorValue(r: 1, g: 1, b: 1)
    static let black = ColorValue(r: 0, g: 0, b: 0)
}

extension Double {
    var clamped01: Double { isNaN ? 0 : Swift.min(1, Swift.max(0, self)) }
}

/// The 148 CSS named colours, used to describe a colour in words.
enum CSSColorNames {
    static let all: [(String, ColorValue)] = raw.split(separator: " ").map { pair in
        let parts = pair.split(separator: ":")
        return (String(parts[0]), ColorValue(text: String(parts[1]))!)
    }

    private static let raw = "aliceblue:f0f8ff antiquewhite:faebd7 aqua:00ffff aquamarine:7fffd4 azure:f0ffff beige:f5f5dc bisque:ffe4c4 black:000000 blanchedalmond:ffebcd blue:0000ff blueviolet:8a2be2 brown:a52a2a burlywood:deb887 cadetblue:5f9ea0 chartreuse:7fff00 chocolate:d2691e coral:ff7f50 cornflowerblue:6495ed cornsilk:fff8dc crimson:dc143c darkblue:00008b darkcyan:008b8b darkgoldenrod:b8860b darkgray:a9a9a9 darkgreen:006400 darkkhaki:bdb76b darkmagenta:8b008b darkolivegreen:556b2f darkorange:ff8c00 darkorchid:9932cc darkred:8b0000 darksalmon:e9967a darkseagreen:8fbc8f darkslateblue:483d8b darkslategray:2f4f4f darkturquoise:00ced1 darkviolet:9400d3 deeppink:ff1493 deepskyblue:00bfff dimgray:696969 dodgerblue:1e90ff firebrick:b22222 floralwhite:fffaf0 forestgreen:228b22 fuchsia:ff00ff gainsboro:dcdcdc ghostwhite:f8f8ff gold:ffd700 goldenrod:daa520 gray:808080 green:008000 greenyellow:adff2f honeydew:f0fff0 hotpink:ff69b4 indianred:cd5c5c indigo:4b0082 ivory:fffff0 khaki:f0e68c lavender:e6e6fa lavenderblush:fff0f5 lawngreen:7cfc00 lemonchiffon:fffacd lightblue:add8e6 lightcoral:f08080 lightcyan:e0ffff lightgoldenrodyellow:fafad2 lightgray:d3d3d3 lightgreen:90ee90 lightpink:ffb6c1 lightsalmon:ffa07a lightseagreen:20b2aa lightskyblue:87cefa lightslategray:778899 lightsteelblue:b0c4de lightyellow:ffffe0 lime:00ff00 limegreen:32cd32 linen:faf0e6 maroon:800000 mediumaquamarine:66cdaa mediumblue:0000cd mediumorchid:ba55d3 mediumpurple:9370db mediumseagreen:3cb371 mediumslateblue:7b68ee mediumspringgreen:00fa9a mediumturquoise:48d1cc mediumvioletred:c71585 midnightblue:191970 mintcream:f5fffa mistyrose:ffe4e1 moccasin:ffe4b5 navajowhite:ffdead navy:000080 oldlace:fdf5e6 olive:808000 olivedrab:6b8e23 orange:ffa500 orangered:ff4500 orchid:da70d6 palegoldenrod:eee8aa palegreen:98fb98 paleturquoise:afeeee palevioletred:db7093 papayawhip:ffefd5 peachpuff:ffdab9 peru:cd853f pink:ffc0cb plum:dda0dd powderblue:b0e0e6 purple:800080 rebeccapurple:663399 red:ff0000 rosybrown:bc8f8f royalblue:4169e1 saddlebrown:8b4513 salmon:fa8072 sandybrown:f4a460 seagreen:2e8b57 seashell:fff5ee sienna:a0522d silver:c0c0c0 skyblue:87ceeb slateblue:6a5acd slategray:708090 snow:fffafa springgreen:00ff7f steelblue:4682b4 tan:d2b48c teal:008080 thistle:d8bfd8 tomato:ff6347 turquoise:40e0d0 violet:ee82ee wheat:f5deb3 white:ffffff whitesmoke:f5f5f5 yellow:ffff00 yellowgreen:9acd32"
}

import AppKit
import Observation

@MainActor
@Observable
final class ColorPickerViewModel {
    enum Style: String, CaseIterable, Identifiable {
        case wheel, hexagons, rectangle
        var id: String { rawValue }
        var title: String { ["wheel": "Ruota", "hexagons": "Esagoni", "rectangle": "Rettangolo"][rawValue]! }
        var symbol: String { ["wheel": "circle.circle", "hexagons": "hexagon", "rectangle": "square.grid.3x3.square"][rawValue]! }
    }

    /// Hue, saturation, brightness and opacity are the source of truth, so the hue survives greys and black.
    var hue: Double = 210
    var saturation: Double = 0.75
    var brightness: Double = 0.9
    var alpha: Double = 1
    var style: Style = .wheel
    private(set) var original = ColorValue(h: 210, s: 0.75, v: 0.9)
    private(set) var recent: [ColorValue] = []
    var copied: String?

    private static let recentKey = "colorPicker.recent"

    init() {
        let stored = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        recent = stored.compactMap(ColorValue.init(text:))
        if let last = recent.first { set(last, remember: false); original = last }
    }

    var color: ColorValue { ColorValue(h: hue, s: saturation, v: brightness, a: alpha) }

    func set(_ value: ColorValue, remember: Bool = true) {
        let hsb = value.hsb
        if let h = hsb.h { hue = h }
        saturation = hsb.s
        brightness = hsb.v
        alpha = value.a
        if remember { self.remember() }
    }

    /// Called when an interaction ends: the colour joins the recent list.
    func remember() {
        let current = color
        recent.removeAll { $0.distance(to: current) < 0.5 }
        recent.insert(current, at: 0)
        recent = Array(recent.prefix(18))
        UserDefaults.standard.set(recent.map(\.hexWithAlpha), forKey: Self.recentKey)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    func markOriginal() { original = color }

    /// System eyedropper: picks any pixel on any screen, no extra permission needed.
    func sampleScreen() {
        NSColorSampler().show { [weak self] picked in
            guard let picked else { return }
            Task { @MainActor in
                self?.set(ColorValue(picked))
                self?.markOriginal()
            }
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == text { copied = nil }
        }
    }

    // MARK: Harmonies

    struct Harmony: Identifiable {
        let id: String
        let colors: [ColorValue]
    }

    var harmonies: [Harmony] {
        func turn(_ degrees: Double...) -> [ColorValue] {
            [color] + degrees.map { ColorValue(h: hue + $0, s: saturation, v: brightness, a: alpha) }
        }
        let tints = (1...4).map { ColorValue(h: hue, s: saturation * (1 - Double($0) * 0.22), v: brightness + (1 - brightness) * Double($0) * 0.22, a: alpha) }
        let shades = (1...4).map { ColorValue(h: hue, s: saturation, v: brightness * (1 - Double($0) * 0.22), a: alpha) }
        return [
            Harmony(id: "Complementare", colors: turn(180)),
            Harmony(id: "Analoghi", colors: turn(-30, 30)),
            Harmony(id: "Triade", colors: turn(120, 240)),
            Harmony(id: "Complementari divisi", colors: turn(150, 210)),
            Harmony(id: "Tetrade", colors: turn(90, 180, 270)),
            Harmony(id: "Tinte e ombre", colors: tints.reversed() + [color] + shades),
        ]
    }

    // MARK: Data

    struct Row: Identifiable {
        var id: String { label }
        let label: String
        let value: String
    }

    var rows: [Row] {
        let c = color
        func n(_ x: Double, _ digits: Int = 0) -> String { x.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US"))) }
        func pct(_ x: Double) -> String { n(x * 100, 0) + "%" }
        func deg(_ h: Double?) -> String { h.map { n($0, 0) + "°" } ?? "—" }
        let (r, g, b) = c.rgb255
        let hsb = c.hsb, hsl = c.hsl, hwb = c.hwb, cmyk = c.cmyk, lab = c.lab, lch = c.lch, ok = c.oklab, okl = c.oklch, xyz = c.xyz
        let p3 = c.displayP3
        let alphaCSS = c.a < 1 ? " / \(n(c.a, 2))" : ""
        let onWhite = c.contrast(with: .white), onBlack = c.contrast(with: .black)
        func wcag(_ ratio: Double) -> String { ratio >= 7 ? "AAA" : ratio >= 4.5 ? "AA" : ratio >= 3 ? "AA testo grande" : "insufficiente" }
        let name = c.nearestName
        var rows = [
            Row(label: "HEX", value: c.a < 1 ? c.hexWithAlpha : c.hex),
            Row(label: "RGB", value: "\(r), \(g), \(b)"),
            Row(label: "RGB %", value: "\(pct(c.r)), \(pct(c.g)), \(pct(c.b))"),
            Row(label: "HSB", value: "\(deg(hsb.h)), \(pct(hsb.s)), \(pct(hsb.v))"),
            Row(label: "HSL", value: "\(deg(hsl.h)), \(pct(hsl.s)), \(pct(hsl.l))"),
            Row(label: "HWB", value: "\(deg(hwb.h)), \(pct(hwb.w)), \(pct(hwb.b))"),
            Row(label: "CMYK", value: "\(pct(cmyk.c)), \(pct(cmyk.m)), \(pct(cmyk.y)), \(pct(cmyk.k))"),
            Row(label: "Lab (D50)", value: "\(n(lab.l, 1)), \(n(lab.a, 1)), \(n(lab.b, 1))"),
            Row(label: "LCH", value: "\(n(lch.l, 1)), \(n(lch.c, 1)), \(n(lch.h, 0))°"),
            Row(label: "OKLab", value: "\(n(ok.l, 3)), \(n(ok.a, 3)), \(n(ok.b, 3))"),
            Row(label: "OKLCH", value: "\(n(okl.l, 3)), \(n(okl.c, 3)), \(n(okl.h, 0))°"),
            Row(label: "XYZ (D65)", value: "\(n(xyz.x * 100, 2)), \(n(xyz.y * 100, 2)), \(n(xyz.z * 100, 2))"),
            Row(label: "Display P3", value: "\(n(p3.0, 4)), \(n(p3.1, 4)), \(n(p3.2, 4))"),
            Row(label: "Opacità", value: pct(c.a)),
            Row(label: "Luminanza", value: n(c.luminance * 100, 1) + "%"),
            Row(label: "Contrasto su bianco", value: "\(n(onWhite, 2)):1 · \(wcag(onWhite))"),
            Row(label: "Contrasto su nero", value: "\(n(onBlack, 2)):1 · \(wcag(onBlack))"),
            Row(label: "Nome più vicino", value: name.distance < 0.5 ? name.name : "\(name.name) (ΔE \(n(name.distance, 1)))"),
        ]
        if let kelvin = c.temperature { rows.append(Row(label: "Temperatura", value: "≈ \(kelvin) K")) }
        rows += [
            Row(label: "CSS", value: "rgb(\(r) \(g) \(b)\(alphaCSS))"),
            Row(label: "CSS P3", value: "color(display-p3 \(n(p3.0, 4)) \(n(p3.1, 4)) \(n(p3.2, 4))\(alphaCSS))"),
            Row(label: "CSS OKLCH", value: "oklch(\(n(okl.l * 100, 1))% \(n(okl.c, 3)) \(n(okl.h, 1))\(alphaCSS))"),
            Row(label: "SwiftUI", value: "Color(red: \(n(c.r, 3)), green: \(n(c.g, 3)), blue: \(n(c.b, 3))\(c.a < 1 ? ", opacity: \(n(c.a, 2))" : ""))"),
            Row(label: "NSColor", value: "NSColor(srgbRed: \(n(c.r, 3)), green: \(n(c.g, 3)), blue: \(n(c.b, 3)), alpha: \(n(c.a, 2)))"),
            Row(label: "UIColor", value: "UIColor(red: \(n(c.r, 3)), green: \(n(c.g, 3)), blue: \(n(c.b, 3)), alpha: \(n(c.a, 2)))"),
        ]
        return rows
    }
}

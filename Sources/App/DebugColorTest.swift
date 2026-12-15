#if DEBUG
import Foundation

/// Debug-only check of the colour maths against reference values: `ToolKit --selftest-colors`.
@MainActor
enum DebugColorTest {
    static func runIfRequested() {
        guard CommandLine.arguments.contains("--selftest-colors") else { return }
        var failures = 0, checks = 0
        func check(_ ok: Bool, _ text: String) {
            checks += 1
            if !ok { failures += 1 }
            print((ok ? "OK   " : "FAIL ") + text)
        }
        func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

        let red = ColorValue(text: "#FF0000")!
        check(red.hex == "#FF0000" && red.rgb255 == (255, 0, 0), "HEX e RGB")
        check(near(red.hsl.h!, 0, 0.01) && near(red.hsl.s, 1, 1e-9) && near(red.hsl.l, 0.5, 1e-9), "HSL rosso = 0°, 100%, 50%")
        check(red.cmyk == (0, 1, 1, 0), "CMYK rosso = 0, 100, 100, 0")
        let lab = red.lab
        check(near(lab.l, 54.29, 0.05) && near(lab.a, 80.81, 0.1) && near(lab.b, 69.89, 0.1), "Lab D50 rosso ≈ 54.29 80.81 69.89 (CSS): \(lab)")
        let ok = red.oklch
        check(near(ok.l, 0.6280, 0.001) && near(ok.c, 0.2577, 0.001) && near(ok.h, 29.23, 0.1), "OKLCH rosso ≈ 0.628 0.258 29.2: \(ok)")
        check(near(red.luminance, 0.2126, 1e-4) && near(red.contrast(with: .white), 3.998, 0.01), "luminanza WCAG e contrasto 4:1 su bianco")
        let p3 = red.displayP3
        check(near(p3.0, 0.9175, 0.002) && near(p3.1, 0.2003, 0.002) && near(p3.2, 0.1386, 0.002), "Display P3 rosso ≈ 0.9175 0.2003 0.1386: \(p3)")
        check(near(ColorValue.white.contrast(with: .black), 21, 1e-9), "contrasto bianco/nero 21:1")
        check(abs((ColorValue.white.temperature ?? 0) - 6504) < 20, "temperatura del bianco sRGB ≈ 6504 K: \(ColorValue.white.temperature ?? 0)")
        check(ColorValue(text: "6495ed")!.nearestName.name == "cornflowerblue", "nome più vicino")
        check(ColorValue(text: "#abc")!.hex == "#AABBCC" && ColorValue(text: "#11223380")!.a == 128.0 / 255, "HEX corto e con alfa")
        check(ColorValue(text: "rgba(10, 20, 30, 0.5)").map { $0.rgb255 == (10, 20, 30) && $0.a == 0.5 } == true, "testo rgba()")
        check(ColorValue(text: "#GG0000") == nil && ColorValue(text: "#12345") == nil, "testo non valido rifiutato")

        var worst = 0.0
        for i in 0..<5000 {
            let c = ColorValue(r: Double(i % 17) / 16, g: Double(i * 7 % 23) / 22, b: Double(i * 13 % 29) / 28)
            let hsb = c.hsb, hsl = c.hsl, k = c.cmyk
            for back in [ColorValue(h: hsb.h ?? 0, s: hsb.s, v: hsb.v), ColorValue(h: hsl.h ?? 0, s: hsl.s, l: hsl.l), ColorValue(c: k.c, m: k.m, y: k.y, k: k.k)] {
                worst = max(worst, abs(back.r - c.r), abs(back.g - c.g), abs(back.b - c.b))
            }
        }
        check(worst < 1e-9, "andata e ritorno HSB, HSL, CMYK su 5000 colori (errore max \(worst))")
        let model = ColorPickerViewModel()
        model.set(ColorValue(text: "#336699")!, remember: false)
        model.brightness = 0
        model.brightness = 0.6
        check(model.color.hex == "#336699", "la tinta sopravvive al nero")
        check(model.rows.count >= 24, "\(model.rows.count) dati mostrati")
        print("== \(checks - failures)/\(checks) OK")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif

#if DEBUG
import AppKit
import PDFKit

/// Debug-only check of the vectoriser on a drawn sample: `ToolKit --selftest-vector <folder> [image]`.
@MainActor
enum DebugVectorTest {
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--selftest-vector"), arguments.count > flag + 1 else { return }
        let folder = URL(filePath: arguments[flag + 1], directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var failures = 0, checks = 0
        func check(_ ok: Bool, _ text: String) {
            checks += 1
            if !ok { failures += 1 }
            print((ok ? "OK   " : "FAIL ") + text)
        }
        /// Mean difference per channel (0...255) over a white background.
        func difference(_ a: CGImage, _ b: CGImage) -> Double {
            func bytes(_ image: CGImage) -> [UInt8] {
                var data = [UInt8](repeating: 0, count: 400 * 300 * 4)
                data.withUnsafeMutableBytes { raw in
                    let c = CGContext(data: raw.baseAddress, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 1600,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
                    c.draw(image, in: CGRect(x: 0, y: 0, width: 400, height: 300))
                }
                return data
            }
            let x = bytes(a), y = bytes(b)
            return zip(x, y).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(x.count)
        }

        do {
            let opaque = try sample(folder.appending(path: "logo.png"), background: true)
            let clear = try sample(folder.appending(path: "logo-trasparente.png"), background: false)
            let image = Vectorizer.readImage(opaque, maxPixel: 400)!.image

            let logo = try Vectorizer.vectorize(opaque, options: .preset(.logo))
            check(Set(logo.layers.map(\.hex)) == ["#FFFFFF", "#E61A26", "#1A4DD9", "#FFCC00"], "colori esatti: \(logo.layers.map(\.hex))")
            check(logo.shapeCount == 4, "una forma per zona: \(logo.shapeCount)")
            check(logo.width == 400 && logo.height == 300, "dimensioni originali")
            check(difference(image, logo.render(maxPixel: 400)!) < 1, "uguale all'originale (differenza media \(difference(image, logo.render(maxPixel: 400)!)) su 255)")
            let triangle = logo.layers.first { $0.hex == "#FFCC00" }!.shapes[0]
            let lines = triangle.filter { if case .line = $0 { return true }; return false }.count
            check(lines == 3 && triangle.count == 5, "il triangolo ha 3 lati dritti")

            let alpha = try Vectorizer.vectorize(clear, options: .preset(.logo))
            check(!alpha.layers.contains { $0.hex == "#FFFFFF" }, "la trasparenza resta trasparente")
            var options = VectorizerOptions.preset(.logo)
            options.removeBackground = true
            check(try !Vectorizer.vectorize(opaque, options: options).layers.contains { $0.hex == "#FFFFFF" }, "«Togli lo sfondo» elimina il bianco")
            let mono = try Vectorizer.vectorize(opaque, options: .preset(.blackAndWhite))
            check(Set(mono.layers.map(\.hex)) == ["#000000", "#FFFFFF"], "bianco e nero: \(mono.layers.map(\.hex))")
            check(try Vectorizer.vectorize(opaque, options: .preset(.logo)).svg() == logo.svg(), "stesso risultato a ogni esecuzione")

            for format in VectorDrawing.Format.allCases {
                let url = folder.appending(path: "logo." + format.rawValue)
                try logo.data(as: format).write(to: url)
                switch format {
                case .svg:
                    let parsed = try XMLDocument(contentsOf: url)
                    check(try parsed.nodes(forXPath: "//*[local-name()='path']").count == logo.shapeCount, "SVG valido, con tutte le forme")
                    let drawn = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    check(drawn.map { difference(image, $0) < 1.5 } == true, "SVG disegnato da macOS uguale all'originale")
                case .pdf:
                    let page = PDFDocument(url: url)?.page(at: 0)
                    let drawn = page?.thumbnail(of: CGSize(width: 400, height: 300), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
                    check(drawn.map { difference(image, $0) < 1.5 } == true, "PDF disegnato da macOS uguale all'originale")
                case .eps:
                    let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                    check(text.hasPrefix("%!PS-Adobe-3.0 EPSF-3.0") && text.components(separatedBy: "\nf\n").count - 1 == logo.shapeCount, "EPS con tutte le forme")
                }
            }
            do {
                _ = try Vectorizer.vectorize(folder.appending(path: "logo.svg"), options: .preset(.logo))
                check(false, "file non immagine rifiutato")
            } catch { check(error is VectorizerError, "file non immagine rifiutato: \(error.localizedDescription)") }

            if arguments.count > flag + 2 {
                let url = URL(filePath: arguments[flag + 2])
                for style in VectorizerOptions.Style.allCases {
                    let start = Date()
                    let drawing = try Vectorizer.vectorize(url, options: .preset(style))
                    let svg = drawing.svg()
                    try svg.write(to: folder.appending(path: "immagine-\(style.rawValue).svg"))
                    check((try? XMLDocument(data: svg)) != nil, "\(style.title): \(drawing.layers.count) colori, \(drawing.shapeCount) forme, \(svg.count / 1024) KB, \(String(format: "%.1f", -start.timeIntervalSinceNow)) s")
                }
            }
        } catch { check(false, "errore: \(error)") }
        print("== \(checks - failures)/\(checks) OK")
        exit(failures == 0 ? 0 : 1)
    }

    private static func sample(_ url: URL, background: Bool) throws -> URL {
        let c = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if background { c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 400, height: 300)) }
        c.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.15, alpha: 1))
        c.fillEllipse(in: CGRect(x: 30, y: 100, width: 160, height: 160))
        c.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.85, alpha: 1))
        c.fill(CGRect(x: 120, y: 130, width: 120, height: 90))
        c.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1))
        c.move(to: CGPoint(x: 300, y: 270)); c.addLine(to: CGPoint(x: 380, y: 120)); c.addLine(to: CGPoint(x: 250, y: 140)); c.closePath()
        c.fillPath()
        guard let data = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:]) else { throw VectorizerError.exportFailed }
        try data.write(to: url)
        return url
    }
}
#endif

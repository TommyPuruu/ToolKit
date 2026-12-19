import CoreGraphics
import Foundation

/// Result of a vectorisation: flat-coloured shapes made of lines and cubic Béziers, in pixels of the source image.
struct VectorDrawing: Sendable {
    enum Segment: Sendable {
        case move(CGPoint), line(CGPoint), curve(CGPoint, CGPoint, CGPoint), close
    }

    struct Layer: Sendable {
        let red: UInt8, green: UInt8, blue: UInt8
        var shapes: [[Segment]]
        var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    }

    let width: Double, height: Double
    /// Drawn in order: the largest areas first.
    let layers: [Layer]
    /// Thin outline in the fill colour: it hides the hairlines that renderers leave between touching shapes.
    let seam: Double

    var shapeCount: Int { layers.reduce(0) { $0 + $1.shapes.count } }
    var nodeCount: Int {
        layers.reduce(0) { $0 + $1.shapes.reduce(0) { $0 + $1.reduce(0) { if case .close = $1 { return $0 }; return $0 + 1 } } }
    }

    // MARK: Export

    enum Format: String, CaseIterable, Identifiable, Sendable {
        case svg, pdf, eps
        var id: String { rawValue }
        var title: String { rawValue.uppercased() }
    }

    func data(as format: Format) throws -> Data {
        switch format {
        case .svg: return svg()
        case .pdf: return try pdf()
        case .eps: return eps()
        }
    }

    func svg() -> Data {
        var out = Data()
        func add(_ text: String) { out.append(contentsOf: text.utf8) }
        let w = Self.number(width), h = Self.number(height)
        add("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(w)\" height=\"\(h)\" viewBox=\"0 0 \(w) \(h)\" fill-rule=\"evenodd\">\n")
        for layer in layers {
            let stroke = seam > 0 ? " stroke=\"\(layer.hex)\" stroke-width=\"\(Self.number(seam))\" stroke-linejoin=\"round\"" : ""
            add("<g fill=\"\(layer.hex)\"\(stroke)>\n")
            for shape in layer.shapes {
                var d = ""
                for segment in shape {
                    switch segment {
                    case .move(let p): d += "M" + Self.pair(p)
                    case .line(let p): d += "L" + Self.pair(p)
                    case .curve(let a, let b, let p): d += "C" + Self.pair(a) + " " + Self.pair(b) + " " + Self.pair(p)
                    case .close: d += "Z"
                    }
                }
                add("<path d=\"\(d)\"/>\n")
            }
            add("</g>\n")
        }
        add("</svg>\n")
        return out
    }

    func pdf() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw VectorizerError.exportFailed
        }
        context.beginPDFPage(nil)
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        draw(in: context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func eps() -> Data {
        var out = Data()
        func add(_ text: String) { out.append(contentsOf: text.utf8) }
        func pt(_ p: CGPoint) -> String { Self.number(p.x) + " " + Self.number(height - p.y) }
        add("%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 \(Int(width.rounded(.up))) \(Int(height.rounded(.up)))\n")
        add("%%HiResBoundingBox: 0 0 \(Self.number(width)) \(Self.number(height))\n%%LanguageLevel: 2\n%%EndComments\n")
        add("gsave\n/m {moveto} bind def /l {lineto} bind def /c {curveto} bind def /h {closepath} bind def\n")
        add(seam > 0 ? "/f {gsave eofill grestore stroke} bind def\n1 setlinejoin \(Self.number(seam)) setlinewidth\n" : "/f {eofill} bind def\n")
        for layer in layers {
            func unit(_ v: UInt8) -> String { String(format: "%.4f", Double(v) / 255) }
            add("\(unit(layer.red)) \(unit(layer.green)) \(unit(layer.blue)) setrgbcolor\n")
            for shape in layer.shapes {
                add("newpath\n")
                for segment in shape {
                    switch segment {
                    case .move(let p): add(pt(p) + " m\n")
                    case .line(let p): add(pt(p) + " l\n")
                    case .curve(let a, let b, let p): add("\(pt(a)) \(pt(b)) \(pt(p)) c\n")
                    case .close: add("h\n")
                    }
                }
                add("f\n")
            }
        }
        add("grestore\nshowpage\n%%EOF\n")
        return out
    }

    // MARK: Drawing

    static func cgPath(_ shape: [Segment]) -> CGPath {
        let path = CGMutablePath()
        for segment in shape {
            switch segment {
            case .move(let p): path.move(to: p)
            case .line(let p): path.addLine(to: p)
            case .curve(let a, let b, let p): path.addCurve(to: p, control1: a, control2: b)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    /// Draws with a top-left origin: the caller flips the context.
    func draw(in context: CGContext, outlines: Double? = nil) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        context.setLineJoin(.round)
        context.setLineWidth(outlines ?? seam)
        for layer in layers {
            let color = CGColor(colorSpace: space, components: [CGFloat(layer.red) / 255, CGFloat(layer.green) / 255, CGFloat(layer.blue) / 255, 1])!
            context.setFillColor(color)
            context.setStrokeColor(outlines == nil ? color : CGColor(srgbRed: 0.04, green: 0.45, blue: 1, alpha: 1))
            for shape in layer.shapes {
                context.addPath(Self.cgPath(shape))
                if outlines != nil {
                    context.strokePath()
                } else {
                    context.drawPath(using: seam > 0 ? .eoFillStroke : .eoFill)
                }
            }
        }
    }

    /// Bitmap preview. With `outlines` only the contours are drawn.
    func render(maxPixel: Double, outlines: Bool = false) -> CGImage? {
        let scale = maxPixel / max(width, height)
        let w = max(1, Int((width * scale).rounded())), h = max(1, Int((height * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(w) / width, y: -CGFloat(h) / height)
        draw(in: context, outlines: outlines ? 2.5 / scale : nil)
        return context.makeImage()
    }

    // MARK: Number formatting

    /// At most two decimals, no trailing zeros. Much faster than `String(format:)` on tens of thousands of nodes.
    static func number(_ value: Double) -> String {
        let scaled = Int((value * 100).rounded()), magnitude = abs(scaled)
        var text = (scaled < 0 ? "-" : "") + String(magnitude / 100)
        let cents = magnitude % 100
        if cents != 0 {
            text += "." + String(cents / 10)
            if cents % 10 != 0 { text += String(cents % 10) }
        }
        return text
    }

    private static func pair(_ p: CGPoint) -> String { number(p.x) + " " + number(p.y) }
}

enum VectorizerError: LocalizedError {
    case unreadable, empty, exportFailed
    var errorDescription: String? {
        switch self {
        case .unreadable: return "Immagine non leggibile. Prova con JPEG, PNG, HEIC, TIFF, WebP o RAW."
        case .empty: return "Nessuna forma trovata: aumenta il dettaglio o disattiva «Togli lo sfondo»."
        case .exportFailed: return "Impossibile creare il file vettoriale."
        }
    }
}

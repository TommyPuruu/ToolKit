import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Archives in the converter: extraction to a folder and re-packing between formats.
struct ArchiveConverter: ConverterEngineProtocol {
    let id = "native.archive"
    let displayName = "libarchive + hdiutil (sistema)"

    private static let creatable: [String: ArchiveFormat] = [
        "zip": .zip, "7z": .sevenZip, "tar": .tar, "tar.gz": .tarGz, "tar.bz2": .tarBz2, "tar.xz": .tarXz,
        "iso": .iso, "iso-udf": .udf, "gma": .gma, "dmg": .dmg,
    ]

    func outputs(for input: FileFormat) -> [String] {
        guard input.category == .archive || ["cbr", "cb7", "livp"].contains(input.id) else { return [] }
        return ["folder"] + ["zip", "7z", "tar", "tar.gz", "tar.bz2", "tar.xz", "iso", "iso-udf", "gma"]
    }

    func missingTool(for input: FileFormat, output: FileFormat) -> LocalTool? {
        ["alz", "egg"].contains(input.id) && !LocalTool.unar.isAvailable ? .unar : nil
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let extracted: URL
        let scratch: URL?
        if job.output.id == "folder" {
            extracted = FileSystemPaths.uniqueURL(for: job.destinationFolder.appending(path: job.input.baseName, directoryHint: .isDirectory))
            scratch = nil
        } else {
            let dir = try FileSystemPaths.makeScratchDirectory("repack")
            scratch = dir
            extracted = dir.appending(path: job.input.baseName, directoryHint: .isDirectory)
        }
        defer { if let scratch { FileSystemPaths.cleanupScratch(scratch) } }
        try await ArchiveEngine.extract(job.input, to: extracted)
        guard job.output.id != "folder" else { return [extracted] }
        guard let format = Self.creatable[job.output.id] else { throw ConversionError.unsupported(job.output.name) }
        let items = DirectorySizer.children(of: extracted, includeHidden: false)
        let url = job.outputURL(extension: format.fileExtension)
        return [try await ArchiveEngine.create(items.isEmpty ? [extracted] : items, format: format, destination: url)]
    }
}

/// Small native codecs: SVG ⇄ SVGZ, TTF/OTF ⇄ WOFF, G-code and Gerber rendering, ASCII DXF rendering.
struct SpecialtyNativeConverter: ConverterEngineProtocol {
    let id = "native.specialty"
    let displayName = "Codec specialistici (nativo)"

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "svg": return ["svgz"]
        case "svgz": return ["svg"]
        case "ttf", "otf": return ["woff"]
        case "woff": return ["ttf", "otf"]
        case "gcode": return ["png", "gcode-iso", "svg", "pdf"]
        case "gerber": return ["svg", "png", "pdf"]
        case "dxf": return ["svg", "png", "pdf"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let url = job.outputURL()
        switch (job.inputFormat.id, job.output.id) {
        case ("svg", "svgz"):
            try Zlib.deflate(Data(contentsOf: job.input), format: .gzip).write(to: url)
        case ("svgz", "svg"):
            try Zlib.inflate(Data(contentsOf: job.input), format: .gzip).write(to: url)
        case ("ttf", "woff"), ("otf", "woff"):
            try WOFFCodec.encode(Data(contentsOf: job.input)).write(to: url)
        case ("woff", _):
            let font = try WOFFCodec.decode(Data(contentsOf: job.input))
            let flavor = font.uint32BE(at: 0)
            let isCFF = flavor == 0x4F54_544F
            let finalURL = job.outputURL(extension: isCFF ? "otf" : "ttf")
            try font.write(to: finalURL)
            return [finalURL]
        case ("gcode", _):
            let paths = try GCodeParser.parse(TextDecoding.string(from: job.input))
            try VectorPlot.write(paths, to: url, format: job.output.id, isometric: job.output.id == "gcode-iso", size: job.options.maxPixelSize ?? 1600)
        case ("gerber", _):
            let paths = try GerberParser.parse(TextDecoding.string(from: job.input))
            try VectorPlot.write(paths, to: url, format: job.output.id, isometric: false, size: job.options.maxPixelSize ?? 2000)
        case ("dxf", _):
            let paths = try DXFParser.parse(TextDecoding.string(from: job.input))
            try VectorPlot.write(paths, to: url, format: job.output.id, isometric: false, size: job.options.maxPixelSize ?? 2000)
        default:
            throw ConversionError.unsupported(job.output.name)
        }
        return [url]
    }
}

// MARK: - WOFF 1.0

enum WOFFCodec {
    static func encode(_ font: Data) throws -> Data {
        let numTables = Int(font.uint16BE(at: 4))
        guard numTables > 0, font.count >= 12 + numTables * 16 else { throw ConversionError.failed("Font non valido") }
        struct Table { let tag: UInt32; let checksum: UInt32; let original: Data; let stored: Data }
        var tables: [Table] = []
        for i in 0..<numTables {
            let record = 12 + i * 16
            let tag = font.uint32BE(at: record), checksum = font.uint32BE(at: record + 4)
            let offset = Int(font.uint32BE(at: record + 8)), length = Int(font.uint32BE(at: record + 12))
            guard offset + length <= font.count else { throw ConversionError.failed("Tabella font fuori dai limiti") }
            let original = font.subdata(in: offset..<offset + length)
            let compressed = try Zlib.deflate(original, format: .zlib)
            tables.append(Table(tag: tag, checksum: checksum, original: original, stored: compressed.count < original.count ? compressed : original))
        }
        var header = Data()
        var body = Data()
        let dataStart = 44 + numTables * 20
        var directory = Data()
        var totalSfnt = 12 + numTables * 16
        for table in tables {
            directory.appendBE(table.tag)
            directory.appendBE(UInt32(dataStart + body.count))
            directory.appendBE(UInt32(table.stored.count))
            directory.appendBE(UInt32(table.original.count))
            directory.appendBE(table.checksum)
            body.append(table.stored)
            while body.count % 4 != 0 { body.append(0) }
            totalSfnt += (table.original.count + 3) & ~3
        }
        header.append(contentsOf: Array("wOFF".utf8))
        header.appendBE(font.uint32BE(at: 0))
        header.appendBE(UInt32(dataStart + body.count))
        header.append(contentsOf: [UInt8(numTables >> 8), UInt8(numTables & 0xFF), 0, 0])
        header.appendBE(UInt32(totalSfnt))
        header.append(contentsOf: [0, 1, 0, 0])            // version 1.0
        header.append(Data(count: 20))                     // no metadata / private block
        return header + directory + body
    }

    static func decode(_ woff: Data) throws -> Data {
        guard String(decoding: woff.prefix(4), as: UTF8.self) == "wOFF" else {
            if String(decoding: woff.prefix(4), as: UTF8.self) == "wOF2" { throw ConversionError.toolMissing(.fonttools) }
            throw ConversionError.failed("WOFF non valido")
        }
        let flavor = woff.uint32BE(at: 4)
        let numTables = Int(woff.uint16BE(at: 12))
        var entries: [(UInt32, Data, UInt32)] = []
        for i in 0..<numTables {
            let record = 44 + i * 20
            let tag = woff.uint32BE(at: record), offset = Int(woff.uint32BE(at: record + 4))
            let compLength = Int(woff.uint32BE(at: record + 8)), origLength = Int(woff.uint32BE(at: record + 12))
            let checksum = woff.uint32BE(at: record + 16)
            let stored = woff.subdata(in: offset..<offset + compLength)
            entries.append((tag, compLength < origLength ? try Zlib.inflate(stored, format: .zlib, expectedSize: origLength) : stored, checksum))
        }
        var searchRange = 1, selector = 0
        while searchRange * 2 <= numTables { searchRange *= 2; selector += 1 }
        var font = Data()
        font.appendBE(flavor)
        font.append(contentsOf: [UInt8(numTables >> 8), UInt8(numTables & 0xFF)])
        let sr = searchRange * 16
        font.append(contentsOf: [UInt8(sr >> 8), UInt8(sr & 0xFF), UInt8(selector >> 8), UInt8(selector & 0xFF)])
        let rangeShift = numTables * 16 - sr
        font.append(contentsOf: [UInt8(rangeShift >> 8 & 0xFF), UInt8(rangeShift & 0xFF)])
        var offset = 12 + numTables * 16
        var tableData = Data()
        for (tag, data, checksum) in entries {
            font.appendBE(tag); font.appendBE(checksum); font.appendBE(UInt32(offset)); font.appendBE(UInt32(data.count))
            tableData.append(data)
            while tableData.count % 4 != 0 { tableData.append(0) }
            offset = 12 + numTables * 16 + tableData.count
        }
        return font + tableData
    }
}

// MARK: - 2D/3D toolpaths

struct PlotPath: Sendable {
    var points: [SIMD3<Double>]
    var isTravel: Bool = false
    var width: Double = 0
    var filled = false
}

enum GCodeParser {
    static func parse(_ text: String) throws -> [PlotPath] {
        var paths: [PlotPath] = []
        var position = SIMD3<Double>(0, 0, 0)
        var absolute = true
        var inches = false
        var current = PlotPath(points: [position])
        // 3D-printer files mark extrusion with E; there, G1 without E is a travel move.
        let usesExtrusion = text.range(of: #"\bE[-+]?\d"#, options: .regularExpression) != nil
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.components(separatedBy: ";").first?.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression).uppercased() ?? ""
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var words: [Character: Double] = [:]
            for match in line.matches(of: /([A-Z])\s*([-+]?\d*\.?\d+)/) {
                if let letter = match.1.first, let value = Double(match.2) { words[letter] = value }
            }
            if let g = words["G"] {
                switch Int(g) {
                case 90: absolute = true
                case 91: absolute = false
                case 20: inches = true
                case 21: inches = false
                case 0, 1, 2, 3:
                    let scale = inches ? 25.4 : 1
                    var target = position
                    if let x = words["X"] { target.x = absolute ? x * scale : position.x + x * scale }
                    if let y = words["Y"] { target.y = absolute ? y * scale : position.y + y * scale }
                    if let z = words["Z"] { target.z = absolute ? z * scale : position.z + z * scale }
                    let travel = Int(g) == 0 || (usesExtrusion && words["E"] == nil)
                    if travel != current.isTravel {
                        if current.points.count > 1 { paths.append(current) }
                        current = PlotPath(points: [position], isTravel: travel)
                    }
                    current.points.append(target)
                    position = target
                default: break
                }
            }
        }
        if current.points.count > 1 { paths.append(current) }
        guard !paths.isEmpty else { throw ConversionError.failed("Nessun movimento G0/G1 trovato") }
        return paths
    }
}

/// RS-274X subset: circular/rectangular apertures, D01 draw, D02 move, D03 flash, regions G36/G37.
enum GerberParser {
    static func parse(_ text: String) throws -> [PlotPath] {
        var apertures: [Int: Double] = [:]
        var current: Double = 0.1
        var scale = 1.0
        var divisor = 1_000_000.0
        var position = SIMD3<Double>(0, 0, 0)
        var paths: [PlotPath] = []
        var region: PlotPath?
        let blocks = text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").components(separatedBy: "*")
        for block in blocks {
            let b = block.replacingOccurrences(of: "%", with: "")
            if b.hasPrefix("MOIN") { scale = 25.4 } else if b.hasPrefix("MOMM") { scale = 1 }
            if let m = b.firstMatch(of: /^FS[LT][AI]X(\d)(\d)Y\d\d/) { divisor = pow(10, Double(m.2) ?? 6) }
            if let m = b.firstMatch(of: /^ADD(\d+)([CROP]),([\d.]+)/) { apertures[Int(m.1) ?? 0] = (Double(m.3) ?? 0.1) * scale; continue }
            if b == "G36" { region = PlotPath(points: [], filled: true); continue }
            if b == "G37" { if let r = region, r.points.count > 2 { paths.append(r) }; region = nil; continue }
            if let m = b.firstMatch(of: /^(?:G54)?D(\d+)$/), let code = Int(m.1), code >= 10 { current = apertures[code] ?? current; continue }
            guard b.contains("X") || b.contains("Y") || b.hasSuffix("D01") || b.hasSuffix("D02") || b.hasSuffix("D03") else { continue }
            var target = position
            if let m = b.firstMatch(of: /X([-+]?\d+)/) { target.x = (Double(m.1) ?? 0) / divisor * scale }
            if let m = b.firstMatch(of: /Y([-+]?\d+)/) { target.y = (Double(m.1) ?? 0) / divisor * scale }
            if b.hasSuffix("D01") {
                if region != nil {
                    if region!.points.isEmpty { region!.points.append(position) }
                    region!.points.append(target)
                } else {
                    paths.append(PlotPath(points: [position, target], width: current))
                }
            } else if b.hasSuffix("D03") {
                paths.append(PlotPath(points: [target, target], width: current))
            }
            position = target
        }
        guard !paths.isEmpty else { throw ConversionError.failed("Nessuna traccia Gerber riconosciuta") }
        return paths
    }
}

/// ASCII DXF entities: LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC.
enum DXFParser {
    static func parse(_ text: String) throws -> [PlotPath] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var pairs: [(Int, String)] = []
        var i = 0
        while i + 1 < lines.count { if let code = Int(lines[i]) { pairs.append((code, lines[i + 1])) }; i += 2 }
        var paths: [PlotPath] = []
        var index = 0
        func entity() -> (String, [(Int, String)]) {
            let type = pairs[index].1
            var body: [(Int, String)] = []
            index += 1
            while index < pairs.count, pairs[index].0 != 0 { body.append(pairs[index]); index += 1 }
            return (type, body)
        }
        func value(_ body: [(Int, String)], _ code: Int) -> Double { Double(body.first { $0.0 == code }?.1 ?? "") ?? 0 }
        var polyline: PlotPath?
        while index < pairs.count {
            guard pairs[index].0 == 0 else { index += 1; continue }
            let (type, body) = entity()
            switch type {
            case "LINE":
                paths.append(PlotPath(points: [SIMD3(value(body, 10), value(body, 20), 0), SIMD3(value(body, 11), value(body, 21), 0)]))
            case "LWPOLYLINE":
                let xs = body.filter { $0.0 == 10 }.compactMap { Double($0.1) }, ys = body.filter { $0.0 == 20 }.compactMap { Double($0.1) }
                var points = zip(xs, ys).map { SIMD3($0, $1, 0) }
                if (Int(body.first { $0.0 == 70 }?.1 ?? "0") ?? 0) & 1 == 1, let first = points.first { points.append(first) }
                paths.append(PlotPath(points: points))
            case "POLYLINE": polyline = PlotPath(points: [])
            case "VERTEX": polyline?.points.append(SIMD3(value(body, 10), value(body, 20), 0))
            case "SEQEND": if let p = polyline { paths.append(p) }; polyline = nil
            case "CIRCLE", "ARC":
                let c = SIMD3(value(body, 10), value(body, 20), 0), r = value(body, 40)
                let start = type == "ARC" ? value(body, 50) : 0
                var end = type == "ARC" ? value(body, 51) : 360
                if end < start { end += 360 }
                let steps = max(12, Int((end - start) / 5))
                paths.append(PlotPath(points: (0...steps).map { s in
                    let a = (start + (end - start) * Double(s) / Double(steps)) * .pi / 180
                    return c + SIMD3(r * cos(a), r * sin(a), 0)
                }))
            default: break
            }
        }
        guard !paths.isEmpty else { throw ConversionError.failed("Nessuna entità DXF supportata (LINE, POLYLINE, CIRCLE, ARC)") }
        return paths
    }
}

/// Renders plot paths as SVG, PDF or PNG, top view or isometric.
enum VectorPlot {
    static func project(_ p: SIMD3<Double>, isometric: Bool) -> CGPoint {
        guard isometric else { return CGPoint(x: p.x, y: p.y) }
        let angle = Double.pi / 6
        return CGPoint(x: (p.x - p.y) * cos(angle), y: (p.x + p.y) * sin(angle) + p.z)
    }

    static func write(_ paths: [PlotPath], to url: URL, format: String, isometric: Bool, size: Int) throws {
        let projected = paths.map { $0.points.map { project($0, isometric: isometric) } }
        let all = projected.flatMap { $0 }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return }
        let width = max(maxX - minX, 1e-6), height = max(maxY - minY, 1e-6)
        let scale = Double(size) * 0.92 / max(width, height)
        let canvas = CGSize(width: width * scale / 0.92, height: height * scale / 0.92)
        let margin = CGPoint(x: (canvas.width - width * scale) / 2, y: (canvas.height - height * scale) / 2)
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: margin.x + (p.x - minX) * scale, y: margin.y + (p.y - minY) * scale) }

        if format == "svg" {
            var svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(canvas.width))\" height=\"\(Int(canvas.height))\" viewBox=\"0 0 \(Int(canvas.width)) \(Int(canvas.height))\"><g transform=\"translate(0,\(Int(canvas.height))) scale(1,-1)\" fill=\"none\" stroke-linecap=\"round\" stroke-linejoin=\"round\">"
            for (path, points) in zip(paths, projected) {
                let d = points.enumerated().map { ($0.offset == 0 ? "M" : "L") + String(format: "%.2f %.2f", map($0.element).x, map($0.element).y) }.joined(separator: " ")
                let stroke = path.isTravel ? "#9aa0a6\" stroke-dasharray=\"4 4" : "#0a84ff"
                let w = path.width > 0 ? path.width * scale : 1.2
                svg += path.filled ? "<path d=\"\(d) Z\" fill=\"#0a84ff\" stroke=\"none\"/>" : "<path d=\"\(d)\" stroke=\"\(stroke)\" stroke-width=\"\(String(format: "%.2f", w))\"/>"
            }
            try (svg + "</g></svg>").write(to: url, atomically: true, encoding: .utf8)
            return
        }

        func draw(_ ctx: CGContext) {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: canvas))
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            for (path, points) in zip(paths, projected) where points.count > 1 {
                ctx.beginPath()
                ctx.move(to: map(points[0]))
                for p in points.dropFirst() { ctx.addLine(to: map(p)) }
                if path.filled {
                    ctx.closePath(); ctx.setFillColor(CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)); ctx.fillPath()
                } else {
                    ctx.setStrokeColor(path.isTravel ? CGColor(gray: 0.6, alpha: 0.6) : CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1))
                    ctx.setLineDash(phase: 0, lengths: path.isTravel ? [4, 4] : [])
                    ctx.setLineWidth(path.width > 0 ? max(path.width * scale, 0.5) : 1.2)
                    ctx.strokePath()
                }
            }
        }
        if format == "pdf" {
            var box = CGRect(origin: .zero, size: canvas)
            guard let consumer = CGDataConsumer(url: url as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
            return
        }
        guard let ctx = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        draw(ctx)
        guard let image = ctx.makeImage() else { return }
        try NativePDFConverter.encode(image, type: .png, quality: 1).write(to: url)
    }
}

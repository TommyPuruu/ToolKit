import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decodes both files with ImageIO and compares the raw decoded samples of every frame.
enum PixelComparator {
    /// Decodes both files once and compares every frame strip by strip. Memory stays bounded
    /// (two small strip buffers) instead of two full 16-bit copies of a 48 MP photo.
    static func assertIdentical(_ a: URL, _ b: URL) throws {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let sa = CGImageSourceCreateWithURL(a as CFURL, nil),
              let sb = CGImageSourceCreateWithURL(b as CFURL, nil) else {
            throw OptimizationError.verificationFailed("immagine non leggibile")
        }
        let frames = CGImageSourceGetCount(sa)
        guard frames == CGImageSourceGetCount(sb), frames > 0 else { throw OptimizationError.verificationFailed("numero di fotogrammi diverso") }
        for index in 0..<frames {
            try autoreleasepool {
                guard let ia = CGImageSourceCreateImageAtIndex(sa, index, options),
                      let ib = CGImageSourceCreateImageAtIndex(sb, index, options) else {
                    throw OptimizationError.verificationFailed("fotogramma \(index) non decodificabile")
                }
                guard ia.width == ib.width, ia.height == ib.height else { throw OptimizationError.verificationFailed("dimensioni diverse") }
                guard try stripsEqual(ia, ib) else { throw OptimizationError.verificationFailed("pixel diversi nel fotogramma \(index)") }
            }
        }
    }

    /// Both images are rendered with identical settings into the same normalized format
    /// (8-bit, or 16-bit for deep images) in the first image's colour space.
    private static func stripsEqual(_ a: CGImage, _ b: CGImage) throws -> Bool {
        let deep = max(a.bitsPerComponent, b.bitsPerComponent) > 8
        let bpc = deep ? 16 : 8
        let bytesPerPixel = deep ? 8 : 4
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let space = a.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let stripHeight = 256
        let bytesPerRow = a.width * bytesPerPixel
        var bufferA = [UInt8](repeating: 0, count: bytesPerRow * stripHeight)
        var bufferB = bufferA
        var top = 0
        while top < a.height {
            let rows = min(stripHeight, a.height - top)
            func render(_ image: CGImage, into buffer: inout [UInt8]) -> Bool {
                buffer.withUnsafeMutableBytes { raw in
                    guard let ctx = CGContext(data: raw.baseAddress, width: image.width, height: rows, bitsPerComponent: bpc,
                                              bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo) else { return false }
                    ctx.interpolationQuality = .none
                    ctx.clear(CGRect(x: 0, y: 0, width: image.width, height: rows))
                    // Shift so that rows [top, top + rows) of the image land in this strip.
                    ctx.draw(image, in: CGRect(x: 0, y: rows + top - image.height, width: image.width, height: image.height))
                    return true
                }
            }
            guard render(a, into: &bufferA), render(b, into: &bufferB) else {
                throw OptimizationError.verificationFailed("contesto grafico non disponibile")
            }
            let length = bytesPerRow * rows
            let equal = bufferA.withUnsafeBytes { pa in bufferB.withUnsafeBytes { pb in memcmp(pa.baseAddress, pb.baseAddress, length) == 0 } }
            if !equal { return false }
            top += rows
        }
        return true
    }
}

/// Copies an image container without re-encoding pixels while removing selected metadata.
enum ImageIOMetadataStripper {
    static func copy(_ input: URL, to output: URL, excludeGPS: Bool, excludeXMP: Bool) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, type, CGImageSourceGetCount(source), nil) else {
            throw OptimizationError.notApplicable("Contenitore non scrivibile")
        }
        var options: [CFString: Any] = [kCGImageDestinationMergeMetadata: false]
        if excludeGPS { options[kCGImageMetadataShouldExcludeGPS] = true }
        if excludeXMP { options[kCGImageMetadataShouldExcludeXMP] = true }
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            options[kCGImageDestinationMetadata] = metadata
        }
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            throw OptimizationError.notApplicable(error?.takeRetainedValue().localizedDescription ?? "Copia senza ricodifica non supportata")
        }
    }
}

// MARK: - JPEG

/// Removes redundant segments without touching the entropy-coded scan, then (if `jpegtran`
/// is installed) rebuilds optimal Huffman tables. Both steps are mathematically lossless.
struct JPEGLosslessStrategy: LosslessStrategy {
    let name = "JPEG lossless"

    func canHandle(_ url: URL, type: UTType) -> Bool { type.conforms(to: .jpeg) }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        var notes: [String] = []
        var working = try Data(contentsOf: input)
        if options.stripNonEssentialMetadata {
            let stripped = try Self.stripSegments(working)
            if stripped.count < working.count { notes.append("metadati superflui rimossi"); working = stripped }
        }
        try working.write(to: output)

        if let jpegtran = LocalTool.jpegtran.url {
            let tmp = output.deletingLastPathComponent().appending(path: "huff-" + output.lastPathComponent)
            let result = try await ProcessRunner.run(jpegtran, arguments: ["-copy", "all", "-optimize", "-outfile", tmp.path(percentEncoded: false), output.path(percentEncoded: false)])
            if result.succeeded, tmp.logicalFileSize > 0, tmp.logicalFileSize < output.logicalFileSize {
                _ = try FileManager.default.replaceItemAt(output, withItemAt: tmp)
                notes.append("tabelle Huffman ottimizzate")
            } else {
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        if options.stripEXIFAndGPS {
            let tmp = output.deletingLastPathComponent().appending(path: "gps-" + output.lastPathComponent)
            try ImageIOMetadataStripper.copy(output, to: tmp, excludeGPS: true, excludeXMP: true)
            _ = try FileManager.default.replaceItemAt(output, withItemAt: tmp)
            notes.append("posizione GPS rimossa")
        }
        if notes.isEmpty { throw OptimizationError.notApplicable("Nessun intervento lossless possibile") }
        return notes.joined(separator: ", ")
    }

    func verify(original: URL, optimized: URL) async throws {
        try PixelComparator.assertIdentical(original, optimized)
    }

    /// Drops COM, Ducky (APP12) and plain XMP packets. Keeps EXIF (orientation), ICC, Adobe
    /// colour transform (APP14), IPTC (APP13) and any XMP describing gain maps, depth or motion photos.
    static func stripSegments(_ data: Data) throws -> Data {
        guard data.count > 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 else {
            throw OptimizationError.notApplicable("JPEG non valido")
        }
        var output = Data([0xFF, 0xD8])
        var position = 2
        let preserveXMPMarkers = ["GCamera", "MotionPhoto", "MicroVideo", "hdrgm", "GContainer", "GDepth", "GImage", "apdi", "HDRGainMap"]
        while position + 4 <= data.count {
            guard data[data.startIndex + position] == 0xFF else { throw OptimizationError.notApplicable("Struttura JPEG inattesa") }
            let marker = data[data.startIndex + position + 1]
            if marker == 0xFF { position += 1; continue }
            if marker == 0xDA {   // Start of scan: copy the rest verbatim (scans, EOI, trailing MPF images)
                output.append(data.subdata(in: data.startIndex + position ..< data.endIndex))
                return output
            }
            let length = Int(data.uint16BE(at: position + 2))
            let end = position + 2 + length
            guard length >= 2, end <= data.count else { throw OptimizationError.notApplicable("Segmento JPEG troncato") }
            let segment = data.subdata(in: data.startIndex + position ..< data.startIndex + end)
            var drop = false
            switch marker {
            case 0xFE, 0xEC: drop = true                       // COM, APP12 "Ducky"
            case 0xE1:
                let payload = segment.dropFirst(4)
                if payload.starts(with: Data("http://ns.adobe.com/xap/1.0/".utf8)) {
                    let text = String(decoding: payload.prefix(65_536), as: UTF8.self)
                    drop = !preserveXMPMarkers.contains { text.contains($0) }
                }
            default: break
            }
            if !drop { output.append(segment) }
            position = end
        }
        throw OptimizationError.notApplicable("JPEG senza dati immagine")
    }
}

// MARK: - PNG

/// oxipng-style recompression: unfilter, try several filter strategies and zlib settings at level 9,
/// keep only rendering-relevant chunks. Pixel data is byte-identical after decoding.
struct PNGLosslessStrategy: LosslessStrategy {
    let name = "PNG lossless"

    private static let essential: Set<String> = ["IHDR", "PLTE", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "sBIT", "pHYs",
                                                 "bKGD", "hIST", "sPLT", "cICP", "mDCV", "cLLI", "eXIf", "IEND"]

    func canHandle(_ url: URL, type: UTType) -> Bool { type.conforms(to: .png) }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        let data = try Data(contentsOf: input)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > 8, Array(data.prefix(8)) == signature else { throw OptimizationError.notApplicable("PNG non valido") }

        struct Chunk { let type: String; let body: Data }
        var chunks: [Chunk] = []
        var position = 8
        while position + 12 <= data.count {
            let length = Int(data.uint32BE(at: position))
            guard position + 12 + length <= data.count else { throw OptimizationError.notApplicable("Chunk PNG troncato") }
            let type = String(decoding: data.subdata(in: data.startIndex + position + 4 ..< data.startIndex + position + 8), as: UTF8.self)
            chunks.append(Chunk(type: type, body: data.subdata(in: data.startIndex + position + 8 ..< data.startIndex + position + 8 + length)))
            position += 12 + length
            if type == "IEND" { break }
        }
        let types = Set(chunks.map(\.type))
        if types.contains("acTL") || types.contains("CgBI") { throw OptimizationError.notApplicable("PNG animato o ottimizzato per iOS: lasciato intatto") }
        guard let ihdr = chunks.first(where: { $0.type == "IHDR" })?.body, ihdr.count == 13 else { throw OptimizationError.notApplicable("IHDR mancante") }

        let width = Int(ihdr.uint32BE(at: 0)), height = Int(ihdr.uint32BE(at: 4))
        let bitDepth = Int(ihdr[ihdr.startIndex + 8]), colorType = Int(ihdr[ihdr.startIndex + 9])
        let interlaced = ihdr[ihdr.startIndex + 12] != 0
        let channels = [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][colorType] ?? 0
        guard channels > 0, width > 0, height > 0 else { throw OptimizationError.notApplicable("Formato PNG sconosciuto") }
        let bitsPerPixel = channels * bitDepth
        let bpp = max(1, bitsPerPixel / 8)
        let rowBytes = (width * bitsPerPixel + 7) / 8

        let compressed = chunks.filter { $0.type == "IDAT" }.reduce(into: Data()) { $0.append($1.body) }
        let filtered = try Zlib.inflate(compressed, format: .zlib, expectedSize: (rowBytes + 1) * height)

        var candidates: [Data] = [filtered]
        if !interlaced, filtered.count == (rowBytes + 1) * height {
            let raw = try Self.unfilter(filtered, rowBytes: rowBytes, height: height, bpp: bpp)
            candidates.append(Self.filterAll(raw, rowBytes: rowBytes, height: height, bpp: bpp, fixed: 0))
            if bitDepth >= 8 && colorType != 3 {
                candidates.append(Self.filterAdaptive(raw, rowBytes: rowBytes, height: height, bpp: bpp))
            }
        }
        try Task.checkCancellation()
        var best = compressed
        for candidate in candidates {
            for strategy in [Z_DEFAULT_STRATEGY_VALUE, Z_FILTERED_VALUE] {
                let deflated = try Zlib.deflate(candidate, format: .zlib, level: 9, strategy: strategy)
                if deflated.count < best.count { best = deflated }
            }
        }

        var out = Data(signature)
        var wroteIDAT = false
        var droppedMetadata = false
        func writeChunk(_ type: String, _ body: Data) {
            out.appendBE(UInt32(body.count))
            let typeData = Data(type.utf8)
            out.append(typeData)
            out.append(body)
            out.appendBE(Zlib.crc32(body, seed: Zlib.crc32(typeData)))
        }
        for chunk in chunks {
            if chunk.type == "IDAT" {
                if !wroteIDAT { writeChunk("IDAT", best); wroteIDAT = true }
                continue
            }
            let isAncillary = chunk.type.first?.isLowercase ?? false
            if options.stripNonEssentialMetadata && isAncillary && !Self.essential.contains(chunk.type) {
                droppedMetadata = true
                continue
            }
            writeChunk(chunk.type, chunk.body)
        }
        try out.write(to: output)
        var notes = ["ricompressione deflate massima"]
        if droppedMetadata { notes.append("chunk di testo rimossi") }
        return notes.joined(separator: ", ")
    }

    func verify(original: URL, optimized: URL) async throws {
        try PixelComparator.assertIdentical(original, optimized)
    }

    // zlib constants as plain Int32 to keep the import local to Zlib.swift.
    private var Z_DEFAULT_STRATEGY_VALUE: Int32 { 0 }
    private var Z_FILTERED_VALUE: Int32 { 1 }

    static func unfilter(_ data: Data, rowBytes: Int, height: Int, bpp: Int) throws -> [UInt8] {
        let src = [UInt8](data)
        var raw = [UInt8](repeating: 0, count: rowBytes * height)
        for y in 0..<height {
            let filter = src[y * (rowBytes + 1)]
            let inBase = y * (rowBytes + 1) + 1
            let outBase = y * rowBytes
            for x in 0..<rowBytes {
                let value = src[inBase + x]
                let a = x >= bpp ? Int(raw[outBase + x - bpp]) : 0
                let b = y > 0 ? Int(raw[outBase - rowBytes + x]) : 0
                let c = (x >= bpp && y > 0) ? Int(raw[outBase - rowBytes + x - bpp]) : 0
                let predictor: Int
                switch filter {
                case 0: predictor = 0
                case 1: predictor = a
                case 2: predictor = b
                case 3: predictor = (a + b) / 2
                case 4: predictor = paeth(a, b, c)
                default: throw OptimizationError.notApplicable("Filtro PNG non valido")
                }
                raw[outBase + x] = UInt8(truncatingIfNeeded: Int(value) + predictor)
            }
        }
        return raw
    }

    static func filterRow(_ raw: [UInt8], y: Int, rowBytes: Int, bpp: Int, filter: Int, into out: inout [UInt8]) {
        let base = y * rowBytes
        for x in 0..<rowBytes {
            let value = Int(raw[base + x])
            let a = x >= bpp ? Int(raw[base + x - bpp]) : 0
            let b = y > 0 ? Int(raw[base - rowBytes + x]) : 0
            let c = (x >= bpp && y > 0) ? Int(raw[base - rowBytes + x - bpp]) : 0
            let predictor: Int
            switch filter {
            case 1: predictor = a
            case 2: predictor = b
            case 3: predictor = (a + b) / 2
            case 4: predictor = paeth(a, b, c)
            default: predictor = 0
            }
            out.append(UInt8(truncatingIfNeeded: value - predictor))
        }
    }

    static func filterAll(_ raw: [UInt8], rowBytes: Int, height: Int, bpp: Int, fixed: Int) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity((rowBytes + 1) * height)
        for y in 0..<height {
            out.append(UInt8(fixed))
            filterRow(raw, y: y, rowBytes: rowBytes, bpp: bpp, filter: fixed, into: &out)
        }
        return Data(out)
    }

    /// libpng heuristic: per row, the filter with the minimum sum of absolute signed residuals.
    static func filterAdaptive(_ raw: [UInt8], rowBytes: Int, height: Int, bpp: Int) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity((rowBytes + 1) * height)
        var scratch: [UInt8] = []
        scratch.reserveCapacity(rowBytes)
        for y in 0..<height {
            var bestFilter = 0, bestScore = Int.max
            var bestRow: [UInt8] = []
            for filter in 0...4 {
                scratch.removeAll(keepingCapacity: true)
                filterRow(raw, y: y, rowBytes: rowBytes, bpp: bpp, filter: filter, into: &scratch)
                var score = 0
                for byte in scratch { score += byte < 128 ? Int(byte) : 256 - Int(byte) }
                if score < bestScore { bestScore = score; bestFilter = filter; bestRow = scratch }
            }
            out.append(UInt8(bestFilter))
            out.append(contentsOf: bestRow)
        }
        return Data(out)
    }

    @inline(__always) static func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }
}

// MARK: - TIFF / HEIC

/// TIFF: re-encodes uncompressed/PackBits pages with LZW (lossless). HEIC/HEIF: container copy
/// without re-encoding, only when the user asked to drop XMP/GPS.
struct ImageIOContainerStrategy: LosslessStrategy {
    let name = "ImageIO lossless"

    func canHandle(_ url: URL, type: UTType) -> Bool {
        type.conforms(to: .tiff) || type.conforms(to: .heic) || type.conforms(to: .heif)
    }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        guard let type = input.contentType else { throw OptimizationError.notApplicable("Tipo sconosciuto") }
        if type.conforms(to: .tiff) {
            guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else { throw OptimizationError.notApplicable("TIFF illeggibile") }
            let count = CGImageSourceGetCount(source)
            guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.tiff.identifier as CFString, count, nil) else {
                throw OptimizationError.notApplicable("TIFF non scrivibile")
            }
            for index in 0..<count {
                var properties = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]) ?? [:]
                var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                tiff[kCGImagePropertyTIFFCompression] = 5   // LZW
                properties[kCGImagePropertyTIFFDictionary] = tiff
                CGImageDestinationAddImageFromSource(destination, source, index, properties as CFDictionary)
            }
            guard CGImageDestinationFinalize(destination) else { throw OptimizationError.notApplicable("Scrittura TIFF fallita") }
            return "compressione LZW senza perdita"
        }
        guard options.stripNonEssentialMetadata || options.stripEXIFAndGPS else {
            throw OptimizationError.notApplicable("HEIC è già compresso: nessun metadato da rimuovere")
        }
        try ImageIOMetadataStripper.copy(input, to: output, excludeGPS: options.stripEXIFAndGPS, excludeXMP: options.stripNonEssentialMetadata)
        return "metadati XMP\(options.stripEXIFAndGPS ? "/GPS" : "") rimossi senza ricodifica"
    }

    func verify(original: URL, optimized: URL) async throws {
        try PixelComparator.assertIdentical(original, optimized)
    }
}

// MARK: - SVG

/// Removes comments, editor metadata (Inkscape/Sodipodi/Illustrator) and inter-tag whitespace.
struct SVGMinifyStrategy: LosslessStrategy {
    let name = "SVG minify"

    func canHandle(_ url: URL, type: UTType) -> Bool { type.conforms(to: .svg) || url.pathExtension.lowercased() == "svg" }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        let text = try String(contentsOf: input, encoding: .utf8)
        try Self.minify(text).write(to: output, atomically: true, encoding: .utf8)
        return "markup minimizzato"
    }

    static func minify(_ source: String) -> String {
        var s = source
        func replace(_ pattern: String, _ template: String = "") {
            s = s.replacingOccurrences(of: pattern, with: template, options: [.regularExpression])
        }
        replace(#"<!--(?!\[)[\s\S]*?-->"#)
        replace(#"<metadata[\s\S]*?</metadata>"#)
        replace(#"<sodipodi:namedview[\s\S]*?(/>|</sodipodi:namedview>)"#)
        replace(#"\s(inkscape|sodipodi):[\w-]+="[^"]*""#)
        replace(#"\sxmlns:(inkscape|sodipodi)="[^"]*""#)
        replace(#"\sdata-name="[^"]*""#)
        let hasTextLayout = s.contains("<text") || s.contains("xml:space") || s.contains("<pre") || s.contains("<foreignObject")
        if !hasTextLayout {
            replace(#">\s+<"#, "><")
        }
        replace(#"[ \t]+\n"#, "\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func verify(original: URL, optimized: URL) async throws {
        func census(_ url: URL) throws -> [String: Int] {
            guard let parser = XMLParser(contentsOf: url) else { throw OptimizationError.verificationFailed("SVG non leggibile") }
            let delegate = ElementCensus()
            parser.delegate = delegate
            guard parser.parse() else { throw OptimizationError.verificationFailed("XML non valido") }
            return delegate.counts
        }
        guard try census(original) == census(optimized) else {
            throw OptimizationError.verificationFailed("elementi grafici diversi")
        }
    }
}

/// Counts drawing elements; metadata/editor-only nodes are ignored.
final class ElementCensus: NSObject, XMLParserDelegate {
    private static let ignored: Set<String> = ["metadata", "sodipodi:namedview", "title", "desc"]
    private var ignoreDepth = 0
    private(set) var counts: [String: Int] = [:]

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if ignoreDepth > 0 || Self.ignored.contains(elementName) || elementName.hasPrefix("rdf:") || elementName.hasPrefix("inkscape:") {
            ignoreDepth += 1
            return
        }
        counts[elementName, default: 0] += 1
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if ignoreDepth > 0 { ignoreDepth -= 1 }
    }
}

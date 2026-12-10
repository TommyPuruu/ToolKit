import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// PDFKit-based conversion out of PDF, plus the merge/split/compress toolkit.
struct NativePDFConverter: ConverterEngineProtocol {
    let id = "native.pdf"
    let displayName = "PDFKit (nativo)"

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "pdf": return ["txt", "rtf", "docx", "odt", "html", "md", "png", "jpg", "tiff", "heic", "cbz", "pptx", "xlsx", "csv", "epub"]
        case "cbz": return ["pdf"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        if job.inputFormat.id == "cbz" { return [try Self.cbzToPDF(job)] }
        guard let document = PDFDocument(url: job.input) else { throw ConversionError.failed("PDF non leggibile") }
        if document.isLocked { throw ConversionError.failed("Il PDF è protetto da password") }
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }

        switch job.output.id {
        case "txt":
            let url = job.outputURL()
            try (document.string ?? "").write(to: url, atomically: true, encoding: .utf8)
            return [url]
        case "md":
            let url = job.outputURL()
            let text = pages.enumerated().map { "## Pagina \($0.offset + 1)\n\n" + ($0.element.string ?? "") }.joined(separator: "\n\n")
            try text.write(to: url, atomically: true, encoding: .utf8)
            return [url]
        case "rtf", "docx", "odt", "html":
            let url = job.outputURL()
            let combined = NSMutableAttributedString()
            for (index, page) in pages.enumerated() {
                if let text = page.attributedString { combined.append(text) }
                if index < pages.count - 1 { combined.append(NSAttributedString(string: "\u{0C}")) }   // page break
            }
            try NativeDocumentConverter.writeFile(combined, to: url, format: job.output.id)
            return [url]
        case "png", "jpg", "tiff", "heic":
            return try Self.rasterize(pages, job: job)
        case "cbz":
            let url = job.outputURL()
            var zip = ZipWriter()
            for (index, page) in pages.enumerated() {
                try zip.add(name: String(format: "%04d.jpg", index + 1), data: Self.encode(Self.render(page, dpi: job.options.rasterDPI), type: .jpeg, quality: job.options.quality), level: nil)
            }
            try zip.finish().write(to: url, options: .atomic)
            return [url]
        case "pptx":
            let url = job.outputURL()
            let box = pages.first?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 16, height: 9)
            let slides = try pages.map { try Self.encode(Self.render($0, dpi: max(job.options.rasterDPI, 150)), type: .jpeg, quality: 0.9) }
            try OfficeWriters.pptx(slides: slides, aspect: box.width / max(box.height, 1), to: url)
            return [url]
        case "xlsx", "csv":
            let url = job.outputURL()
            let sheets = pages.enumerated().map { (name: "Pagina \($0.offset + 1)", rows: Self.tableRows(from: $0.element)) }
            if job.output.id == "xlsx" {
                try OfficeWriters.xlsx(sheets: sheets, to: url)
            } else {
                try TableCodec.writeDelimited(sheets.flatMap(\.rows), separator: ",").write(to: url, atomically: true, encoding: .utf8)
            }
            return [url]
        case "epub":
            let url = job.outputURL()
            let chapters = pages.enumerated().map { index, page in
                OfficeWriters.EPUBChapter(title: "Pagina \(index + 1)",
                                          xhtmlBody: (page.string ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
                                            .map { "<p>\($0.xmlEscaped)</p>" }.joined())
            }
            let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? job.input.baseName
            let author = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
            try OfficeWriters.epub(title: title, author: author, language: "it", chapters: chapters, to: url)
            return [url]
        default:
            throw ConversionError.unsupported(job.output.name)
        }
    }

    /// Heuristic table extraction: one row per text line, columns split on tabs or runs of 2+ spaces.
    static func tableRows(from page: PDFPage) -> [[String]] {
        (page.string ?? "").components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.components(separatedBy: "\t").flatMap {
                $0.replacingOccurrences(of: #" {2,}"#, with: "\u{1F}", options: .regularExpression).components(separatedBy: "\u{1F}")
            }
        }
    }

    private static func rasterize(_ pages: [PDFPage], job: ConversionJob) throws -> [URL] {
        let type: UTType = ["png": .png, "jpg": .jpeg, "tiff": .tiff, "heic": .heic][job.output.id] ?? .png
        if job.output.id == "tiff" {   // multipage TIFF in one file
            let url = job.outputURL()
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, pages.count, nil) else {
                throw ConversionError.failed("TIFF non scrivibile")
            }
            for page in pages {
                CGImageDestinationAddImage(dest, try render(page, dpi: job.options.rasterDPI, gray: job.options.grayscale),
                                           [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
            }
            guard CGImageDestinationFinalize(dest) else { throw ConversionError.failed("TIFF non scrivibile") }
            return [url]
        }
        return try pages.enumerated().map { index, page in
            let url = job.outputURL(suffix: pages.count > 1 ? String(format: "-%03d", index + 1) : "")
            try encode(render(page, dpi: job.options.rasterDPI, gray: job.options.grayscale), type: type, quality: job.options.quality).write(to: url)
            return url
        }
    }

    static func render(_ page: PDFPage, dpi: Double, gray: Bool = false) throws -> CGImage {
        let box = page.bounds(for: .cropBox)
        let scale = dpi / 72
        let width = max(1, Int(box.width * scale)), height = max(1, Int(box.height * scale))
        let space = gray ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.failed("Rendering pagina non riuscito")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        guard let image = ctx.makeImage() else { throw ConversionError.failed("Rendering pagina non riuscito") }
        return image
    }

    static func encode(_ image: CGImage, type: UTType, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ConversionError.failed("Codifica immagine non riuscita")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConversionError.failed("Codifica immagine non riuscita") }
        return data as Data
    }

    private static func cbzToPDF(_ job: ConversionJob) throws -> URL {
        let zip = try ZipReader(url: job.input)
        let scratch = try FileSystemPaths.makeScratchDirectory("cbz")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let images = zip.entries.filter { ["jpg", "jpeg", "png", "webp", "gif", "heic"].contains(($0.name as NSString).pathExtension.lowercased()) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var files: [URL] = []
        for (index, entry) in images.enumerated() {
            let url = scratch.appending(path: "\(index).\((entry.name as NSString).pathExtension)")
            try zip.extract(entry).write(to: url)
            files.append(url)
        }
        let output = job.outputURL()
        try NativeImageConverter.writePDF(from: files, to: output, options: job.options)
        return output
    }
}

// MARK: - PDF toolkit: merge, split, compress

enum PDFToolkit {
    struct PageReference: Identifiable, Hashable, Sendable {
        let id = UUID()
        let source: URL
        let pageIndex: Int
    }

    enum SplitMode: Hashable, Sendable {
        case singlePages
        case everyN(Int)
        case equalParts(Int)
        case ranges(String)
    }

    enum CompressionLevel: String, CaseIterable, Identifiable, Sendable {
        case light, strong
        var id: String { rawValue }
        var title: String { self == .light ? "Ottimizzazione PDFKit (immagini per lo schermo)" : "Forte (Ghostscript /ebook)" }
    }

    /// Accepts PDFs and images; images become pages.
    static func pages(of url: URL) -> [PageReference] {
        if url.contentType?.conforms(to: .pdf) == true, let document = PDFDocument(url: url) {
            return (0..<document.pageCount).map { PageReference(source: url, pageIndex: $0) }
        }
        return [PageReference(source: url, pageIndex: 0)]
    }

    static func merge(_ references: [PageReference], to output: URL) throws {
        let result = PDFDocument()
        var cache: [URL: PDFDocument] = [:]
        for reference in references {
            let page: PDFPage?
            if reference.source.contentType?.conforms(to: .pdf) == true {
                let document = cache[reference.source] ?? PDFDocument(url: reference.source)
                cache[reference.source] = document
                page = document?.page(at: reference.pageIndex)?.copy() as? PDFPage
            } else if let image = NSImage(contentsOf: reference.source) {
                page = PDFPage(image: image)
            } else {
                page = nil
            }
            if let page { result.insert(page, at: result.pageCount) }
        }
        guard result.pageCount > 0, result.write(to: output) else { throw ConversionError.failed("Unione PDF non riuscita") }
    }

    static func split(_ input: URL, mode: SplitMode, into folder: URL) throws -> [URL] {
        guard let document = PDFDocument(url: input) else { throw ConversionError.failed("PDF non leggibile") }
        let count = document.pageCount
        var groups: [[Int]] = []
        switch mode {
        case .singlePages:
            groups = (0..<count).map { [$0] }
        case .everyN(let n):
            let size = max(1, n)
            groups = stride(from: 0, to: count, by: size).map { Array($0..<min($0 + size, count)) }
        case .equalParts(let parts):
            let k = max(1, min(parts, count))
            let size = Int((Double(count) / Double(k)).rounded(.up))
            groups = stride(from: 0, to: count, by: size).map { Array($0..<min($0 + size, count)) }
        case .ranges(let text):
            groups = try parseRanges(text, pageCount: count)
        }
        var outputs: [URL] = []
        for (index, group) in groups.enumerated() where !group.isEmpty {
            let part = PDFDocument()
            for pageIndex in group {
                if let page = document.page(at: pageIndex)?.copy() as? PDFPage { part.insert(page, at: part.pageCount) }
            }
            let label = group.count == 1 ? "p\(group[0] + 1)" : "p\(group.first! + 1)-\(group.last! + 1)"
            let url = FileSystemPaths.uniqueURL(for: folder.appending(path: "\(input.baseName) – \(String(format: "%02d", index + 1)) (\(label)).pdf"))
            guard part.write(to: url) else { throw ConversionError.failed("Scrittura parte \(index + 1) non riuscita") }
            outputs.append(url)
        }
        return outputs
    }

    /// "1-3, 5, 8-" → [[0,1,2],[4],[7…last]]
    static func parseRanges(_ text: String, pageCount: Int) throws -> [[Int]] {
        try text.split(separator: ",").map { token in
            let parts = token.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let first = Int(parts[0].isEmpty ? "1" : parts[0]) else { throw ConversionError.failed("Intervallo non valido: \(token)") }
            let last = parts.count > 1 ? (parts[1].isEmpty ? pageCount : (Int(parts[1]) ?? first)) : first
            let lo = max(1, min(first, last)), hi = min(pageCount, max(first, last))
            guard lo <= hi else { throw ConversionError.failed("Intervallo fuori dal documento: \(token)") }
            return Array((lo - 1)...(hi - 1))
        }
    }

    static func compress(_ input: URL, level: CompressionLevel, to output: URL) async throws {
        if level == .strong {
            guard let gs = LocalTool.gs.url else { throw ConversionError.toolMissing(.gs) }
            try await ProcessRunner.runChecked(gs, arguments: ["-sDEVICE=pdfwrite", "-dCompatibilityLevel=1.6", "-dPDFSETTINGS=/ebook",
                                                               "-dNOPAUSE", "-dQUIET", "-dBATCH", "-dSAFER",
                                                               "-sOutputFile=\(output.path(percentEncoded: false))", input.path(percentEncoded: false)])
            return
        }
        guard let document = PDFDocument(url: input) else { throw ConversionError.failed("PDF non leggibile") }
        let options: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
        guard document.write(to: output, withOptions: options) else { throw ConversionError.failed("Compressione non riuscita") }
    }
}

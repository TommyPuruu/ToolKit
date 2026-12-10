import AppKit
import CoreText
import Foundation

/// Rich-text documents through AppKit's document readers/writers (DOCX, DOC, ODT, RTF, HTML,
/// WebArchive), plus EML, iWork previews, Markdown, source code, Jupyter, OPML and Obsidian Canvas.
struct NativeDocumentConverter: ConverterEngineProtocol {
    let id = "native.document"
    let displayName = "AppKit Text System (nativo)"

    private static let richOutputs = ["pdf", "docx", "doc", "odt", "rtf", "html", "txt", "md", "epub", "kepub"]

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "docx", "doc", "odt", "rtf", "html", "webarchive", "eml", "wps": return Self.richOutputs + ["xlsx", "csv", "ods"]
        case "txt", "source": return ["txt", "pdf", "html", "docx", "rtf", "odt", "epub"]
        case "md": return ["html", "pdf", "docx", "rtf", "odt", "txt", "epub"]
        case "ipynb": return ["md", "html", "txt", "pdf", "docx"]
        case "opml": return ["md", "txt", "html"]
        case "canvas": return ["md"]
        case "pages", "numbers", "key": return ["pdf", "jpg", "png"]
        case "mhtml": return ["html", "txt", "pdf"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let url = job.outputURL()
        switch job.inputFormat.id {
        case "pages", "numbers", "key":
            try Self.iWorkPreview(job.input, to: url, output: job.output.id)
            return [url]
        case "canvas":
            try ObsidianCanvas.markdown(from: job.input).write(to: url, atomically: true, encoding: .utf8)
            return [url]
        case "opml":
            let markdown = try OPML.markdown(from: job.input)
            try await Self.emit(markdown: markdown, title: job.input.baseName, to: url, format: job.output.id)
            return [url]
        case "ipynb":
            let markdown = try Jupyter.markdown(from: job.input)
            try await Self.emit(markdown: markdown, title: job.input.baseName, to: url, format: job.output.id)
            return [url]
        case "md":
            let markdown = try TextDecoding.string(from: job.input)
            try await Self.emit(markdown: markdown, title: job.input.baseName, to: url, format: job.output.id)
            return [url]
        case "txt", "source":
            let text = try TextDecoding.string(from: job.input)
            if job.output.id == "txt" {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } else {
                // Named fonts (not the private system UI font) so Word, Pages and LibreOffice resolve them.
                let mono = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Menlo", size: 10) ?? NSFont.userFixedPitchFont(ofSize: 10)!])
                try await Self.write(mono, to: url, format: job.output.id, title: job.input.baseName)
            }
            return [url]
        case "mhtml":
            let html = try MHTML.html(from: job.input)
            let attributed = try await Self.attributed(fromHTML: Data(html.utf8))
            try await Self.write(attributed, to: url, format: job.output.id, title: job.input.baseName)
            return [url]
        default:
            let attributed = try await Self.read(job.input, format: job.inputFormat.id)
            if ["xlsx", "csv", "ods"].contains(job.output.id) {
                let html = try Self.htmlData(attributed)
                let tables = HTMLTables.extract(String(decoding: html, as: UTF8.self))
                guard !tables.isEmpty else { throw ConversionError.failed("Nessuna tabella trovata nel documento") }
                try TableCodec.write(tables.enumerated().map { (name: "Tabella \($0.offset + 1)", rows: $0.element) }, to: url, format: job.output.id)
            } else {
                try await Self.write(attributed, to: url, format: job.output.id, title: job.input.baseName)
            }
            return [url]
        }
    }

    // MARK: Reading

    static func read(_ url: URL, format: String) async throws -> NSAttributedString {
        if format == "eml" { return try EML.attributed(from: url) }
        if format == "html" || format == "webarchive" {
            return try await attributed(fromHTML: Data(contentsOf: url), isWebArchive: format == "webarchive")
        }
        let type: NSAttributedString.DocumentType
        switch format {
        case "docx": type = .officeOpenXML
        case "doc", "wps": type = .docFormat
        case "odt": type = .openDocument
        case "rtf": type = url.pathExtension.lowercased() == "rtfd" ? .rtfd : .rtf
        default: type = .plain
        }
        return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
    }

    /// HTML import uses WebKit internally and must run on the main thread.
    @MainActor
    static func attributed(fromHTML data: Data, isWebArchive: Bool = false) throws -> sending NSAttributedString {
        try NSAttributedString(data: data, options: [.documentType: isWebArchive ? NSAttributedString.DocumentType.webArchive : .html,
                                                     .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
    }

    // MARK: Writing

    static func write(_ text: NSAttributedString, to url: URL, format: String, title: String = "") async throws {
        switch format {
        case "pdf":
            try PaginatedPDFWriter.write(text, to: url)
        case "md":
            try MarkdownExporter.markdown(from: text).write(to: url, atomically: true, encoding: .utf8)
        case "epub", "kepub":
            let html = String(decoding: try htmlData(text), as: UTF8.self)
            let body = html.range(of: "<body[^>]*>", options: .regularExpression).flatMap { start in
                html.range(of: "</body>").map { String(html[start.upperBound..<$0.lowerBound]) }
            } ?? "<p>\(text.string.xmlEscaped)</p>"
            try OfficeWriters.epub(title: title, author: "", language: Locale.current.language.languageCode?.identifier ?? "it",
                                   chapters: [.init(title: title, xhtmlBody: XHTMLSanitizer.sanitize(body))], kobo: format == "kepub", to: url)
        default:
            try writeFile(text, to: url, format: format)
        }
    }

    static func writeFile(_ text: NSAttributedString, to url: URL, format: String) throws {
        let range = NSRange(location: 0, length: text.length)
        switch format {
        case "txt":
            try text.string.write(to: url, atomically: true, encoding: .utf8)
        case "pdf":
            try PaginatedPDFWriter.write(text, to: url)
        case "md":
            try MarkdownExporter.markdown(from: text).write(to: url, atomically: true, encoding: .utf8)
        default:
            let type: NSAttributedString.DocumentType = ["docx": .officeOpenXML, "doc": .docFormat, "odt": .openDocument,
                                                         "rtf": .rtf, "html": .html][format] ?? .rtf
            let data = try text.data(from: range, documentAttributes: [.documentType: type, .characterEncoding: String.Encoding.utf8.rawValue])
            try data.write(to: url, options: .atomic)
        }
    }

    static func htmlData(_ text: NSAttributedString) throws -> Data {
        try text.data(from: NSRange(location: 0, length: text.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue])
    }

    static func emit(markdown: String, title: String, to url: URL, format: String) async throws {
        switch format {
        case "md":
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        case "txt":
            try MarkdownRenderer.plainText(markdown).write(to: url, atomically: true, encoding: .utf8)
        case "html":
            try MarkdownRenderer.htmlDocument(markdown, title: title).write(to: url, atomically: true, encoding: .utf8)
        case "epub", "kepub":
            try OfficeWriters.epub(title: title, author: "", language: "it",
                                   chapters: [.init(title: title, xhtmlBody: XHTMLSanitizer.sanitize(MarkdownRenderer.html(markdown)))],
                                   kobo: format == "kepub", to: url)
        default:
            let attributed = try await attributed(fromHTML: Data(MarkdownRenderer.htmlDocument(markdown, title: title).utf8))
            try writeFile(attributed, to: url, format: format)
        }
    }

    /// Pages, Numbers and Keynote packages embed a full-resolution preview (or a PDF in older versions).
    static func iWorkPreview(_ input: URL, to output: URL, output format: String) throws {
        var previewData: Data?
        var isPDF = false
        if input.isDirectoryURL {
            for name in ["QuickLook/Preview.pdf", "preview.jpg", "QuickLook/Thumbnail.jpg"] {
                if let data = try? Data(contentsOf: input.appending(path: name)) { previewData = data; isPDF = name.hasSuffix(".pdf"); break }
            }
        } else {
            let zip = try ZipReader(url: input)
            for name in ["QuickLook/Preview.pdf", "preview.jpg", "QuickLook/Thumbnail.jpg", "preview-web.jpg"] {
                if let data = try zip.extract(named: name) { previewData = data; isPDF = name.hasSuffix(".pdf"); break }
            }
        }
        guard let data = previewData else { throw ConversionError.toolMissing(.soffice) }
        let scratch = try FileSystemPaths.makeScratchDirectory("iwork")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let preview = scratch.appending(path: isPDF ? "preview.pdf" : "preview.jpg")
        try data.write(to: preview)
        if format == "pdf" {
            if isPDF { try FileManager.default.copyItem(at: preview, to: output) }
            else { try NativeImageConverter.writePDF(from: [preview], to: output, options: ConversionOptions()) }
        } else {
            try NativeImageConverter.convertRaster(preview, to: output, format: FormatCatalog.format(format), options: ConversionOptions())
        }
    }
}

// MARK: - Paginated PDF via CoreText

enum PaginatedPDFWriter {
    static func write(_ text: NSAttributedString, to url: URL, pageSize: CGSize = CGSize(width: 595, height: 842), margin: CGFloat = 56) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ConversionError.failed("PDF non scrivibile")
        }
        // Text without colour attributes is drawn black, not in the current appearance colour.
        let printable = NSMutableAttributedString(attributedString: text)
        printable.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: printable.length)) { value, range, _ in
            if value == nil { printable.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        let framesetter = CTFramesetterCreateWithAttributedString(printable)
        var location = 0
        let total = printable.length
        repeat {
            var box = CGRect(origin: .zero, size: pageSize)
            ctx.beginPage(mediaBox: &box)
            let path = CGPath(rect: box.insetBy(dx: margin, dy: margin), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame)
            ctx.endPage()
            if visible.length == 0 { break }
            location += visible.length
        } while location < total
        ctx.closePDF()
    }
}

// MARK: - Encoding detection

enum TextDecoding {
    /// UTF-8/16 BOMs first, then Foundation's detector with Korean (CP949), Japanese, Chinese and Western fallbacks.
    static func string(from url: URL) throws -> String {
        try string(from: Data(contentsOf: url))
    }

    static func string(from data: Data) throws -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let s = String(data: data, encoding: .utf16) { return s }
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        var converted: NSString?
        let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        let suggested = [cp949, .shiftJIS, gb18030, big5, .windowsCP1252, .isoLatin1].map { NSNumber(value: $0.rawValue) }
        let detected = NSString.stringEncoding(for: data, encodingOptions: [.suggestedEncodingsKey: suggested, .useOnlySuggestedEncodingsKey: false],
                                               convertedString: &converted, usedLossyConversion: nil)
        if detected != 0, let converted { return converted as String }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        throw ConversionError.failed("Codifica del testo non riconosciuta")
    }
}

// MARK: - Markdown

enum MarkdownRenderer {
    /// CommonMark-style block renderer: headings, lists, quotes, fenced code, tables, rules, paragraphs.
    static func html(_ markdown: String) -> String {
        var out: [String] = []
        var paragraph: [String] = []
        var listStack: [String] = []
        var inCode = false
        var codeLines: [String] = []
        var tableRows: [[String]] = []

        func flushParagraph() {
            if !paragraph.isEmpty { out.append("<p>\(inline(paragraph.joined(separator: " ")))</p>"); paragraph = [] }
        }
        func closeLists() { while let tag = listStack.popLast() { out.append("</\(tag)>") } }
        func flushTable() {
            guard !tableRows.isEmpty else { return }
            var html = "<table><thead><tr>" + tableRows[0].map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
            for row in tableRows.dropFirst() { html += "<tr>" + row.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }
            out.append(html + "</tbody></table>")
            tableRows = []
        }

        for rawLine in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if inCode {
                    out.append("<pre><code>\(codeLines.joined(separator: "\n").xmlEscaped)</code></pre>")
                    codeLines = []; inCode = false
                } else { flushParagraph(); closeLists(); flushTable(); inCode = true }
                continue
            }
            if inCode { codeLines.append(line); continue }
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
                flushParagraph(); closeLists()
                let cells = trimmed.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.range(of: #"^:?-{2,}:?$"#, options: .regularExpression) != nil }) { tableRows.append(cells) }
                continue
            } else { flushTable() }
            if trimmed.isEmpty { flushParagraph(); closeLists(); continue }
            if let match = trimmed.range(of: #"^#{1,6} "#, options: .regularExpression) {
                flushParagraph(); closeLists()
                let level = trimmed[match].count - 1
                out.append("<h\(level)>\(inline(String(trimmed[match.upperBound...])))</h\(level)>")
                continue
            }
            if trimmed.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil {
                flushParagraph(); closeLists(); out.append("<hr/>"); continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph(); closeLists()
                out.append("<blockquote><p>\(inline(trimmed.drop { $0 == ">" || $0 == " " }.description))</p></blockquote>")
                continue
            }
            let unordered = trimmed.range(of: #"^[-*+] (\[[ xX]\] )?"#, options: .regularExpression)
            let ordered = trimmed.range(of: #"^\d+[.)] "#, options: .regularExpression)
            if let marker = unordered ?? ordered {
                flushParagraph()
                let tag = unordered != nil ? "ul" : "ol"
                if listStack.last != tag { closeLists(); out.append("<\(tag)>"); listStack.append(tag) }
                var item = String(trimmed[marker.upperBound...])
                let markerText = String(trimmed[marker])
                if markerText.contains("[x]") || markerText.contains("[X]") { item = "☑ " + item }
                else if markerText.contains("[ ]") { item = "☐ " + item }
                out.append("<li>\(inline(item))</li>")
                continue
            }
            closeLists()
            paragraph.append(trimmed)
        }
        if inCode { out.append("<pre><code>\(codeLines.joined(separator: "\n").xmlEscaped)</code></pre>") }
        flushParagraph(); closeLists(); flushTable()
        return out.joined(separator: "\n")
    }

    static func inline(_ text: String) -> String {
        var s = text.xmlEscaped
        func sub(_ pattern: String, _ template: String) {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        sub(#"`([^`]+)`"#, "<code>$1</code>")
        sub(#"!\[([^\]]*)\]\(([^)\s]+)[^)]*\)"#, "<img alt=\"$1\" src=\"$2\"/>")
        sub(#"\[([^\]]+)\]\(([^)\s]+)[^)]*\)"#, "<a href=\"$2\">$1</a>")
        sub(#"\*\*([^*]+)\*\*"#, "<strong>$1</strong>")
        sub(#"__([^_]+)__"#, "<strong>$1</strong>")
        sub(#"(?<![*\w])\*([^*]+)\*(?!\*)"#, "<em>$1</em>")
        sub(#"(?<![_\w])_([^_]+)_(?!\w)"#, "<em>$1</em>")
        sub(#"~~([^~]+)~~"#, "<del>$1</del>")
        return s
    }

    static func htmlDocument(_ markdown: String, title: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>\(title.xmlEscaped)</title>
        <style>body{font:15px -apple-system,Helvetica,sans-serif;line-height:1.5;max-width:46em;margin:2em auto;padding:0 1em;color:#1d1d1f}
        pre{background:#f5f5f7;padding:12px;border-radius:8px;overflow:auto}code{font-family:ui-monospace,Menlo,monospace}
        table{border-collapse:collapse}td,th{border:1px solid #d2d2d7;padding:4px 8px}blockquote{border-left:3px solid #d2d2d7;margin-left:0;padding-left:1em;color:#555}</style>
        </head><body>\(html(markdown))</body></html>
        """
    }

    static func plainText(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: #"(?m)^#{1,6} "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|__|~~|`"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
    }
}

/// Attributed string → Markdown (headings from font size, bold/italic, lists from bullets).
enum MarkdownExporter {
    static func markdown(from text: NSAttributedString) -> String {
        var lines: [String] = []
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { _, range, _, _ in
            guard range.length > 0 else { lines.append(""); return }
            var line = ""
            var maxSize: CGFloat = 0
            text.enumerateAttributes(in: range) { attributes, run, _ in
                var piece = string.substring(with: run)
                if let font = attributes[.font] as? NSFont {
                    maxSize = max(maxSize, font.pointSize)
                    let traits = font.fontDescriptor.symbolicTraits
                    let trimmed = piece.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        if traits.contains(.bold) && traits.contains(.italic) { piece = piece.replacingOccurrences(of: trimmed, with: "***\(trimmed)***") }
                        else if traits.contains(.bold) { piece = piece.replacingOccurrences(of: trimmed, with: "**\(trimmed)**") }
                        else if traits.contains(.italic) { piece = piece.replacingOccurrences(of: trimmed, with: "*\(trimmed)*") }
                    }
                }
                if let link = attributes[.link] {
                    let target = (link as? URL)?.absoluteString ?? "\(link)"
                    piece = "[\(piece)](\(target))"
                }
                line += piece
            }
            if line.hasPrefix("•\t") || line.hasPrefix("• ") { line = "- " + line.dropFirst(2) }
            if maxSize >= 22 { line = "# " + line.replacingOccurrences(of: "**", with: "") }
            else if maxSize >= 17 { line = "## " + line.replacingOccurrences(of: "**", with: "") }
            else if maxSize >= 14.5 { line = "### " + line.replacingOccurrences(of: "**", with: "") }
            lines.append(line)
            lines.append("")
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }
}

/// Makes AppKit's HTML export well-formed XHTML for EPUB.
enum XHTMLSanitizer {
    static func sanitize(_ html: String) -> String {
        var s = html
        for tag in ["br", "hr", "img", "meta", "link", "col", "input"] {
            s = s.replacingOccurrences(of: "<\(tag)([^>]*?)(?<!/)>", with: "<\(tag)$1/>", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "&nbsp;", with: "&#160;")
        return s
    }
}

// MARK: - EML / MHTML

enum EML {
    struct Message { var headers: [(String, String)]; var text: String; var html: String? }

    static func parse(_ data: Data) throws -> Message {
        let raw = try TextDecoding.string(from: data).replacingOccurrences(of: "\r\n", with: "\n")
        guard let split = raw.range(of: "\n\n") else { throw ConversionError.failed("E-mail non valida") }
        let headerBlock = raw[..<split.lowerBound].replacingOccurrences(of: #"\n[ \t]+"#, with: " ", options: .regularExpression)
        var headers: [(String, String)] = []
        for line in headerBlock.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers.append((String(line[..<colon]), decodeWords(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))))
        }
        let body = String(raw[split.upperBound...])
        let contentType = headers.first { $0.0.lowercased() == "content-type" }?.1 ?? "text/plain"
        var text = "", html: String?
        if let boundary = contentType.range(of: #"boundary="?([^";]+)"?"#, options: .regularExpression).map({ String(contentType[$0]) }) {
            let marker = "--" + boundary.replacingOccurrences(of: #"boundary="?"#, with: "", options: .regularExpression).replacingOccurrences(of: "\"", with: "")
            for part in body.components(separatedBy: marker) {
                guard let partSplit = part.range(of: "\n\n") else { continue }
                let partHeaders = part[..<partSplit.lowerBound].lowercased()
                let partBody = decodeTransfer(String(part[partSplit.upperBound...]), headers: partHeaders)
                if partHeaders.contains("text/html"), html == nil { html = partBody }
                else if partHeaders.contains("text/plain"), text.isEmpty { text = partBody }
                else if partHeaders.contains("multipart/"), let nested = try? parse(Data(part.utf8)) {
                    if text.isEmpty { text = nested.text }
                    if html == nil { html = nested.html }
                }
            }
        } else {
            let decoded = decodeTransfer(body, headers: headers.map { "\($0.0): \($0.1)" }.joined(separator: "\n").lowercased())
            if contentType.lowercased().contains("html") { html = decoded } else { text = decoded }
        }
        return Message(headers: headers, text: text, html: html)
    }

    static func attributed(from url: URL) throws -> NSAttributedString {
        let message = try parse(Data(contentsOf: url))
        let result = NSMutableAttributedString()
        for key in ["From", "To", "Cc", "Date", "Subject"] {
            if let value = message.headers.first(where: { $0.0.caseInsensitiveCompare(key) == .orderedSame })?.1 {
                result.append(NSAttributedString(string: "\(key): ", attributes: [.font: EML.font(bold: true)]))
                result.append(NSAttributedString(string: value + "\n", attributes: [.font: EML.font(bold: false)]))
            }
        }
        result.append(NSAttributedString(string: "\n"))
        let bodyText = message.text.isEmpty ? (message.html.map(HTMLTables.stripTags) ?? "") : message.text
        result.append(NSAttributedString(string: bodyText, attributes: [.font: font(bold: false)]))
        return result
    }

    static func font(bold: Bool) -> NSFont {
        NSFont(name: bold ? "HelveticaNeue-Bold" : "HelveticaNeue", size: 12) ?? NSFont.userFont(ofSize: 12)!
    }

    static func decodeTransfer(_ body: String, headers: String) -> String {
        if headers.contains("base64") {
            let compact = body.components(separatedBy: .whitespacesAndNewlines).joined()
            if let data = Data(base64Encoded: compact) { return (try? TextDecoding.string(from: data)) ?? "" }
        }
        if headers.contains("quoted-printable") { return quotedPrintable(body) }
        return body
    }

    static func quotedPrintable(_ s: String) -> String {
        var bytes: [UInt8] = []
        let chars = Array(s.replacingOccurrences(of: "=\n", with: "").utf8)
        var i = 0
        while i < chars.count {
            if chars[i] == UInt8(ascii: "="), i + 2 < chars.count, let v = UInt8(String(bytes: chars[i + 1...i + 2], encoding: .ascii) ?? "", radix: 16) {
                bytes.append(v); i += 3
            } else { bytes.append(chars[i]); i += 1 }
        }
        return (try? TextDecoding.string(from: Data(bytes))) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// RFC 2047 encoded words (=?utf-8?B?...?= / =?utf-8?Q?...?=).
    static func decodeWords(_ s: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#) else { return s }
        var result = s
        for match in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let whole = Range(match.range, in: s), let kind = Range(match.range(at: 2), in: s), let payload = Range(match.range(at: 3), in: s) else { continue }
            let text = String(s[payload])
            let decoded: String
            if s[kind].lowercased() == "b" {
                decoded = Data(base64Encoded: text).flatMap { try? TextDecoding.string(from: $0) } ?? text
            } else {
                decoded = quotedPrintable(text.replacingOccurrences(of: "_", with: " "))
            }
            result.replaceSubrange(whole, with: decoded)
        }
        return result
    }
}

enum MHTML {
    static func html(from url: URL) throws -> String {
        let message = try EML.parse(Data(contentsOf: url))
        if let html = message.html { return html }
        return "<pre>\(message.text.xmlEscaped)</pre>"
    }
}

// MARK: - Jupyter, OPML, Obsidian Canvas

enum Jupyter {
    static func markdown(from url: URL) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let cells = json["cells"] as? [[String: Any]] else { throw ConversionError.failed("Notebook non valido") }
        let language = ((json["metadata"] as? [String: Any])?["kernelspec"] as? [String: Any])?["language"] as? String ?? "python"
        return cells.map { cell -> String in
            let source = (cell["source"] as? [String])?.joined() ?? cell["source"] as? String ?? ""
            switch cell["cell_type"] as? String {
            case "markdown": return source
            case "code":
                var block = "```\(language)\n\(source)\n```"
                for output in cell["outputs"] as? [[String: Any]] ?? [] {
                    let text = (output["text"] as? [String])?.joined()
                        ?? ((output["data"] as? [String: Any])?["text/plain"] as? [String])?.joined()
                    if let text { block += "\n\n```\n\(text)\n```" }
                }
                return block
            default: return source
            }
        }.joined(separator: "\n\n")
    }
}

enum OPML {
    final class Delegate: NSObject, XMLParserDelegate {
        var lines: [String] = []
        var depth = 0
        var title: String?
        private var inTitle = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if name == "title" { inTitle = true }
            guard name == "outline" else { return }
            let text = attributes["text"] ?? attributes["title"] ?? ""
            let link = attributes["htmlUrl"] ?? attributes["xmlUrl"] ?? attributes["url"]
            lines.append(String(repeating: "  ", count: depth) + "- " + (link.map { "[\(text)](\($0))" } ?? text))
            depth += 1
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if inTitle { title = (title ?? "") + string } }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "outline" { depth -= 1 }
            if name == "title" { inTitle = false }
        }
    }

    static func markdown(from url: URL) throws -> String {
        guard let parser = XMLParser(contentsOf: url) else { throw ConversionError.failed("OPML non leggibile") }
        let delegate = Delegate()
        parser.delegate = delegate
        guard parser.parse() else { throw ConversionError.failed("OPML non valido") }
        return (delegate.title.map { "# \($0.trimmingCharacters(in: .whitespacesAndNewlines))\n\n" } ?? "") + delegate.lines.joined(separator: "\n")
    }
}

/// JSON Canvas (Obsidian): nodes in reading order (top-to-bottom, left-to-right), then connections.
enum ObsidianCanvas {
    static func markdown(from url: URL) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw ConversionError.failed("Canvas non valido")
        }
        let nodes = (json["nodes"] as? [[String: Any]] ?? []).sorted {
            let (y0, y1) = ($0["y"] as? Double ?? 0, $1["y"] as? Double ?? 0)
            return y0 == y1 ? ($0["x"] as? Double ?? 0) < ($1["x"] as? Double ?? 0) : y0 < y1
        }
        var labels: [String: String] = [:]
        var out: [String] = ["# \(url.baseName)", ""]
        for node in nodes {
            let id = node["id"] as? String ?? UUID().uuidString
            switch node["type"] as? String {
            case "text":
                let text = node["text"] as? String ?? ""
                labels[id] = text.components(separatedBy: "\n").first ?? id
                out += [text, ""]
            case "file":
                let file = node["file"] as? String ?? ""
                labels[id] = file
                out += ["![[\(file)]]", ""]
            case "link":
                let link = node["url"] as? String ?? ""
                labels[id] = link
                out += ["<\(link)>", ""]
            case "group":
                let label = node["label"] as? String ?? "Gruppo"
                labels[id] = label
                out += ["## \(label)", ""]
            default: break
            }
        }
        let edges = json["edges"] as? [[String: Any]] ?? []
        if !edges.isEmpty {
            out += ["## Collegamenti", ""]
            for edge in edges {
                let from = labels[edge["fromNode"] as? String ?? ""] ?? "?"
                let to = labels[edge["toNode"] as? String ?? ""] ?? "?"
                out.append("- \(from) → \(to)" + ((edge["label"] as? String).map { " (\($0))" } ?? ""))
            }
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - HTML tables

enum HTMLTables {
    static func extract(_ html: String) -> [[[String]]] {
        var tables: [[[String]]] = []
        let lower = html as NSString
        guard let tableRegex = try? NSRegularExpression(pattern: "<table[\\s\\S]*?</table>", options: .caseInsensitive),
              let rowRegex = try? NSRegularExpression(pattern: "<tr[\\s\\S]*?</tr>", options: .caseInsensitive),
              let cellRegex = try? NSRegularExpression(pattern: "<t[dh][^>]*>([\\s\\S]*?)</t[dh]>", options: .caseInsensitive) else { return [] }
        for table in tableRegex.matches(in: html, range: NSRange(location: 0, length: lower.length)) {
            let tableHTML = lower.substring(with: table.range) as NSString
            var rows: [[String]] = []
            for row in rowRegex.matches(in: tableHTML as String, range: NSRange(location: 0, length: tableHTML.length)) {
                let rowHTML = tableHTML.substring(with: row.range) as NSString
                let cells = cellRegex.matches(in: rowHTML as String, range: NSRange(location: 0, length: rowHTML.length)).map {
                    stripTags(rowHTML.substring(with: $0.range(at: 1)))
                }
                if !cells.isEmpty { rows.append(cells) }
            }
            if !rows.isEmpty { tables.append(rows) }
        }
        return tables
    }

    static func stripTags(_ html: String) -> String {
        html.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

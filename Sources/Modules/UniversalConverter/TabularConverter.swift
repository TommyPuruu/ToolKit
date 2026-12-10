import AppKit
import Foundation

typealias Sheet = (name: String, rows: [[String]])

/// CSV/TSV/XLSX/ODS/HTML/JSON/PDF tables.
struct TabularConverter: ConverterEngineProtocol {
    let id = "native.table"
    let displayName = "Tabelle (nativo)"

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "csv", "tsv", "xlsx": return ["csv", "tsv", "xlsx", "ods", "json", "html", "pdf", "md"]
        case "numbers": return ["pdf"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let sheets = try TableCodec.read(job.input, format: job.inputFormat.id)
        let url = job.outputURL()
        if job.output.id == "pdf" {
            let html = TableCodec.html(sheets, title: job.input.baseName)
            let attributed = try await NativeDocumentConverter.attributed(fromHTML: Data(html.utf8))
            try PaginatedPDFWriter.write(attributed, to: url, pageSize: CGSize(width: 842, height: 595), margin: 36)
        } else {
            try TableCodec.write(sheets, to: url, format: job.output.id)
        }
        return [url]
    }
}

enum TableCodec {
    // MARK: Read

    static func read(_ url: URL, format: String) throws -> [Sheet] {
        switch format {
        case "xlsx": return try XLSXReader.read(url)
        case "tsv": return [(url.baseName, parseDelimited(try TextDecoding.string(from: url), separator: "\t"))]
        default:
            let text = try TextDecoding.string(from: url)
            return [(url.baseName, parseDelimited(text, separator: detectSeparator(text)))]
        }
    }

    static func detectSeparator(_ text: String) -> Character {
        let sample = text.prefix(4096)
        let candidates: [Character] = [",", ";", "\t", "|"]
        return candidates.max { a, b in sample.filter { $0 == a }.count < sample.filter { $0 == b }.count } ?? ","
    }

    /// RFC 4180 parser (quoted fields, escaped quotes, newlines inside quotes).
    static func parseDelimited(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character? = nil
        while let ch = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if ch == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                    } else { inQuotes = false }
                } else { field.append(ch) }
                continue
            }
            switch ch {
            case "\"" where field.isEmpty: inQuotes = true
            case separator: row.append(field); field = ""
            case "\n", "\r\n":
                row.append(field); rows.append(row); row = []; field = ""
            case "\r": break
            default: field.append(ch)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    // MARK: Write

    static func write(_ sheets: [Sheet], to url: URL, format: String) throws {
        switch format {
        case "xlsx": try OfficeWriters.xlsx(sheets: sheets, to: url)
        case "ods": try ODSWriter.write(sheets, to: url)
        case "csv": try writeDelimited(sheets.flatMap(\.rows), separator: ",").write(to: url, atomically: true, encoding: .utf8)
        case "tsv": try writeDelimited(sheets.flatMap(\.rows), separator: "\t").write(to: url, atomically: true, encoding: .utf8)
        case "html": try html(sheets, title: url.baseName).write(to: url, atomically: true, encoding: .utf8)
        case "md": try markdown(sheets).write(to: url, atomically: true, encoding: .utf8)
        case "json":
            let value = DataValue.fromTable(sheets.first?.rows ?? [])
            try JSONCodec.encode(value, pretty: true).write(to: url, atomically: true, encoding: .utf8)
        default: throw ConversionError.unsupported(format)
        }
    }

    static func writeDelimited(_ rows: [[String]], separator: String) -> String {
        rows.map { row in
            row.map { field in
                field.contains(separator) || field.contains("\"") || field.contains("\n")
                    ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
            }.joined(separator: separator)
        }.joined(separator: "\r\n") + "\r\n"
    }

    static func html(_ sheets: [Sheet], title: String) -> String {
        var html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(title.xmlEscaped)</title><style>body{font:12px -apple-system,Helvetica}table{border-collapse:collapse;margin-bottom:2em}td,th{border:1px solid #ccc;padding:3px 6px;text-align:left}th{background:#f2f2f7}</style></head><body>"
        for sheet in sheets {
            if sheets.count > 1 { html += "<h2>\(sheet.name.xmlEscaped)</h2>" }
            html += "<table>"
            for (index, row) in sheet.rows.enumerated() {
                let tag = index == 0 ? "th" : "td"
                html += "<tr>" + row.map { "<\(tag)>\($0.xmlEscaped)</\(tag)>" }.joined() + "</tr>"
            }
            html += "</table>"
        }
        return html + "</body></html>"
    }

    static func markdown(_ sheets: [Sheet]) -> String {
        sheets.map { sheet in
            guard let header = sheet.rows.first else { return "" }
            let width = sheet.rows.map(\.count).max() ?? header.count
            func line(_ row: [String]) -> String {
                "| " + (row + Array(repeating: "", count: max(0, width - row.count))).map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
            }
            return ([line(header), "|" + String(repeating: " --- |", count: width)] + sheet.rows.dropFirst().map(line)).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

// MARK: - XLSX reader

enum XLSXReader {
    private final class SharedStrings: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var current = ""
        private var inText = false
        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if e == "si" { current = "" }
            if e == "t" { inText = true }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { current += string } }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "t" { inText = false }
            if e == "si" { strings.append(current) }
        }
    }

    private final class SheetParser: NSObject, XMLParserDelegate {
        let shared: [String]
        var rows: [Int: [Int: String]] = [:]
        private var ref = "", type = "", value = "", capture = false
        init(shared: [String]) { self.shared = shared }

        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            switch e {
            case "c": ref = attributes["r"] ?? ""; type = attributes["t"] ?? "n"; value = ""
            case "v", "t": capture = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if capture { value += string } }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "v" || e == "t" { capture = false }
            guard e == "c" else { return }
            let (row, col) = XLSXReader.position(ref)
            var text = value
            if type == "s", let index = Int(value), index < shared.count { text = shared[index] }
            if type == "b" { text = value == "1" ? "TRUE" : "FALSE" }
            rows[row, default: [:]][col] = text
        }
    }

    static func position(_ ref: String) -> (Int, Int) {
        var col = 0, rowDigits = ""
        for ch in ref {
            if let ascii = ch.asciiValue, ch.isLetter { col = col * 26 + Int(ascii - 64) } else { rowDigits.append(ch) }
        }
        return ((Int(rowDigits) ?? 1) - 1, max(col - 1, 0))
    }

    static func read(_ url: URL) throws -> [Sheet] {
        let zip = try ZipReader(url: url)
        var shared: [String] = []
        if let data = try zip.extract(named: "xl/sharedStrings.xml") {
            let delegate = SharedStrings()
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.parse()
            shared = delegate.strings
        }
        // Sheet names from workbook.xml in order; files resolved via relationships.
        let workbook = String(decoding: try zip.extract(named: "xl/workbook.xml") ?? Data(), as: UTF8.self)
        let rels = String(decoding: try zip.extract(named: "xl/_rels/workbook.xml.rels") ?? Data(), as: UTF8.self)
        var targets: [String: String] = [:]
        for match in rels.matches(of: /<Relationship[^>]*Id="([^"]+)"[^>]*Target="([^"]+)"/) { targets[String(match.1)] = String(match.2) }
        for match in rels.matches(of: /<Relationship[^>]*Target="([^"]+)"[^>]*Id="([^"]+)"/) { targets[String(match.2)] = String(match.1) }
        var sheets: [Sheet] = []
        for match in workbook.matches(of: /<sheet [^>]*name="([^"]+)"[^>]*r:id="([^"]+)"/) {
            guard let target = targets[String(match.2)] else { continue }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            guard let data = try zip.extract(named: path) else { continue }
            let delegate = SheetParser(shared: shared)
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.parse()
            let maxRow = delegate.rows.keys.max() ?? -1
            let maxCol = delegate.rows.values.flatMap(\.keys).max() ?? -1
            let rows = (0...max(maxRow, 0)).map { r in (0...max(maxCol, 0)).map { c in delegate.rows[r]?[c] ?? "" } }
            sheets.append((String(match.1).replacingOccurrences(of: "&amp;", with: "&"), maxRow < 0 ? [] : rows))
        }
        guard !sheets.isEmpty else { throw ConversionError.failed("Nessun foglio leggibile nel file XLSX") }
        return sheets
    }
}

// MARK: - ODS writer

enum ODSWriter {
    static func write(_ sheets: [Sheet], to url: URL) throws {
        var zip = ZipWriter()
        try zip.add(name: "mimetype", data: Data("application/vnd.oasis.opendocument.spreadsheet".utf8), level: nil)
        try zip.add(name: "META-INF/manifest.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">\
        <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/>\
        <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>
        """.utf8))
        var content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2"><office:body><office:spreadsheet>
        """
        for sheet in sheets {
            content += "<table:table table:name=\"\(sheet.name.xmlEscaped)\">"
            for row in sheet.rows {
                content += "<table:table-row>"
                for cell in row {
                    if let number = Double(cell), !cell.isEmpty {
                        content += "<table:table-cell office:value-type=\"float\" office:value=\"\(number)\"><text:p>\(cell.xmlEscaped)</text:p></table:table-cell>"
                    } else {
                        content += "<table:table-cell office:value-type=\"string\"><text:p>\(OfficeWriters.sanitizeXML(cell).xmlEscaped)</text:p></table:table-cell>"
                    }
                }
                content += "</table:table-row>"
            }
            content += "</table:table>"
        }
        content += "</office:spreadsheet></office:body></office:document-content>"
        try zip.add(name: "content.xml", data: Data(content.utf8))
        try zip.finish().write(to: url, options: .atomic)
    }
}

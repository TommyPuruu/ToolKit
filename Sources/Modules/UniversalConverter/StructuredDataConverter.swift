import Foundation

/// Order-preserving document model shared by every structured-data codec.
indirect enum DataValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([DataValue])
    case object([(String, DataValue)])

    static func == (lhs: DataValue, rhs: DataValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.double(a), .double(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)): return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    var scalarText: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case .string(let s): return s
        case .array, .object: return (try? JSONCodec.encode(self, pretty: false)) ?? ""
        }
    }

    subscript(key: String) -> DataValue? {
        if case .object(let pairs) = self { return pairs.first { $0.0 == key }?.1 }
        return nil
    }

    /// Infers a scalar from text (used by CSV, YAML plain scalars, XML text).
    static func infer(_ text: String) -> DataValue {
        switch text {
        case "": return .string("")
        case "true", "True", "TRUE": return .bool(true)
        case "false", "False", "FALSE": return .bool(false)
        case "null", "Null", "NULL", "~": return .null
        default:
            if text.first != "0" || text == "0" || text.hasPrefix("0."), let i = Int(text) { return .int(i) }
            if text.first != "0" || text.hasPrefix("0."), let d = Double(text), !text.lowercased().contains("inf"), !text.lowercased().contains("nan") { return .double(d) }
            return .string(text)
        }
    }

    // MARK: Table flattening

    /// Array of objects (or object holding one) → header + rows with dotted column paths.
    func toTable() -> [[String]] {
        var records: [DataValue]
        switch self {
        case .array(let items): records = items
        case .object(let pairs):
            if let array = pairs.first(where: { if case .array = $0.1 { return true }; return false })?.1, case .array(let items) = array, pairs.count == 1 {
                records = items
            } else { records = [self] }
        default: records = [self]
        }
        var columns: [String] = []
        var flatRows: [[String: String]] = []
        for record in records {
            var flat: [String: String] = [:]
            func walk(_ value: DataValue, _ path: String) {
                switch value {
                case .object(let pairs) where !pairs.isEmpty:
                    for (k, v) in pairs { walk(v, path.isEmpty ? k : "\(path).\(k)") }
                case .array(let items) where items.allSatisfy({ if case .object = $0 { return false }; if case .array = $0 { return false }; return true }):
                    let key = path.isEmpty ? "value" : path
                    if !columns.contains(key) { columns.append(key) }
                    flat[key] = items.map(\.scalarText).joined(separator: "; ")
                default:
                    let key = path.isEmpty ? "value" : path
                    if !columns.contains(key) { columns.append(key) }
                    flat[key] = value.scalarText
                }
            }
            walk(record, "")
            flatRows.append(flat)
        }
        return [columns] + flatRows.map { row in columns.map { row[$0] ?? "" } }
    }

    /// Header + rows → array of objects, re-nesting dotted column names.
    static func fromTable(_ rows: [[String]]) -> DataValue {
        guard let header = rows.first else { return .array([]) }
        return .array(rows.dropFirst().map { row in
            var object: DataValue = .object([])
            for (index, key) in header.enumerated() {
                object = object.setting(path: key.split(separator: ".").map(String.init), to: infer(index < row.count ? row[index] : ""))
            }
            return object
        })
    }

    func setting(path: [String], to value: DataValue) -> DataValue {
        guard let head = path.first else { return value }
        var pairs: [(String, DataValue)]
        if case .object(let existing) = self { pairs = existing } else { pairs = [] }
        if let index = pairs.firstIndex(where: { $0.0 == head }) {
            pairs[index].1 = pairs[index].1.setting(path: Array(path.dropFirst()), to: value)
        } else {
            pairs.append((head, DataValue.object([]).setting(path: Array(path.dropFirst()), to: value)))
        }
        return .object(pairs)
    }
}

struct StructuredDataConverter: ConverterEngineProtocol {
    let id = "native.data"
    let displayName = "Dati strutturati (nativo)"

    private static let formats = ["json", "jsonl", "yaml", "toml", "xml", "vcf", "ics"]

    func outputs(for input: FileFormat) -> [String] {
        if Self.formats.contains(input.id) { return Self.formats + ["csv", "tsv", "xlsx"] }
        if ["csv", "tsv", "xlsx"].contains(input.id) { return ["json", "jsonl", "yaml", "toml", "xml"] }
        return []
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let value = try Self.read(job.input, format: job.inputFormat.id)
        let url = job.outputURL()
        switch job.output.id {
        case "csv", "tsv", "xlsx":
            try TableCodec.write([(job.input.baseName, value.toTable())], to: url, format: job.output.id)
        default:
            try Self.encode(value, format: job.output.id).write(to: url, atomically: true, encoding: .utf8)
        }
        return [url]
    }

    static func read(_ url: URL, format: String) throws -> DataValue {
        if ["csv", "tsv", "xlsx"].contains(format) {
            return DataValue.fromTable(try TableCodec.read(url, format: format).first?.rows ?? [])
        }
        let text = try TextDecoding.string(from: url)
        switch format {
        case "json": return try JSONCodec.decode(text)
        case "jsonl": return .array(try text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { try JSONCodec.decode(String($0)) })
        case "yaml": return try YAMLCodec.decode(text)
        case "toml": return try TOMLCodec.decode(text)
        case "xml": return try XMLCodec.decode(Data(text.utf8))
        case "vcf", "ics": return ContentLineCodec.decode(text)
        default: throw ConversionError.unsupported(format)
        }
    }

    static func encode(_ value: DataValue, format: String) throws -> String {
        switch format {
        case "json": return try JSONCodec.encode(value, pretty: true)
        case "jsonl":
            let items: [DataValue]
            if case .array(let a) = value { items = a } else { items = [value] }
            return try items.map { try JSONCodec.encode($0, pretty: false) }.joined(separator: "\n") + "\n"
        case "yaml": return YAMLCodec.encode(value)
        case "toml": return try TOMLCodec.encode(value)
        case "xml": return XMLCodec.encode(value)
        case "vcf": return ContentLineCodec.encode(value, defaultComponent: "VCARD")
        case "ics": return ContentLineCodec.encode(value, defaultComponent: "VCALENDAR")
        default: throw ConversionError.unsupported(format)
        }
    }
}

// MARK: - JSON (ordered)

enum JSONCodec {
    static func decode(_ text: String) throws -> DataValue {
        var parser = Parser(Array(text.utf8))
        parser.skip()
        let value = try parser.value()
        parser.skip()
        guard parser.atEnd else { throw ConversionError.failed("JSON non valido: caratteri in eccesso") }
        return value
    }

    struct Parser {
        let bytes: [UInt8]
        var i = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }
        var atEnd: Bool { i >= bytes.count }

        mutating func skip() { while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 } }

        mutating func value() throws -> DataValue {
            skip()
            guard i < bytes.count else { throw ConversionError.failed("JSON troncato") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1; var pairs: [(String, DataValue)] = []
                skip()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                while true {
                    skip(); let key = try string(); skip()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw ConversionError.failed("JSON: atteso ':'") }
                    i += 1
                    pairs.append((key, try value())); skip()
                    guard i < bytes.count else { throw ConversionError.failed("JSON troncato") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                    throw ConversionError.failed("JSON: atteso ',' o '}'")
                }
            case UInt8(ascii: "["):
                i += 1; var items: [DataValue] = []
                skip()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    items.append(try value()); skip()
                    guard i < bytes.count else { throw ConversionError.failed("JSON troncato") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw ConversionError.failed("JSON: atteso ',' o ']'")
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): i += 4; return .bool(true)
            case UInt8(ascii: "f"): i += 5; return .bool(false)
            case UInt8(ascii: "n"): i += 4; return .null
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                let text = String(decoding: bytes[start..<i], as: UTF8.self)
                if let int = Int(text) { return .int(int) }
                if let double = Double(text) { return .double(double) }
                throw ConversionError.failed("JSON: valore non valido '\(text)'")
            }
        }

        mutating func string() throws -> String {
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw ConversionError.failed("JSON: attesa stringa") }
            i += 1
            var out = [UInt8]()
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                if b == UInt8(ascii: "\\"), i + 1 < bytes.count {
                    i += 1
                    switch bytes[i] {
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "u"):
                        let hex = String(decoding: bytes[(i + 1)..<min(i + 5, bytes.count)], as: UTF8.self)
                        var scalar = UInt32(hex, radix: 16) ?? 0xFFFD
                        i += 4
                        if (0xD800...0xDBFF).contains(scalar), i + 6 < bytes.count, bytes[i + 1] == UInt8(ascii: "\\") {
                            let low = UInt32(String(decoding: bytes[(i + 3)..<(i + 7)], as: UTF8.self), radix: 16) ?? 0
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                            i += 6
                        }
                        out.append(contentsOf: Array(String(UnicodeScalar(scalar).map(Character.init) ?? "\u{FFFD}").utf8))
                    default: out.append(bytes[i])
                    }
                    i += 1
                    continue
                }
                out.append(b); i += 1
            }
            throw ConversionError.failed("JSON: stringa non terminata")
        }
    }

    static func encode(_ value: DataValue, pretty: Bool, indent: Int = 0) throws -> String {
        let pad = pretty ? String(repeating: "  ", count: indent + 1) : ""
        let closePad = pretty ? String(repeating: "  ", count: indent) : ""
        let nl = pretty ? "\n" : ""
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return d.isFinite ? String(d) : "null"
        case .string(let s): return quote(s)
        case .array(let items):
            if items.isEmpty { return "[]" }
            return "[" + nl + (try items.map { pad + (try encode($0, pretty: pretty, indent: indent + 1)) }.joined(separator: "," + nl)) + nl + closePad + "]"
        case .object(let pairs):
            if pairs.isEmpty { return "{}" }
            return "{" + nl + (try pairs.map { pad + quote($0.0) + (pretty ? ": " : ":") + (try encode($0.1, pretty: pretty, indent: indent + 1)) }.joined(separator: "," + nl)) + nl + closePad + "}"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }
}

// MARK: - YAML (block/flow subset used by configuration files)

enum YAMLCodec {
    private struct Line { let indent: Int; let text: String }

    static func decode(_ text: String) throws -> DataValue {
        var lines: [Line] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmedRight = stripComment(raw)
            let content = trimmedRight.trimmingCharacters(in: .whitespaces)
            if content.isEmpty || content == "---" || content == "..." || content.hasPrefix("%") { continue }
            lines.append(Line(indent: trimmedRight.prefix { $0 == " " }.count, text: content))
        }
        var index = 0
        return try parseBlock(lines, &index, indent: lines.first?.indent ?? 0)
    }

    private static func stripComment(_ line: String) -> String {
        var inSingle = false, inDouble = false, previous: Character = " "
        for (offset, ch) in line.enumerated() {
            if ch == "'" && !inDouble { inSingle.toggle() }
            if ch == "\"" && !inSingle && previous != "\\" { inDouble.toggle() }
            if ch == "#" && !inSingle && !inDouble && (previous == " " || offset == 0) {
                return String(line.prefix(offset)).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            }
            previous = ch
        }
        return line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
    }

    private static func parseBlock(_ lines: [Line], _ index: inout Int, indent: Int) throws -> DataValue {
        guard index < lines.count else { return .null }
        if lines[index].text.hasPrefix("- ") || lines[index].text == "-" {
            var items: [DataValue] = []
            while index < lines.count, lines[index].indent == indent, lines[index].text.hasPrefix("-") {
                let rest = String(lines[index].text.dropFirst()).trimmingCharacters(in: .whitespaces)
                index += 1
                if rest.isEmpty {
                    items.append(index < lines.count && lines[index].indent > indent ? try parseBlock(lines, &index, indent: lines[index].indent) : .null)
                } else if let (key, value) = splitKey(rest), !rest.hasPrefix("\""), !rest.hasPrefix("{"), !rest.hasPrefix("[") {
                    // "- key: value" starts a mapping whose other keys are indented by 2 more.
                    var pairs: [(String, DataValue)] = []
                    let childIndent = indent + 2
                    pairs.append((key, try valueFor(value, lines, &index, parentIndent: childIndent)))
                    while index < lines.count, lines[index].indent == childIndent, !lines[index].text.hasPrefix("- "), let (k, v) = splitKey(lines[index].text) {
                        index += 1
                        pairs.append((k, try valueFor(v, lines, &index, parentIndent: childIndent)))
                    }
                    items.append(.object(pairs))
                } else {
                    items.append(scalar(rest))
                }
            }
            return .array(items)
        }
        var pairs: [(String, DataValue)] = []
        while index < lines.count, lines[index].indent == indent {
            guard let (key, value) = splitKey(lines[index].text) else {
                let text = lines[index].text
                index += 1
                return scalar(text)
            }
            index += 1
            pairs.append((key, try valueFor(value, lines, &index, parentIndent: indent)))
        }
        return .object(pairs)
    }

    private static func valueFor(_ value: String, _ lines: [Line], _ index: inout Int, parentIndent: Int) throws -> DataValue {
        if value == "|" || value == ">" || value.hasPrefix("|") || value.hasPrefix(">") {
            var block: [String] = []
            let base = index < lines.count ? lines[index].indent : parentIndent + 2
            while index < lines.count, lines[index].indent > parentIndent {
                block.append(String(repeating: " ", count: max(0, lines[index].indent - base)) + lines[index].text)
                index += 1
            }
            return .string(value.hasPrefix(">") ? block.joined(separator: " ") : block.joined(separator: "\n") + (value.hasSuffix("-") ? "" : "\n"))
        }
        if value.isEmpty {
            guard index < lines.count, lines[index].indent > parentIndent || (lines[index].indent == parentIndent && lines[index].text.hasPrefix("- ")) else { return .null }
            return try parseBlock(lines, &index, indent: lines[index].indent)
        }
        return scalar(value)
    }

    private static func splitKey(_ text: String) -> (String, String)? {
        var inQuote: Character? = nil
        let chars = Array(text)
        for i in chars.indices {
            let ch = chars[i]
            if ch == "\"" || ch == "'" { inQuote = inQuote == ch ? nil : (inQuote ?? ch) }
            if ch == ":" && inQuote == nil && (i + 1 == chars.count || chars[i + 1] == " ") {
                var key = String(chars[..<i]).trimmingCharacters(in: .whitespaces)
                if key.count >= 2, let f = key.first, f == "\"" || f == "'", key.last == f { key = String(key.dropFirst().dropLast()) }
                return (key, String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    static func scalar(_ raw: String) -> DataValue {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2 {
            return (try? JSONCodec.decode(text)) ?? .string(String(text.dropFirst().dropLast()))
        }
        if text.hasPrefix("'") && text.hasSuffix("'") && text.count >= 2 {
            return .string(String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'"))
        }
        if text.hasPrefix("[") || text.hasPrefix("{") { return flow(text) }
        if ["yes", "Yes", "on", "On"].contains(text) { return .bool(true) }
        if ["no", "No", "off", "Off"].contains(text) { return .bool(false) }
        return DataValue.infer(text)
    }

    /// Flow collections: `[a, b]`, `{k: v}` with nesting.
    static func flow(_ text: String) -> DataValue {
        let inner = String(text.dropFirst().dropLast())
        var parts: [String] = [], depth = 0, current = "", quote: Character? = nil
        for ch in inner {
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch) }
            if quote == nil {
                if ch == "[" || ch == "{" { depth += 1 }
                if ch == "]" || ch == "}" { depth -= 1 }
                if ch == "," && depth == 0 { parts.append(current); current = ""; continue }
            }
            current.append(ch)
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
        if text.hasPrefix("[") { return .array(parts.map { scalar($0) }) }
        return .object(parts.compactMap { part in
            guard let (k, v) = splitKey(part.trimmingCharacters(in: .whitespaces)) ?? splitKeyTight(part) else { return nil }
            return (k, scalar(v))
        })
    }

    private static func splitKeyTight(_ part: String) -> (String, String)? {
        guard let colon = part.firstIndex(of: ":") else { return nil }
        return (part[..<colon].trimmingCharacters(in: .whitespaces), part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    static func encode(_ value: DataValue, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        switch value {
        case .object(let pairs):
            if pairs.isEmpty { return pad + "{}\n" }
            return pairs.map { key, child in
                switch child {
                case .object(let p) where !p.isEmpty: return "\(pad)\(yamlKey(key)):\n" + encode(child, indent: indent + 1)
                case .array(let a) where !a.isEmpty: return "\(pad)\(yamlKey(key)):\n" + encode(child, indent: indent + 1)
                default: return "\(pad)\(yamlKey(key)): \(scalarText(child))\n"
                }
            }.joined()
        case .array(let items):
            if items.isEmpty { return pad + "[]\n" }
            return items.map { item in
                switch item {
                case .object(let p) where !p.isEmpty:
                    let body = encode(item, indent: indent + 1)
                    return pad + "- " + body.dropFirst(pad.count + 2)
                case .array(let a) where !a.isEmpty:
                    return pad + "-\n" + encode(item, indent: indent + 1)
                default: return "\(pad)- \(scalarText(item))\n"
                }
            }.joined()
        default:
            return pad + scalarText(value) + "\n"
        }
    }

    private static func yamlKey(_ key: String) -> String {
        key.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_\-. ]*$"#, options: .regularExpression) != nil && !key.hasSuffix(" ") ? key : JSONCodec.quote(key)
    }

    private static func scalarText(_ value: DataValue) -> String {
        switch value {
        case .null: return "null"
        case .string(let s):
            let needsQuotes = s.isEmpty || s.contains(": ") || s.contains(" #") || s.hasPrefix(" ") || s.hasSuffix(" ")
                || "-?:,[]{}#&*!|>'\"%@`".contains(s.first!) || DataValue.infer(s) != .string(s) || s.contains("\n")
            return needsQuotes ? JSONCodec.quote(s) : s
        case .array: return "[]"
        case .object: return "{}"
        default: return value.scalarText
        }
    }
}

// MARK: - TOML

enum TOMLCodec {
    static func decode(_ text: String) throws -> DataValue {
        var root: DataValue = .object([])
        var tablePath: [String] = []
        var arrayTableIndex: [String: Int] = [:]
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        while let raw = lines.popFirst() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                tablePath = keyPath(String(line.dropFirst(2).dropLast(2)))
                let joined = tablePath.joined(separator: ".")
                let existing = root.value(at: tablePath)
                var items: [DataValue] = []
                if case .array(let a)? = existing { items = a }
                items.append(.object([]))
                arrayTableIndex[joined] = items.count - 1
                root = root.setting(path: tablePath, to: .array(items))
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                tablePath = keyPath(String(line.dropFirst().dropLast()))
                if root.value(at: tablePath) == nil { root = root.setting(path: tablePath, to: .object([])) }
                continue
            }
            guard let eq = indexOfEquals(line) else { throw ConversionError.failed("TOML non valido: \(line)") }
            let key = keyPath(String(line[..<eq]))
            var valueText = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            // Multi-line strings and arrays.
            if valueText.hasPrefix("\"\"\"") || valueText.hasPrefix("'''") {
                let delimiter = String(valueText.prefix(3))
                while valueText.dropFirst(3).range(of: delimiter) == nil, let next = lines.popFirst() { valueText += "\n" + next }
            } else if valueText.hasPrefix("[") {
                while bracketBalance(valueText) > 0, let next = lines.popFirst() { valueText += " " + next.trimmingCharacters(in: .whitespaces) }
            }
            line = valueText
            let value = try parseValue(stripTrailingComment(line))
            let joined = tablePath.joined(separator: ".")
            if let index = arrayTableIndex[joined], case .array(var items)? = root.value(at: tablePath) {
                items[index] = items[index].setting(path: key, to: value)
                root = root.setting(path: tablePath, to: .array(items))
            } else {
                root = root.setting(path: tablePath + key, to: value)
            }
        }
        return root
    }

    private static func indexOfEquals(_ line: String) -> String.Index? {
        var quote: Character? = nil
        for index in line.indices {
            let ch = line[index]
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch) }
            if ch == "=" && quote == nil { return index }
        }
        return nil
    }

    private static func bracketBalance(_ s: String) -> Int {
        var depth = 0, quote: Character? = nil
        for ch in s {
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch) }
            if quote == nil { if ch == "[" { depth += 1 } else if ch == "]" { depth -= 1 } }
        }
        return depth
    }

    private static func stripTrailingComment(_ s: String) -> String {
        var quote: Character? = nil
        for index in s.indices {
            let ch = s[index]
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch) }
            if ch == "#" && quote == nil { return s[..<index].trimmingCharacters(in: .whitespaces) }
        }
        return s
    }

    private static func keyPath(_ text: String) -> [String] {
        var parts: [String] = [], current = "", quote: Character? = nil
        for ch in text {
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch); continue }
            if ch == "." && quote == nil { parts.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
            current.append(ch)
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts
    }

    static func parseValue(_ text: String) throws -> DataValue {
        if text.hasPrefix("\"\"\"") { return .string(String(text.dropFirst(3).dropLast(3)).trimmingPrefixNewline()) }
        if text.hasPrefix("'''") { return .string(String(text.dropFirst(3).dropLast(3)).trimmingPrefixNewline()) }
        if text.hasPrefix("\"") { return try JSONCodec.decode(text) }
        if text.hasPrefix("'") { return .string(String(text.dropFirst().dropLast())) }
        if text.hasPrefix("[") {
            let inner = String(text.dropFirst().dropLast())
            return .array(try splitTopLevel(inner).map { try parseValue($0) })
        }
        if text.hasPrefix("{") {
            let inner = String(text.dropFirst().dropLast())
            var object: DataValue = .object([])
            for part in splitTopLevel(inner) {
                guard let eq = indexOfEquals(part) else { continue }
                object = object.setting(path: keyPath(String(part[..<eq])), to: try parseValue(part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)))
            }
            return object
        }
        let cleaned = text.replacingOccurrences(of: "_", with: "")
        if let int = Int(cleaned) { return .int(int) }
        if cleaned.hasPrefix("0x"), let int = Int(cleaned.dropFirst(2), radix: 16) { return .int(int) }
        if let double = Double(cleaned) { return .double(double) }
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        return .string(text)   // dates/times stay as RFC 3339 text
    }

    private static func splitTopLevel(_ s: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0, quote: Character? = nil
        for ch in s {
            if ch == "\"" || ch == "'" { quote = quote == ch ? nil : (quote ?? ch) }
            if quote == nil {
                if ch == "[" || ch == "{" { depth += 1 }
                if ch == "]" || ch == "}" { depth -= 1 }
                if ch == "," && depth == 0 { parts.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
            }
            current.append(ch)
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { parts.append(last) }
        return parts.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    static func encode(_ value: DataValue) throws -> String {
        guard case .object(let pairs) = value else {
            return try encode(.object([("items", value)]))
        }
        var out = ""
        func bare(_ key: String) -> String {
            key.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil ? key : JSONCodec.quote(key)
        }
        func inline(_ v: DataValue) throws -> String {
            switch v {
            case .null: return "\"\""
            case .string(let s): return JSONCodec.quote(s)
            case .array(let items): return "[" + (try items.map(inline)).joined(separator: ", ") + "]"
            case .object(let p): return "{ " + (try p.map { "\(bare($0.0)) = \(try inline($0.1))" }).joined(separator: ", ") + " }"
            default: return v.scalarText
            }
        }
        func isTableArray(_ v: DataValue) -> Bool {
            if case .array(let items) = v, !items.isEmpty { return items.allSatisfy { if case .object = $0 { return true }; return false } }
            return false
        }
        func emit(_ pairs: [(String, DataValue)], path: [String]) throws {
            for (k, v) in pairs {
                if case .object = v { continue }
                if isTableArray(v) { continue }
                out += "\(bare(k)) = \(try inline(v))\n"
            }
            for (k, v) in pairs {
                let childPath = path + [bare(k)]
                if case .object(let child) = v {
                    out += "\n[\(childPath.joined(separator: "."))]\n"
                    try emit(child, path: childPath)
                } else if isTableArray(v), case .array(let items) = v {
                    for item in items {
                        out += "\n[[\(childPath.joined(separator: "."))]]\n"
                        if case .object(let child) = item { try emit(child, path: childPath) }
                    }
                }
            }
        }
        try emit(pairs, path: [])
        return out
    }
}

private extension String {
    func trimmingPrefixNewline() -> String { hasPrefix("\n") ? String(dropFirst()) : self }
}

extension DataValue {
    func value(at path: [String]) -> DataValue? {
        guard let head = path.first else { return self }
        return self[head]?.value(at: Array(path.dropFirst()))
    }
}

// MARK: - XML

enum XMLCodec {
    private final class Builder: NSObject, XMLParserDelegate {
        struct Node { var name: String; var attributes: [(String, String)]; var children: [(String, DataValue)] = []; var text = "" }
        var stack: [Node] = []
        var root: (String, DataValue)?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append(Node(name: name, attributes: attributes.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if !stack.isEmpty { stack[stack.count - 1].text += string } }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { if !stack.isEmpty { stack[stack.count - 1].text += String(decoding: data, as: UTF8.self) } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let node = stack.popLast() else { return }
            let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var value: DataValue
            if node.attributes.isEmpty && node.children.isEmpty {
                value = DataValue.infer(text)
            } else {
                var pairs: [(String, DataValue)] = node.attributes.map { ("@" + $0.0, DataValue.infer($0.1)) }
                // Group repeated children into arrays, keeping first-seen order.
                var order: [String] = []
                var grouped: [String: [DataValue]] = [:]
                for (k, v) in node.children { if grouped[k] == nil { order.append(k) }; grouped[k, default: []].append(v) }
                for k in order { pairs.append((k, grouped[k]!.count == 1 ? grouped[k]![0] : .array(grouped[k]!))) }
                if !text.isEmpty { pairs.append(("#text", .string(text))) }
                value = .object(pairs)
            }
            if stack.isEmpty { root = (name, value) } else { stack[stack.count - 1].children.append((name, value)) }
        }
    }

    static func decode(_ data: Data) throws -> DataValue {
        let parser = XMLParser(data: data)
        let builder = Builder()
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw ConversionError.failed("XML non valido: \(parser.parserError?.localizedDescription ?? "")")
        }
        return .object([root])
    }

    static func encode(_ value: DataValue) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        func name(_ key: String) -> String {
            let cleaned = key.replacingOccurrences(of: #"[^A-Za-z0-9_.\-:]"#, with: "_", options: .regularExpression)
            return cleaned.first.map { $0.isLetter || $0 == "_" } == true ? cleaned : "_" + cleaned
        }
        func element(_ key: String, _ v: DataValue, _ indent: Int) {
            let pad = String(repeating: "  ", count: indent)
            switch v {
            case .array(let items):
                for item in items { element(key, item, indent) }
            case .object(let pairs):
                let attrs = pairs.filter { $0.0.hasPrefix("@") }.map { " \(name(String($0.0.dropFirst())))=\"\($0.1.scalarText.xmlEscaped)\"" }.joined()
                let text = pairs.first { $0.0 == "#text" }?.1.scalarText
                let children = pairs.filter { !$0.0.hasPrefix("@") && $0.0 != "#text" }
                if children.isEmpty {
                    out += "\(pad)<\(name(key))\(attrs)>\((text ?? "").xmlEscaped)</\(name(key))>\n"
                } else {
                    out += "\(pad)<\(name(key))\(attrs)>\n"
                    if let text { out += "\(pad)  \(text.xmlEscaped)\n" }
                    for (k, child) in children { element(k, child, indent + 1) }
                    out += "\(pad)</\(name(key))>\n"
                }
            default:
                out += "\(pad)<\(name(key))>\(v.scalarText.xmlEscaped)</\(name(key))>\n"
            }
        }
        if case .object(let pairs) = value, pairs.count == 1 {
            element(pairs[0].0, pairs[0].1, 0)
        } else {
            element("root", value, 0)
        }
        return out
    }
}

// MARK: - vCard / iCalendar (RFC 6350 / RFC 5545 content lines)

enum ContentLineCodec {
    static func decode(_ text: String) -> DataValue {
        let unfolded = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: #"\n[ \t]"#, with: "", options: .regularExpression)
        var stack: [(String, [(String, DataValue)])] = [("root", [])]
        for line in unfolded.components(separatedBy: "\n") where !line.isEmpty {
            guard let colon = contentColon(line) else { continue }
            let name = String(line[..<colon]).uppercased()
            let value = String(line[line.index(after: colon)...])
                .replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
            if name == "BEGIN" {
                stack.append((value.uppercased(), []))
            } else if name == "END", stack.count > 1 {
                let (component, pairs) = stack.removeLast()
                append(&stack[stack.count - 1].1, key: component, value: .object(pairs))
            } else {
                append(&stack[stack.count - 1].1, key: name, value: .string(value))
            }
        }
        let rootPairs = stack[0].1
        if rootPairs.count == 1, case .array = rootPairs[0].1 { return rootPairs[0].1 }
        return .object(rootPairs)
    }

    private static func contentColon(_ line: String) -> String.Index? {
        var inQuotes = false
        for index in line.indices {
            if line[index] == "\"" { inQuotes.toggle() }
            if line[index] == ":" && !inQuotes { return index }
        }
        return nil
    }

    private static func append(_ pairs: inout [(String, DataValue)], key: String, value: DataValue) {
        if let index = pairs.firstIndex(where: { $0.0 == key }) {
            if case .array(var items) = pairs[index].1 { items.append(value); pairs[index].1 = .array(items) }
            else { pairs[index].1 = .array([pairs[index].1, value]) }
        } else {
            pairs.append((key, value))
        }
    }

    static func encode(_ value: DataValue, defaultComponent: String) -> String {
        var lines: [String] = []
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: ",", with: "\\,")
        }
        func emit(component: String, _ v: DataValue) {
            guard case .object(let pairs) = v else { return }
            lines.append("BEGIN:\(component)")
            for (key, child) in pairs {
                switch child {
                case .object: emit(component: key, child)
                case .array(let items):
                    for item in items {
                        if case .object = item { emit(component: key, item) } else { lines.append("\(key):\(escape(item.scalarText))") }
                    }
                default: lines.append("\(key.uppercased()):\(key.uppercased().hasPrefix("N") || key.uppercased().hasPrefix("ADR") ? child.scalarText : escape(child.scalarText))")
                }
            }
            lines.append("END:\(component)")
        }
        switch value {
        case .array(let items): for item in items { emit(component: defaultComponent, item) }
        case .object(let pairs):
            if pairs.allSatisfy({ ["VCARD", "VCALENDAR"].contains($0.0) }) {
                for (k, v) in pairs {
                    if case .array(let items) = v { items.forEach { emit(component: k, $0) } } else { emit(component: k, v) }
                }
            } else { emit(component: defaultComponent, value) }
        default: break
        }
        // Fold at 75 octets as both RFCs require.
        return lines.map { line in
            var folded = "", count = 0
            for ch in line {
                let size = String(ch).utf8.count
                if count + size > 75 { folded += "\r\n "; count = 1 }
                folded.append(ch); count += size
            }
            return folded
        }.joined(separator: "\r\n") + "\r\n"
    }
}

import Foundation

/// Bidirectional subtitle conversion, always written as UTF-8. Legacy encodings (CP949, Shift-JIS,
/// GB18030, Big5, Windows-1252) are detected automatically on input.
struct SubtitleConverter: ConverterEngineProtocol {
    let id = "native.subtitle"
    let displayName = "Sottotitoli (nativo)"

    struct Cue: Sendable {
        var start: Double
        var end: Double
        var text: String
    }

    private static let formats = ["srt", "ass", "vtt", "smi", "lrc", "krc", "ttml", "sub", "txt"]

    func outputs(for input: FileFormat) -> [String] {
        guard Self.formats.contains(input.id), input.id != "txt", input.category == .subtitle else { return [] }
        return Self.formats
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let cues = try Self.read(job.input, format: job.inputFormat.id, fps: job.options.subtitleFPS)
        guard !cues.isEmpty else { throw ConversionError.failed("Nessun sottotitolo trovato") }
        let url = job.outputURL()
        if job.output.id == "krc" {
            try KRC.encode(cues).write(to: url)
        } else {
            try Self.write(cues, format: job.output.id, fps: job.options.subtitleFPS, title: job.input.baseName)
                .write(to: url, atomically: true, encoding: .utf8)
        }
        return [url]
    }

    // MARK: Reading

    static func read(_ url: URL, format: String, fps: Double) throws -> [Cue] {
        if format == "krc" { return try KRC.decode(Data(contentsOf: url)) }
        let text = try TextDecoding.string(from: url).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        switch format {
        case "srt", "vtt": return parseSRTorVTT(text)
        case "ass": return parseASS(text)
        case "smi": return parseSAMI(text)
        case "lrc": return parseLRC(text)
        case "ttml": return try parseTTML(Data(text.utf8))
        case "sub": return parseMicroDVD(text, fps: fps)
        default: throw ConversionError.unsupported(format)
        }
    }

    static func clock(_ s: String) -> Double? {
        let cleaned = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").map(String.init)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    static func parseSRTorVTT(_ text: String) -> [Cue] {
        var cues: [Cue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let timeIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2, let start = clock(parts[0]),
                  let end = clock(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(timeIndex + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: #"</?(c|v|lang|ruby|rt)[^>]*>"#, with: "", options: .regularExpression)
            cues.append(Cue(start: start, end: end, text: body))
        }
        return cues
    }

    static func parseASS(_ text: String) -> [Cue] {
        var format: [String] = ["Layer", "Start", "End", "Style", "Name", "MarginL", "MarginR", "MarginV", "Effect", "Text"]
        var cues: [Cue] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("Format:"), cues.isEmpty {
                let fields = line.dropFirst(7).components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if fields.contains("Text") { format = fields }
            }
            guard line.hasPrefix("Dialogue:") else { continue }
            let values = line.dropFirst(9).split(separator: ",", maxSplits: format.count - 1, omittingEmptySubsequences: false).map(String.init)
            guard values.count == format.count, let s = format.firstIndex(of: "Start"), let e = format.firstIndex(of: "End"),
                  let t = format.firstIndex(of: "Text"), let start = clock(values[s]), let end = clock(values[e]) else { continue }
            let body = values[t].replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
            cues.append(Cue(start: start, end: end, text: body.trimmingCharacters(in: .whitespaces)))
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func parseSAMI(_ text: String) -> [Cue] {
        guard let regex = try? NSRegularExpression(pattern: #"<SYNC[^>]*Start\s*=\s*"?(\d+)"?[^>]*>([\s\S]*?)(?=<SYNC|</BODY|$)"#, options: .caseInsensitive) else { return [] }
        let ns = text as NSString
        var raw: [(Double, String)] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let start = (Double(ns.substring(with: match.range(at: 1))) ?? 0) / 1000
            let body = HTMLTables.stripTags(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive))
            raw.append((start, body))
        }
        var cues: [Cue] = []
        for (index, item) in raw.enumerated() where !item.1.isEmpty {
            let end = index + 1 < raw.count ? raw[index + 1].0 : item.0 + 4
            cues.append(Cue(start: item.0, end: end, text: item.1))
        }
        return cues
    }

    static func parseLRC(_ text: String) -> [Cue] {
        var raw: [(Double, String)] = []
        var offset = 0.0
        for line in text.components(separatedBy: "\n") {
            if let match = line.firstMatch(of: /^\[offset:\s*([+-]?\d+)\]/) { offset = (Double(match.1) ?? 0) / 1000; continue }
            let stamps = line.matches(of: /\[(\d+):(\d+(?:[.:]\d+)?)\]/)
            guard !stamps.isEmpty else { continue }
            let body = line.replacing(/\[\d+:\d+(?:[.:]\d+)?\]/, with: "").replacing(/<\d+:\d+(?:\.\d+)?>/, with: "").trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                let seconds = (Double(stamp.1) ?? 0) * 60 + (Double(stamp.2.replacingOccurrences(of: ":", with: ".")) ?? 0) - offset
                raw.append((max(0, seconds), body))
            }
        }
        raw.sort { $0.0 < $1.0 }
        return raw.enumerated().compactMap { index, item in
            guard !item.1.isEmpty else { return nil }
            let end = index + 1 < raw.count ? raw[index + 1].0 : item.0 + 5
            return Cue(start: item.0, end: end, text: item.1)
        }
    }

    private final class TTMLParser: NSObject, XMLParserDelegate {
        var cues: [Cue] = []
        var frameRate = 30.0, tickRate = 10_000_000.0
        private var current: (Double, Double)?
        private var text = ""
        private var depth = 0

        func time(_ s: String?) -> Double? {
            guard var s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            for (suffix, factor) in [("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0)] where s.hasSuffix(suffix) {
                return Double(s.dropLast(suffix.count)).map { $0 * factor }
            }
            if s.hasSuffix("t") { return Double(s.dropLast()).map { $0 / tickRate } }
            if s.hasSuffix("f") { return Double(s.dropLast()).map { $0 / frameRate } }
            let parts = s.split(separator: ":")
            if parts.count == 4 { s = parts[0...2].joined(separator: ":"); return SubtitleConverter.clock(s).map { $0 + (Double(parts[3]) ?? 0) / frameRate } }
            return SubtitleConverter.clock(s)
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = name.components(separatedBy: ":").last ?? name
            if local == "tt" {
                frameRate = Double(attributes["ttp:frameRate"] ?? "") ?? frameRate
                tickRate = Double(attributes["ttp:tickRate"] ?? "") ?? tickRate
            }
            if local == "p", let begin = time(attributes["begin"]) {
                let end = time(attributes["end"]) ?? time(attributes["dur"]).map { begin + $0 } ?? begin + 3
                current = (begin, end); text = ""; depth = 0
            } else if current != nil {
                depth += 1
                if local == "br" { text += "\n" }
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if current != nil { text += string } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let local = name.components(separatedBy: ":").last ?? name
            if local == "p", let (s, e) = current {
                cues.append(Cue(start: s, end: e, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                current = nil
            }
        }
    }

    static func parseTTML(_ data: Data) throws -> [Cue] {
        let parser = XMLParser(data: data)
        let delegate = TTMLParser()
        parser.delegate = delegate
        guard parser.parse() else { throw ConversionError.failed("TTML non valido") }
        return delegate.cues
    }

    static func parseMicroDVD(_ text: String, fps: Double) -> [Cue] {
        var rate = fps
        return text.components(separatedBy: "\n").compactMap { line in
            guard let match = line.firstMatch(of: /^\{(\d+)\}\{(\d*)\}(.*)$/) else { return nil }
            let start = Double(match.1) ?? 0, end = Double(match.2) ?? start + rate * 3
            let body = String(match.3).replacing(/\{[^}]*\}/, with: "").replacingOccurrences(of: "|", with: "\n")
            if start <= 1, end <= 1, let declared = Double(body.trimmingCharacters(in: .whitespaces)) { rate = declared; return nil }
            return Cue(start: start / rate, end: end / rate, text: body)
        }
    }

    // MARK: Writing

    static func stamp(_ t: Double, separator: String = ",", hours: Bool = true) -> String {
        let ms = Int((t * 1000).rounded())
        let h = ms / 3_600_000, m = ms / 60_000 % 60, s = ms / 1000 % 60, f = ms % 1000
        return hours ? String(format: "%02d:%02d:%02d%@%03d", h, m, s, separator, f) : String(format: "%02d:%02d%@%03d", m, s, separator, f)
    }

    static func write(_ cues: [Cue], format: String, fps: Double, title: String) throws -> String {
        switch format {
        case "srt":
            return cues.enumerated().map { "\($0.offset + 1)\n\(stamp($0.element.start)) --> \(stamp($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
        case "vtt":
            return "WEBVTT\n\n" + cues.map { "\(stamp($0.start, separator: ".")) --> \(stamp($0.end, separator: "."))\n\($0.text)\n" }.joined(separator: "\n")
        case "ass":
            func t(_ v: Double) -> String {
                let cs = Int((v * 100).rounded())
                return String(format: "%d:%02d:%02d.%02d", cs / 360_000, cs / 6000 % 60, cs / 100 % 60, cs % 100)
            }
            return """
            [Script Info]
            Title: \(title)
            ScriptType: v4.00+
            PlayResX: 1920
            PlayResY: 1080

            [V4+ Styles]
            Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
            Style: Default,Helvetica Neue,64,&H00FFFFFF,&H000000FF,&H00000000,&H64000000,0,0,0,0,100,100,0,0,1,3,1,2,40,40,50,1

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

            """ + cues.map { "Dialogue: 0,\(t($0.start)),\(t($0.end)),Default,,0,0,0,,\($0.text.replacingOccurrences(of: "\n", with: "\\N"))" }.joined(separator: "\n") + "\n"
        case "smi":
            var out = "<SAMI>\n<HEAD><TITLE>\(title.xmlEscaped)</TITLE><STYLE TYPE=\"text/css\"><!--\nP { font-family: sans-serif; }\n.KRCC { Name: Default; lang: und; }\n--></STYLE></HEAD>\n<BODY>\n"
            for cue in cues {
                out += "<SYNC Start=\(Int(cue.start * 1000))><P Class=KRCC>\(cue.text.xmlEscaped.replacingOccurrences(of: "\n", with: "<br>"))\n"
                out += "<SYNC Start=\(Int(cue.end * 1000))><P Class=KRCC>&nbsp;\n"
            }
            return out + "</BODY>\n</SAMI>\n"
        case "lrc":
            return "[ti:\(title)]\n" + cues.map { cue in
                let cs = Int((cue.start * 100).rounded())
                return String(format: "[%02d:%02d.%02d]", cs / 6000, cs / 100 % 60, cs % 100) + cue.text.replacingOccurrences(of: "\n", with: " ")
            }.joined(separator: "\n") + "\n"
        case "ttml":
            return """
            <?xml version="1.0" encoding="UTF-8"?>
            <tt xmlns="http://www.w3.org/ns/ttml" xml:lang="und"><body><div>
            """ + cues.map { "<p begin=\"\(stamp($0.start, separator: "."))\" end=\"\(stamp($0.end, separator: "."))\">\($0.text.xmlEscaped.replacingOccurrences(of: "\n", with: "<br/>"))</p>" }.joined(separator: "\n") + "\n</div></body></tt>\n"
        case "sub":
            return "{1}{1}\(String(format: "%.3f", fps))\n" + cues.map {
                "{\(Int(($0.start * fps).rounded()))}{\(Int(($0.end * fps).rounded()))}\($0.text.replacingOccurrences(of: "\n", with: "|"))"
            }.joined(separator: "\n") + "\n"
        case "txt":
            return cues.map(\.text).joined(separator: "\n\n") + "\n"
        default:
            throw ConversionError.unsupported(format)
        }
    }
}

/// Kugou KRC: "krc1" + zlib stream XOR-ed with a fixed 16-byte key.
enum KRC {
    private static let key: [UInt8] = [64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105]

    static func decode(_ data: Data) throws -> [SubtitleConverter.Cue] {
        guard data.count > 4, String(decoding: data.prefix(4), as: UTF8.self) == "krc1" else { throw ConversionError.failed("File KRC non valido") }
        let xored = Data(data.dropFirst(4).enumerated().map { $0.element ^ key[$0.offset % key.count] })
        let text = try TextDecoding.string(from: Zlib.inflate(xored, format: .zlib))
        return text.components(separatedBy: .newlines).compactMap { line in
            guard let match = line.firstMatch(of: /^\[(\d+),(\d+)\](.*)$/) else { return nil }
            let start = (Double(match.1) ?? 0) / 1000, duration = (Double(match.2) ?? 0) / 1000
            let body = String(match.3).replacing(/<\d+,\d+,\d+>/, with: "")
            return SubtitleConverter.Cue(start: start, end: start + duration, text: body)
        }
    }

    static func encode(_ cues: [SubtitleConverter.Cue]) throws -> Data {
        let text = cues.map { cue in
            let start = Int(cue.start * 1000), duration = max(1, Int((cue.end - cue.start) * 1000))
            return "[\(start),\(duration)]<0,\(duration),0>\(cue.text.replacingOccurrences(of: "\n", with: " "))"
        }.joined(separator: "\r\n")
        let compressed = try Zlib.deflate(Data(text.utf8), format: .zlib)
        return Data("krc1".utf8) + Data(compressed.enumerated().map { $0.element ^ key[$0.offset % key.count] })
    }
}

import Foundation

enum VideoDownloadError: LocalizedError, Equatable {
    case invalidLink, componentsMissing, updateFailed(String), failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "Questo non è un link a un video di YouTube."
        case .componentsMissing: return "I componenti per il download mancano: reinstalla ToolKit."
        case .updateFailed(let why): return "Aggiornamento del motore non riuscito: \(why)."
        case .failed(let message): return message
        }
    }

    /// Turns yt-dlp's English diagnostics into something useful for the person reading them.
    static func from(stderr: String) -> VideoDownloadError {
        let line = stderr.split(separator: "\n").last { $0.hasPrefix("ERROR:") }.map(String.init) ?? stderr
        let text = line.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        if has("not a bot") { return .failed("YouTube chiede di confermare che non sei un robot. Riprova tra qualche minuto o da un'altra rete.") }
        if has("confirm your age", "age-restricted") { return .failed("Il video è riservato ai maggiorenni e richiede l'accesso a YouTube.") }
        if has("private video") { return .failed("Il video è privato.") }
        if has("members-only", "join this channel") { return .failed("Il video è riservato agli abbonati del canale.") }
        if has("not available in your country", "blocked it in your country", "geo") { return .failed("Il video non è disponibile nel tuo Paese.") }
        if has("drm") { return .failed("Il video è protetto da DRM e non si può scaricare.") }
        if has("premieres in", "live event will begin", "this live event") { return .failed("Il video non è ancora iniziato.") }
        if has("unavailable", "no longer available", "has been removed", "been terminated", "does not exist") { return .failed("Il video non esiste o è stato rimosso.") }
        if has("no space left") { return .failed("Spazio sul disco insufficiente.") }
        if has("getaddrinfo", "failed to resolve", "network is unreachable", "timed out", "connection", "nodename nor servname") {
            return .failed("YouTube non è raggiungibile: controlla la connessione a Internet.")
        }
        if has("429", "too many requests") { return .failed("YouTube ha limitato le richieste. Riprova tra qualche minuto.") }
        if has("403", "signature", "nsig", "requested format is not available", "unable to extract", "challenge") {
            return .failed("YouTube ha rifiutato la richiesta. Premi «Aggiorna motore» e riprova.")
        }
        let clean = line.replacingOccurrences(of: "ERROR: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(clean.isEmpty ? "Download non riuscito." : String(clean.prefix(300)))
    }
}

/// Accepts every usual form of YouTube address and reduces it to the video id, so nothing typed
/// by the user ever reaches the command line as it is.
enum YouTubeLink {
    static func videoID(in text: String) -> String? {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") { address = "https://" + address }
        guard let parts = URLComponents(string: address), ["http", "https"].contains(parts.scheme?.lowercased()),
              let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        var candidate: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            candidate = path.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "www.youtube-nocookie.com" {
            if path.first == "watch" || path.isEmpty {
                candidate = parts.queryItems?.first { $0.name == "v" }?.value
            } else if path.count >= 2, ["shorts", "live", "embed", "v", "e"].contains(path[0]) {
                candidate = path[1]
            }
        }
        guard let id = candidate, id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        return id
    }

    static func watchURL(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }
}

// MARK: - What yt-dlp reports

struct VideoInfo: Decodable, Sendable {
    struct Format: Decodable, Sendable {
        let format_id: String
        let ext: String?
        let vcodec: String?, acodec: String?
        let width: Double?, height: Double?, fps: Double?
        let dynamic_range: String?
        let tbr: Double?, abr: Double?, asr: Double?
        let audio_channels: Double?
        let filesize: Double?, filesize_approx: Double?
        let language: String?
        let language_preference: Double?
        let `protocol`: String?
        let has_drm: Bool?
    }
    struct Subtitle: Decodable, Sendable { let ext: String?; let name: String? }

    let id: String
    let title: String
    let channel: String?, uploader: String?
    let description: String?
    let duration: Double?
    let view_count: Double?, like_count: Double?
    let upload_date: String?
    let thumbnail: String?
    let live_status: String?
    let language: String?
    let formats: [Format]?
    let subtitles: [String: [Subtitle]]?
    let automatic_captions: [String: [Subtitle]]?

    var author: String { channel ?? uploader ?? "Autore sconosciuto" }
    var isLive: Bool { live_status == "is_live" || live_status == "is_upcoming" || live_status == "post_live" }
    var uploadDate: Date? {
        guard let upload_date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.date(from: upload_date)
    }
}

// MARK: - Choices offered to the user

struct VideoTrack: Identifiable, Hashable, Sendable {
    enum Codec: String, Sendable {
        case h264 = "H.264", hevc = "HEVC", vp9 = "VP9", av1 = "AV1", other = "Altro"
        init(_ name: String) {
            switch name.prefix(4).lowercased() {
            case "avc1", "h264": self = .h264
            case "hvc1", "hev1": self = .hevc
            case "vp9", "vp09", "vp9.": self = .vp9
            case "av01": self = .av1
            default: self = .other
            }
        }
        /// Order of preference at the same resolution: what every Mac and iPhone plays comes first.
        var rank: Int { [.h264: 0, .hevc: 1, .av1: 2, .vp9: 3, .other: 4][self]! }
    }

    let id: String
    let lines: Int          // 1080 for both 1920×1080 and a vertical 1080×1920
    let fps: Int
    let isHDR: Bool
    let codec: Codec
    let bitrate: Double
    let bytes: Int64?
    let hasAudio: Bool

    var resolution: String {
        let name = lines >= 4320 ? " 8K" : lines >= 2160 ? " 4K" : ""
        return "\(lines)p\(fps > 30 ? "\(fps)" : "")\(name)\(isHDR ? " HDR" : "")"
    }
    var label: String { ([resolution, codec.rawValue] + (bytes.map { [ByteFormatter.string($0)] } ?? [])).joined(separator: " · ") }
}

struct AudioTrack: Identifiable, Hashable, Sendable {
    enum Codec: String, Sendable {
        case aac = "AAC", opus = "Opus", ac3 = "Dolby Digital", eac3 = "Dolby Digital Plus", other = "Altro"
        init(_ name: String) {
            let name = name.lowercased()
            if name.hasPrefix("mp4a") || name.hasPrefix("aac") { self = .aac }
            else if name.hasPrefix("opus") { self = .opus }
            else if name.hasPrefix("ec-3") || name.hasPrefix("eac3") { self = .eac3 }
            else if name.hasPrefix("ac-3") || name.hasPrefix("ac3") { self = .ac3 }
            else { self = .other }
        }
    }

    let id: String
    let codec: Codec
    let kbps: Int
    let channels: Int
    let language: String?
    let isOriginal: Bool
    let bytes: Int64?

    var label: String {
        var parts = ["\(kbps) kbps", codec.rawValue]
        if channels > 2 { parts.append("\(channels - 1).1 canali") }
        if let language { parts.append(LanguageName.italian(language) + (isOriginal ? " (originale)" : "")) }
        if let bytes { parts.append(ByteFormatter.string(bytes)) }
        return parts.joined(separator: " · ")
    }
}

struct SubtitleTrack: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case manual, automatic, translated }
    let code: String
    let kind: Kind
    var id: String { (kind == .manual ? "m:" : "a:") + code }
    var languageCode: String { code.replacingOccurrences(of: "-orig", with: "") }
    var label: String { LanguageName.italian(languageCode) + (kind == .automatic ? " (automatici)" : "") }
}

enum LanguageName {
    static func italian(_ code: String) -> String {
        let name = Locale(identifier: "it").localizedString(forIdentifier: code.replacingOccurrences(of: "-", with: "_")) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension VideoInfo {
    private func size(_ f: Format) -> Int64? { (f.filesize ?? f.filesize_approx).map { Int64($0) } }
    /// Direct files are preferred over HLS copies of the same track: exact size and faster download.
    private func isDirect(_ f: Format) -> Bool { !(f.protocol ?? "").contains("m3u8") }

    /// One entry per resolution, frame rate, dynamic range and codec; best first.
    var videoTracks: [VideoTrack] {
        let all = (formats ?? []).filter { $0.has_drm != true && ($0.vcodec ?? "none") != "none" && $0.height != nil }
        let separate = all.filter { ($0.acodec ?? "none") == "none" }
        var best: [String: (VideoTrack, Bool)] = [:]
        for f in separate.isEmpty ? all : separate {
            let lines = Int(min(f.width ?? f.height!, f.height!))
            let track = VideoTrack(id: f.format_id, lines: lines, fps: Int((f.fps ?? 0).rounded()),
                                   isHDR: (f.dynamic_range ?? "SDR") != "SDR", codec: .init(f.vcodec!),
                                   bitrate: f.tbr ?? 0, bytes: size(f), hasAudio: (f.acodec ?? "none") != "none")
            let key = "\(lines)|\(max(track.fps, 30))|\(track.isHDR)|\(track.codec)"
            if let current = best[key], (current.1 && !isDirect(f)) || (current.1 == isDirect(f) && current.0.bitrate >= track.bitrate) { continue }
            best[key] = (track, isDirect(f))
        }
        return best.values.map(\.0).sorted {
            ($1.lines, $1.fps, $1.isHDR ? 1 : 0, $0.codec.rank) < ($0.lines, $0.fps, $0.isHDR ? 1 : 0, $1.codec.rank)
        }
    }

    /// One entry per codec, bitrate, channel layout and language; original language and best quality first.
    var audioTracks: [AudioTrack] {
        let usable = (formats ?? []).filter {
            $0.has_drm != true && ($0.vcodec ?? "none") == "none" && ($0.acodec ?? "none") != "none" && !$0.format_id.contains("-drc")
        }
        let direct = usable.filter(isDirect)
        let languages = Set(usable.compactMap(\.language))
        var seen = Set<String>()
        return (direct.isEmpty ? usable : direct).map { f in
            AudioTrack(id: f.format_id, codec: .init(f.acodec!), kbps: Int((f.abr ?? f.tbr ?? 0).rounded()), channels: Int(f.audio_channels ?? 2),
                       language: languages.count > 1 ? f.language : nil, isOriginal: (f.language_preference ?? 0) > 0, bytes: size(f))
        }
        .sorted { ($0.isOriginal ? 1 : 0, $0.kbps) > ($1.isOriginal ? 1 : 0, $1.kbps) }
        .filter { seen.insert("\($0.codec)|\($0.kbps)|\($0.channels)|\($0.language ?? "")").inserted }
    }

    /// Subtitles written by the author, then YouTube's automatic ones, then its machine translations.
    var subtitleTracks: [SubtitleTrack] {
        let manual = (subtitles ?? [:]).keys.filter { $0 != "live_chat" }
        let automatic = (automatic_captions ?? [:]).keys
        let originals = Set(automatic.filter { $0.hasSuffix("-orig") })
        let spoken = originals.isEmpty ? Set(automatic.filter { $0 == language || automatic.count < 20 }) : originals
        let byName: (SubtitleTrack, SubtitleTrack) -> Bool = { $0.label.localizedCompare($1.label) == .orderedAscending }
        let authored = manual.map { SubtitleTrack(code: $0, kind: .manual) }.sorted(by: byName)
        let machine = spoken.filter { !manual.contains($0) }.map { SubtitleTrack(code: $0, kind: .automatic) }.sorted(by: byName)
        let translated = automatic.filter { !spoken.contains($0) && !originals.contains($0 + "-orig") && !manual.contains($0) }
            .map { SubtitleTrack(code: $0, kind: .translated) }.sorted(by: byName)
        return authored + machine + translated
    }
}

// MARK: - Request

enum DownloadMode: String, CaseIterable, Identifiable, Sendable {
    case video, audio, subtitles
    var id: String { rawValue }
    var title: String { ["video": "Video", "audio": "Solo audio", "subtitles": "Solo sottotitoli"][rawValue]! }
    var symbol: String { ["video": "film", "audio": "waveform", "subtitles": "captions.bubble"][rawValue]! }
}

enum VideoContainer: String, CaseIterable, Identifiable, Sendable {
    case mp4, mkv, webm
    var id: String { rawValue }

    func accepts(_ track: VideoTrack) -> Bool {
        switch self {
        case .mp4: return track.codec != .other
        case .mkv: return true
        case .webm: return track.codec == .vp9 || track.codec == .av1
        }
    }
    func accepts(_ track: AudioTrack) -> Bool {
        switch self {
        case .mp4: return [.aac, .ac3, .eac3].contains(track.codec)
        case .mkv: return true
        case .webm: return track.codec == .opus
        }
    }
}

enum AudioOutput: String, CaseIterable, Identifiable, Sendable {
    case m4a, mp3, opus, wav
    var id: String { rawValue }
}

enum SubtitleOutput: String, CaseIterable, Identifiable, Sendable {
    case srt, vtt, ass
    var id: String { rawValue }
}

struct DownloadRequest: Sendable {
    enum Content: Sendable {
        case video(VideoTrack, audio: AudioTrack?, container: VideoContainer, subtitle: SubtitleTrack?, embedSubtitle: Bool)
        case audio(AudioTrack, output: AudioOutput)
        case subtitles(SubtitleTrack, output: SubtitleOutput)
    }
    let videoID: String
    let content: Content
    let destination: URL

    var fileExtension: String {
        switch content {
        case .video(_, _, let container, _, _): return container.rawValue
        case .audio(_, let output): return output.rawValue
        case .subtitles(_, let output): return output.rawValue
        }
    }
}

struct DownloadProgress: Sendable, Equatable {
    var fraction: Double?
    var stage: String
    var detail = ""
}

extension String {
    /// A title turned into a file name: no separators or control characters, sensible length.
    var asFileName: String {
        var name = replacingOccurrences(of: ":", with: " -").replacingOccurrences(of: "/", with: "-")
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Video" : name
    }
}

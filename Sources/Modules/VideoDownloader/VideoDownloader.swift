import Foundation

/// Talks to the embedded yt-dlp. Everything is downloaded into a scratch folder and moved to the
/// destination only when complete, so a failed or cancelled download never leaves partial files.
enum VideoDownloader {
    private static func baseArguments() throws -> (URL, [String]) {
        guard let engine = EmbeddedHelpers.ytDlp?.url, let quickJS = EmbeddedHelpers.tool("qjs"),
              EmbeddedHelpers.tool("ffmpeg") != nil else { throw VideoDownloadError.componentsMissing }
        let cache = FileSystemPaths.inHome("Library/Caches/\(Bundle.main.bundleIdentifier ?? "app.toolkit.suite")/yt-dlp")
        return (engine, ["--ignore-config", "--no-playlist", "--color", "never", "--socket-timeout", "20",
                         "--no-js-runtimes", "--js-runtimes", "quickjs:" + quickJS.path(percentEncoded: false),
                         "--ffmpeg-location", EmbeddedHelpers.folder.path(percentEncoded: false),
                         "--cache-dir", cache.path(percentEncoded: false)])
    }

    // MARK: Information

    static func info(for videoID: String) async throws -> VideoInfo {
        let (engine, base) = try baseArguments()
        let output = try await ProcessStreamer.run(engine, arguments: base + ["--dump-single-json", YouTubeLink.watchURL(videoID)])
        guard output.succeeded else { throw VideoDownloadError.from(stderr: output.stderrString) }
        do {
            return try JSONDecoder().decode(VideoInfo.self, from: output.stdout)
        } catch {
            throw VideoDownloadError.failed("Risposta di YouTube non riconosciuta. Premi «Aggiorna motore» e riprova.")
        }
    }

    // MARK: Download

    /// Returns the files created: the chosen one first, then separate subtitles if requested.
    static func download(_ request: DownloadRequest, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> [URL] {
        let (engine, base) = try baseArguments()
        let scratch = try FileSystemPaths.makeScratchDirectory("download")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "ToolKit: download richiesto dall'utente")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        var arguments = base + ["--newline", "--no-mtime", "--retries", "5", "--fragment-retries", "5", "--concurrent-fragments", "4",
                                "--progress-template", "download:TK|%(info.format_id)s|%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s",
                                "--output", scratch.path(percentEncoded: false) + "/video.%(ext)s"]
        var expected: [String: Double] = [:]
        switch request.content {
        case let .video(video, audio, container, subtitle, embed):
            arguments += ["--format", [video.id, audio?.id].compactMap { $0 }.joined(separator: "+"),
                          "--merge-output-format", container.rawValue, "--remux-video", container.rawValue, "--embed-metadata"]
            expected[video.id] = Double(video.bytes ?? 0)
            if let audio { expected[audio.id] = Double(audio.bytes ?? 0) }
            if let subtitle {
                arguments += subtitleArguments(subtitle, convertTo: container == .webm && embed ? "vtt" : "srt")
                if embed { arguments.append("--embed-subs") }
            }
        case let .audio(track, output):
            arguments += ["--format", track.id, "--extract-audio", "--audio-format", output.rawValue, "--audio-quality", "0", "--embed-metadata"]
            if output != .wav { arguments += ["--embed-thumbnail", "--convert-thumbnails", "jpg"] }
            expected[track.id] = Double(track.bytes ?? 0)
        case let .subtitles(track, output):
            arguments += ["--skip-download"] + subtitleArguments(track, convertTo: output.rawValue)
        }
        arguments.append(YouTubeLink.watchURL(request.videoID))

        progress(DownloadProgress(fraction: nil, stage: "Contatto YouTube…"))
        let parser = ProgressParser(expected: expected)
        var output = try await ProcessStreamer.run(engine, arguments: arguments) { line in
            if let update = parser.consume(line) { progress(update) }
        }
        // YouTube refuses machine-translated subtitles at random (HTTP 429). They are requested before
        // the video, so trying again costs little.
        for pause in [4, 8, 15, 25] where subtitlesWereRefused(output) {
            progress(DownloadProgress(fraction: nil, stage: "YouTube sta limitando i sottotitoli: riprovo tra \(pause) secondi…"))
            try await Task.sleep(for: .seconds(pause))
            output = try await ProcessStreamer.run(engine, arguments: arguments) { line in
                if let update = parser.consume(line) { progress(update) }
            }
        }
        if subtitlesWereRefused(output) {
            throw VideoDownloadError.failed("YouTube sta limitando questi sottotitoli. Riprova tra qualche minuto, oppure scegli un'altra lingua.")
        }
        guard output.succeeded else { throw VideoDownloadError.from(stderr: output.stderrString) }
        progress(DownloadProgress(fraction: 1, stage: "Salvataggio…"))
        return try collect(request, from: scratch, stderr: output.stderrString)
    }

    private static func subtitlesWereRefused(_ output: ProcessOutput) -> Bool {
        !output.succeeded && output.stderrString.contains("Unable to download video subtitles") && output.stderrString.contains("429")
    }

    private static func subtitleArguments(_ track: SubtitleTrack, convertTo format: String) -> [String] {
        [track.kind == .manual ? "--write-subs" : "--write-auto-subs", "--sub-langs", "^" + NSRegularExpression.escapedPattern(for: track.code) + "$",
         "--sub-format", "srt/vtt/best", "--convert-subs", format]
    }

    private static func collect(_ request: DownloadRequest, from scratch: URL, stderr: String) throws -> [URL] {
        let produced = DirectorySizer.children(of: scratch)
        func file(_ ext: String) -> URL? { produced.first { $0.pathExtension.lowercased() == ext && $0.logicalFileSize > 0 } }
        guard let main = file(request.fileExtension) else {
            if case .subtitles = request.content {
                throw VideoDownloadError.failed("YouTube non ha fornito questi sottotitoli.")
            }
            throw VideoDownloadError.from(stderr: stderr)
        }
        var results = [try save(main, to: request.destination)]
        if case let .video(_, _, _, subtitle?, embed) = request.content, !embed {
            guard let subtitles = file("srt") else {
                throw VideoDownloadError.failed("Il video è stato salvato, ma YouTube non ha fornito i sottotitoli.")
            }
            let name = request.destination.deletingPathExtension().lastPathComponent + ".\(subtitle.languageCode).srt"
            let beside = FileSystemPaths.uniqueURL(for: request.destination.deletingLastPathComponent().appending(path: name))
            results.append(try save(subtitles, to: beside))
        }
        return results
    }

    /// The save panel already asked before replacing a file; the old one goes to the Trash anyway.
    private static func save(_ file: URL, to destination: URL) throws -> URL {
        let fm = FileManager.default
        if destination.fileExists { try fm.trashItem(at: destination, resultingItemURL: nil) }
        try fm.moveItem(at: file, to: destination)
        return destination
    }
}

/// Turns yt-dlp's output into one overall progress, summing the separate video and audio files.
final class ProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private let expected: [String: Double]
    private var done: [String: Double] = [:]
    private var totals: [String: Double] = [:]

    init(expected: [String: Double]) { self.expected = expected }

    func consume(_ line: String) -> DownloadProgress? {
        lock.lock(); defer { lock.unlock() }
        if line.hasPrefix("TK|") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { return nil }
            // While merging formats the id reads "299+140"; each file reports its own id.
            let id = fields[1]
            done[id] = Double(fields[2]) ?? done[id] ?? 0
            totals[id] = Double(fields[3]) ?? expected[id] ?? 0
            let total = Set(expected.keys).union(totals.keys).reduce(0.0) { $0 + (totals[$1] ?? expected[$1] ?? 0) }
            let received = done.values.reduce(0, +)
            var detail = [ByteFormatter.string(Int64(received)) + (total > 0 ? " di " + ByteFormatter.string(Int64(total)) : "")]
            if let speed = Double(fields[4]) { detail.append(ByteFormatter.string(Int64(speed)) + "/s") }
            return DownloadProgress(fraction: total > 0 ? min(received / total, 1) : nil, stage: "Download in corso…", detail: detail.joined(separator: " · "))
        }
        for (prefix, stage) in [("[Merger]", "Unisco audio e video…"), ("[ExtractAudio]", "Creo il file audio…"), ("[EmbedSubtitle]", "Incorporo i sottotitoli…"),
                                ("[SubtitlesConvertor]", "Converto i sottotitoli…"), ("[VideoRemuxer]", "Preparo il file…")] where line.hasPrefix(prefix) {
            return DownloadProgress(fraction: nil, stage: stage)
        }
        return nil
    }
}

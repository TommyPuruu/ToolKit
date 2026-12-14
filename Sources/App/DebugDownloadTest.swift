#if DEBUG
import AppKit
import AVFoundation
import Foundation

/// Debug-only check of the video downloader against YouTube: `ToolKit --selftest-download <folder>`.
@MainActor
enum DebugDownloadTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--selftest-download"), flag + 1 < args.count else { return }
        let folder = URL(filePath: args[flag + 1], directoryHint: .isDirectory)
        Task { await run(in: folder); exit(0) }
    }

    nonisolated private static func log(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    private static func check(_ ok: Bool, _ text: String) { log((ok ? "OK   " : "FAIL ") + text) }

    private static func probe(_ url: URL) async -> String {
        guard let ffprobe = EmbeddedHelpers.tool("ffprobe"),
              let output = try? await ProcessRunner.run(ffprobe, arguments: ["-v", "error", "-show_entries", "stream=codec_type,codec_name,height:format=duration",
                                                                             "-of", "csv=p=0", url.path(percentEncoded: false)]) else { return "?" }
        return output.stdoutString.split(separator: "\n").joined(separator: " ")
    }

    static func run(in root: URL) async {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        log("== Link")
        let id = "jNQXAC9IVRw"
        for link in ["https://www.youtube.com/watch?v=\(id)", "youtu.be/\(id)?si=abc", "https://m.youtube.com/watch?list=PL1&v=\(id)&t=3s", "https://youtube.com/shorts/\(id)",
                     "https://www.youtube.com/live/\(id)?feature=share", "  https://music.youtube.com/watch?v=\(id)  "] {
            check(YouTubeLink.videoID(in: link) == id, "accettato \(link)")
        }
        for link in ["https://vimeo.com/123", "https://notyoutube.com/watch?v=\(id)", "https://youtube.com.evil.it/watch?v=\(id)", "--exec rm", "https://www.youtube.com/playlist?list=PL1",
                     "file:///etc/passwd", "https://www.youtube.com/watch?v=corto"] {
            check(YouTubeLink.videoID(in: link) == nil, "rifiutato \(link)")
        }
        log("== Nomi file")
        check("AC/DC: Live\n \"2024\"".asFileName == "AC-DC - Live \"2024\"", "AC/DC: Live → \("AC/DC: Live\n \"2024\"".asFileName)")
        check("...".asFileName == "Video" && String(repeating: "è🎬", count: 200).asFileName.utf8.count <= 200, "titoli vuoti o lunghissimi")

        log("== Scelta delle tracce (dati di prova)")
        let sample = """
        {"id":"x","title":"t","formats":[
        {"format_id":"a","vcodec":"avc1.6","acodec":"none","width":1080,"height":1920,"fps":30,"tbr":2000,"protocol":"https"},
        {"format_id":"b","vcodec":"avc1.6","acodec":"none","width":1080,"height":1920,"fps":30,"tbr":9000,"protocol":"m3u8_native"},
        {"format_id":"c","vcodec":"av01.0","acodec":"none","width":1080,"height":1920,"fps":60,"dynamic_range":"HDR10","tbr":3000,"protocol":"https"},
        {"format_id":"d","vcodec":"avc1","acodec":"none","width":1920,"height":1080,"has_drm":true,"protocol":"https"},
        {"format_id":"it","vcodec":"none","acodec":"mp4a.40.2","abr":128,"language":"it","language_preference":-1,"protocol":"https"},
        {"format_id":"en","vcodec":"none","acodec":"mp4a.40.2","abr":128,"language":"en-US","language_preference":10,"protocol":"https"},
        {"format_id":"en-drc","vcodec":"none","acodec":"mp4a.40.2","abr":128,"language":"en-US","language_preference":10,"protocol":"https"}]}
        """
        if let info = try? JSONDecoder().decode(VideoInfo.self, from: Data(sample.utf8)) {
            check(info.videoTracks.map(\.id) == ["c", "a"], "verticale, HDR, DRM e copie HLS: \(info.videoTracks.map(\.label))")
            check(info.audioTracks.map(\.id) == ["en", "it"], "doppiaggi, originale per primo: \(info.audioTracks.map(\.label))")
        } else { check(false, "lettura dati di prova") }

        log("== Informazioni")
        log("motore yt-dlp \(EmbeddedHelpers.ytDlp?.version ?? "assente") in \(EmbeddedHelpers.ytDlp?.url.path(percentEncoded: false) ?? "-")")
        guard let short = try? await VideoDownloader.info(for: id), let long = try? await VideoDownloader.info(for: "aqz-KE-bpKQ") else { log("FAIL lettura informazioni"); return }
        for info in [short, long] {
            check(info.view_count ?? 0 > 0 && info.like_count ?? 0 > 0 && info.duration ?? 0 > 0 && info.thumbnail != nil && !(info.description ?? "").isEmpty,
                  "\(info.title) · \(info.author) · \(Int(info.duration ?? 0))s · \(Int(info.view_count ?? 0)) visual. · \(Int(info.like_count ?? 0)) mi piace")
            log("     video: \(info.videoTracks.map(\.label))")
            log("     audio: \(info.audioTracks.map(\.label))")
            log("     sottotitoli: \(info.subtitleTracks.prefix(6).map(\.label)) (\(info.subtitleTracks.count))")
        }
        check(Set(long.videoTracks.map(\.lines)).isSuperset(of: [2160, 1440, 1080, 720, 480, 360]), "qualità da 360p a 4K elencate")

        log("== Download")
        let audio = short.audioTracks, aac = audio.first { $0.codec == .aac }!, opus = audio.first { $0.codec == .opus }!
        let h264 = short.videoTracks.first { $0.codec == .h264 }!, vp9 = short.videoTracks.first { $0.codec == .vp9 }!
        let english = short.subtitleTracks.first { $0.code == "en" }
        var jobs: [(String, DownloadRequest.Content, String)] = [
            ("mp4", .video(h264, audio: aac, container: .mp4, subtitle: nil, embedSubtitle: true), "video,audio"),
            ("mp4 sottotitoli dentro", .video(h264, audio: aac, container: .mp4, subtitle: english, embedSubtitle: true), "video,audio,subtitle"),
            ("mkv sottotitoli a parte", .video(vp9, audio: opus, container: .mkv, subtitle: english, embedSubtitle: false), "video,audio"),
            ("webm sottotitoli dentro", .video(vp9, audio: opus, container: .webm, subtitle: english, embedSubtitle: true), "video,audio,subtitle"),
            ("mp4 senza audio", .video(h264, audio: nil, container: .mp4, subtitle: nil, embedSubtitle: true), "video"),
        ]
        for output in AudioOutput.allCases { jobs.append(("solo audio \(output)", .audio(output == .opus ? opus : aac, output: output), "audio")) }
        jobs.append(("m4a da Opus", .audio(opus, output: .m4a), "audio"))
        if let english { for output in SubtitleOutput.allCases { jobs.append(("sottotitoli \(output)", .subtitles(english, output: output), "")) } }
        for (index, job) in jobs.enumerated() {
            var request = DownloadRequest(videoID: id, content: job.1, destination: root)
            request = DownloadRequest(videoID: id, content: job.1, destination: root.appending(path: "\(index) – \(job.0).\(request.fileExtension)"))
            let updates = Counter()
            do {
                let start = Date()
                let files = try await VideoDownloader.download(request) { if $0.fraction != nil { _ = updates.increment() } }
                let streams = await probe(files[0])
                let wanted = job.2.split(separator: ",").allSatisfy { streams.contains($0) } && (job.2.contains("audio") || !streams.contains("audio"))
                let separate = job.0.contains("a parte") ? files.count == 2 && files[1].logicalFileSize > 0 : files.count == 1
                check(files[0].logicalFileSize > 0 && wanted && separate, "\(job.0): \(files.map { "\($0.lastPathComponent) \($0.logicalFileSize)B" }) [\(streams)] \(updates.increment() - 1) avanzamenti, \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
            } catch { check(false, "\(job.0): \(error.localizedDescription)") }
        }

        check((try? await AVURLAsset(url: root.appending(path: "1 – mp4 sottotitoli dentro.mp4")).load(.isPlayable)) == true, "MP4 riproducibile da QuickTime (AVFoundation)")
        for (name, track) in [("automatici", long.subtitleTracks.first { $0.kind == .automatic }), ("tradotti in italiano", long.subtitleTracks.first { $0.code == "it" })] {
            guard let track else { check(false, "sottotitoli \(name) assenti"); continue }
            let target = root.appending(path: "\(name).srt")
            do {
                _ = try await VideoDownloader.download(DownloadRequest(videoID: "aqz-KE-bpKQ", content: .subtitles(track, output: .srt), destination: target)) { if $0.stage.contains("riprovo") { log("     \($0.stage)") } }
                check((try? String(contentsOf: target, encoding: .utf8))?.contains("-->") == true, "sottotitoli \(name): \(target.logicalFileSize)B")
            } catch { check(error.localizedDescription.contains("limitando"), "sottotitoli \(name): \(error.localizedDescription)") }
        }

        log("== Sostituzione, annullamento, errori")
        let existing = root.appending(path: "esistente.srt")
        try? "vecchio".write(to: existing, atomically: true, encoding: .utf8)
        if let english {
            _ = try? await VideoDownloader.download(DownloadRequest(videoID: id, content: .subtitles(english, output: .srt), destination: existing)) { _ in }
            check((try? String(contentsOf: existing, encoding: .utf8))?.contains("-->") == true, "file esistente sostituito")
        }
        let big = root.appending(path: "annullato.mp4")
        let heavy = long.videoTracks.first { $0.lines == 2160 }!
        let task = Task.detached {
            try await VideoDownloader.download(DownloadRequest(videoID: "aqz-KE-bpKQ", content: .video(heavy, audio: nil, container: .mp4, subtitle: nil, embedSubtitle: true), destination: big)) { _ in }
        }
        try? await Task.sleep(for: .seconds(14))
        let before = DirectorySizer.allocatedSize(of: FileManager.default.temporaryDirectory.appending(path: "ToolKit"))
        task.cancel()
        let result = await task.result
        var cancelled = false
        if case .failure(let error) = result { cancelled = error is CancellationError }
        let left = DirectorySizer.allocatedSize(of: FileManager.default.temporaryDirectory.appending(path: "ToolKit"))
        let survivors = (try? await ProcessRunner.run(URL(filePath: "/usr/bin/pgrep"), arguments: ["-f", "yt-dlp_macos"]))?.stdoutString ?? ""
        check(cancelled && !big.fileExists && before > 1_000_000 && left < 100_000 && survivors.isEmpty, "annullato dopo \(ByteFormatter.string(before)), residui \(left)B, processi [\(survivors.trimmingCharacters(in: .newlines))]")
        do { _ = try await VideoDownloader.info(for: "aaaaaaaaaaa"); check(false, "video inesistente") } catch { check(error is VideoDownloadError, "video inesistente: \(error.localizedDescription)") }
        do { let r = try await EmbeddedHelpers.updateYtDlp(); check(true, "controllo aggiornamenti: \(r)") } catch { check(false, "aggiornamento: \(error.localizedDescription)") }
        log("== FINE")
    }
}
#endif

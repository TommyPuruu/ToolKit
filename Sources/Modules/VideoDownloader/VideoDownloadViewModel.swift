import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class VideoDownloadViewModel {
    enum Phase { case idle, loading, loaded(VideoInfo), failed(String) }
    enum Job { case none, running(DownloadProgress), done([URL]), failed(String) }

    var link = "" { didSet { if link != oldValue { linkChanged() } } }
    private(set) var phase: Phase = .idle
    private(set) var job: Job = .none
    private(set) var engineMessage: (InlineBanner.Style, String)?
    private(set) var isUpdating = false
    private(set) var engineVersion = EmbeddedHelpers.ytDlp?.version ?? "non disponibile"

    // Choices
    var mode: DownloadMode = .video
    var container: VideoContainer = .mp4 { didSet { if container != oldValue { pickCompatibleTracks() } } }
    var audioOutput: AudioOutput = .m4a { didSet { if audioOutput != oldValue { pickAudioForOutput() } } }
    var subtitleOutput: SubtitleOutput = .srt
    var videoID: String?
    var audioID: String?          // nil = video without sound
    var soundtrackID: String?     // "Solo audio"
    var subtitleID: String?       // nil = none (video mode)
    var embedSubtitle = true

    private(set) var videoTracks: [VideoTrack] = []
    private(set) var audioTracks: [AudioTrack] = []
    private(set) var subtitleTracks: [SubtitleTrack] = []

    private var loadedVideoID: String?
    private var suggestedVideoID: String?   // last quality picked by the app rather than by the user
    private var loadTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?

    var info: VideoInfo? { if case .loaded(let info) = phase { return info }; return nil }
    var isDownloading: Bool { if case .running = job { return true }; return false }
    var containerVideoTracks: [VideoTrack] { videoTracks.filter(container.accepts) }
    var containerAudioTracks: [AudioTrack] { audioTracks.filter(container.accepts) }
    var selectedVideo: VideoTrack? { containerVideoTracks.first { $0.id == videoID } }
    var selectedAudio: AudioTrack? { containerAudioTracks.first { $0.id == audioID } }
    var selectedSubtitle: SubtitleTrack? { subtitleTracks.first { $0.id == subtitleID } }

    var estimatedBytes: Int64? {
        switch mode {
        case .video:
            guard let video = selectedVideo?.bytes else { return nil }
            return video + (selectedAudio?.bytes ?? 0)
        case .audio: return audioTracks.first { $0.id == soundtrackID }?.bytes
        case .subtitles: return nil
        }
    }

    /// QuickTime plays H.264 and HEVC everywhere; AV1 and VP9 depend on the Mac and the player.
    var compatibilityNote: String? {
        if mode != .audio, selectedSubtitle?.kind == .translated { return "YouTube limita spesso le traduzioni automatiche: se non arrivano, riprova più tardi o scegli la lingua originale." }
        guard mode == .video, let codec = selectedVideo?.codec else { return nil }
        if container != .mp4 { return "I file .\(container.rawValue) non si aprono con QuickTime: serve un lettore come VLC o IINA." }
        switch codec {
        case .av1: return "AV1 si apre con QuickTime solo sui Mac con chip M3 o successivi; altrove serve VLC o IINA."
        case .vp9: return "VP9 non si apre con QuickTime: serve un lettore come VLC o IINA."
        default: return nil
        }
    }

    // MARK: Link

    private func linkChanged() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { reset(); return }
        guard let id = YouTubeLink.videoID(in: text) else {
            loadTask?.cancel()
            loadedVideoID = nil
            // While someone is still typing there is nothing to complain about yet.
            phase = text.count > 12 ? .failed(VideoDownloadError.invalidLink.localizedDescription) : .idle
            return
        }
        if id != loadedVideoID { load(id) }
    }

    func reload() { if let id = YouTubeLink.videoID(in: link) { load(id) } }

    private func reset() {
        loadTask?.cancel()
        loadedVideoID = nil
        phase = .idle
        if !isDownloading { job = .none }
    }

    private func load(_ id: String) {
        loadTask?.cancel()
        loadedVideoID = id
        phase = .loading
        if !isDownloading { job = .none }
        loadTask = Task {
            do {
                let info = try await VideoDownloader.info(for: id)
                guard !Task.isCancelled, loadedVideoID == id else { return }
                if info.isLive { throw VideoDownloadError.failed("Le dirette si possono scaricare solo quando sono finite.") }
                prepareChoices(info)
                phase = .loaded(info)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, loadedVideoID == id else { return }
                loadedVideoID = nil
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func prepareChoices(_ info: VideoInfo) {
        videoTracks = info.videoTracks
        audioTracks = info.audioTracks
        subtitleTracks = info.subtitleTracks
        subtitleID = nil
        videoID = nil
        audioID = nil
        if videoTracks.isEmpty { mode = .audio }
        if mode == .subtitles && subtitleTracks.isEmpty { mode = .video }
        pickCompatibleTracks()
        pickAudioForOutput()
    }

    /// Default: the highest resolution up to 1080p in the most compatible codec, with the best audio.
    private func pickCompatibleTracks() {
        if selectedVideo == nil || videoID == suggestedVideoID {
            // Changing format keeps the resolution but moves to the codec that suits it best.
            let tracks = containerVideoTracks, limit = videoTracks.first { $0.id == videoID }?.lines ?? 1080
            videoID = (tracks.first { $0.lines <= limit } ?? tracks.last)?.id
            suggestedVideoID = videoID
        }
        if selectedAudio == nil { audioID = containerAudioTracks.first { $0.channels <= 2 }?.id ?? containerAudioTracks.first?.id }
    }

    /// The same codec as the output avoids a second lossy conversion.
    private func pickAudioForOutput() {
        let native: AudioTrack.Codec? = [.m4a: .aac, .opus: .opus][audioOutput]
        let stereo = audioTracks.filter { $0.channels <= 2 }
        soundtrackID = (stereo.first { $0.codec == native } ?? stereo.first ?? audioTracks.first)?.id
    }

    // MARK: Download

    var canDownload: Bool {
        guard info != nil, !isDownloading else { return false }
        switch mode {
        case .video: return selectedVideo != nil
        case .audio: return soundtrackID != nil
        case .subtitles: return selectedSubtitle != nil
        }
    }

    private func content() -> DownloadRequest.Content? {
        switch mode {
        case .video:
            guard let video = selectedVideo else { return nil }
            return .video(video, audio: video.hasAudio ? nil : selectedAudio, container: container, subtitle: selectedSubtitle, embedSubtitle: embedSubtitle)
        case .audio:
            return audioTracks.first { $0.id == soundtrackID }.map { .audio($0, output: audioOutput) }
        case .subtitles:
            return selectedSubtitle.map { .subtitles($0, output: subtitleOutput) }
        }
    }

    /// Asks name and folder (title + extension in Downloads by default), then starts.
    func startDownload() async {
        guard canDownload, let info, let content = content() else { return }
        let ext = mode == .video ? container.rawValue : mode == .audio ? audioOutput.rawValue : subtitleOutput.rawValue
        guard let destination = await Self.askDestination(name: "\(info.title.asFileName).\(ext)", ext: ext) else { return }
        let request = DownloadRequest(videoID: info.id, content: content, destination: destination)
        job = .running(DownloadProgress(fraction: nil, stage: "Contatto YouTube…"))
        downloadTask = Task {
            do {
                let files = try await VideoDownloader.download(request) { update in
                    Task { @MainActor in if self.isDownloading { self.job = .running(update) } }
                }
                job = .done(files)
            } catch is CancellationError {
                job = .none
            } catch {
                job = .failed(error.localizedDescription)
            }
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    private static func askDestination(name: String, ext: String) async -> URL? {
        let panel = NSSavePanel()
        panel.title = "Salva"
        panel.prompt = "Scarica"
        panel.nameFieldLabel = "Nome:"
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) {
            guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        } else if panel.runModal() != .OK { return nil }
        guard let url = panel.url else { return nil }
        return url.pathExtension.lowercased() == ext ? url : url.appendingPathExtension(ext)
    }

    // MARK: Engine

    func updateEngine() async {
        isUpdating = true
        defer { isUpdating = false }
        do {
            switch try await EmbeddedHelpers.updateYtDlp() {
            case .alreadyCurrent(let version): engineMessage = (.success, "Il motore è già aggiornato (\(version)).")
            case .updated(let version): engineMessage = (.success, "Motore aggiornato alla versione \(version).")
            }
            engineVersion = EmbeddedHelpers.ytDlp?.version ?? engineVersion
        } catch {
            engineMessage = (.warning, (error as? VideoDownloadError)?.localizedDescription ?? VideoDownloadError.updateFailed("controlla la connessione a Internet").localizedDescription)
        }
    }
}

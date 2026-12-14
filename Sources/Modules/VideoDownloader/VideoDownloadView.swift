import AppKit
import SwiftUI

struct VideoDownloadView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.videoDownloader
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ToolHeader(tool: .videoDownloader, trailing: AnyView(engineButton))
                    if let message = vm.engineMessage { InlineBanner(style: message.0, text: message.1) }
                    linkCard
                    switch vm.phase {
                    case .idle:
                        ContentUnavailableView("Incolla un link di YouTube", systemImage: "link",
                                               description: Text("Copertina, titolo e qualità disponibili compaiono da soli."))
                            .frame(maxWidth: .infinity)
                    case .loading:
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Leggo le informazioni del video…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                    case .failed(let message):
                        InlineBanner(style: .warning, text: message, actionTitle: YouTubeLink.videoID(in: vm.link) == nil ? nil : "Riprova") { vm.reload() }
                    case .loaded(let info):
                        VideoInfoCard(info: info)
                        optionsCard
                    }
                }
                .padding(24)
            }
            footer
        }
    }

    private var engineButton: some View {
        let vm = model.videoDownloader
        return Button {
            Task { await vm.updateEngine() }
        } label: {
            if vm.isUpdating { ProgressView().controlSize(.small) } else { Label("Aggiorna motore", systemImage: "arrow.clockwise") }
        }
        .disabled(vm.isUpdating || vm.isDownloading)
        .help("yt-dlp \(vm.engineVersion). YouTube cambia spesso: se un download non funziona, aggiorna il motore.")
    }

    private var linkCard: some View {
        @Bindable var vm = model.videoDownloader
        return SectionCard(footer: "Scarica solo video tuoi, con licenza libera o per cui hai il permesso dell'autore.") {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("Link del video", text: $vm.link, prompt: Text(verbatim: "https://www.youtube.com/watch?v=…"))
                    .textFieldStyle(.plain)
                    .onSubmit { if vm.info == nil { vm.reload() } }
                if !vm.link.isEmpty {
                    Button("Cancella", systemImage: "xmark.circle.fill") { vm.link = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Button("Incolla", systemImage: "doc.on.clipboard") {
                    if let text = NSPasteboard.general.string(forType: .string) { vm.link = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
        }
    }

    // MARK: Options

    private var optionsCard: some View {
        @Bindable var vm = model.videoDownloader
        return SectionCard(title: "Cosa scaricare", footer: vm.compatibilityNote) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Contenuto", selection: $vm.mode) {
                    ForEach(DownloadMode.allCases.filter { $0 != .subtitles || !vm.subtitleTracks.isEmpty }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    switch vm.mode {
                    case .video: videoRows
                    case .audio: audioRows
                    case .subtitles: subtitleRows
                    }
                }
            }
        }
        .disabled(vm.isDownloading)
    }

    @ViewBuilder private var videoRows: some View {
        @Bindable var vm = model.videoDownloader
        formatRow($vm.container, values: VideoContainer.allCases.filter { c in vm.videoTracks.contains(where: c.accepts) })
        row("Qualità video") {
            Picker("Qualità video", selection: $vm.videoID) {
                ForEach(vm.containerVideoTracks) { Text($0.label).tag(String?.some($0.id)) }
            }
        }
        row("Qualità audio") {
            Picker("Qualità audio", selection: $vm.audioID) {
                ForEach(vm.containerAudioTracks) { Text($0.label).tag(String?.some($0.id)) }
                Divider()
                Text("Nessun audio").tag(String?.none)
            }
            .disabled(vm.selectedVideo?.hasAudio == true)
        }
        row("Sottotitoli") {
            if vm.subtitleTracks.isEmpty {
                Text("Non disponibili per questo video").foregroundStyle(.secondary)
            } else {
                SubtitlePicker(tracks: vm.subtitleTracks, allowsNone: true, selection: $vm.subtitleID)
            }
        }
        if vm.selectedSubtitle != nil {
            row("") {
                Picker("Sottotitoli nel video", selection: $vm.embedSubtitle) {
                    Text("Dentro il video").tag(true)
                    Text("File .srt separato").tag(false)
                }
                .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            }
        }
    }

    @ViewBuilder private var audioRows: some View {
        @Bindable var vm = model.videoDownloader
        formatRow($vm.audioOutput, values: AudioOutput.allCases)
        row("Qualità audio") {
            Picker("Qualità audio", selection: $vm.soundtrackID) {
                ForEach(vm.audioTracks) { Text($0.label).tag(String?.some($0.id)) }
            }
        }
    }

    @ViewBuilder private var subtitleRows: some View {
        @Bindable var vm = model.videoDownloader
        formatRow($vm.subtitleOutput, values: SubtitleOutput.allCases)
        row("Lingua") { SubtitlePicker(tracks: vm.subtitleTracks, allowsNone: false, selection: $vm.subtitleID) }
    }

    private func formatRow<Value: Hashable & Identifiable & RawRepresentable>(_ selection: Binding<Value>, values: [Value]) -> some View where Value.RawValue == String {
        row("Formato") {
            Picker("Formato", selection: selection) {
                ForEach(values) { Text($0.rawValue.uppercased()).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
        }
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            content().labelsHidden().frame(maxWidth: 420, alignment: .leading)
        }
    }

    // MARK: Footer

    private var footer: some View {
        let vm = model.videoDownloader
        return HStack(spacing: 12) {
            switch vm.job {
            case .none:
                Text(vm.info == nil ? "Nessun video" : vm.estimatedBytes.map { "Circa \(ByteFormatter.string($0))" } ?? "Pronto")
                    .foregroundStyle(.secondary).monospacedDigit()
            case .running(let progress):
                VStack(alignment: .leading, spacing: 3) {
                    if let fraction = progress.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                    HStack {
                        Text(progress.stage)
                        Spacer()
                        Text(progress.detail).monospacedDigit()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            case .done(let files):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Salvato: \(files.map(\.lastPathComponent).joined(separator: ", "))").lineLimit(1).truncationMode(.middle)
                    .help(files.first?.path(percentEncoded: false) ?? "")
                Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).lineLimit(2).help(message)
            }
            Spacer(minLength: 8)
            if vm.isDownloading {
                Button("Annulla", systemImage: "xmark") { vm.cancelDownload() }
            } else {
                Button("Scarica…", systemImage: "arrow.down.circle") { Task { await vm.startDownload() } }
                    .buttonStyle(.borderedProminent).disabled(!vm.canDownload)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
    }
}

// MARK: - Pieces

/// Author's subtitles first, then automatic ones; the many machine translations sit in a submenu.
private struct SubtitlePicker: View {
    let tracks: [SubtitleTrack]
    let allowsNone: Bool
    @Binding var selection: String?

    var body: some View {
        Menu {
            if allowsNone { item("Nessuno", nil); Divider() }
            ForEach(tracks.filter { $0.kind != .translated }) { item($0.label, $0.id) }
            let translated = tracks.filter { $0.kind == .translated }
            if !translated.isEmpty {
                Menu("Tradotti automaticamente") { ForEach(translated) { item($0.label, $0.id) } }
            }
        } label: {
            Text(tracks.first { $0.id == selection }.map { $0.label + ($0.kind == .translated ? " (tradotti)" : "") } ?? (allowsNone ? "Nessuno" : "Scegli la lingua"))
        }
        .fixedSize()
    }

    private func item(_ title: String, _ id: String?) -> some View {
        Toggle(title, isOn: Binding(get: { selection == id }, set: { if $0 { selection = id } }))
    }
}

private struct VideoInfoCard: View {
    let info: VideoInfo
    @State private var showsFullDescription = false

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    cover
                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.title).font(.title3.weight(.semibold)).textSelection(.enabled).lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                        Label(info.author, systemImage: "person.crop.circle").foregroundStyle(.secondary)
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                            stat("clock", "Durata", info.duration.map(Self.duration) ?? "—")
                            stat("eye", "Visualizzazioni", info.view_count.map(Self.number) ?? "Non pubbliche")
                            stat("hand.thumbsup", "Mi piace", info.like_count.map(Self.number) ?? "Nascosti")
                            if let date = info.uploadDate { stat("calendar", "Pubblicato", date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "it")))) }
                        }
                        .font(.callout)
                    }
                    Spacer(minLength: 0)
                }
                if let description = info.description, !description.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Descrizione").font(.headline)
                        // Plain text on purpose: links written by strangers are not made clickable.
                        Text(verbatim: description).font(.callout).textSelection(.enabled)
                            .lineLimit(showsFullDescription ? nil : 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if description.count > 280 || description.filter(\.isNewline).count > 3 {
                            Button(showsFullDescription ? "Mostra meno" : "Mostra tutto") { withAnimation(.snappy) { showsFullDescription.toggle() } }
                                .buttonStyle(.link)
                        }
                    }
                }
            }
        }
        .id(info.id)
    }

    private var cover: some View {
        AsyncImage(url: info.thumbnail.flatMap(URL.init(string:))) { image in
            image.resizable().aspectRatio(contentMode: .fit)
        } placeholder: {
            Rectangle().fill(.quaternary).overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: 256, height: 144)
        .background(.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Copertina del video")
    }

    private func stat(_ symbol: String, _ title: String, _ value: String) -> some View {
        GridRow {
            Label(title, systemImage: symbol).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func number(_ value: Double) -> String { Int(value).formatted(.number.locale(Locale(identifier: "it"))) }
}

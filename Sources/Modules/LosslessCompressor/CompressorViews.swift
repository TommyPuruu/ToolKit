import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class CompressorViewModel {
    struct Row: Identifiable {
        var id: String { outcome.url.path(percentEncoded: false) }
        let outcome: OptimizationOutcome
        var isSelected: Bool
    }

    var options = OptimizationOptions()
    private(set) var rows: [Row] = []
    private(set) var isAnalyzing = false
    private(set) var progress: (done: Int, total: Int) = (0, 0)
    var lastReport: OperationReport?
    private var task: Task<Void, Never>?
    private let gatekeeper: ConfirmationGatekeeper

    init(gatekeeper: ConfirmationGatekeeper) { self.gatekeeper = gatekeeper }

    var candidates: [OptimizationCandidate] {
        rows.compactMap { row in
            if case .optimized(let c) = row.outcome, row.isSelected { return c }
            return nil
        }
    }

    var potentialSavings: Int64 { candidates.reduce(0) { $0 + $1.savedBytes } }

    func add(_ urls: [URL]) {
        let files = Self.expand(urls).filter { url in !rows.contains { $0.id == url.path(percentEncoded: false) } }
        guard !files.isEmpty else { return }
        lastReport = nil
        isAnalyzing = true
        progress = (0, files.count)
        let options = self.options
        task = Task {
            let outcomes = await InPlaceOptimizerEngine.shared.analyze(files, options: options) { done, total in
                Task { @MainActor in self.progress = (done, total) }
            }
            self.rows += outcomes.map { outcome in
                if case .optimized = outcome { return Row(outcome: outcome, isSelected: true) }
                return Row(outcome: outcome, isSelected: false)
            }
            self.isAnalyzing = false
        }
    }

    func toggle(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].isSelected.toggle()
    }

    func clear() {
        task?.cancel()
        InPlaceOptimizerEngine.shared.discard(rows.compactMap { if case .optimized(let c) = $0.outcome { return c }; return nil })
        rows = []
        isAnalyzing = false
    }

    func apply() async {
        let chosen = candidates
        guard !chosen.isEmpty, let approved = await gatekeeper.request(InPlaceOptimizerEngine.shared.plan(for: chosen)) else { return }
        lastReport = await FileOperator.execute(approved)
        let done = Set(chosen.map(\.id))
        let failures = lastReport?.failures ?? []
        rows.removeAll { row in
            done.contains(row.id) && !failures.contains { $0.hasPrefix(row.outcome.url.lastPathComponent) }
        }
    }

    static func expand(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls {
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
            if url.isDirectoryURL, isPackage != true {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while result.count < 5000, let child = enumerator?.nextObject() as? URL {
                    if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { result.append(child) }
                }
            } else {
                result.append(url)
            }
        }
        return result
    }
}

struct CompressorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.compressor
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ToolHeader(tool: .losslessCompressor)
                    SectionCard(footer: "JPEG (segmenti e Huffman), PNG (ricompressione stile oxipng), TIFF (LZW), HEIC, SVG, PDF, DOCX/XLSX/PPTX/ODF/EPUB, MP4/MOV/M4A, WAV, FLAC, MKV. Nessun archivio: i file restano apribili con doppio clic.") {
                        Toggle("Rimuovi metadati superflui (XMP, commenti, testo PNG)", isOn: $vm.options.stripNonEssentialMetadata)
                        Toggle("Rimuovi anche posizione GPS da foto", isOn: $vm.options.stripEXIFAndGPS)
                        Toggle("Video H.264 → HEVC percettivamente identico (non bit a bit)", isOn: $vm.options.allowPerceptualVideo)
                    }
                    DropZone(title: "Trascina foto, video, PDF o documenti Office",
                             subtitle: "Analisi non distruttiva: le copie ottimizzate vengono verificate prima di proportele") { vm.add($0) }
                    if vm.isAnalyzing {
                        ProgressView(value: Double(vm.progress.done), total: Double(max(vm.progress.total, 1))) {
                            Text("Analisi \(vm.progress.done) di \(vm.progress.total)").contentTransition(.numericText())
                        }
                    }
                    if let report = vm.lastReport { InlineBanner(style: report.bannerStyle, text: report.bannerText) }
                    if !vm.rows.isEmpty {
                        SectionCard(title: "Risultati") {
                            ForEach(vm.rows) { row in
                                resultRow(row)
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
                .padding(24)
                .animation(.snappy, value: vm.rows.map(\.id))
            }
            HStack {
                Text(vm.potentialSavings > 0 ? "Risparmio selezionato: \(ByteFormatter.string(vm.potentialSavings))" : "Nessun file da sostituire")
                    .foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
                Spacer()
                Button("Svuota elenco") { vm.clear() }.disabled(vm.rows.isEmpty)
                Button("Sostituisci originali…", systemImage: "arrow.down.right.and.arrow.up.left") { Task { await vm.apply() } }
                    .buttonStyle(.borderedProminent).disabled(vm.candidates.isEmpty || vm.isAnalyzing)
            }
            .padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
        }
    }

    @ViewBuilder private func resultRow(_ row: CompressorViewModel.Row) -> some View {
        let vm = model.compressor
        switch row.outcome {
        case .optimized(let c):
            HStack {
                Toggle("", isOn: Binding(get: { row.isSelected }, set: { _ in vm.toggle(row.id) })).labelsHidden().toggleStyle(.checkbox)
                FilePreviewRow(url: c.original, subtitle: "\(c.strategy) · \(c.note)") {
                    VStack(alignment: .trailing) {
                        Text("−\(Int((c.savedRatio * 100).rounded()))%").font(.headline).foregroundStyle(.green)
                        Text("\(ByteFormatter.string(c.originalBytes)) → \(ByteFormatter.string(c.optimizedBytes))")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        case .noGain(let url, let why), .unsupported(let url, let why):
            FilePreviewRow(url: url, subtitle: why) { Image(systemName: "equal.circle").foregroundStyle(.secondary) }
                .padding(.leading, 24)
        case .failed(let url, let why):
            FilePreviewRow(url: url, subtitle: why) { Image(systemName: "xmark.octagon").foregroundStyle(.red) }
                .padding(.leading, 24)
        }
    }
}

// MARK: - Classic archives

@MainActor
@Observable
final class ArchiveViewModel {
    var items: [URL] = []
    var format: ArchiveFormat = .zip
    var compressionLevel: Double = 9
    private(set) var isWorking = false
    var message: (InlineBanner.Style, String)?

    func create() async {
        guard let first = items.first,
              let folder = await FolderAccessStore.pickDestination(suggested: first.deletingLastPathComponent()) else { return }
        let name = items.count == 1 ? first.baseName : "Archivio"
        let destination = FileSystemPaths.uniqueURL(for: folder.appending(path: "\(name).\(format.fileExtension)"))
        isWorking = true
        defer { isWorking = false }
        do {
            let url = try await ArchiveEngine.create(items, format: format, destination: destination, level: Int32(compressionLevel))
            message = (.success, "Creato \(url.lastPathComponent) (\(ByteFormatter.string(url.logicalFileSize)))")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = (.warning, error.localizedDescription)
        }
    }

    func extract(_ archives: [URL]) async {
        guard let first = archives.first,
              let folder = await FolderAccessStore.pickDestination(suggested: first.deletingLastPathComponent()) else { return }
        isWorking = true
        defer { isWorking = false }
        var done: [URL] = []
        for archive in archives {
            let target = FileSystemPaths.uniqueURL(for: folder.appending(path: archive.baseName, directoryHint: .isDirectory))
            do {
                try await ArchiveEngine.extract(archive, to: target)
                done.append(target)
            } catch {
                message = (.warning, "\(archive.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !done.isEmpty {
            message = (.success, "Estratti \(done.count) archivi")
            NSWorkspace.shared.activateFileViewerSelecting(done)
        }
    }
}

struct ArchiveView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.archives
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ToolHeader(tool: .archives)
                if let message = vm.message { InlineBanner(style: message.0, text: message.1) }
                SectionCard(title: "Crea archivio") {
                    VStack(alignment: .leading, spacing: 10) {
                        DropZone(title: "Trascina file e cartelle da raggruppare", subtitle: "\(vm.items.count) elementi") { vm.items += $0 }
                        ForEach(vm.items, id: \.self) { url in
                            FilePreviewRow(url: url) {
                                Button("Rimuovi", systemImage: "minus.circle") { vm.items.removeAll { $0 == url } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                        Picker("Formato", selection: $vm.format) {
                            ForEach(ArchiveFormat.allCases) { Text($0.title).tag($0) }
                        }
                        if vm.format == .zip {
                            Slider(value: $vm.compressionLevel, in: 1...9, step: 1) { Text("Livello \(Int(vm.compressionLevel))") }
                        }
                        HStack {
                            Spacer()
                            Button("Crea…", systemImage: "archivebox") { Task { await vm.create() } }
                                .buttonStyle(.borderedProminent).disabled(vm.items.isEmpty || vm.isWorking)
                        }
                    }
                }
                SectionCard(title: "Estrai", footer: "ZIP, 7Z, RAR, TAR.*, GZ, ISO, CAB, DMG, JAR, NUPKG, APKS/XAPK/APKM, AAB, ZXP, WBPZ, GMA, VPK, BSP. ALZ ed EGG richiedono unar.") {
                    DropZone(title: "Trascina gli archivi da estrarre", symbol: "arrow.up.bin", allowsFolders: false) { urls in
                        Task { await vm.extract(urls) }
                    }
                }
                if vm.isWorking { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(24)
        }
    }
}

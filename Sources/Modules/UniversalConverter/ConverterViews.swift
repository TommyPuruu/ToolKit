import AppKit
import Observation
import PDFKit
import SwiftUI

// MARK: - Converter queue

@MainActor
@Observable
final class ConverterViewModel {
    enum Status: Equatable {
        case pending, running, done([URL]), failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        let format: FileFormat?
        let routes: [ConversionRoute]
        var output: String?
        var status: Status = .pending
    }

    var items: [Item] = []
    var options = ConversionOptions()
    var useCustomDestination = false
    var destination: URL?
    private(set) var isConverting = false
    var showMatrix = false

    func add(_ urls: [URL]) {
        for url in urls where !items.contains(where: { $0.url == url }) {
            let format = FormatCatalog.detect(url)
            let routes = format.map { ConversionRegistry.shared.routes(for: $0) } ?? []
            // Same input type as an existing item → reuse its chosen output.
            let previous = items.last { $0.format?.id == format?.id }?.output
            items.append(Item(url: url, format: format, routes: routes, output: previous ?? routes.first { $0.isAvailable }?.output.id))
        }
    }

    func applyToSameType(_ item: Item) {
        for i in items.indices where items[i].format?.id == item.format?.id && items[i].status == .pending {
            items[i].output = item.output
        }
    }

    func chooseDestination() async {
        destination = await FolderAccessStore.pickDestination(suggested: destination ?? items.first?.url.deletingLastPathComponent())
        useCustomDestination = destination != nil
    }

    var pendingCount: Int { items.filter { $0.status == .pending && $0.output != nil }.count }

    func convertAll() async {
        isConverting = true
        defer { isConverting = false }
        let options = self.options
        let target = useCustomDestination ? destination : nil
        let jobs: [(UUID, ConversionJob, ConversionRoute)] = items.compactMap { item in
            guard item.status == .pending, let outputID = item.output, let format = item.format,
                  let route = item.routes.first(where: { $0.output.id == outputID }) else { return nil }
            let folder = target ?? item.url.deletingLastPathComponent()
            return (item.id, ConversionJob(input: item.url, inputFormat: format, output: route.output, destinationFolder: folder, options: options), route)
        }
        for (id, _, _) in jobs { setStatus(id, .running) }
        let results: [(UUID, Status)] = await ThermalAwareTaskScheduler.map(jobs) { id, job, route in
            do {
                let urls = try await ConversionRegistry.shared.convert(job, route: route)
                return (id, .done(urls))
            } catch is CancellationError {
                return (id, .failed("Annullato"))
            } catch {
                return (id, .failed(error.localizedDescription))
            }
        }
        for (id, status) in results { setStatus(id, status) }
    }

    private func setStatus(_ id: UUID, _ status: Status) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].status = status }
    }

    func clearFinished() {
        items.removeAll { if case .pending = $0.status { return false }; if case .running = $0.status { return false }; return true }
    }
}

struct ConverterView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.converter
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ToolHeader(tool: .converter, trailing: AnyView(
                        Button("Formati supportati", systemImage: "square.grid.3x3") { vm.showMatrix.toggle() }))
                    DropZone(title: "Trascina i file da convertire",
                             subtitle: "\(FormatCatalog.all.count) formati in 18 famiglie · i file originali non vengono mai modificati") { vm.add($0) }
                    optionsCard
                    if !vm.items.isEmpty {
                        SectionCard(title: "Coda") {
                            ForEach(vm.items) { item in
                                row(item)
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
                .padding(24)
                .animation(.snappy, value: vm.items.map(\.id))
            }
            HStack {
                Text(vm.useCustomDestination ? "Destinazione: \(vm.destination?.lastPathComponent ?? "")" : "Destinazione: stessa cartella dell'originale")
                    .foregroundStyle(.secondary)
                Button("Cambia…") { Task { await vm.chooseDestination() } }.controlSize(.small)
                if vm.useCustomDestination { Button("Ripristina") { vm.useCustomDestination = false }.controlSize(.small) }
                Spacer()
                Button("Rimuovi completati") { vm.clearFinished() }.disabled(vm.items.isEmpty)
                Button("Converti \(vm.pendingCount)", systemImage: "arrow.triangle.2.circlepath") { Task { await vm.convertAll() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.pendingCount == 0 || vm.isConverting)
            }
            .padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
        }
        .inspector(isPresented: $vm.showMatrix) {
            FormatMatrixView().inspectorColumnWidth(min: 280, ideal: 340, max: 460)
        }
    }

    private var optionsCard: some View {
        @Bindable var vm = model.converter
        return SectionCard(title: "Opzioni") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Lato massimo (immagini)")
                    Picker("", selection: $vm.options.maxPixelSize) {
                        Text("Originale").tag(Int?.none)
                        ForEach([4096, 2048, 1600, 1080, 512, 256], id: \.self) { Text("\($0) px").tag(Int?.some($0)) }
                    }.labelsHidden().frame(width: 150)
                    Toggle("Scala di grigi", isOn: $vm.options.grayscale)
                }
                GridRow {
                    Text("Qualità (formati con perdita)")
                    Slider(value: $vm.options.quality, in: 0.4...1).frame(width: 150)
                    Text("\(Int(vm.options.quality * 100))%").monospacedDigit().contentTransition(.numericText())
                }
                GridRow {
                    Text("Risoluzione video")
                    Picker("", selection: $vm.options.resolution) {
                        ForEach(ConversionOptions.Resolution.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 150)
                    Stepper("Dividi in \(vm.options.splitParts) \(vm.options.splitParts == 1 ? "parte" : "parti")", value: $vm.options.splitParts, in: 1...20)
                }
                GridRow {
                    Text("DPI (PDF → immagini)")
                    Picker("", selection: $vm.options.rasterDPI) {
                        ForEach([72.0, 150, 300, 600], id: \.self) { Text("\(Int($0))").tag($0) }
                    }.labelsHidden().frame(width: 150)
                    Stepper("Animazioni: \(vm.options.animationFPS) fps", value: $vm.options.animationFPS, in: 5...30)
                }
            }
        }
    }

    private func row(_ item: ConverterViewModel.Item) -> some View {
        let vm = model.converter
        return FilePreviewRow(url: item.url, subtitle: subtitle(item)) {
            HStack(spacing: 8) {
                if item.routes.isEmpty {
                    Text("Nessuna conversione disponibile").font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("Converti in", selection: Binding(get: { item.output ?? "" }, set: { value in
                        if let i = vm.items.firstIndex(where: { $0.id == item.id }) { vm.items[i].output = value }
                    })) {
                        ForEach(groupedRoutes(item.routes), id: \.0) { group in
                            Section(group.0) {
                                ForEach(group.1) { route in
                                    Text(route.isAvailable ? route.output.name : "\(route.output.name) — richiede \(route.missingTool?.displayName ?? "")")
                                        .tag(route.output.id)
                                }
                            }
                        }
                    }
                    .labelsHidden().frame(minWidth: 160, idealWidth: 240, maxWidth: 260)
                    .disabled(item.status != .pending)
                    Menu {
                        Button("Applica a tutti i file \(item.format?.name ?? "") in coda") { vm.applyToSameType(item) }
                        Button("Rimuovi dalla coda", role: .destructive) { vm.items.removeAll { $0.id == item.id } }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).frame(width: 28)
                }
                statusView(item)
            }
        }
    }

    private func subtitle(_ item: ConverterViewModel.Item) -> String {
        let base = item.format.map { "\($0.name) · \($0.category.title)" } ?? "Formato non riconosciuto"
        switch item.status {
        case .failed(let message): return message
        case .done(let urls): return "Creato: " + urls.map(\.lastPathComponent).joined(separator: ", ")
        default:
            if let output = item.output, let route = item.routes.first(where: { $0.output.id == output }) {
                if let tool = route.missingTool { return "Richiede \(tool.displayName): \(tool.installHint)" }
                return "\(base) · via \(route.engineName)"
            }
            return base
        }
    }

    @ViewBuilder private func statusView(_ item: ConverterViewModel.Item) -> some View {
        switch item.status {
        case .pending: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done(let urls):
            Button { NSWorkspace.shared.activateFileViewerSelecting(urls) } label: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).symbolEffect(.bounce, value: urls.count)
            }.buttonStyle(.borderless).help("Mostra nel Finder")
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func groupedRoutes(_ routes: [ConversionRoute]) -> [(String, [ConversionRoute])] {
        var order: [String] = []
        var groups: [String: [ConversionRoute]] = [:]
        for route in routes {
            let key = route.output.category.title
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(route)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

/// The full MIME/UTType table, browsable in the inspector.
struct FormatMatrixView: View {
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Cerca formato o estensione", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            matrix
        }
    }

    private var matrix: some View {
        List {
            ForEach(FormatCategory.allCases) { category in
                let formats = FormatCatalog.formats(in: category).filter {
                    query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.extensions.contains { $0.contains(query.lowercased()) }
                }
                if !formats.isEmpty {
                    Section {
                        ForEach(formats) { format in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.name)
                                Text(format.extensions.filter { !$0.isEmpty }.map { "." + $0 }.joined(separator: " ") + "  ·  " + format.mimeType)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                if let type = format.utType {
                                    Text(type.identifier).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    } header: {
                        Label(category.title, systemImage: category.symbol)
                    }
                }
            }
        }
    }
}

// MARK: - PDF tools

@MainActor
@Observable
final class PDFToolsViewModel {
    enum Mode: String, CaseIterable, Identifiable {
        case merge, split, compress
        var id: String { rawValue }
        var title: String { ["merge": "Unisci", "split": "Dividi", "compress": "Comprimi"][rawValue]! }
        var symbol: String { ["merge": "rectangle.stack.badge.plus", "split": "scissors", "compress": "arrow.down.right.and.arrow.up.left"][rawValue]! }
    }

    enum SplitChoice: String, CaseIterable, Identifiable {
        case single, everyN, equal, ranges
        var id: String { rawValue }
        var title: String { ["single": "Ogni pagina", "everyN": "Ogni N pagine", "equal": "In parti uguali", "ranges": "Intervalli personalizzati"][rawValue]! }
    }

    struct Page: Identifiable {
        let reference: PDFToolkit.PageReference
        let thumbnail: NSImage
        var id: UUID { reference.id }
    }

    var mode: Mode = .merge
    var pages: [Page] = []
    var splitFile: URL?
    var splitChoice: SplitChoice = .single
    var splitN = 2
    var splitRanges = "1-3, 4-"
    var compressFiles: [URL] = []
    var compressLevel: PDFToolkit.CompressionLevel = .light
    private(set) var isWorking = false
    var message: (InlineBanner.Style, String)?

    func addToMerge(_ urls: [URL]) {
        for url in urls {
            for reference in PDFToolkit.pages(of: url) {
                pages.append(Page(reference: reference, thumbnail: thumbnail(reference)))
            }
        }
    }

    private func thumbnail(_ reference: PDFToolkit.PageReference) -> NSImage {
        if let page = PDFDocument(url: reference.source)?.page(at: reference.pageIndex) {
            return page.thumbnail(of: CGSize(width: 120, height: 160), for: .cropBox)
        }
        return NSImage(contentsOf: reference.source) ?? NSWorkspace.shared.icon(forFile: reference.source.path(percentEncoded: false))
    }

    func move(from source: IndexSet, to destination: Int) { pages.move(fromOffsets: source, toOffset: destination) }

    func merge() async {
        guard let first = pages.first?.reference.source,
              let folder = await FolderAccessStore.pickDestination(suggested: first.deletingLastPathComponent()) else { return }
        let output = FileSystemPaths.uniqueURL(for: folder.appending(path: "PDF unito.pdf"))
        await run {
            try PDFToolkit.merge(self.pages.map(\.reference), to: output)
            return [output]
        }
    }

    func split() async {
        guard let file = splitFile, let folder = await FolderAccessStore.pickDestination(suggested: file.deletingLastPathComponent()) else { return }
        let mode: PDFToolkit.SplitMode
        switch splitChoice {
        case .single: mode = .singlePages
        case .everyN: mode = .everyN(splitN)
        case .equal: mode = .equalParts(splitN)
        case .ranges: mode = .ranges(splitRanges)
        }
        await run { try PDFToolkit.split(file, mode: mode, into: folder) }
    }

    func compress() async {
        let level = compressLevel
        let files = compressFiles
        let outputs = await run {
            var outputs: [URL] = []
            for file in files {
                let output = FileSystemPaths.uniqueURL(for: file.deletingLastPathComponent().appending(path: "\(file.baseName) (compresso).pdf"))
                try await PDFToolkit.compress(file, level: level, to: output)
                outputs.append(output)
            }
            return outputs
        }
        if !outputs.isEmpty {
            let before = files.reduce(Int64(0)) { $0 + $1.logicalFileSize }
            let after = outputs.reduce(Int64(0)) { $0 + $1.logicalFileSize }
            message = (.success, "\(ByteFormatter.string(before)) → \(ByteFormatter.string(after)). I nuovi file sono accanto agli originali, che restano invariati.")
        }
    }

    @discardableResult
    private func run(_ work: @escaping () async throws -> [URL]) async -> [URL] {
        isWorking = true
        defer { isWorking = false }
        do {
            let outputs = try await work()
            message = (.success, "Creati \(outputs.count) file")
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
            return outputs
        } catch {
            message = (.warning, error.localizedDescription)
            return []
        }
    }
}

struct PDFToolsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.pdfTools
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ToolHeader(tool: .pdfTools)
                Picker("Strumento", selection: $vm.mode.animation(.snappy)) {
                    ForEach(PDFToolsViewModel.Mode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if let message = vm.message { InlineBanner(style: message.0, text: message.1) }
                switch vm.mode {
                case .merge: mergeSection
                case .split: splitSection
                case .compress: compressSection
                }
                if vm.isWorking { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(24)
        }
    }

    private var mergeSection: some View {
        let vm = model.pdfTools
        return VStack(alignment: .leading, spacing: 12) {
            DropZone(title: "Trascina PDF o immagini da unire", subtitle: "Poi trascina le pagine per riordinarle", allowsFolders: false) { vm.addToMerge($0) }
            if !vm.pages.isEmpty {
                SectionCard(title: "\(vm.pages.count) pagine", footer: "Trascina per riordinare. Il nuovo PDF non sostituisce i file originali.") {
                    List {
                        ForEach(Array(vm.pages.enumerated()), id: \.element.id) { index, page in
                            HStack(spacing: 12) {
                                Image(nsImage: page.thumbnail).resizable().scaledToFit().frame(width: 44, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 4)).shadow(radius: 1)
                                VStack(alignment: .leading) {
                                    Text("Pagina \(index + 1)").font(.headline)
                                    Text("\(page.reference.source.lastPathComponent) · p. \(page.reference.pageIndex + 1)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Rimuovi", systemImage: "minus.circle") { vm.pages.removeAll { $0.id == page.id } }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                        .onMove { vm.move(from: $0, to: $1) }
                    }
                    .frame(minHeight: 260, maxHeight: 460)
                    .listStyle(.inset)
                    HStack {
                        Button("Svuota") { vm.pages = [] }
                        Spacer()
                        Button("Unisci…", systemImage: "rectangle.stack.badge.plus") { Task { await vm.merge() } }
                            .buttonStyle(.borderedProminent).disabled(vm.isWorking)
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    private var splitSection: some View {
        @Bindable var vm = model.pdfTools
        return VStack(alignment: .leading, spacing: 12) {
            DropZone(title: vm.splitFile?.lastPathComponent ?? "Trascina il PDF da dividere", allowsFolders: false) { vm.splitFile = $0.first }
            SectionCard {
                Picker("Modalità", selection: $vm.splitChoice) {
                    ForEach(PDFToolsViewModel.SplitChoice.allCases) { Text($0.title).tag($0) }
                }
                if vm.splitChoice == .everyN || vm.splitChoice == .equal {
                    Stepper(vm.splitChoice == .everyN ? "Ogni \(vm.splitN) pagine" : "\(vm.splitN) parti", value: $vm.splitN, in: 1...500)
                }
                if vm.splitChoice == .ranges {
                    TextField("Intervalli (es. 1-3, 5, 8-)", text: $vm.splitRanges).textFieldStyle(.roundedBorder)
                }
                HStack {
                    Spacer()
                    Button("Dividi…", systemImage: "scissors") { Task { await vm.split() } }
                        .buttonStyle(.borderedProminent).disabled(vm.splitFile == nil || vm.isWorking)
                }
            }
        }
    }

    private var compressSection: some View {
        @Bindable var vm = model.pdfTools
        return VStack(alignment: .leading, spacing: 12) {
            DropZone(title: "Trascina i PDF da comprimere", subtitle: "\(vm.compressFiles.count) file", allowsFolders: false) { vm.compressFiles += $0 }
            ForEach(vm.compressFiles, id: \.self) { url in
                FilePreviewRow(url: url) { Text(ByteFormatter.string(url.logicalFileSize)).monospacedDigit().foregroundStyle(.secondary) }
            }
            SectionCard(footer: "Riduce il peso ricomprimendo le immagini: può ridurre la qualità delle foto. Per una compressione senza perdita usa Alleggerimento in-place.") {
                Picker("Livello", selection: $vm.compressLevel) {
                    ForEach(PDFToolkit.CompressionLevel.allCases) { level in
                        Text(level == .strong && !LocalTool.gs.isAvailable ? level.title + " — richiede Ghostscript" : level.title).tag(level)
                    }
                }
                HStack {
                    Spacer()
                    Button("Comprimi", systemImage: "arrow.down.right.and.arrow.up.left") { Task { await vm.compress() } }
                        .buttonStyle(.borderedProminent).disabled(vm.compressFiles.isEmpty || vm.isWorking)
                }
            }
        }
    }
}

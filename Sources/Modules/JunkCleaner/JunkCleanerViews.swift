import AppKit
import SwiftUI

// MARK: - Overview

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var disk: (free: Int64, total: Int64) = (0, 0)
    @State private var memory = MemoryPurger.snapshot()
    @State private var budget = ThermalAwareTaskScheduler.currentBudget()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ToolHeader(tool: .overview)
                if !model.permissions.hasFullDiskAccess {
                    InlineBanner(style: .warning,
                                 text: "Senza Accesso completo al disco alcune cartelle (Cestino, Mail, log) non sono analizzabili.",
                                 actionTitle: "Apri Impostazioni") { model.permissions.openFullDiskAccessSettings() }
                }
                HStack(spacing: 16) {
                    statCard(title: "Disco di avvio", symbol: "internaldrive",
                             progress: disk.total == 0 ? 0 : 1 - Double(disk.free) / Double(disk.total),
                             label: ByteFormatter.string(disk.free), caption: "liberi")
                    statCard(title: "Memoria", symbol: "memorychip",
                             progress: memory.pressure,
                             label: "\(Int(memory.pressure * 100))%", caption: "in uso")
                    statCard(title: "Spazio recuperabile", symbol: "sparkles",
                             progress: disk.total == 0 ? 0 : Double(model.junk.selectedBytes) / Double(max(disk.total - disk.free, 1)),
                             label: ByteFormatter.string(model.junk.selectedBytes), caption: model.junk.phase == .idle ? "non analizzato" : "selezionato")
                }
                SectionCard(title: "Azioni rapide") {
                    VStack(spacing: 10) {
                        quickAction("Analizza la spazzatura di sistema", symbol: "magnifyingglass", tool: .systemJunk) { model.junk.scan() }
                        Divider()
                        quickAction("Trova i file più grandi", symbol: "doc.viewfinder", tool: .largeFiles) {}
                        Divider()
                        quickAction("Converti un file", symbol: "arrow.triangle.2.circlepath", tool: .converter) {}
                        Divider()
                        quickAction("Scarica un video", symbol: "arrow.down.circle", tool: .videoDownloader) {}
                        Divider()
                        quickAction("Alleggerisci foto e documenti", symbol: "arrow.down.right.and.arrow.up.left", tool: .losslessCompressor) {}
                    }
                }
                SectionCard(title: "Efficienza", footer: "ToolKit lavora solo quando glielo chiedi: nessun processo resta attivo dopo la chiusura.") {
                    LabeledContent("Parallelismo attuale", value: budget.description)
                    LabeledContent("Core", value: cores)
                    LabeledContent("Rete", value: "Solo in Scarica video, quando lo chiedi tu")
                }
            }
            .padding(24)
        }
        .task {
            #if DEBUG
            if DebugDemo.isOn { (disk, memory, budget) = (DebugDemo.disk, DebugDemo.memory, DebugDemo.budget); return }
            #endif
            let values = try? URL(filePath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            disk = (values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeTotalCapacity ?? 0))
            memory = MemoryPurger.snapshot()
            budget = ThermalAwareTaskScheduler.currentBudget()
            model.permissions.refresh()
        }
    }

    private var cores: String {
        #if DEBUG
        if DebugDemo.isOn { return DebugDemo.cores }
        #endif
        return "\(ThermalAwareTaskScheduler.performanceCores) prestazioni · \(ThermalAwareTaskScheduler.efficiencyCores) efficienza"
    }

    private func statCard(title: String, symbol: String, progress: Double, label: String, caption: String) -> some View {
        VStack(spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            ProgressRingView(progress: progress, label: label, caption: caption).frame(width: 120, height: 120)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func quickAction(_ title: String, symbol: String, tool: Tool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            model.selection = tool
        } label: {
            HStack {
                Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Junk section

struct JunkSectionView: View {
    @Environment(AppModel.self) private var model
    let tool: Tool
    let section: JunkSection
    @State private var expanded: Set<String> = []

    private var junk: JunkCleanerViewModel { model.junk }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ToolHeader(tool: tool, trailing: AnyView(scanControls))
                    banners
                    if case .scanning(let text) = junk.phase {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: junk.scanProgress)
                            Text(text).font(.caption).foregroundStyle(.secondary).contentTransition(.numericText())
                        }
                    }
                    let categories = junk.categories(in: section)
                    if categories.isEmpty, junk.phase == .finished {
                        ContentUnavailableView("Niente da pulire", systemImage: "checkmark.seal",
                                               description: Text("In questa sezione non è stato trovato nulla di rimovibile."))
                            .frame(maxWidth: .infinity)
                    } else if categories.isEmpty, junk.phase == .idle {
                        ContentUnavailableView("Avvia un'analisi", systemImage: section.symbol,
                                               description: Text("L'analisi è di sola lettura: nulla viene modificato senza la tua conferma."))
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(categories) { category in
                        categoryCard(category)
                    }
                }
                .padding(24)
                .animation(.snappy, value: junk.categories(in: section).map(\.id))
            }
            footer
        }
    }

    @ViewBuilder private var banners: some View {
        if !model.permissions.hasFullDiskAccess && section != .optimizable {
            InlineBanner(style: .info, text: "Concedi Accesso completo al disco per analizzare anche Cestino, Mail e log protetti.",
                         actionTitle: "Apri Impostazioni") { model.permissions.openFullDiskAccessSettings() }
        }
        if let report = junk.lastReport {
            InlineBanner(style: report.bannerStyle, text: report.bannerText)
        }
    }

    private var scanControls: some View {
        HStack {
            if section == .optimizable {
                Toggle("Includi nella scansione", isOn: Binding(get: { junk.includeOptimizableMedia }, set: { junk.includeOptimizableMedia = $0 }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            if junk.isBusy {
                Button("Interrompi", systemImage: "stop.circle") { junk.cancelScan() }
            } else {
                Button(junk.phase == .idle ? "Analizza" : "Analizza di nuovo", systemImage: "magnifyingglass") {
                    if section == .optimizable { junk.includeOptimizableMedia = true }
                    junk.scan()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func categoryCard(_ category: JunkCategory) -> some View {
        SectionCard(footer: category.note) {
            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(category.id) },
                                                set: { if $0 { expanded.insert(category.id) } else { expanded.remove(category.id) } })) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(category.items.prefix(500)) { item in
                        itemRow(item, category: category)
                        Divider().opacity(0.4)
                    }
                    if category.items.count > 500 {
                        Text("…e altri \(category.items.count - 500) elementi (inclusi nella selezione della categoria)")
                            .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 10) {
                    if category.isReadOnly {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 18)
                    } else {
                        TriStateToggle(state: junk.selectionState(category)) { junk.setAllSelected($0, categoryID: category.id) }
                    }
                    Image(systemName: category.symbol).symbolRenderingMode(.hierarchical).foregroundStyle(.tint).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(category.title).font(.headline)
                        Text(category.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ByteFormatter.string(category.totalBytes)).monospacedDigit().contentTransition(.numericText())
                        if !category.isReadOnly {
                            Text("\(ByteFormatter.string(category.selectedBytes)) selezionati")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
                        }
                    }
                    .animation(.snappy, value: category.selectedBytes)
                }
            }
        }
    }

    private func itemRow(_ item: JunkItem, category: JunkCategory) -> some View {
        HStack(spacing: 8) {
            if item.isSelectable {
                Toggle("", isOn: Binding(get: { item.isSelected }, set: { junk.setSelected($0, item: item, in: category.id) }))
                    .labelsHidden().toggleStyle(.checkbox)
            } else {
                Image(systemName: "lock").foregroundStyle(.tertiary).frame(width: 16)
            }
            FilePreviewRow(url: item.url, subtitle: item.detail.isEmpty ? nil : item.detail) {
                HStack(spacing: 8) {
                    if item.risk == .review {
                        Image(systemName: "eye").foregroundStyle(.orange).help("Da verificare: non preselezionato")
                    }
                    if item.title.contains("Foto") { Button("Apri Foto") { openApp("com.apple.Photos") }.controlSize(.small) }
                    if item.title == "Cestino Mail" { Button("Apri Mail") { openApp("com.apple.mail") }.controlSize(.small) }
                    if item.bytes > 0 {
                        Text(ByteFormatter.string(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func openApp(_ bundleID: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    private var footer: some View {
        HStack {
            let selected = junk.selectedBytes(in: section)
            Text(selected > 0 ? "Selezionati: \(ByteFormatter.string(selected))" : "Nessun elemento selezionato")
                .monospacedDigit().contentTransition(.numericText())
                .foregroundStyle(.secondary)
            Spacer()
            Button(section == .optimizable ? "Ottimizza…" : "Rivedi e pulisci…", systemImage: section == .optimizable ? "wand.and.sparkles" : "trash") {
                Task { await junk.clean(section: section) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected == 0 || junk.isBusy)
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .background(.bar)
        .animation(.snappy, value: junk.selectedBytes(in: section))
    }
}

// MARK: - Large & old files

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.largeFiles
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                ToolHeader(tool: .largeFiles, trailing: AnyView(
                    HStack {
                        Button("Aggiungi cartella…", systemImage: "folder.badge.plus") { Task { await vm.addFolder() } }
                        Button(vm.files.isEmpty ? "Indicizza" : "Aggiorna", systemImage: "magnifyingglass") { Task { await vm.scan() } }
                            .buttonStyle(.borderedProminent).disabled(vm.isScanning)
                    }))
                let filters = Group {
                    Picker("Dimensione", selection: $vm.sizeFilter) {
                        ForEach(LargeFilesViewModel.SizeFilter.allCases) { Text("> \($0.title)").tag($0) }
                    }
                    Picker("Tipo", selection: $vm.kindFilter) {
                        ForEach(LargeFile.Kind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Ultimo accesso", selection: $vm.ageFilter) {
                        ForEach(LargeFilesViewModel.AgeFilter.allCases) { Text($0.title).tag($0) }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { filters.fixedSize() }
                    VStack(alignment: .leading, spacing: 8) { filters.fixedSize() }
                }
                Text("Solo indicizzazione: nessun file viene selezionato automaticamente. Cartelle: Download, Filmati, Documenti, Scrivania, Musica, backup di iPhone/iPad\(vm.extraRoots.isEmpty ? "" : " e \(vm.extraRoots.count) cartelle aggiunte").")
                    .font(.caption).foregroundStyle(.secondary)
                if let report = vm.lastReport { InlineBanner(style: report.bannerStyle, text: report.bannerText) }
            }
            .padding([.horizontal, .top], 24).padding(.bottom, 12)

            if vm.isScanning {
                ProgressView("Indicizzazione in corso…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.files.isEmpty {
                ContentUnavailableView("Nessun indice", systemImage: "doc.viewfinder", description: Text("Premi Indicizza per cercare i file oltre 50 MB."))
                    .frame(maxHeight: .infinity)
            } else {
                Table(vm.filtered, selection: $vm.selection) {
                    TableColumn("Nome") { file in
                        FilePreviewRow(url: file.url, subtitle: file.kind == .backup ? LargeFilesIndexer.backupDeviceName(file.url) : nil) { EmptyView() }
                    }
                    TableColumn("Tipo") { Label($0.kind.title, systemImage: $0.kind.symbol) }.width(140)
                    TableColumn("Ultimo accesso") { file in
                        Text((file.lastAccess ?? file.modified).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—")
                    }.width(120)
                    TableColumn("Dimensione") { Text(ByteFormatter.string($0.bytes)).monospacedDigit() }.width(100)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    Button("Mostra nel Finder") {
                        let urls = vm.files.filter { ids.contains($0.id) }.map(\.url)
                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                    }
                }
            }

            HStack {
                Text("\(vm.filtered.count) file · \(vm.selection.count) selezionati (\(ByteFormatter.string(vm.selectedBytes)))")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Sposta nel Cestino…", systemImage: "trash") { Task { await vm.trashSelected() } }
                    .disabled(vm.selection.isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
        }
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let vm = model.maintenance
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ToolHeader(tool: .maintenance, trailing: AnyView(
                    Button("Aggiorna", systemImage: "arrow.clockwise") { Task { await vm.refresh() } }.disabled(vm.isLoading)))
                if let report = vm.lastReport { InlineBanner(style: report.bannerStyle, text: report.bannerText) }

                SectionCard(title: "Memoria", footer: "Dati letti solo ora, su tua richiesta: nessun monitoraggio continuo.") {
                    let m = vm.memory
                    HStack(alignment: .center, spacing: 24) {
                        ProgressRingView(progress: m.pressure, label: "\(Int(m.pressure * 100))%", caption: "in uso")
                            .frame(width: 110, height: 110)
                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                            row("Totale", m.total); row("App (attiva)", m.active); row("Wired", m.wired)
                            row("Compressa", m.compressed); row("Inattiva", m.inactive); row("Libera", m.free)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("Recuperabile: \(ByteFormatter.memory(m.reclaimable))").monospacedDigit()
                            Button("Libera memoria…", systemImage: "memorychip") { Task { await vm.purge() } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }

                SectionCard(title: "App in esecuzione",
                            footer: model.permissions.hasAccessibility ? "Le app che non rispondono sono elencate per prime." : "Concedi Accessibilità per riconoscere le app che non rispondono.") {
                    if !model.permissions.hasAccessibility {
                        Button("Apri impostazioni Accessibilità") { model.permissions.openAccessibilitySettings() }
                            .padding(.bottom, 8)
                    }
                    if vm.isLoading && vm.apps.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(vm.apps) { app in
                        HStack {
                            if let id = app.bundleIdentifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                                Image(nsImage: IconCache.icon(for: url)).resizable().frame(width: 24, height: 24)
                            }
                            Text(app.name)
                            if app.isResponding == false {
                                Label("Non risponde", systemImage: "exclamationmark.octagon.fill")
                                    .font(.caption).foregroundStyle(.red).symbolEffect(.pulse)
                            }
                            Spacer()
                            Text(ByteFormatter.memory(app.memoryFootprint)).monospacedDigit().foregroundStyle(.secondary)
                            Button("Chiudi") { Task { await vm.quit(app, force: false) } }.controlSize(.small)
                            Button("Forza") { Task { await vm.quit(app, force: true) } }.controlSize(.small)
                        }
                        .padding(.vertical, 2)
                        Divider().opacity(0.4)
                    }
                }
            }
            .padding(24)
            .animation(.snappy, value: vm.apps)
        }
        .task { model.permissions.refresh(); await vm.refresh() }
    }

    private func row(_ title: String, _ bytes: UInt64) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(ByteFormatter.memory(bytes)).monospacedDigit()
        }
    }
}

// MARK: - Permissions

struct PermissionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let p = model.permissions
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ToolHeader(tool: .permissions, trailing: AnyView(Button("Ricontrolla", systemImage: "arrow.clockwise") { p.refresh() }))
                SectionCard(footer: "Necessario per analizzare Cestino, Mail, log di sistema e alcune cache. ToolKit non invia i tuoi dati a nessuno: l'unico strumento che usa Internet è Scarica video.") {
                    permissionRow("Accesso completo al disco", symbol: "externaldrive.fill.badge.checkmark", granted: p.hasFullDiskAccess) { p.openFullDiskAccessSettings() }
                }
                SectionCard(footer: "Richiesto da macOS solo se scegli di rimuovere lingue o slice inutili dalle app di terze parti.") {
                    permissionRow("Gestione app", symbol: "app.badge.checkmark", granted: nil) { p.openAppManagementSettings() }
                }
                SectionCard(footer: "Facoltativo: serve a riconoscere le app che non rispondono e a bloccare la tastiera in Pulizia.") {
                    permissionRow("Accessibilità", symbol: "accessibility", granted: p.hasAccessibility) { p.openAccessibilitySettings() }
                }
                SectionCard(title: "Regole di sicurezza sempre attive") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Mai scritture in /System o percorsi protetti da SIP", systemImage: "lock.shield")
                        Label("Mai accesso a Portachiavi e credenziali", systemImage: "key.slash")
                        Label("App Apple e del Mac App Store mai modificate", systemImage: "apple.logo")
                        Label("Documenti, foto e progetti toccati solo se li scegli tu", systemImage: "person.badge.shield.checkmark")
                        Label("Ogni modifica richiede un riepilogo e la tua conferma", systemImage: "checklist.checked")
                    }
                }
                SectionCard(title: "Strumenti locali opzionali", footer: "Ampliano i formati supportati. Vengono eseguiti offline, solo durante il lavoro richiesto.") {
                    ForEach(LocalTool.allCases) { tool in
                        HStack {
                            Image(systemName: tool.isAvailable ? "checkmark.circle.fill" : "circle.dashed")
                                .foregroundStyle(tool.isAvailable ? .green : .secondary)
                            Text(tool.displayName)
                            Spacer()
                            Text(tool.isEmbedded ? "incluso in ToolKit" : tool.isAvailable ? (tool.url?.path(percentEncoded: false) ?? "") : tool.installHint)
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(24)
        }
    }

    private func permissionRow(_ title: String, symbol: String, granted: Bool?, open: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical).font(.title2).foregroundStyle(.tint).frame(width: 32)
            Text(title).font(.headline)
            Spacer()
            if let granted {
                Label(granted ? "Concesso" : "Non concesso", systemImage: granted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(granted ? .green : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            Button("Apri Impostazioni", action: open)
        }
    }
}

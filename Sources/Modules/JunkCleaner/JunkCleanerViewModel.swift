import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class JunkCleanerViewModel {
    enum Phase: Equatable {
        case idle
        case scanning(String)
        case cleaning
        case finished
    }

    private(set) var categories: [JunkCategory] = []
    private(set) var phase: Phase = .idle
    private(set) var completedScanners = 0
    private(set) var totalScanners = 0
    var lastReport: OperationReport?
    var includeOptimizableMedia = false
    private var scanTask: Task<Void, Never>?

    private let gatekeeper: ConfirmationGatekeeper

    init(gatekeeper: ConfirmationGatekeeper) {
        self.gatekeeper = gatekeeper
        #if DEBUG
        if DebugDemo.isOn { categories = DebugDemo.categories; phase = .finished }
        #endif
    }

    var isBusy: Bool {
        switch phase {
        case .scanning, .cleaning: return true
        default: return false
        }
    }

    func categories(in section: JunkSection) -> [JunkCategory] {
        categories.filter { $0.section == section && !$0.items.isEmpty }
    }

    func totalBytes(in section: JunkSection) -> Int64 { categories(in: section).reduce(0) { $0 + $1.totalBytes } }
    func selectedBytes(in section: JunkSection) -> Int64 { categories(in: section).reduce(0) { $0 + $1.selectedBytes } }
    var selectedBytes: Int64 { categories.reduce(0) { $0 + $1.selectedBytes } }
    var scanProgress: Double { totalScanners == 0 ? 0 : Double(completedScanners) / Double(totalScanners) }

    // MARK: Scan

    func scan() {
        scanTask?.cancel()
        InPlaceOptimizerEngine.shared.discard(optimizationCandidates())
        categories = []
        lastReport = nil
        var scanners: [any JunkScanner] = [CacheScanner(), LogsScanner(), XcodeCleaner(), PreferencesAuditor(),
                                           LocalizationCleaner(), UniversalBinaryThinner(),
                                           MailAttachmentScanner(), UnifiedTrashScanner()]
        if includeOptimizableMedia { scanners.append(MediaOptimizationScanner()) }
        totalScanners = scanners.count
        completedScanners = 0
        phase = .scanning("Preparazione…")

        scanTask = Task {
            let context = await ScanContext.make()
            await withTaskGroup(of: [JunkCategory].self) { group in
                // Scanners are I/O bound; each one throttles its own inner work by thermal budget.
                let budget = ThermalAwareTaskScheduler.currentBudget(ioBound: true)
                for scanner in scanners {
                    group.addTask(priority: budget.priority) {
                        await scanner.scan(context: context)
                    }
                }
                for await result in group {
                    if Task.isCancelled { break }
                    self.categories.append(contentsOf: result)
                    self.completedScanners += 1
                    self.phase = .scanning("\(self.completedScanners) di \(self.totalScanners) analisi completate")
                }
            }
            self.categories.sort { $0.totalBytes > $1.totalBytes }
            self.phase = Task.isCancelled ? .idle : .finished
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        phase = categories.isEmpty ? .idle : .finished
    }

    // MARK: Selection

    func setSelected(_ selected: Bool, item: JunkItem, in categoryID: String) {
        guard let c = categories.firstIndex(where: { $0.id == categoryID }),
              let i = categories[c].items.firstIndex(where: { $0.id == item.id }),
              categories[c].items[i].isSelectable else { return }
        categories[c].items[i].isSelected = selected
    }

    func setAllSelected(_ selected: Bool, categoryID: String) {
        guard let c = categories.firstIndex(where: { $0.id == categoryID }) else { return }
        for i in categories[c].items.indices where categories[c].items[i].isSelectable {
            categories[c].items[i].isSelected = selected
        }
    }

    func selectionState(_ category: JunkCategory) -> Bool? {
        let selectable = category.selectableItems
        guard !selectable.isEmpty else { return false }
        let selected = selectable.filter(\.isSelected).count
        if selected == 0 { return false }
        return selected == selectable.count ? true : nil
    }

    private func optimizationCandidates() -> [OptimizationCandidate] {
        categories.flatMap(\.items).compactMap {
            if case .optimize(let candidate) = $0.action { return candidate }
            return nil
        }
    }

    // MARK: Clean

    func clean(section: JunkSection) async {
        let selected = categories(in: section).flatMap { category in
            category.items.filter { $0.isSelected && $0.isSelectable }.map { (category, $0) }
        }
        guard !selected.isEmpty else { return }

        var plan = ActionPlan(title: "Pulire \(selected.count) elementi da \(section.title)?",
                              summary: "Verranno recuperati circa \(ByteFormatter.string(selected.reduce(0) { $0 + $1.1.bytes })). Controlla l'elenco: nulla viene toccato finché non confermi.",
                              items: [], confirmTitle: section == .optimizable ? "Ottimizza" : "Pulisci")
        var touchesBundles = false
        var hasRemovals = false
        for (category, item) in selected {
            let operation: PlannedOperation
            switch item.action {
            case .remove(let context):
                operation = .removeItem(item.url, context: context); hasRemovals = true
            case let .bundleResources(app, resources):
                operation = .removeBundleResources(app: app, resources: resources); touchesBundles = true
            case let .thin(app, executables, keep):
                operation = .thinBinaries(app: app, executables: executables, keepArchitecture: keep); touchesBundles = true
            case .simulator(let udid):
                operation = .deleteSimulator(udid: udid, url: item.url)
            case .optimize(let candidate):
                operation = .replaceFile(original: candidate.original, optimized: candidate.optimized)
            case .readOnly:
                continue
            }
            plan.items.append(PlanItem(title: item.title, detail: "\(category.title) · \(item.detail)", bytes: item.bytes, operation: operation))
        }
        plan.offersDeletionModes = hasRemovals
        if touchesBundles {
            plan.warnings.append("Le app modificate vengono ri-firmate con una firma ad-hoc locale: aggiornamenti automatici, iCloud o portachiavi di alcune app potrebbero smettere di funzionare finché non le reinstalli.")
            plan.warnings.append("macOS chiederà il permesso 'Gestione app' (Privacy e sicurezza) per modificare i pacchetti.")
            plan.requiresAcknowledgement = true
        }
        if selected.contains(where: { $0.1.risk == .review }) {
            plan.warnings.append("Hai selezionato elementi da verificare manualmente (non preselezionati).")
        }
        if section == .optimizable {
            plan.warnings.append("Gli originali vengono spostati nel Cestino: puoi ripristinarli da lì.")
        }

        guard let approved = await gatekeeper.request(plan) else { return }
        phase = .cleaning
        let report = await FileOperator.execute(approved)
        lastReport = report
        let failedTitles = Set(report.failures.compactMap { $0.components(separatedBy: ":").first })
        let executedIDs = Set(selected.map(\.1.id))
        for c in categories.indices {
            categories[c].items.removeAll { executedIDs.contains($0.id) && !failedTitles.contains($0.title) }
        }
        phase = .finished
    }
}

// MARK: - Large & old files

@MainActor
@Observable
final class LargeFilesViewModel {
    enum AgeFilter: Int, CaseIterable, Identifiable {
        case any = 0, month = 30, halfYear = 182, year = 365
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .any: return "Qualsiasi data"
            case .month: return "Non aperti da 1 mese"
            case .halfYear: return "Non aperti da 6 mesi"
            case .year: return "Non aperti da 1 anno"
            }
        }
    }

    enum SizeFilter: Int64, CaseIterable, Identifiable {
        case mb50 = 50_000_000, mb500 = 500_000_000, gb1 = 1_000_000_000
        var id: Int64 { rawValue }
        var title: String { ByteFormatter.string(rawValue) }
    }

    private(set) var files: [LargeFile] = []
    private(set) var isScanning = false
    var sizeFilter: SizeFilter = .mb50
    var kindFilter: LargeFile.Kind = .all
    var ageFilter: AgeFilter = .any
    var selection: Set<String> = []
    var extraRoots: [URL] = FolderAccessStore.savedFolders()
    var lastReport: OperationReport?
    private let gatekeeper: ConfirmationGatekeeper

    init(gatekeeper: ConfirmationGatekeeper) { self.gatekeeper = gatekeeper }

    var filtered: [LargeFile] {
        let cutoff = ageFilter == .any ? nil : Date().addingTimeInterval(-Double(ageFilter.rawValue) * 86_400)
        return files.filter { file in
            file.bytes >= sizeFilter.rawValue
                && (kindFilter == .all || file.kind == kindFilter)
                && (cutoff == nil || (file.lastAccess ?? file.modified ?? .distantPast) < cutoff!)
        }
    }

    var selectedBytes: Int64 { files.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.bytes } }

    func scan() async {
        isScanning = true
        selection = []
        files = await LargeFilesIndexer.index(roots: LargeFilesIndexer.defaultRoots + extraRoots)
        isScanning = false
    }

    func addFolder() async {
        extraRoots += await FolderAccessStore.pickFolders(message: "Scegli altre cartelle da indicizzare")
    }

    func reveal(_ file: LargeFile) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }

    func trashSelected() async {
        let chosen = files.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let plan = ActionPlan(title: "Spostare \(chosen.count) file nel Cestino?",
                              summary: "Li hai scelti tu dall'indice. Restano recuperabili dal Cestino finché non lo svuoti.",
                              items: chosen.map {
                                  PlanItem(title: $0.url.lastPathComponent, detail: $0.url.deletingLastPathComponent().path(percentEncoded: false),
                                           bytes: $0.bytes, operation: .removeItem($0.url, context: .userSelection))
                              },
                              warnings: chosen.contains { $0.kind == .backup } ? ["Stai rimuovendo un backup di iPhone/iPad: assicurati di averne uno più recente."] : [],
                              confirmTitle: "Sposta nel Cestino", offersDeletionModes: true)
        guard let approved = await gatekeeper.request(plan) else { return }
        lastReport = await FileOperator.execute(approved)
        files.removeAll { !$0.url.fileExists }
        selection = selection.filter { id in files.contains { $0.id == id } }
    }
}

// MARK: - Maintenance (RAM & unresponsive apps)

@MainActor
@Observable
final class MaintenanceViewModel {
    private(set) var memory = MemoryPurger.snapshot()
    private(set) var apps: [MemoryPurger.AppProcess] = []
    private(set) var isLoading = false
    var lastReport: OperationReport?
    private let gatekeeper: ConfirmationGatekeeper

    init(gatekeeper: ConfirmationGatekeeper) { self.gatekeeper = gatekeeper }

    func refresh() async {
        isLoading = true
        memory = MemoryPurger.snapshot()
        apps = await MemoryPurger.userApps()
        isLoading = false
    }

    func purge() async {
        let plan = ActionPlan(title: "Liberare la memoria inattiva?",
                              summary: "Esegue 'purge' una sola volta con la password di amministratore: svuota le cache su disco inattive. Le app potrebbero rallentare per qualche secondo mentre le ricaricano.",
                              items: [PlanItem(title: "Memoria inattiva e purgeable", detail: "purge (una tantum, nessun processo residente)",
                                               bytes: Int64(memory.reclaimable), operation: .purgeInactiveMemory)],
                              confirmTitle: "Libera memoria")
        guard let approved = await gatekeeper.request(plan) else { return }
        lastReport = await FileOperator.execute(approved)
        await refresh()
    }

    func quit(_ app: MemoryPurger.AppProcess, force: Bool) async {
        let plan = ActionPlan(title: force ? "Uscita forzata da \(app.name)?" : "Chiudere \(app.name)?",
                              summary: force ? "Le modifiche non salvate in \(app.name) andranno perse." : "\(app.name) riceve una normale richiesta di chiusura e può chiederti di salvare.",
                              items: [PlanItem(title: app.name, detail: "PID \(app.pid) · \(ByteFormatter.string(Int64(app.memoryFootprint)))",
                                               bytes: 0, operation: .terminateApp(pid: app.pid, name: app.name, force: force))],
                              confirmTitle: force ? "Forza uscita" : "Chiudi")
        guard let approved = await gatekeeper.request(plan) else { return }
        lastReport = await FileOperator.execute(approved)
        try? await Task.sleep(for: .seconds(1))
        await refresh()
    }
}

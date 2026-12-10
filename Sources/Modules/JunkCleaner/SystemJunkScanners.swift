import Foundation

/// Measures each child of `folder` concurrently and wraps it as a removable junk item.
private func measuredChildren(of folder: URL, context: GuardContext = .junkCleanup,
                              includeHidden: Bool = false,
                              filter: @escaping @Sendable (URL) -> Bool = { _ in true },
                              risk: @escaping @Sendable (URL) -> RiskLevel = { _ in .safe },
                              detail: @escaping @Sendable (URL) -> String = { _ in "" }) async -> [JunkItem] {
    let children = DirectorySizer.children(of: folder, includeHidden: includeHidden).filter(filter)
    let items: [JunkItem?] = await ThermalAwareTaskScheduler.map(children, ioBound: true) { url in
        let decision = FileSystemGuard.shared.check(url, for: context)
        let size = DirectorySizer.allocatedSize(of: url)
        guard size > 0 else { return nil }
        let level: RiskLevel = decision.isAllowed ? risk(url) : .readOnly
        return JunkItem(url: url, detail: decision.isAllowed ? detail(url) : "Solo lettura",
                        bytes: size, action: decision.isAllowed ? .remove(context) : .readOnly, risk: level)
    }
    return items.compactMap { $0 }.sorted { $0.bytes > $1.bytes }
}

// MARK: - Caches

struct CacheScanner: JunkScanner {
    let name = "Cache"

    func scan(context: ScanContext) async -> [JunkCategory] {
        let ownID = Bundle.main.bundleIdentifier ?? ""
        // Without Full Disk Access, Apple's own caches sit behind privacy prompts (Music, Photos…):
        // they are skipped instead of triggering system dialogs.
        let skipApple = !context.hasFullDiskAccess
        let user = await measuredChildren(of: FileSystemPaths.inHome("Library/Caches"),
                                          filter: { $0.lastPathComponent != ownID && !(skipApple && $0.lastPathComponent.hasPrefix("com.apple.")) },
                                          risk: { context.isInUse($0.lastPathComponent) ? .review : .safe },
                                          detail: { context.isInUse($0.lastPathComponent) ? "App in esecuzione: chiudila prima" : "Cache applicazione" })
        let shared = await measuredChildren(of: URL(filePath: "/Library/Caches"), detail: { _ in "Cache condivisa" })
        // /System/Library/Caches is SIP-protected: listed for transparency, never writable.
        let system = await measuredChildren(of: URL(filePath: "/System/Library/Caches"), risk: { _ in .readOnly })

        return [
            JunkCategory(id: "cache.user", section: .systemJunk, title: "Cache delle applicazioni",
                         subtitle: "~/Library/Caches", symbol: "archivebox", items: user,
                         note: "Le app ricreano le cache quando servono." + (skipApple ? " Le cache di app Apple richiedono Accesso completo al disco." : "")),
            JunkCategory(id: "cache.shared", section: .systemJunk, title: "Cache condivise",
                         subtitle: "/Library/Caches", symbol: "archivebox.fill", items: shared,
                         note: "Gli elementi di proprietà di sistema richiedono la password di amministratore."),
            JunkCategory(id: "cache.system", section: .systemJunk, title: "Cache di sistema (protette)",
                         subtitle: "/System/Library/Caches", symbol: "lock.shield", items: system,
                         note: "Protette da SIP: macOS le gestisce da solo, ToolKit non le modifica."),
        ]
    }
}

// MARK: - Logs & crash reports

struct LogsScanner: JunkScanner {
    let name = "Log"
    private static let crashExtensions: Set<String> = ["crash", "ips", "diag", "spin", "hang", "panic", "cpu_resource", "wakeups_resource"]
    private static func isCrash(_ url: URL) -> Bool { crashExtensions.contains(url.pathExtension.lowercased()) }

    func scan(context: ScanContext) async -> [JunkCategory] {

        var crashes: [JunkItem] = []
        for folder in [FileSystemPaths.inHome("Library/Logs/DiagnosticReports"), URL(filePath: "/Library/Logs/DiagnosticReports")] {
            crashes += await measuredChildren(of: folder, filter: { Self.isCrash($0) || $0.isDirectoryURL },
                                              detail: { _ in "Report di arresto anomalo / diagnostica" })
        }
        let userLogs = await measuredChildren(of: FileSystemPaths.inHome("Library/Logs"),
                                              filter: { $0.lastPathComponent != "DiagnosticReports" },
                                              detail: { _ in "Log utente" })
        let systemLogs = await measuredChildren(of: URL(filePath: "/Library/Logs"),
                                                filter: { $0.lastPathComponent != "DiagnosticReports" },
                                                detail: { _ in "Log di sistema" })
        // /var/log: only rotated archives or logs older than a week (active logs stay).
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        let varLogs = await measuredChildren(of: URL(filePath: "/private/var/log"), filter: { url in
            let name = url.lastPathComponent
            if name.hasSuffix(".gz") || name.hasSuffix(".bz2") || name.hasSuffix(".zip") { return true }
            if name.range(of: #"\.\d+$"#, options: .regularExpression) != nil { return true }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            return modified < weekAgo && !url.isDirectoryURL
        }, detail: { _ in "Log ruotato / obsoleto" })

        return [
            JunkCategory(id: "logs.crash", section: .systemJunk, title: "Report di arresto anomalo",
                         subtitle: "DiagnosticReports (.crash, .ips)", symbol: "exclamationmark.triangle", items: crashes),
            JunkCategory(id: "logs.user", section: .systemJunk, title: "Log utente",
                         subtitle: "~/Library/Logs", symbol: "doc.text", items: userLogs),
            JunkCategory(id: "logs.system", section: .systemJunk, title: "Log di sistema",
                         subtitle: "/Library/Logs, /var/log", symbol: "doc.text.fill", items: systemLogs + varLogs,
                         note: "I log attivi di /var/log non vengono toccati."),
        ]
    }
}

// MARK: - Xcode

struct XcodeCleaner: JunkScanner {
    let name = "Xcode"

    private struct SimctlList: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let isAvailable: Bool?
            let dataPath: String?
            let lastBootedAt: String?
        }
        let devices: [String: [Device]]
    }

    func scan(context: ScanContext) async -> [JunkCategory] {
        let developer = FileSystemPaths.inHome("Library/Developer")
        guard developer.fileExists else { return [] }

        let derived = await measuredChildren(of: developer.appending(path: "Xcode/DerivedData"),
                                             detail: { _ in "File intermedi di build (ricreati alla prossima build)" })
        var archives: [JunkItem] = []
        for day in DirectorySizer.children(of: developer.appending(path: "Xcode/Archives")) {
            let dayItems = await measuredChildren(of: day, filter: { $0.pathExtension == "xcarchive" },
                                                  risk: { _ in .review },
                                                  detail: { url in
                                                      let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                                                      return "Archivio del \(date.formatted(date: .abbreviated, time: .omitted)) — servono i dSYM per i crash?"
                                                  })
            archives += dayItems
        }
        var deviceSupport: [JunkItem] = []
        for platform in ["iOS DeviceSupport", "macOS DeviceSupport", "watchOS DeviceSupport"] {
            deviceSupport += await measuredChildren(of: developer.appending(path: "Xcode/\(platform)"),
                                                    risk: { _ in .review },
                                                    detail: { _ in "Simboli di dispositivo (riscaricati al prossimo collegamento)" })
        }

        var simulators: [JunkItem] = []
        if let output = try? await ProcessRunner.run(URL(filePath: "/usr/bin/xcrun"), arguments: ["simctl", "list", "-j", "devices"]),
           output.succeeded, let list = try? JSONDecoder().decode(SimctlList.self, from: output.stdout) {
            let devicesRoot = developer.appending(path: "CoreSimulator/Devices")
            for (runtime, devices) in list.devices {
                let runtimeName = runtime.components(separatedBy: ".").last?.replacingOccurrences(of: "-", with: " ") ?? runtime
                for device in devices {
                    let url = devicesRoot.appending(path: device.udid)
                    let size = DirectorySizer.allocatedSize(of: url)
                    guard size > 0 else { continue }
                    let unavailable = device.isAvailable == false
                    simulators.append(JunkItem(url: url, title: "\(device.name) (\(runtimeName))",
                                               detail: unavailable ? "Runtime non più installato" : (device.lastBootedAt == nil ? "Mai avviato" : "In uso di recente"),
                                               bytes: size, action: .simulator(udid: device.udid),
                                               risk: unavailable ? .safe : .review))
                }
            }
        }
        simulators.sort { $0.bytes > $1.bytes }
        let simCaches = await measuredChildren(of: developer.appending(path: "CoreSimulator/Caches"),
                                               detail: { _ in "Cache del simulatore" })

        return [
            JunkCategory(id: "xcode.derived", section: .systemJunk, title: "Xcode · DerivedData",
                         subtitle: "~/Library/Developer/Xcode/DerivedData", symbol: "hammer", items: derived),
            JunkCategory(id: "xcode.archives", section: .systemJunk, title: "Xcode · Archivi",
                         subtitle: "~/Library/Developer/Xcode/Archives", symbol: "shippingbox", items: archives,
                         note: "Gli archivi contengono i simboli di debug delle versioni pubblicate: non sono preselezionati."),
            JunkCategory(id: "xcode.devicesupport", section: .systemJunk, title: "Xcode · Supporto dispositivi",
                         subtitle: "DeviceSupport", symbol: "iphone.gen3", items: deviceSupport),
            JunkCategory(id: "xcode.simulators", section: .systemJunk, title: "Simulatori",
                         subtitle: "~/Library/Developer/CoreSimulator", symbol: "ipad.and.iphone", items: simulators + simCaches,
                         note: "I simulatori si eliminano con 'simctl delete', come fa Xcode."),
        ].filter { !$0.items.isEmpty }
    }
}

// MARK: - Preferences & orphaned Application Support

struct PreferencesAuditor: JunkScanner {
    let name = "Preferenze"

    /// Apple-owned or shared folders that must never be flagged as orphans.
    private static let protectedSupportFolders: Set<String> = [
        "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "CloudDocs", "CrashReporter", "Dock", "FileProvider",
        "Knowledge", "MobileSync", "SyncServices", "iCloud", "icdd", "accountsd", "Animoji", "DiskImages", "Ubiquity",
        "networkserviceproxy", "AppStore", "App Store", "Accounts", "CoreParsec", "DifferentialPrivacy", "Quick Look",
        "ScreenTimeAgent", "Photos", "Mail", "Safari", "Maps", "FaceTime", "Wallpaper", "Siri", "Spotlight",
        "TextInput", "homeenergyd", "locationaccessstored", "videosubscriptionsd", "AppleMediaServices", "ToolKit",
    ]

    func scan(context: ScanContext) async -> [JunkCategory] {
        // Corrupted plists: unreadable by PropertyListSerialization.
        let prefsFolder = FileSystemPaths.inHome("Library/Preferences")
        // Apple's preference domains are maintained by cfprefsd and some are privacy-protected: never audited.
        func audited(_ url: URL) -> Bool { url.pathExtension == "plist" && !url.lastPathComponent.hasPrefix("com.apple.") && !url.lastPathComponent.hasPrefix(".GlobalPreferences") }
        var files = DirectorySizer.children(of: prefsFolder).filter(audited)
        files += DirectorySizer.children(of: prefsFolder.appending(path: "ByHost")).filter(audited)
        let corrupted: [JunkItem?] = await ThermalAwareTaskScheduler.map(files, ioBound: true) { url in
            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                return JunkItem(url: url, detail: "File vuoto o illeggibile", bytes: max(url.fileSize, 1), action: .remove(.junkCleanup), risk: .review)
            }
            if (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil { return nil }
            return JunkItem(url: url, detail: "Property list danneggiata", bytes: max(url.fileSize, 1), action: .remove(.junkCleanup), risk: .safe)
        }

        // Orphaned Application Support folders.
        let ids = Set(context.installedApps.compactMap { $0.bundleIdentifier?.lowercased() })
        let names = context.installedApps.map { $0.name.lowercased() }
        let support = FileSystemPaths.inHome("Library/Application Support")
        let candidates = DirectorySizer.children(of: support).filter { url in
            let name = url.lastPathComponent
            let lower = name.lowercased()
            guard url.isDirectoryURL, !Self.protectedSupportFolders.contains(name), !lower.hasPrefix("com.apple.") else { return false }
            if lower.split(separator: ".").count >= 3 {               // reverse-DNS bundle id
                return !ids.contains(lower) && !ids.contains(where: { $0.hasPrefix(lower) || lower.hasPrefix($0) })
            }
            // Vendor/app name: orphan only when no installed app name or bundle id mentions it.
            return !names.contains(where: { $0.contains(lower) || lower.contains($0) })
                && !ids.contains(where: { $0.contains(lower.replacingOccurrences(of: " ", with: "")) })
        }
        let orphans: [JunkItem?] = await ThermalAwareTaskScheduler.map(candidates, ioBound: true) { url in
            let size = DirectorySizer.allocatedSize(of: url)
            guard size > 0 else { return nil }
            return JunkItem(url: url, detail: "Nessuna app installata corrispondente", bytes: size, action: .remove(.junkCleanup), risk: .review)
        }

        return [
            JunkCategory(id: "prefs.broken", section: .systemJunk, title: "Preferenze danneggiate",
                         subtitle: "~/Library/Preferences", symbol: "slider.horizontal.3", items: corrupted.compactMap { $0 },
                         note: "Solo i file .plist che macOS non riesce a leggere."),
            JunkCategory(id: "support.orphans", section: .systemJunk, title: "Dati di app disinstallate",
                         subtitle: "~/Library/Application Support", symbol: "questionmark.folder",
                         items: orphans.compactMap { $0 }.sorted { $0.bytes > $1.bytes },
                         note: "Confronto con le app in /Applications e ~/Applications: controlla prima di rimuovere, nulla è preselezionato."),
        ]
    }
}

import Foundation

enum JunkSection: String, CaseIterable, Identifiable, Sendable {
    case systemJunk, mailAttachments, trashBins, optimizable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemJunk: return "Spazzatura di sistema"
        case .mailAttachments: return "Allegati Mail"
        case .trashBins: return "Cestini"
        case .optimizable: return "File ottimizzabili senza perdita di qualità"
        }
    }

    var symbol: String {
        switch self {
        case .systemJunk: return "gearshape.2"
        case .mailAttachments: return "paperclip"
        case .trashBins: return "trash"
        case .optimizable: return "wand.and.sparkles"
        }
    }
}

enum JunkItemAction: Sendable, Hashable {
    case remove(GuardContext)
    case bundleResources(app: URL, resources: [URL])
    case thin(app: URL, executables: [URL], keep: String)
    case simulator(udid: String)
    case optimize(OptimizationCandidate)
    /// Shown for information only; the UI never offers a checkbox.
    case readOnly
}

enum RiskLevel: Sendable, Hashable {
    /// Regenerated automatically; pre-selected.
    case safe
    /// Worth a look before removing; never pre-selected.
    case review
    /// Cannot be changed (SIP, Apple data or API limits).
    case readOnly
}

struct JunkItem: Identifiable, Sendable, Hashable {
    let id: String
    let url: URL
    let title: String
    let detail: String
    let bytes: Int64
    let action: JunkItemAction
    let risk: RiskLevel
    var isSelected: Bool

    init(url: URL, title: String? = nil, detail: String = "", bytes: Int64, action: JunkItemAction, risk: RiskLevel, id: String? = nil) {
        self.id = id ?? url.path(percentEncoded: false)
        self.url = url
        self.title = title ?? url.lastPathComponent
        self.detail = detail
        self.bytes = bytes
        self.action = action
        self.risk = risk
        self.isSelected = risk == .safe
    }

    var isSelectable: Bool { risk != .readOnly }
}

struct JunkCategory: Identifiable, Sendable {
    let id: String
    let section: JunkSection
    let title: String
    let subtitle: String
    let symbol: String
    var items: [JunkItem]
    var note: String?

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var selectedBytes: Int64 { items.filter { $0.isSelected && $0.isSelectable }.reduce(0) { $0 + $1.bytes } }
    var selectableItems: [JunkItem] { items.filter(\.isSelectable) }
    var isReadOnly: Bool { selectableItems.isEmpty }
}

protocol JunkScanner: Sendable {
    var name: String { get }
    func scan(context: ScanContext) async -> [JunkCategory]
}

/// Facts computed once per scan and shared by all scanners.
struct ScanContext: Sendable {
    struct InstalledApp: Sendable {
        let url: URL
        let bundleIdentifier: String?
        let name: String
        let isApple: Bool
        let isAppStore: Bool
        let executable: URL?
    }

    let nativeArchitecture: String
    let keptLanguageFolders: Set<String>
    let installedApps: [InstalledApp]
    let runningBundleIDs: Set<String>
    /// Lower-cased bundle ids and names of running apps, to spot caches in use ("Google" ↔ Chrome).
    let runningNames: Set<String>
    let hasFullDiskAccess: Bool

    func isInUse(_ folderName: String) -> Bool {
        let lower = folderName.lowercased()
        return runningNames.contains { $0 == lower || $0.contains(lower) || (lower.count > 3 && lower.contains($0)) }
    }

    static func make() async -> ScanContext {
        let (running, names) = await MainActor.run {
            (Set(NSWorkspaceRunningApps.bundleIdentifiers()), Set(NSWorkspaceRunningApps.names()))
        }
        return ScanContext(nativeArchitecture: Self.machineArchitecture(),
                           keptLanguageFolders: Self.languagesToKeep(),
                           installedApps: Self.enumerateApps(),
                           runningBundleIDs: running,
                           runningNames: names.union(running.map { $0.lowercased() }),
                           hasFullDiskAccess: PermissionManager.probeFullDiskAccess())
    }

    static func machineArchitecture() -> String {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0, value == 1 { return "arm64" }
        return "x86_64"
    }

    /// System languages + English/Base fallbacks, in all historical `.lproj` spellings.
    static func languagesToKeep() -> Set<String> {
        let legacyNames: [String: String] = [
            "en": "English", "it": "Italian", "fr": "French", "de": "German", "es": "Spanish",
            "ja": "Japanese", "nl": "Dutch", "pt": "Portuguese", "sv": "Swedish", "da": "Danish",
            "fi": "Finnish", "no": "Norwegian", "nb": "Norwegian", "ko": "Korean", "zh": "Chinese",
            "ru": "Russian", "pl": "Polish",
        ]
        var keep: Set<String> = ["base", "en", "english", "en_us", "en-us", "en_gb", "en-gb"]
        for identifier in Locale.preferredLanguages + [Locale.current.identifier] {
            let lower = identifier.lowercased()
            let language = Locale(identifier: identifier).language.languageCode?.identifier.lowercased() ?? lower
            keep.insert(lower)
            keep.insert(lower.replacingOccurrences(of: "-", with: "_"))
            keep.insert(language)
            if let region = Locale(identifier: identifier).region?.identifier.lowercased() {
                keep.insert("\(language)_\(region)"); keep.insert("\(language)-\(region)")
            }
            if let script = Locale(identifier: identifier).language.script?.identifier.lowercased() {
                keep.insert("\(language)-\(script)"); keep.insert("\(language)_\(script)")
            }
            if let legacy = legacyNames[language] { keep.insert(legacy.lowercased()) }
        }
        return keep
    }

    static func enumerateApps() -> [InstalledApp] {
        let roots = [URL(filePath: "/Applications"), FileSystemPaths.inHome("Applications")]
        var apps: [InstalledApp] = []
        for root in roots {
            let first = DirectorySizer.children(of: root)
            var candidates = first.filter { $0.pathExtension == "app" }
            // One level of sub-folders (e.g. /Applications/Utilities, vendor folders).
            for folder in first where folder.pathExtension != "app" && folder.isDirectoryURL {
                candidates += DirectorySizer.children(of: folder).filter { $0.pathExtension == "app" }
            }
            for url in candidates {
                let bundle = Bundle(url: url)
                let id = bundle?.bundleIdentifier
                let isApple = id?.hasPrefix("com.apple.") ?? false
                let isMAS = FileManager.default.fileExists(atPath: url.appending(path: "Contents/_MASReceipt").path(percentEncoded: false))
                apps.append(InstalledApp(url: url, bundleIdentifier: id,
                                         name: url.deletingPathExtension().lastPathComponent,
                                         isApple: isApple, isAppStore: isMAS,
                                         executable: bundle?.executableURL))
            }
        }
        return apps
    }
}

import AppKit

@MainActor
enum NSWorkspaceRunningApps {
    static func bundleIdentifiers() -> [String] {
        NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
    }

    static func names() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.localizedName?.lowercased() }
    }
}

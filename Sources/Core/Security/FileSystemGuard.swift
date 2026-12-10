import Foundation
import Darwin

/// Why a path may be touched. Each context opens a different, narrow set of roots.
enum GuardContext: Sendable, Hashable {
    /// Junk cleaner: caches, logs, developer data, trash, mail downloads…
    case junkCleanup
    /// Changing resources inside a third-party `.app` bundle (localisations, binary thinning).
    case bundleMaintenance
    /// A file the user picked explicitly (Large & Old Files, media optimisation, converter output).
    case userSelection
}

enum GuardDecision: Sendable, Equatable {
    case allowed
    case denied(String)

    var isAllowed: Bool { self == .allowed }
}

/// Hard-coded, non-negotiable write/delete policy. Every destructive call in the app goes through
/// `check(_:for:)` immediately before it runs, so a path that changes between scan and action
/// (symlink swap, remount) is re-evaluated.
struct FileSystemGuard: Sendable {
    static let shared = FileSystemGuard()

    private let home: String

    /// Never writable, in any context, including their descendants.
    private let deniedRoots: [String]
    /// Directories that may be emptied in `.junkCleanup` (only their descendants, never the root itself).
    private let junkRoots: [String]

    init(homeDirectory: String = NSHomeDirectory()) {
        let home = URL(filePath: homeDirectory).canonicalPath
        self.home = home
        // Every root goes through the same canonicalisation as the checked path
        // (e.g. /private/var/log and /var/log become the same string).
        func canonical(_ paths: [String]) -> [String] {
            Array(Set(paths.flatMap { [$0, URL(filePath: $0).canonicalPath] }))
        }
        deniedRoots = canonical([
            "/System", "/bin", "/sbin", "/usr", "/etc", "/private/etc", "/dev", "/cores",
            "/private/var/db", "/private/var/vm", "/private/var/root", "/private/var/protected",
            "/Library/Keychains", "/Library/Apple", "/Library/Security", "/Library/SystemExtensions",
            "/Library/Application Support/com.apple.TCC",
            home + "/Library/Keychains",
            home + "/Library/Application Support/com.apple.TCC",
            home + "/Library/Mobile Documents",       // iCloud Drive
            home + "/Library/CloudStorage",           // File Provider (Dropbox, OneDrive, Drive…)
            home + "/Library/Group Containers",
            home + "/Library/Accounts",
            home + "/Library/Cookies",
            home + "/Library/Safari",
            home + "/Library/Messages",
            home + "/Library/Photos",
            home + "/Library/Caches/com.apple.bird",          // iCloud Drive daemon state
            home + "/Library/Caches/CloudKit",
            home + "/Library/Caches/com.apple.CloudPhotosConfiguration",
            home + "/Library/Caches/com.apple.akd",
            home + "/Library/Caches/com.apple.nsurlsessiond",
            "/Library/Caches/com.apple.amsengagementd.classicdatavault",
        ])
        junkRoots = canonical([
            home + "/Library/Caches",
            "/Library/Caches",
            home + "/Library/Logs",
            "/Library/Logs",
            "/private/var/log",
            home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Developer/Xcode/Archives",
            home + "/Library/Developer/Xcode/iOS DeviceSupport",
            home + "/Library/Developer/Xcode/macOS DeviceSupport",
            home + "/Library/Developer/Xcode/watchOS DeviceSupport",
            home + "/Library/Developer/CoreSimulator/Devices",
            home + "/Library/Developer/CoreSimulator/Caches",
            home + "/Library/Preferences",
            home + "/Library/Application Support",
            home + "/Library/Mail",
            home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
            home + "/.Trash",
        ])
    }

    // MARK: Public API

    func check(_ url: URL, for context: GuardContext) -> GuardDecision {
        let raw = url.standardizedFileURL.path(percentEncoded: false)
        guard raw.hasPrefix("/"), !raw.contains("/../") else { return .denied("Percorso non valido") }
        let path = url.canonicalPath
        guard path != "/", path != home, path != "/Volumes", path != "/Applications", path != "/Users" else {
            return .denied("Cartella di primo livello protetta")
        }
        if path == Bundle.main.bundleURL.canonicalPath || path.hasPrefix(Bundle.main.bundleURL.canonicalPath + "/") {
            return .denied("Non è possibile modificare ToolKit stesso")
        }
        for denied in deniedRoots where Self.isSame(path, orInside: denied) {
            return .denied("Percorso protetto (\(denied.replacingOccurrences(of: home, with: "~")))")
        }
        if let reason = protectionFlagsReason(path) { return .denied(reason) }

        switch context {
        case .junkCleanup:
            if isVolumeTrash(path) { return .allowed }
            guard let root = junkRoots.first(where: { Self.isStrictlyInside(path, $0) }) else {
                return .denied("Fuori dalle cartelle di pulizia consentite")
            }
            if root.hasSuffix("/Library/Mail"), !(path.contains("/Attachments/") || path.hasSuffix("/Attachments")) {
                return .denied("In Mail si possono rimuovere solo gli allegati scaricati")
            }
            if root.hasSuffix("/Library/Preferences"), !path.hasSuffix(".plist") {
                return .denied("In Preferenze si possono rimuovere solo file .plist")
            }
            return .allowed

        case .bundleMaintenance:
            guard let bundle = enclosingAppBundle(of: path) else { return .denied("Non è dentro un'app") }
            guard bundle.hasPrefix("/Applications/") || bundle.hasPrefix(home + "/Applications/") else {
                return .denied("Solo app in /Applications o ~/Applications")
            }
            guard path != bundle, path.hasPrefix(bundle + "/Contents/") else { return .denied("Solo risorse interne del pacchetto") }
            if let id = Bundle(path: bundle)?.bundleIdentifier, id.hasPrefix("com.apple.") {
                return .denied("Le app Apple non vengono mai modificate")
            }
            if FileManager.default.fileExists(atPath: bundle + "/Contents/_MASReceipt") {
                return .denied("Le app del Mac App Store non vengono modificate")
            }
            return .allowed

        case .userSelection:
            let inHome = Self.isStrictlyInside(path, home)
            let onVolume = path.hasPrefix("/Volumes/") && path.split(separator: "/").count > 2
            guard inHome || onVolume else { return .denied("Sono ammessi solo file nella cartella Inizio o su dischi esterni") }
            if Self.isSame(path, orInside: home + "/Library"),
               !Self.isSame(path, orInside: home + "/Library/Application Support/MobileSync/Backup") {
                return .denied("La Libreria si gestisce dalla Pulizia, non da qui")
            }
            return .allowed
        }
    }

    /// Read access is broader than write access but still refuses credential stores.
    func canRead(_ url: URL) -> Bool {
        let path = url.canonicalPath
        return !(Self.isSame(path, orInside: "/Library/Keychains") || Self.isSame(path, orInside: home + "/Library/Keychains"))
    }

    // MARK: Helpers

    private static func isSame(_ path: String, orInside root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    private static func isStrictlyInside(_ path: String, _ root: String) -> Bool {
        path.hasPrefix(root + "/")
    }

    private func isVolumeTrash(_ path: String) -> Bool {
        // /Volumes/<name>/.Trashes/<uid>/<item>
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 5 && parts[0] == "Volumes" && parts[2] == ".Trashes" && parts[3] == "\(getuid())"
    }

    func enclosingAppBundle(of path: String) -> String? {
        guard let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) else {
            return nil
        }
        return String(path[..<range.upperBound]).replacingOccurrences(of: ".app/", with: ".app")
    }

    /// SIP (`SF_RESTRICTED`) and immutable flags, read with `lstat` so symlinks are not followed.
    private func protectionFlagsReason(_ path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let flags = UInt32(info.st_flags)
        if flags & UInt32(SF_RESTRICTED) != 0 { return "Protetto da System Integrity Protection" }
        if flags & UInt32(SF_IMMUTABLE | UF_IMMUTABLE) != 0 { return "File bloccato (immutable)" }
        if flags & UInt32(SF_NOUNLINK) != 0 { return "File non eliminabile per policy di sistema" }
        return nil
    }
}

import AppKit
import ApplicationServices
import Foundation
import Observation

/// Transparent TCC status: nothing is requested silently, the user is guided to System Settings.
@MainActor
@Observable
final class PermissionManager {
    private(set) var hasFullDiskAccess = false
    private(set) var hasAccessibility = false

    init() { refresh() }

    func refresh() {
        #if DEBUG
        if DebugDemo.isOn { hasFullDiskAccess = true; return }
        #endif
        hasFullDiskAccess = Self.probeFullDiskAccess()
        hasAccessibility = AXIsProcessTrusted()
    }

    /// FDA cannot be queried directly; reading a TCC-protected file is the documented-by-practice probe.
    nonisolated static func probeFullDiskAccess() -> Bool {
        let probes = [
            FileSystemPaths.inHome("Library/Application Support/com.apple.TCC/TCC.db"),
            FileSystemPaths.inHome("Library/Safari/CloudTabs.db"),
            FileSystemPaths.inHome("Library/Mail"),
        ]
        for probe in probes where FileManager.default.fileExists(atPath: probe.path(percentEncoded: false)) {
            if probe.isDirectoryURL {
                if (try? FileManager.default.contentsOfDirectory(atPath: probe.path(percentEncoded: false))) != nil { return true }
            } else if let handle = try? FileHandle(forReadingFrom: probe) {
                try? handle.close()
                return true
            }
        }
        return false
    }

    func openFullDiskAccessSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    func openAppManagementSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")
    }

    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// Folders the user adds through `NSOpenPanel` are remembered as bookmarks, so they keep
/// working after a rename or move and access is always traceable to an explicit user choice.
@MainActor
enum FolderAccessStore {
    private static let key = "userFolderBookmarks"

    /// Panels are attached to the main window as sheets, never shown as separate windows.
    private static func present(_ panel: NSOpenPanel) async -> [URL] {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
        }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func pickFolders(message: String) async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = message
        panel.prompt = "Aggiungi"
        let urls = await present(panel)
        save(urls)
        return urls
    }

    static func pickFiles(message: String, allowsFolders: Bool = false) async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = allowsFolders
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.message = message
        return await present(panel)
    }

    static func pickDestination(suggested: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = suggested
        panel.prompt = "Scegli"
        panel.message = "Cartella in cui salvare i risultati"
        return await present(panel).first
    }

    static func save(_ urls: [URL]) {
        var stored = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        for url in urls {
            if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                stored.append(data)
            }
        }
        UserDefaults.standard.set(stored, forKey: key)
    }

    static func savedFolders() -> [URL] {
        let stored = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        var urls: [URL] = []
        var refreshed: [Data] = []
        for data in stored {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            if !urls.contains(url) { urls.append(url) }
            refreshed.append(stale ? ((try? url.bookmarkData()) ?? data) : data)
        }
        UserDefaults.standard.set(refreshed, forKey: key)
        return urls
    }

    static func remove(_ url: URL) {
        let remaining = savedFolders().filter { $0 != url }
        UserDefaults.standard.removeObject(forKey: key)
        save(remaining)
    }
}

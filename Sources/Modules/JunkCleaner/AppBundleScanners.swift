import Foundation

/// Third-party apps that may be modified at all: never Apple, App Store, running or SIP-protected apps.
private func modifiableApps(_ context: ScanContext) -> [ScanContext.InstalledApp] {
    context.installedApps.filter { app in
        !app.isApple && !app.isAppStore
            && !(app.bundleIdentifier.map(context.runningBundleIDs.contains) ?? false)
            && FileSystemGuard.shared.check(app.url.appending(path: "Contents/Info.plist"), for: .bundleMaintenance).isAllowed
    }
}

private func signatureWarning(_ info: CodeSignInspector.SignatureInfo) -> (String, RiskLevel) {
    if info.modificationBreaksDeveloperSignature {
        let note = info.isNotarized
            ? "Notarizzata: la firma dello sviluppatore sarà sostituita da una ad-hoc locale"
            : "Firmata (\(info.teamIdentifier ?? "Developer ID")): verrà ri-firmata ad-hoc"
        return (note, .review)
    }
    return (info.summary, .safe)
}

// MARK: - Unused localisations

struct LocalizationCleaner: JunkScanner {
    let name = "Lingue"

    func scan(context: ScanContext) async -> [JunkCategory] {
        let keep = context.keptLanguageFolders
        let apps = modifiableApps(context)
        let items: [JunkItem?] = await ThermalAwareTaskScheduler.map(apps, ioBound: true) { app in
            let resources = app.url.appending(path: "Contents/Resources")
            let removable = DirectorySizer.children(of: resources).filter { url in
                guard url.pathExtension == "lproj" else { return false }
                let lang = url.deletingPathExtension().lastPathComponent.lowercased()
                let base = lang.split(whereSeparator: { $0 == "_" || $0 == "-" }).first.map(String.init) ?? lang
                return !keep.contains(lang) && !keep.contains(base)
            }
            // Never strip an app down to nothing: there must be at least one kept localisation left.
            let total = DirectorySizer.children(of: resources).filter { $0.pathExtension == "lproj" }.count
            guard !removable.isEmpty, removable.count < total else { return nil }
            let size = removable.reduce(Int64(0)) { $0 + DirectorySizer.allocatedSize(of: $1) }
            guard size > 256 * 1024 else { return nil }
            let (note, risk) = signatureWarning(CodeSignInspector.inspect(app.url))
            return JunkItem(url: app.url, title: app.name,
                            detail: "\(removable.count) lingue · \(note)",
                            bytes: size, action: .bundleResources(app: app.url, resources: removable), risk: risk)
        }
        return [JunkCategory(id: "bundle.localizations", section: .systemJunk, title: "Lingue inutilizzate",
                             subtitle: "/Applications/*.app/Contents/Resources/*.lproj", symbol: "character.bubble",
                             items: items.compactMap { $0 }.sorted { $0.bytes > $1.bytes },
                             note: "Sempre mantenuti: lingue di sistema, inglese e Base. Escluse app Apple, App Store e in esecuzione. Serve il permesso 'Gestione app' in Privacy e sicurezza.")]
    }
}

// MARK: - Universal binaries

struct UniversalBinaryThinner: JunkScanner {
    let name = "Binari universali"

    struct Slice: Sendable {
        let architecture: String
        let size: Int64
    }

    func scan(context: ScanContext) async -> [JunkCategory] {
        let keep = context.nativeArchitecture
        let apps = modifiableApps(context)
        let items: [JunkItem?] = await ThermalAwareTaskScheduler.map(apps, ioBound: true) { app in
            let macOS = app.url.appending(path: "Contents/MacOS")
            var executables: [URL] = []
            var savings: Int64 = 0
            for file in DirectorySizer.children(of: macOS) where !file.isDirectoryURL {
                guard let slices = Self.fatSlices(of: file), slices.count > 1,
                      slices.contains(where: { $0.architecture == keep }) else { continue }
                let removable = slices.filter { $0.architecture != keep }.reduce(Int64(0)) { $0 + $1.size }
                if removable > 0 { executables.append(file); savings += removable }
            }
            guard !executables.isEmpty, savings > 512 * 1024 else { return nil }
            let (note, risk) = signatureWarning(CodeSignInspector.inspect(app.url))
            return JunkItem(url: app.url, title: app.name,
                            detail: "Rimuove le slice non \(keep) · \(note)",
                            bytes: savings, action: .thin(app: app.url, executables: executables, keep: keep), risk: risk)
        }
        return [JunkCategory(id: "bundle.binaries", section: .systemJunk, title: "Binari universali",
                             subtitle: "Architetture non necessarie per questo Mac (\(keep))", symbol: "cpu",
                             items: items.compactMap { $0 }.sorted { $0.bytes > $1.bytes },
                             note: "Firma verificata con Security.framework, poi ri-firma ad-hoc locale. Le app notarizzate perdono la firma dello sviluppatore: non sono preselezionate.")]
    }

    /// Parses a fat Mach-O header (32- or 64-bit offsets). Returns nil for thin or non-Mach-O files.
    static func fatSlices(of url: URL) -> [Slice]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return nil }
        let magic = header.uint32BE(at: 0)
        let is64: Bool
        switch magic {
        case 0xCAFE_BABE: is64 = false
        case 0xCAFE_BABF: is64 = true
        default: return nil
        }
        let count = Int(header.uint32BE(at: 4))
        // 0xCAFEBABE is also the Java class magic; real fat headers have few architectures.
        guard count > 0, count < 16 else { return nil }
        let entrySize = is64 ? 32 : 20
        var slices: [Slice] = []
        for i in 0..<count {
            let base = 8 + i * entrySize
            guard base + entrySize <= header.count else { break }
            let cpuType = header.uint32BE(at: base)
            let size: Int64
            if is64 {
                size = Int64(header.uint32BE(at: base + 16)) << 32 | Int64(header.uint32BE(at: base + 20))
            } else {
                size = Int64(header.uint32BE(at: base + 12))
            }
            slices.append(Slice(architecture: architectureName(cpuType), size: size))
        }
        return slices
    }

    static func architectureName(_ cpuType: UInt32) -> String {
        switch cpuType {
        case 0x0100_000C: return "arm64"
        case 0x0100_0007: return "x86_64"
        case 0x0000_0007: return "i386"
        case 0x0000_000C: return "arm"
        case 0x0000_0012: return "ppc"
        default: return String(format: "cpu-0x%08x", cpuType)
        }
    }

    /// Replaces `executable` with a single-architecture copy produced by `lipo` and verified before swapping.
    static func thin(_ executable: URL, keeping architecture: String) async throws {
        let scratch = try FileSystemPaths.makeScratchDirectory("thin")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let thinned = scratch.appending(path: executable.lastPathComponent)
        let path = executable.path(percentEncoded: false)
        try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/lipo"),
                                           arguments: [path, "-thin", architecture, "-output", thinned.path(percentEncoded: false)])
        let info = try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/lipo"), arguments: ["-archs", thinned.path(percentEncoded: false)])
        guard info.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == architecture else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Verifica lipo fallita per \(executable.lastPathComponent)"])
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
        _ = try FileManager.default.replaceItemAt(executable, withItemAt: thinned)
        if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }
    }
}

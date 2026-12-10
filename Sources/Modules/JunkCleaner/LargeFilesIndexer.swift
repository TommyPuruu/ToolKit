import Foundation
import UniformTypeIdentifiers

/// Index-only: never selects anything for deletion by itself.
struct LargeFile: Identifiable, Sendable, Hashable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case all, video, audio, image, archive, diskImage, document, backup, other
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Tutti i tipi"
            case .video: return "Video"
            case .audio: return "Audio"
            case .image: return "Immagini"
            case .archive: return "Archivi"
            case .diskImage: return "Immagini disco"
            case .document: return "Documenti"
            case .backup: return "Backup iPhone/iPad"
            case .other: return "Altro"
            }
        }
        var symbol: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .video: return "film"
            case .audio: return "waveform"
            case .image: return "photo"
            case .archive: return "doc.zipper"
            case .diskImage: return "opticaldiscdrive"
            case .document: return "doc.richtext"
            case .backup: return "iphone.and.arrow.forward"
            case .other: return "doc"
            }
        }
    }

    var id: String { url.path(percentEncoded: false) }
    let url: URL
    let bytes: Int64
    let kind: Kind
    let lastAccess: Date?
    let modified: Date?
}

enum LargeFilesIndexer {
    static let minimumSize: Int64 = 50 * 1_000_000

    static var defaultRoots: [URL] {
        ["Downloads", "Movies", "Documents", "Desktop", "Music"].map { FileSystemPaths.inHome($0) }
    }

    static var mobileBackups: URL { FileSystemPaths.inHome("Library/Application Support/MobileSync/Backup") }

    static func index(roots: [URL]) async -> [LargeFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .contentTypeKey,
                                         .contentAccessDateKey, .contentModificationDateKey, .isPackageKey]
        let perRoot: [[LargeFile]] = await ThermalAwareTaskScheduler.map(roots, ioBound: true) { root in
            var found: [LargeFile] = []
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return [] }
            var counter = 0
            while let url = enumerator.nextObject() as? URL {
                counter += 1
                if counter % 1024 == 0, Task.isCancelled { break }
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                // Packages (Photos library, .app, Final Cut libraries) count as one item.
                if values.isPackage == true {
                    enumerator.skipDescendants()
                    let size = DirectorySizer.allocatedSize(of: url)
                    if size >= minimumSize {
                        found.append(LargeFile(url: url, bytes: size, kind: kind(for: values.contentType),
                                               lastAccess: values.contentAccessDate, modified: values.contentModificationDate))
                    }
                    continue
                }
                guard values.isRegularFile == true, let size = values.totalFileAllocatedSize, Int64(size) >= minimumSize else { continue }
                found.append(LargeFile(url: url, bytes: Int64(size), kind: kind(for: values.contentType),
                                       lastAccess: values.contentAccessDate, modified: values.contentModificationDate))
            }
            return found
        }
        var results = perRoot.flatMap { $0 }

        // Each device backup folder is one entry.
        for backup in DirectorySizer.children(of: mobileBackups) where backup.isDirectoryURL {
            let size = DirectorySizer.allocatedSize(of: backup)
            let values = try? backup.resourceValues(forKeys: [.contentModificationDateKey])
            results.append(LargeFile(url: backup, bytes: size, kind: .backup, lastAccess: values?.contentModificationDate,
                                     modified: values?.contentModificationDate))
        }
        return results.sorted { $0.bytes > $1.bytes }
    }

    static func kind(for type: UTType?) -> LargeFile.Kind {
        guard let type else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .diskImage) || type.identifier == "com.apple.disk-image-udif" { return .diskImage }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .content) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) { return .document }
        return .other
    }

    /// Device name stored in an iOS backup's Info.plist, for display.
    static func backupDeviceName(_ url: URL) -> String? {
        NSDictionary(contentsOf: url.appending(path: "Info.plist"))?["Device Name"] as? String
    }
}

import Foundation

/// Apple Mail only. Paths are discovered dynamically (V9, V10, V11…).
enum MailLocations {
    static var root: URL { FileSystemPaths.inHome("Library/Mail") }

    static func versionFolders() -> [URL] {
        DirectorySizer.children(of: root).filter {
            $0.lastPathComponent.range(of: #"^V\d+$"#, options: .regularExpression) != nil
        }
    }

    static var downloads: URL {
        FileSystemPaths.inHome("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")
    }
}

struct MailAttachmentScanner: JunkScanner {
    let name = "Allegati Mail"

    func scan(context: ScanContext) async -> [JunkCategory] {
        var attachmentFiles: [URL] = []
        for version in MailLocations.versionFolders() {
            guard let enumerator = FileManager.default.enumerator(at: version, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { continue }
            while let url = enumerator.nextObject() as? URL {
                guard url.lastPathComponent == "Attachments" else { continue }
                enumerator.skipDescendants()
                // Attachments/<message id>/<part>/<file>
                if let inner = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                    while let file = inner.nextObject() as? URL {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                        attachmentFiles.append(file)
                    }
                }
                if Task.isCancelled { return [] }
            }
        }
        let attachments = attachmentFiles.map { url in
            JunkItem(url: url, detail: url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent,
                     bytes: url.fileSize, action: .remove(.junkCleanup), risk: .review)
        }.sorted { $0.bytes > $1.bytes }

        let downloads = DirectorySizer.children(of: MailLocations.downloads).compactMap { url -> JunkItem? in
            let size = DirectorySizer.allocatedSize(of: url)
            guard size > 0 else { return nil }
            return JunkItem(url: url, detail: "Aperto da Mail", bytes: size, action: .remove(.junkCleanup), risk: .safe)
        }

        let reassurance = "Sono copie locali: gli originali restano sul server IMAP, iCloud o Gmail e Mail li riscarica quando apri il messaggio."
        return [
            JunkCategory(id: "mail.attachments", section: .mailAttachments, title: "Allegati scaricati",
                         subtitle: "~/Library/Mail/V*/…/Attachments", symbol: "paperclip", items: attachments,
                         note: context.hasFullDiskAccess ? reassurance : "Serve Accesso completo al disco per leggere l'archivio di Mail."),
            JunkCategory(id: "mail.downloads", section: .mailAttachments, title: "Mail Downloads",
                         subtitle: "Container di Mail", symbol: "arrow.down.doc", items: downloads, note: reassurance),
        ]
    }
}

struct UnifiedTrashScanner: JunkScanner {
    let name = "Cestini"

    func scan(context: ScanContext) async -> [JunkCategory] {
        let userTrash = DirectorySizer.children(of: FileSystemPaths.inHome(".Trash"), includeHidden: true)
            .filter { $0.lastPathComponent != ".DS_Store" }
            .map { JunkItem(url: $0, bytes: DirectorySizer.allocatedSize(of: $0), action: .remove(.junkCleanup), risk: .safe) }
            .filter { $0.bytes > 0 }

        var volumeTrash: [JunkItem] = []
        let uid = getuid()
        for volume in DirectorySizer.children(of: URL(filePath: "/Volumes")) where volume.canonicalPath != "/" {
            let trash = volume.appending(path: ".Trashes/\(uid)")
            for item in DirectorySizer.children(of: trash, includeHidden: true) where item.lastPathComponent != ".DS_Store" {
                let size = DirectorySizer.allocatedSize(of: item)
                if size > 0 {
                    volumeTrash.append(JunkItem(url: item, detail: volume.lastPathComponent, bytes: size, action: .remove(.junkCleanup), risk: .safe))
                }
            }
        }

        // Mail trash: listed, emptied from Mail (deleting .emlx files behind Mail's back corrupts its index).
        var mailTrash: [JunkItem] = []
        for version in MailLocations.versionFolders() {
            for account in DirectorySizer.children(of: version) where account.isDirectoryURL {
                for box in DirectorySizer.children(of: account) {
                    let name = box.deletingPathExtension().lastPathComponent.lowercased()
                    guard box.pathExtension == "mbox", ["deleted messages", "trash", "cestino", "bin", "deleted items"].contains(name) else { continue }
                    let size = DirectorySizer.allocatedSize(of: box)
                    if size > 0 {
                        mailTrash.append(JunkItem(url: box, title: "Cestino Mail", detail: account.lastPathComponent,
                                                  bytes: size, action: .readOnly, risk: .readOnly))
                    }
                }
            }
        }

        // Photos: PhotoKit offers no public API to read or empty "Recently Deleted".
        var photos: [JunkItem] = []
        let library = FileSystemPaths.inHome("Pictures/Photos Library.photoslibrary")
        if library.fileExists {
            photos.append(JunkItem(url: library, title: "Foto · Eliminati di recente",
                                   detail: "Si svuota da Foto (Album › Eliminati di recente)", bytes: 0,
                                   action: .readOnly, risk: .readOnly))
        }

        return [
            JunkCategory(id: "trash.user", section: .trashBins, title: "Cestino", subtitle: "~/.Trash",
                         symbol: "trash", items: userTrash.sorted { $0.bytes > $1.bytes },
                         note: context.hasFullDiskAccess ? nil : "Serve Accesso completo al disco per leggere il Cestino."),
            JunkCategory(id: "trash.volumes", section: .trashBins, title: "Cestini dei dischi esterni",
                         subtitle: "/Volumes/*/.Trashes", symbol: "externaldrive.badge.minus", items: volumeTrash),
            JunkCategory(id: "trash.mail", section: .trashBins, title: "Cestino di Mail", subtitle: "Apple Mail",
                         symbol: "envelope.badge", items: mailTrash,
                         note: "Va svuotato da Mail (Casella › Cancella elementi eliminati) per non danneggiare l'indice dei messaggi."),
            JunkCategory(id: "trash.photos", section: .trashBins, title: "Foto eliminate di recente", subtitle: "Libreria Foto",
                         symbol: "photo.on.rectangle.angled", items: photos,
                         note: "PhotoKit non consente alle app di terze parti di svuotare questo album: ToolKit apre Foto."),
        ]
    }
}

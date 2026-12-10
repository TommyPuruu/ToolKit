import Foundation

enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    case zip, sevenZip = "7z", tar, tarGz = "tar.gz", tarBz2 = "tar.bz2", tarXz = "tar.xz", tarZst = "tar.zst"
    case dmg, iso, udf, gma

    var id: String { rawValue }
    var fileExtension: String { self == .udf ? "iso" : rawValue }

    var title: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7-Zip"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        case .tarZst: return "TAR.ZSTD"
        case .dmg: return "Immagine disco (DMG)"
        case .iso: return "ISO (Joliet)"
        case .udf: return "ISO (UDF)"
        case .gma: return "Garry's Mod (GMA)"
        }
    }
}

enum ArchiveError: LocalizedError {
    case unsupported(String), invalid(String)
    var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Formato non supportato: \(s)"
        case .invalid(let s): return "Archivio non valido: \(s)"
        }
    }
}

/// Classic archiving mode. Uses the system's libarchive (`/usr/bin/tar`), `hdiutil` and the
/// built-in ZIP/GMA/VPK/BSP code; ALZ/EGG need The Unarchiver's `unar`.
enum ArchiveEngine {
    static let bsdtar = URL(filePath: "/usr/bin/tar")
    static let hdiutil = URL(filePath: "/usr/bin/hdiutil")

    /// Extensions the extractor understands.
    static let extractable: Set<String> = [
        "zip", "wbpz", "7z", "rar", "tar", "tar.gz", "tgz", "tar.bz2", "tbz2", "tar.xz", "txz", "tar.zst", "gz", "bz2", "xz",
        "iso", "cab", "xar", "pkg", "lha", "lzh", "cpio", "dmg", "alz", "egg", "gma", "vpk", "bsp", "jar", "war", "nupkg",
        "apk", "apks", "xapk", "apkm", "aab", "zxp", "ipa", "crx", "xpi", "cbz", "cbr", "cb7", "livp",
    ]

    // MARK: Create

    static func create(_ items: [URL], format: ArchiveFormat, destination: URL, level: Int32 = 9) async throws -> URL {
        guard let first = items.first else { throw ArchiveError.invalid("nessun elemento") }
        let parent = first.deletingLastPathComponent()
        let names = items.map(\.lastPathComponent)
        switch format {
        case .zip:
            try await Task.detached(priority: .utility) { try ZipWriter.zip(items: items, to: destination, level: level) }.value
        case .sevenZip, .tar, .tarGz, .tarBz2, .tarXz, .tarZst:
            var args = ["--no-mac-metadata", "-C", parent.path(percentEncoded: false)]
            switch format {
            case .sevenZip: args = ["--format", "7zip", "--options", "7zip:compression-level=9"] + args
            case .tarGz: args = ["-z", "--options", "gzip:compression-level=9"] + args
            case .tarBz2: args = ["-j"] + args
            case .tarXz: args = ["-J", "--options", "xz:compression-level=9"] + args
            case .tarZst: args = ["--zstd"] + args
            default: break
            }
            // libarchive runs `zstd`/`xz` helpers when needed: expose the usual install locations.
            let path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            let output = try await ProcessRunner.run(bsdtar, arguments: ["-c", "-f", destination.path(percentEncoded: false)] + args + names,
                                                     environment: ["PATH": path])
            if !output.succeeded {
                try? FileManager.default.removeItem(at: destination)
                if output.stderrString.contains("zstd") { throw ArchiveError.unsupported("TAR.ZSTD richiede zstd (brew install zstd)") }
                throw ProcessRunnerError.failed(tool: "tar", status: output.status, message: output.stderrString)
            }
        case .dmg, .iso, .udf:
            let staging = try FileSystemPaths.makeScratchDirectory("image")
            defer { FileSystemPaths.cleanupScratch(staging) }
            let source: URL
            if items.count == 1, first.isDirectoryURL {
                source = first
            } else {
                source = staging.appending(path: destination.baseName, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                for item in items { try FileManager.default.copyItem(at: item, to: source.appending(path: item.lastPathComponent)) }
            }
            if format == .dmg {
                try await ProcessRunner.runChecked(hdiutil, arguments: ["create", "-volname", destination.baseName, "-srcfolder",
                                                                        source.path(percentEncoded: false), "-ov", "-format", "ULFO",
                                                                        destination.path(percentEncoded: false)])
            } else {
                let fsArgs = format == .iso ? ["-iso", "-joliet"] : ["-udf", "-udf-version", "2.01"]
                try await ProcessRunner.runChecked(hdiutil, arguments: ["makehybrid"] + fsArgs + ["-default-volume-name", destination.baseName,
                                                                        "-o", destination.path(percentEncoded: false), source.path(percentEncoded: false)])
            }
        case .gma:
            try GMACodec.write(items: items, to: destination)
        }
        return destination
    }

    // MARK: Extract

    static func extract(_ archive: URL, to destination: URL) async throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let ext = archive.normalizedExtension
        let path = archive.path(percentEncoded: false)
        switch ext {
        case "dmg":
            try await extractDiskImage(archive, to: destination)
        case "gma":
            try GMACodec.extract(archive, to: destination)
        case "vpk":
            try VPKCodec.extract(archive, to: destination)
        case "bsp":
            try BSPCodec.extractPakfile(archive, to: destination)
        case "alz", "egg":
            guard let unar = LocalTool.unar.url else { throw ArchiveError.unsupported("\(ext.uppercased()) richiede \(LocalTool.unar.installHint)") }
            try await ProcessRunner.runChecked(unar, arguments: ["-q", "-o", destination.path(percentEncoded: false), "-f", path])
        case "gz", "bz2", "xz":
            // Single compressed file (not a tarball).
            let tool = ["gz": "/usr/bin/gunzip", "bz2": "/usr/bin/bunzip2", "xz": "/usr/bin/xz"][ext]!
            let output = try await ProcessRunner.runChecked(URL(filePath: tool), arguments: ["-c", "-d", path])
            try output.stdout.write(to: destination.appending(path: archive.deletingPathExtension().lastPathComponent))
        case "iso":
            // libarchive reads ISO 9660/Joliet; UDF images are mounted read-only instead.
            let result = try await ProcessRunner.run(bsdtar, arguments: ["-x", "-f", path, "-C", destination.path(percentEncoded: false)])
            if !result.succeeded || DirectorySizer.children(of: destination).isEmpty {
                try await extractDiskImage(archive, to: destination)
            }
        default:
            let result = try await ProcessRunner.run(bsdtar, arguments: ["-x", "-f", path, "-C", destination.path(percentEncoded: false)],
                                                     environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"])
            if !result.succeeded {
                if let unar = LocalTool.unar.url {
                    try await ProcessRunner.runChecked(unar, arguments: ["-q", "-o", destination.path(percentEncoded: false), "-f", path])
                } else {
                    throw ProcessRunnerError.failed(tool: "libarchive", status: result.status, message: result.stderrString)
                }
            }
        }
    }

    /// Mounts read-only, hidden from Finder, copies the content and always detaches.
    private static func extractDiskImage(_ image: URL, to destination: URL) async throws {
        let mountPoint = try FileSystemPaths.makeScratchDirectory("mount")
        defer { FileSystemPaths.cleanupScratch(mountPoint) }
        try await ProcessRunner.runChecked(hdiutil, arguments: ["attach", "-readonly", "-nobrowse", "-noautoopen",
                                                                "-mountpoint", mountPoint.path(percentEncoded: false), image.path(percentEncoded: false)])
        do {
            try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/ditto"), arguments: [mountPoint.path(percentEncoded: false), destination.path(percentEncoded: false)])
        } catch {
            _ = try? await ProcessRunner.run(hdiutil, arguments: ["detach", "-force", mountPoint.path(percentEncoded: false)])
            throw error
        }
        _ = try await ProcessRunner.run(hdiutil, arguments: ["detach", mountPoint.path(percentEncoded: false)])
    }
}

// MARK: - Garry's Mod addon (GMA v3)

enum GMACodec {
    static func extract(_ url: URL, to destination: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 5, String(decoding: data.prefix(4), as: UTF8.self) == "GMAD" else { throw ArchiveError.invalid("intestazione GMA") }
        var p = 4
        let version = data[p]; p += 1
        p += 16 // steam id + timestamp
        func cString() -> String {
            let start = p
            while p < data.count, data[p] != 0 { p += 1 }
            let s = String(decoding: data.subdata(in: start..<p), as: UTF8.self)
            p += 1
            return s
        }
        if version > 1 { while !cString().isEmpty {} }
        _ = cString(); _ = cString(); _ = cString()   // name, description, author
        p += 4                                         // addon version
        var files: [(String, Int)] = []
        while p + 4 <= data.count {
            let number = data.uint32LE(at: p); p += 4
            if number == 0 { break }
            let name = cString()
            let size = Int(data.uint64LE(at: p)); p += 8
            p += 4 // crc
            files.append((name, size))
        }
        for (name, size) in files {
            guard p + size <= data.count else { throw ArchiveError.invalid("dati GMA troncati") }
            guard let relative = name.safeArchivePath else { p += size; continue }
            let target = destination.appending(path: relative)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.subdata(in: p..<p + size).write(to: target)
            p += size
        }
    }

    static func write(items: [URL], to destination: URL) throws {
        var files: [(String, URL)] = []
        for item in items {
            if item.isDirectoryURL {
                let base = item.canonicalPath
                let enumerator = FileManager.default.enumerator(at: item, includingPropertiesForKeys: nil)
                while let child = enumerator?.nextObject() as? URL {
                    if !child.isDirectoryURL { files.append((String(child.canonicalPath.dropFirst(base.count + 1)).lowercased(), child)) }
                }
            } else {
                files.append((item.lastPathComponent.lowercased(), item))
            }
        }
        var out = Data("GMAD".utf8)
        out.append(3)
        out.appendLE(UInt64(0))
        out.appendLE(UInt64(UInt64(Date().timeIntervalSince1970)))
        out.append(0)                                                   // no required content
        out.append(contentsOf: Array(destination.baseName.utf8)); out.append(0)
        out.append(contentsOf: Array(#"{"description":"","type":"tool","tags":[]}"#.utf8)); out.append(0)
        out.append(contentsOf: Array("Author Name".utf8)); out.append(0)
        out.appendLE(UInt32(1))
        var payloads: [Data] = []
        for (index, file) in files.enumerated() {
            let content = try Data(contentsOf: file.1)
            payloads.append(content)
            out.appendLE(UInt32(index + 1))
            out.append(contentsOf: Array(file.0.utf8)); out.append(0)
            out.appendLE(UInt64(content.count))
            out.appendLE(Zlib.crc32(content))
        }
        out.appendLE(UInt32(0))
        for payload in payloads { out.append(payload) }
        out.appendLE(Zlib.crc32(out))
        try out.write(to: destination, options: .atomic)
    }
}

// MARK: - Valve VPK (v1/v2)

enum VPKCodec {
    static func extract(_ url: URL, to destination: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.uint32LE(at: 0) == 0x55AA_1234 else { throw ArchiveError.invalid("firma VPK") }
        let version = data.uint32LE(at: 4)
        let treeSize = Int(data.uint32LE(at: 8))
        let headerSize = version == 2 ? 28 : 12
        var p = headerSize
        func cString() -> String {
            let start = p
            while p < data.count, data[p] != 0 { p += 1 }
            defer { p += 1 }
            return String(decoding: data.subdata(in: start..<p), as: UTF8.self)
        }
        let baseName = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_dir", with: "")
        let folder = url.deletingLastPathComponent()
        while p < headerSize + treeSize {
            let ext = cString(); if ext.isEmpty { break }
            while true {
                let dir = cString(); if dir.isEmpty { break }
                while true {
                    let name = cString(); if name.isEmpty { break }
                    let preload = Int(data.uint16LE(at: p + 4))
                    let archiveIndex = data.uint16LE(at: p + 6)
                    let offset = Int(data.uint32LE(at: p + 8))
                    let length = Int(data.uint32LE(at: p + 12))
                    p += 18
                    var content = data.subdata(in: p..<min(data.count, p + preload))
                    p += preload
                    if length > 0 {
                        if archiveIndex == 0x7FFF {
                            let start = headerSize + treeSize + offset
                            content.append(data.subdata(in: start..<min(data.count, start + length)))
                        } else {
                            let part = folder.appending(path: String(format: "%@_%03d.vpk", baseName, Int(archiveIndex)))
                            if let handle = try? FileHandle(forReadingFrom: part) {
                                try handle.seek(toOffset: UInt64(offset))
                                content.append(try handle.read(upToCount: length) ?? Data())
                                try handle.close()
                            }
                        }
                    }
                    let relative = (dir == " " ? "" : dir + "/") + name + (ext == " " ? "" : "." + ext)
                    guard let safe = relative.safeArchivePath else { continue }
                    let target = destination.appending(path: safe)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try content.write(to: target)
                }
            }
        }
    }
}

// MARK: - Source engine BSP (embedded pakfile)

enum BSPCodec {
    static func extractPakfile(_ url: URL, to destination: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard String(decoding: data.prefix(4), as: UTF8.self) == "VBSP" else { throw ArchiveError.invalid("non è una mappa Source (VBSP)") }
        let lump = 8 + 40 * 16
        let offset = Int(data.uint32LE(at: lump)), length = Int(data.uint32LE(at: lump + 4))
        guard length > 0, offset + length <= data.count else { throw ArchiveError.invalid("la mappa non contiene risorse incorporate") }
        try ZipReader(data: data.subdata(in: offset..<offset + length)).extractAll(to: destination)
    }
}

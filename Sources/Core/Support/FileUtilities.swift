import Foundation
import UniformTypeIdentifiers

enum ByteFormatter {
    static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// RAM is reported in binary units, like Activity Monitor.
    static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

extension URL {
    /// Absolute, symlink-free path used for every security decision.
    var canonicalPath: String {
        Self.trimmingSlash(standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    /// Standardized (no `..`), not symlink-resolved, without trailing slash. Use it to compare paths
    /// that may not exist yet, e.g. extraction targets against their destination folder.
    var standardPath: String {
        Self.trimmingSlash(standardizedFileURL.path(percentEncoded: false))
    }

    private static func trimmingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    var fileExists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }

    var isDirectoryURL: Bool {
        (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// Lower-cased extension, recognising compound ones such as `tar.gz`.
    var normalizedExtension: String {
        let name = lastPathComponent.lowercased()
        for compound in ["tar.gz", "tar.bz2", "tar.xz", "tar.zst", "tar.lz4"] where name.hasSuffix("." + compound) {
            return compound
        }
        return pathExtension.lowercased()
    }

    var contentType: UTType? {
        (try? resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: pathExtension)
    }

    var fileSize: Int64 {
        let values = try? resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
        return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
    }

    var logicalFileSize: Int64 {
        Int64((try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Strips every compound extension (`foo.tar.gz` -> `foo`).
    var baseName: String {
        let ext = normalizedExtension
        let name = lastPathComponent
        guard !ext.isEmpty, name.lowercased().hasSuffix("." + ext) else { return deletingPathExtension().lastPathComponent }
        return String(name.dropLast(ext.count + 1))
    }
}

enum FileSystemPaths {
    static let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
    static func inHome(_ relative: String) -> URL { home.appending(path: relative, directoryHint: .isDirectory) }

    /// Returns a URL that does not exist yet, adding " 2", " 3"… when needed.
    static func uniqueURL(for proposed: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: proposed.path(percentEncoded: false)) else { return proposed }
        let ext = proposed.normalizedExtension
        let base = proposed.baseName
        let dir = proposed.deletingLastPathComponent()
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = dir.appending(path: name)
            if !fm.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
            index += 1
        }
    }

    /// Per-job scratch directory inside the user's temporary folder. Removed by `cleanupScratch`.
    static func makeScratchDirectory(_ label: String = "job") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ToolKit", directoryHint: .isDirectory)
            .appending(path: "\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func cleanupScratch(_ url: URL) {
        guard url.canonicalPath.hasPrefix(FileManager.default.temporaryDirectory.canonicalPath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes every scratch directory left behind (e.g. after a crash). Called at launch and quit.
    static func purgeAllScratch() {
        let root = FileManager.default.temporaryDirectory.appending(path: "ToolKit", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
    }
}

/// Measures on-disk usage without following symlinks; honours task cancellation.
enum DirectorySizer {
    static let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isSymbolicLinkKey]

    /// Physical walk with `fts` (no symlink following, one `lstat` per entry): an order of magnitude
    /// faster than URL resource values on cache folders with hundreds of thousands of files.
    static func allocatedSize(of url: URL) -> Int64 {
        let path = url.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return Int64(info.st_blocks) * 512 }
        return path.withCString { cPath -> Int64 in
            var paths: [UnsafeMutablePointer<CChar>?] = [strdup(cPath), nil]
            defer { free(paths[0]) }
            guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
            defer { fts_close(stream) }
            var total: Int64 = 0
            var counter = 0
            var seenInodes = Set<UInt64>()
            while let entry = fts_read(stream) {
                counter += 1
                if counter % 4096 == 0, Task.isCancelled { break }
                let kind = Int32(entry.pointee.fts_info)
                guard kind == FTS_F, let st = entry.pointee.fts_statp else { continue }
                // Hard links are counted once.
                if st.pointee.st_nlink > 1, !seenInodes.insert(UInt64(st.pointee.st_ino)).inserted { continue }
                total += Int64(st.pointee.st_blocks) * 512
            }
            return total
        }
    }

    /// Immediate children of a directory, without hidden `.DS_Store`-like noise.
    static func children(of url: URL, includeHidden: Bool = false) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        return (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: options)) ?? []
    }
}

/// Small helpers for binary parsing.
extension Data {
    func uint16BE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) << 8 | UInt16(self[startIndex + offset + 1])
    }

    func uint32BE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        var value: UInt32 = 0
        for i in 0..<4 { value = value << 8 | UInt32(self[startIndex + offset + i]) }
        return value
    }

    func uint16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func uint32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        var value: UInt32 = 0
        for i in (0..<4).reversed() { value = value << 8 | UInt32(self[startIndex + offset + i]) }
        return value
    }

    func uint64LE(at offset: Int) -> UInt64 {
        guard offset + 8 <= count else { return 0 }
        var value: UInt64 = 0
        for i in (0..<8).reversed() { value = value << 8 | UInt64(self[startIndex + offset + i]) }
        return value
    }

    mutating func appendBE(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    mutating func appendLE(_ value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    mutating func appendLE(_ value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)])
    }

    mutating func appendLE(_ value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) { append(UInt8(value >> UInt64(shift) & 0xFF)) }
    }

    func range(of needle: [UInt8], from start: Int) -> Int? {
        guard !needle.isEmpty, count >= needle.count, start <= count - needle.count else { return nil }
        return withUnsafeBytes { raw -> Int? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = start
            let last = count - needle.count
            while i <= last {
                if bytes[i] == needle[0] {
                    var match = true
                    for j in 1..<needle.count where bytes[i + j] != needle[j] { match = false; break }
                    if match { return i }
                }
                i += 1
            }
            return nil
        }
    }
}

extension String {
    /// Archive entry name made safe for extraction: no absolute paths, no `..` components.
    var safeArchivePath: String? {
        let parts = replacingOccurrences(of: "\\", with: "/").split(separator: "/").filter { $0 != "." && !$0.isEmpty }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    var xmlEscaped: String {
        var out = ""
        out.reserveCapacity(count)
        for ch in self {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }

    var shellQuoted: String { "'" + replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

import Foundation

enum ZipError: LocalizedError {
    case notZip, corrupt(String), unsupportedMethod(UInt16), encrypted
    var errorDescription: String? {
        switch self {
        case .notZip: return "Il file non è un archivio ZIP valido."
        case .corrupt(let what): return "Archivio ZIP danneggiato (\(what))."
        case .unsupportedMethod(let m): return "Metodo di compressione ZIP non supportato (\(m))."
        case .encrypted: return "L'archivio è protetto da password."
        }
    }
}

/// Minimal, dependency-free ZIP reader (stored + deflate, ZIP64 sizes) used by the
/// lossless OOXML/ODF repacker, Live Photo (.livp), 3MF, EPUB/CBZ and KMZ handling.
struct ZipReader {
    struct Entry: Sendable {
        let name: String
        let method: UInt16
        let flags: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
        let modTime: UInt16
        let modDate: UInt16
        let externalAttributes: UInt32
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    let data: Data
    let entries: [Entry]

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        self.data = data
        guard data.count >= 22 else { throw ZipError.notZip }
        // Locate End Of Central Directory (scan back over a possible comment).
        var eocd = -1
        let lowerBound = max(0, data.count - 22 - 65_535)
        var i = data.count - 22
        while i >= lowerBound {
            if data.uint32LE(at: i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        var entryCount = Int(data.uint16LE(at: eocd + 10))
        var cdOffset = Int(data.uint32LE(at: eocd + 16))
        // ZIP64 locator
        if eocd >= 20, data.uint32LE(at: eocd - 20) == 0x0706_4B50 {
            let z64 = Int(data.uint64LE(at: eocd - 12))
            if z64 + 56 <= data.count, data.uint32LE(at: z64) == 0x0606_4B50 {
                entryCount = Int(data.uint64LE(at: z64 + 32))
                cdOffset = Int(data.uint64LE(at: z64 + 48))
            }
        }
        var list: [Entry] = []
        list.reserveCapacity(entryCount)
        var p = cdOffset
        for _ in 0..<entryCount {
            guard p + 46 <= data.count, data.uint32LE(at: p) == 0x0201_4B50 else { throw ZipError.corrupt("directory centrale") }
            let flags = data.uint16LE(at: p + 8)
            let method = data.uint16LE(at: p + 10)
            let time = data.uint16LE(at: p + 12)
            let date = data.uint16LE(at: p + 14)
            let crc = data.uint32LE(at: p + 16)
            var csize = Int(data.uint32LE(at: p + 20))
            var usize = Int(data.uint32LE(at: p + 24))
            let nameLen = Int(data.uint16LE(at: p + 28))
            let extraLen = Int(data.uint16LE(at: p + 30))
            let commentLen = Int(data.uint16LE(at: p + 32))
            let external = data.uint32LE(at: p + 38)
            var offset = Int(data.uint32LE(at: p + 42))
            let nameData = data.subdata(in: data.startIndex + p + 46 ..< data.startIndex + p + 46 + nameLen)
            let name = String(data: nameData, encoding: flags & 0x800 != 0 ? .utf8 : .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            // ZIP64 extra field
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let tag = data.uint16LE(at: e), size = Int(data.uint16LE(at: e + 2))
                if tag == 0x0001 {
                    var q = e + 4
                    if usize == 0xFFFF_FFFF { usize = Int(data.uint64LE(at: q)); q += 8 }
                    if csize == 0xFFFF_FFFF { csize = Int(data.uint64LE(at: q)); q += 8 }
                    if offset == 0xFFFF_FFFF { offset = Int(data.uint64LE(at: q)) }
                }
                e += 4 + size
            }
            list.append(Entry(name: name, method: method, flags: flags, crc32: crc, compressedSize: csize,
                              uncompressedSize: usize, localHeaderOffset: offset, modTime: time, modDate: date,
                              externalAttributes: external))
            p += 46 + nameLen + extraLen + commentLen
        }
        entries = list
    }

    func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    func rawCompressedData(_ entry: Entry) throws -> Data {
        let h = entry.localHeaderOffset
        guard h + 30 <= data.count, data.uint32LE(at: h) == 0x0403_4B50 else { throw ZipError.corrupt("intestazione locale") }
        let start = h + 30 + Int(data.uint16LE(at: h + 26)) + Int(data.uint16LE(at: h + 28))
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupt(entry.name) }
        return data.subdata(in: data.startIndex + start ..< data.startIndex + start + entry.compressedSize)
    }

    func extract(_ entry: Entry) throws -> Data {
        if entry.flags & 0x1 != 0 { throw ZipError.encrypted }
        let raw = try rawCompressedData(entry)
        let output: Data
        switch entry.method {
        case 0: output = raw
        case 8: output = try Zlib.inflate(raw, format: .raw, expectedSize: entry.uncompressedSize)
        default: throw ZipError.unsupportedMethod(entry.method)
        }
        guard Zlib.crc32(output) == entry.crc32 else { throw ZipError.corrupt("CRC di \(entry.name)") }
        return output
    }

    func extract(named name: String) throws -> Data? {
        guard let entry = entry(named: name) else { return nil }
        return try extract(entry)
    }

    /// Extracts everything below `destination`, refusing path-traversal entries.
    func extractAll(to destination: URL) throws {
        for entry in entries {
            guard let relative = entry.name.safeArchivePath else { continue }
            let target = destination.appending(path: relative)
            if entry.isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try extract(entry).write(to: target)
            }
        }
    }
}

/// Streaming-to-memory ZIP writer with per-entry deflate level control.
struct ZipWriter {
    private var output = Data()
    private var central = Data()
    private var count = 0

    init() {}

    /// Adds a file. `level` nil stores the entry uncompressed (required for ODF/EPUB `mimetype`).
    mutating func add(name: String, data: Data, level: Int32? = 9,
                      modTime: UInt16? = nil, modDate: UInt16? = nil, externalAttributes: UInt32 = 0) throws {
        let crc = Zlib.crc32(data)
        var method: UInt16 = 0
        var payload = data
        if let level, !data.isEmpty {
            let deflated = try Zlib.deflate(data, format: .raw, level: level)
            if deflated.count < data.count { payload = deflated; method = 8 }
        }
        let (dosTime, dosDate) = modTime.flatMap { t in modDate.map { (t, $0) } } ?? Self.dosDateTime(Date())
        let nameData = Data(name.utf8)
        let offset = output.count
        let needsZip64 = payload.count >= 0xFFFF_FFFF || data.count >= 0xFFFF_FFFF || offset >= 0xFFFF_FFFF
        guard !needsZip64 else { throw ZipError.corrupt("file oltre 4 GB non supportato dal writer interno") }

        var local = Data()
        local.appendLE(UInt32(0x0403_4B50))
        local.appendLE(UInt16(20))
        local.appendLE(UInt16(0x0800))          // UTF-8 names
        local.appendLE(method)
        local.appendLE(dosTime); local.appendLE(dosDate)
        local.appendLE(crc)
        local.appendLE(UInt32(payload.count)); local.appendLE(UInt32(data.count))
        local.appendLE(UInt16(nameData.count)); local.appendLE(UInt16(0))
        local.append(nameData)
        output.append(local)
        output.append(payload)

        var cd = Data()
        cd.appendLE(UInt32(0x0201_4B50))
        cd.appendLE(UInt16(0x031E))            // made by Unix, v3.0
        cd.appendLE(UInt16(20))
        cd.appendLE(UInt16(0x0800))
        cd.appendLE(method)
        cd.appendLE(dosTime); cd.appendLE(dosDate)
        cd.appendLE(crc)
        cd.appendLE(UInt32(payload.count)); cd.appendLE(UInt32(data.count))
        cd.appendLE(UInt16(nameData.count)); cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0))
        cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0))
        cd.appendLE(externalAttributes == 0 ? UInt32(0o100644) << 16 : externalAttributes)
        cd.appendLE(UInt32(offset))
        cd.append(nameData)
        central.append(cd)
        count += 1
    }

    mutating func addDirectory(name: String) throws {
        let dirName = name.hasSuffix("/") ? name : name + "/"
        try add(name: dirName, data: Data(), level: nil, externalAttributes: (UInt32(0o040755) << 16) | 0x10)
    }

    mutating func finish() -> Data {
        var result = output
        let cdOffset = result.count
        result.append(central)
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50))
        end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(count)); end.appendLE(UInt16(count))
        end.appendLE(UInt32(central.count)); end.appendLE(UInt32(cdOffset))
        end.appendLE(UInt16(0))
        result.append(end)
        return result
    }

    /// Recursively zips a file or folder.
    static func zip(items: [URL], to destination: URL, level: Int32 = 9) throws {
        var writer = ZipWriter()
        let fm = FileManager.default
        for item in items {
            let base = item.deletingLastPathComponent().canonicalPath
            if item.isDirectoryURL {
                try writer.addDirectory(name: item.lastPathComponent)
                let enumerator = fm.enumerator(at: item, includingPropertiesForKeys: [.isDirectoryKey], options: [])
                while let child = enumerator?.nextObject() as? URL {
                    if Task.isCancelled { throw CancellationError() }
                    let relative = String(child.canonicalPath.dropFirst(base.count + 1))
                    if child.isDirectoryURL { try writer.addDirectory(name: relative) }
                    else { try writer.add(name: relative, data: Data(contentsOf: child), level: level) }
                }
            } else {
                try writer.add(name: item.lastPathComponent, data: Data(contentsOf: item), level: level)
            }
        }
        try writer.finish().write(to: destination, options: .atomic)
    }

    static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let date = UInt16(max(0, (c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, date)
    }
}

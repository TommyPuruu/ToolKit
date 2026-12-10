import Foundation
import zlib

enum ZlibError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        if case .failed(let msg) = self { return "Errore di compressione: \(msg)" }
        return nil
    }
}

/// Thin wrapper around the system zlib (hardware-tuned on Apple platforms).
enum Zlib {
    enum Format {
        case raw          // deflate stream only (ZIP entries)
        case zlib         // zlib header (PNG IDAT)
        case gzip         // gzip header (svgz, .gz)

        var windowBits: Int32 {
            switch self {
            case .raw: return -MAX_WBITS
            case .zlib: return MAX_WBITS
            case .gzip: return MAX_WBITS + 16
            }
        }
    }

    static func deflate(_ input: Data, format: Format, level: Int32 = 9, strategy: Int32 = Z_DEFAULT_STRATEGY) throws -> Data {
        var stream = z_stream()
        var status = deflateInit2_(&stream, level, Z_DEFLATED, format.windowBits, 9, strategy,
                                   ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ZlibError.failed("deflateInit2 \(status)") }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(input.count))) + 64
        var output = Data(count: bound)
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            try output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(bound)
                status = zlib.deflate(&stream, Z_FINISH)
                guard status == Z_STREAM_END else { throw ZlibError.failed("deflate \(status)") }
            }
        }
        output.count = Int(stream.total_out)
        return output
    }

    static func inflate(_ input: Data, format: Format, expectedSize: Int? = nil) throws -> Data {
        var stream = z_stream()
        var status = inflateInit2_(&stream, format == .gzip ? MAX_WBITS + 32 : format.windowBits,
                                   ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ZlibError.failed("inflateInit2 \(status)") }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = max(64 * 1024, min(expectedSize ?? 0, 64 * 1024 * 1024))
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                try buffer.withUnsafeMutableBytes { dst in
                    stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                        throw ZlibError.failed("inflate \(status)")
                    }
                    let produced = chunkSize - Int(stream.avail_out)
                    output.append(contentsOf: dst.prefix(produced))
                }
                if status == Z_BUF_ERROR && stream.avail_in == 0 { break }
            } while status != Z_STREAM_END
        }
        return output
    }

    static func crc32(_ data: Data, seed: UInt32 = 0) -> UInt32 {
        data.withUnsafeBytes { raw in
            UInt32(zlib.crc32(uLong(seed), raw.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
        }
    }
}

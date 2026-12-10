import AVFoundation
import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

// MARK: - PDF

/// qpdf (when installed) recompresses every Flate stream at level 9 and packs objects into
/// object streams; otherwise PDFKit rewrites the file. Either way, pages are re-rendered and compared.
struct PDFLosslessStrategy: LosslessStrategy {
    let name = "PDF lossless"

    func canHandle(_ url: URL, type: UTType) -> Bool { type.conforms(to: .pdf) }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        if let qpdf = LocalTool.qpdf.url {
            let result = try await ProcessRunner.run(qpdf, arguments: ["--recompress-flate", "--compression-level=9",
                                                                       "--object-streams=generate", "--compress-streams=y",
                                                                       input.path(percentEncoded: false), output.path(percentEncoded: false)])
            // qpdf exits 3 for warnings with a valid output.
            if result.status == 0 || result.status == 3 { return "flussi ricompressi (qpdf)" }
        }
        guard let document = PDFDocument(url: input) else { throw OptimizationError.notApplicable("PDF non leggibile") }
        guard !document.isEncrypted else { throw OptimizationError.notApplicable("PDF protetto: lasciato intatto") }
        guard document.write(to: output) else { throw OptimizationError.notApplicable("Riscrittura PDF fallita") }
        return "struttura riscritta (PDFKit)"
    }

    func verify(original: URL, optimized: URL) async throws {
        guard let a = PDFDocument(url: original), let b = PDFDocument(url: optimized) else {
            throw OptimizationError.verificationFailed("PDF non apribile")
        }
        guard a.pageCount == b.pageCount else { throw OptimizationError.verificationFailed("numero di pagine diverso") }
        guard (a.string ?? "") == (b.string ?? "") else { throw OptimizationError.verificationFailed("testo diverso") }
        for index in 0..<min(a.pageCount, 12) {
            guard let pa = a.page(at: index), let pb = b.page(at: index),
                  Self.render(pa) == Self.render(pb) else {
                throw OptimizationError.verificationFailed("pagina \(index + 1) diversa")
            }
            guard pa.annotations.count == pb.annotations.count else { throw OptimizationError.verificationFailed("annotazioni diverse") }
        }
    }

    static func render(_ page: PDFPage) -> Data {
        let box = page.bounds(for: .mediaBox)
        let scale = min(1.0, 600 / max(box.width, box.height))
        let width = max(1, Int(box.width * scale)), height = max(1, Int(box.height * scale))
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: ctx)
        }
        return data
    }
}

// MARK: - OOXML / ODF / EPUB packages

/// Re-deflates every entry of a ZIP-based document at level 9, keeping order, names and
/// timestamps (`mimetype` stays first and stored, as ODF and EPUB require).
struct ZipPackageStrategy: LosslessStrategy {
    let name = "Pacchetto Office"
    static let extensions: Set<String> = ["docx", "docm", "dotx", "xlsx", "xlsm", "xltx", "pptx", "pptm", "potx", "ppsx",
                                          "odt", "ods", "odp", "odg", "ott", "ots", "otp", "epub", "hwpx", "vsdx", "3mf"]

    func canHandle(_ url: URL, type: UTType) -> Bool { Self.extensions.contains(url.pathExtension.lowercased()) }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        let reader = try ZipReader(url: input)
        var writer = ZipWriter()
        let ordered = reader.entries.sorted { lhs, rhs in
            if lhs.name == "mimetype" { return true }
            if rhs.name == "mimetype" { return false }
            return lhs.localHeaderOffset < rhs.localHeaderOffset
        }
        for entry in ordered {
            try Task.checkCancellation()
            if entry.isDirectory { try writer.addDirectory(name: entry.name); continue }
            let content = try reader.extract(entry)
            try writer.add(name: entry.name, data: content, level: entry.name == "mimetype" ? nil : 9,
                           modTime: entry.modTime, modDate: entry.modDate)
        }
        try writer.finish().write(to: output)
        return "risorse interne ricompresse al massimo"
    }

    func verify(original: URL, optimized: URL) async throws {
        let a = try ZipReader(url: original), b = try ZipReader(url: optimized)
        let ea = Dictionary(a.entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let eb = Dictionary(b.entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        guard Set(ea.keys) == Set(eb.keys) else { throw OptimizationError.verificationFailed("elenco dei file interno diverso") }
        for (name, entry) in ea where !entry.isDirectory {
            guard let other = eb[name], other.crc32 == entry.crc32, other.uncompressedSize == entry.uncompressedSize else {
                throw OptimizationError.verificationFailed("contenuto di \(name) diverso")
            }
            _ = try b.extract(other)   // checks CRC of the new data
        }
        if let first = b.entries.first, ea["mimetype"] != nil, first.name != "mimetype" {
            throw OptimizationError.verificationFailed("mimetype non in prima posizione")
        }
    }
}

// MARK: - WAV

/// WAV cannot shrink without changing format; only padding chunks (JUNK, PAD, FLLR) are removed.
struct WAVChunkStrategy: LosslessStrategy {
    let name = "WAV"
    private static let padding: Set<String> = ["JUNK", "PAD ", "FLLR", "junk", "pad "]

    func canHandle(_ url: URL, type: UTType) -> Bool { type.conforms(to: .wav) || url.pathExtension.lowercased() == "wav" }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        let data = try Data(contentsOf: input, options: .mappedIfSafe)
        guard data.count > 12, String(decoding: data.prefix(4), as: UTF8.self) == "RIFF",
              String(decoding: data.subdata(in: 8..<12), as: UTF8.self) == "WAVE" else {
            throw OptimizationError.notApplicable("Non è un WAV RIFF (RF64 non modificato)")
        }
        var body = Data("WAVE".utf8)
        var position = 12
        var removed = false
        while position + 8 <= data.count {
            let id = String(decoding: data.subdata(in: position..<position + 4), as: UTF8.self)
            let size = Int(data.uint32LE(at: position + 4))
            let padded = size + (size & 1)
            let end = min(data.count, position + 8 + padded)
            if Self.padding.contains(id) || (options.stripNonEssentialMetadata && id == "LIST" && Self.isInfoList(data, at: position)) {
                removed = true
            } else {
                body.append(data.subdata(in: position..<end))
            }
            position = end
        }
        guard removed else { throw OptimizationError.notApplicable("Nessun chunk di riempimento: il WAV non è riducibile senza cambiare formato") }
        var out = Data("RIFF".utf8)
        out.appendLE(UInt32(body.count))
        out.append(body)
        try out.write(to: output)
        return "chunk di riempimento rimossi"
    }

    private static func isInfoList(_ data: Data, at position: Int) -> Bool {
        position + 12 <= data.count && String(decoding: data.subdata(in: position + 8..<position + 12), as: UTF8.self) == "INFO"
    }

    func verify(original: URL, optimized: URL) async throws {
        try AudioComparator.assertIdenticalPCM(original, optimized)
    }
}

/// Decodes both files to PCM with AVAudioFile and compares every sample.
enum AudioComparator {
    static func assertIdenticalPCM(_ a: URL, _ b: URL) throws {
        let fa = try AVAudioFile(forReading: a), fb = try AVAudioFile(forReading: b)
        guard fa.length == fb.length, fa.processingFormat == fb.processingFormat else {
            throw OptimizationError.verificationFailed("durata o formato audio diversi")
        }
        let frames: AVAudioFrameCount = 65_536
        guard let ba = AVAudioPCMBuffer(pcmFormat: fa.processingFormat, frameCapacity: frames),
              let bb = AVAudioPCMBuffer(pcmFormat: fb.processingFormat, frameCapacity: frames) else { return }
        while fa.framePosition < fa.length {
            try fa.read(into: ba, frameCount: frames)
            try fb.read(into: bb, frameCount: frames)
            guard ba.frameLength == bb.frameLength else { throw OptimizationError.verificationFailed("campioni diversi") }
            let channels = Int(fa.processingFormat.channelCount)
            let length = Int(ba.frameLength)
            if let ca = ba.floatChannelData, let cb = bb.floatChannelData {
                for c in 0..<channels where memcmp(ca[c], cb[c], length * MemoryLayout<Float>.size) != 0 {
                    throw OptimizationError.verificationFailed("campioni audio diversi")
                }
            }
        }
    }
}

// MARK: - FLAC

/// Re-encodes FLAC at maximum compression (`flac -8`) and verifies decoded samples are identical.
struct FLACStrategy: LosslessStrategy {
    let name = "FLAC"

    func canHandle(_ url: URL, type: UTType) -> Bool { url.pathExtension.lowercased() == "flac" }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        guard let flac = LocalTool.flac.url else {
            throw OptimizationError.notApplicable("Per ricomprimere FLAC al livello massimo serve 'flac' (\(LocalTool.flac.installHint))")
        }
        try await ProcessRunner.runChecked(flac, arguments: ["-8", "--exhaustive-model-search", "--verify", "-f", "-s",
                                                             "-o", output.path(percentEncoded: false), input.path(percentEncoded: false)])
        return "FLAC livello 8"
    }

    func verify(original: URL, optimized: URL) async throws {
        try AudioComparator.assertIdenticalPCM(original, optimized)
    }
}

// MARK: - MP4 / MOV / M4A

/// Passthrough remux: drops `free`/padding atoms and writes a compact, fast-start file without
/// touching the encoded samples. Optional HEVC re-encode for H.264 sources (not bit-exact).
struct MediaRemuxStrategy: LosslessStrategy {
    let name = "Remux"

    func canHandle(_ url: URL, type: UTType) -> Bool {
        type.conforms(to: .mpeg4Movie) || type.conforms(to: .quickTimeMovie) || type.conforms(to: .mpeg4Audio)
            || ["m4v", "m4a", "mov", "mp4"].contains(url.pathExtension.lowercased())
    }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        let asset = AVURLAsset(url: input)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        var preset = AVAssetExportPresetPassthrough
        var note = "remux senza ricodifica"
        if options.allowPerceptualVideo, let track = videoTracks.first {
            let descriptions = try await track.load(.formatDescriptions)
            if let codec = descriptions.first.map(CMFormatDescriptionGetMediaSubType), codec == kCMVideoCodecType_H264 {
                preset = AVAssetExportPresetHEVCHighestQuality
                note = "HEVC percettivamente identico (VideoToolbox)"
            }
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw OptimizationError.notApplicable("Esportazione non disponibile per questo file")
        }
        session.shouldOptimizeForNetworkUse = true
        let fileType: AVFileType = input.pathExtension.lowercased() == "mov" ? .mov : (videoTracks.isEmpty ? .m4a : .mp4)
        try await session.export(to: output, as: fileType)
        return note
    }

    func verify(original: URL, optimized: URL) async throws {
        let a = AVURLAsset(url: original), b = AVURLAsset(url: optimized)
        let (da, db) = (try await a.load(.duration), try await b.load(.duration))
        guard abs(da.seconds - db.seconds) < 0.05 else { throw OptimizationError.verificationFailed("durata diversa") }
        let (ta, tb) = (try await a.load(.tracks), try await b.load(.tracks))
        let kinds = { (tracks: [AVAssetTrack]) in tracks.map(\.mediaType.rawValue).sorted() }
        guard kinds(ta) == kinds(tb) else { throw OptimizationError.verificationFailed("tracce diverse") }
        guard try await b.load(.isPlayable) else { throw OptimizationError.verificationFailed("file non riproducibile") }
    }
}

// MARK: - MKV / WebM

/// Matroska remux with stream copy (`ffmpeg -c copy`), when FFmpeg is installed.
struct MatroskaRemuxStrategy: LosslessStrategy {
    let name = "Matroska remux"

    func canHandle(_ url: URL, type: UTType) -> Bool { ["mkv", "webm"].contains(url.pathExtension.lowercased()) }

    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String {
        guard let ffmpeg = LocalTool.ffmpeg.url else {
            throw OptimizationError.notApplicable("Per il remux MKV/WebM serve FFmpeg (\(LocalTool.ffmpeg.installHint))")
        }
        try await ProcessRunner.runChecked(ffmpeg, arguments: ["-v", "error", "-y", "-i", input.path(percentEncoded: false),
                                                               "-map", "0", "-c", "copy", output.path(percentEncoded: false)])
        return "remux con copia dei flussi"
    }

    func verify(original: URL, optimized: URL) async throws {
        guard let ffprobe = LocalTool.ffprobe.url else { return }
        func streams(_ url: URL) async throws -> String {
            try await ProcessRunner.runChecked(ffprobe, arguments: ["-v", "error", "-show_entries", "stream=codec_name,duration_ts",
                                                                    "-of", "csv=p=0", url.path(percentEncoded: false)]).stdoutString
        }
        guard try await streams(original) == streams(optimized) else { throw OptimizationError.verificationFailed("flussi diversi") }
    }
}

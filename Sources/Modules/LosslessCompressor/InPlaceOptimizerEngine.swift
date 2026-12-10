import Foundation
import UniformTypeIdentifiers

struct OptimizationOptions: Sendable, Hashable {
    /// Removes non-essential metadata (XMP, comments, text chunks). Orientation, colour profiles and EXIF stay.
    var stripNonEssentialMetadata = true
    /// Also drops EXIF/GPS from HEIC/JPEG. Off by default (dates and location are user data).
    var stripEXIFAndGPS = false
    /// Allows a visually transparent (not bit-exact) HEVC re-encode of H.264 video.
    var allowPerceptualVideo = false
}

/// A finished dry run: the optimized copy sits in a scratch folder until the user confirms.
struct OptimizationCandidate: Identifiable, Sendable, Hashable {
    var id: String { original.path(percentEncoded: false) }
    let original: URL
    let optimized: URL
    let originalBytes: Int64
    let optimizedBytes: Int64
    let strategy: String
    let note: String

    var savedBytes: Int64 { max(0, originalBytes - optimizedBytes) }
    var savedRatio: Double { originalBytes == 0 ? 0 : Double(savedBytes) / Double(originalBytes) }
}

enum OptimizationOutcome: Sendable {
    case optimized(OptimizationCandidate)
    case noGain(URL, String)
    case unsupported(URL, String)
    case failed(URL, String)

    var url: URL {
        switch self {
        case .optimized(let c): return c.original
        case .noGain(let u, _), .unsupported(let u, _), .failed(let u, _): return u
        }
    }
}

enum OptimizationError: LocalizedError {
    case verificationFailed(String)
    case notApplicable(String)

    var errorDescription: String? {
        switch self {
        case .verificationFailed(let why): return "Verifica di integrità fallita: \(why)"
        case .notApplicable(let why): return why
        }
    }
}

/// A format-specific lossless strategy. `optimize` writes to `output`; `verify` must prove the
/// result is equivalent (identical pixels, samples, entries or pages) before it can be offered.
protocol LosslessStrategy: Sendable {
    var name: String { get }
    func canHandle(_ url: URL, type: UTType) -> Bool
    func optimize(input: URL, output: URL, options: OptimizationOptions) async throws -> String
    func verify(original: URL, optimized: URL) async throws
}

/// "Keka-style" transparent compression: files stay in their own format and open normally.
/// Phase 1 (`analyze`) is non-destructive. Phase 2 happens only through `FileOperator` with an
/// `ApprovedPlan`, which moves the original to the Trash and swaps in the verified copy.
final class InPlaceOptimizerEngine: Sendable {
    static let shared = InPlaceOptimizerEngine()

    let strategies: [any LosslessStrategy] = [
        JPEGLosslessStrategy(),
        PNGLosslessStrategy(),
        ImageIOContainerStrategy(),
        SVGMinifyStrategy(),
        PDFLosslessStrategy(),
        ZipPackageStrategy(),
        WAVChunkStrategy(),
        FLACStrategy(),
        MediaRemuxStrategy(),
        MatroskaRemuxStrategy(),
    ]

    let scratch: URL

    private init() {
        scratch = (try? FileSystemPaths.makeScratchDirectory("optimizer")) ?? FileManager.default.temporaryDirectory
    }

    func strategy(for url: URL) -> (any LosslessStrategy)? {
        guard let type = url.contentType ?? UTType(filenameExtension: url.pathExtension) else { return nil }
        return strategies.first { $0.canHandle(url, type: type) }
    }

    func isSupported(_ url: URL) -> Bool { strategy(for: url) != nil }

    func analyze(_ urls: [URL], options: OptimizationOptions,
                 progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [OptimizationOutcome] {
        let total = urls.count
        let counter = Counter()
        return await ThermalAwareTaskScheduler.map(urls) { url in
            let outcome = await self.analyze(url, options: options)
            let done = counter.increment()
            progress?(done, total)
            return outcome
        }
    }

    func analyze(_ url: URL, options: OptimizationOptions) async -> OptimizationOutcome {
        guard let strategy = strategy(for: url) else { return .unsupported(url, "Formato non ottimizzabile senza perdita") }
        let workDir = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            let output = workDir.appending(path: url.lastPathComponent)
            let note = try await strategy.optimize(input: url, output: output, options: options)
            try Task.checkCancellation()
            let before = url.logicalFileSize, after = output.logicalFileSize
            guard after > 0, after < before else {
                try? FileManager.default.removeItem(at: workDir)
                return .noGain(url, "Già ottimizzato")
            }
            try await strategy.verify(original: url, optimized: output)
            return .optimized(OptimizationCandidate(original: url, optimized: output, originalBytes: before,
                                                    optimizedBytes: after, strategy: strategy.name, note: note))
        } catch let error as OptimizationError {
            try? FileManager.default.removeItem(at: workDir)
            if case .notApplicable(let why) = error { return .noGain(url, why) }
            return .failed(url, error.localizedDescription)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            return .failed(url, error.localizedDescription)
        }
    }

    func discard(_ candidates: [OptimizationCandidate]) {
        for candidate in candidates {
            let dir = candidate.optimized.deletingLastPathComponent()
            if dir.canonicalPath.hasPrefix(scratch.canonicalPath) { try? FileManager.default.removeItem(at: dir) }
        }
    }

    /// Plan the user must approve before any original is touched.
    func plan(for candidates: [OptimizationCandidate]) -> ActionPlan {
        let saved = candidates.reduce(Int64(0)) { $0 + $1.savedBytes }
        var plan = ActionPlan(
            title: "Sostituire \(candidates.count) file con la versione ottimizzata?",
            summary: "Risparmio totale \(ByteFormatter.string(saved)). Ogni copia è stata verificata (stessi pixel, campioni, pagine o contenuti). Gli originali vanno nel Cestino.",
            items: candidates.map {
                PlanItem(title: $0.original.lastPathComponent,
                         detail: "\(ByteFormatter.string($0.originalBytes)) → \(ByteFormatter.string($0.optimizedBytes)) · \($0.strategy)",
                         bytes: $0.savedBytes,
                         operation: .replaceFile(original: $0.original, optimized: $0.optimized))
            },
            confirmTitle: "Sostituisci")
        if candidates.contains(where: { $0.note.contains("percettiv") }) {
            plan.warnings.append("Alcuni video sono ricodificati in modo percettivamente identico, non bit a bit.")
        }
        return plan
    }
}

/// Lock-protected counter for progress reporting from concurrent tasks.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

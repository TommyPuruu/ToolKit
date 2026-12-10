import Foundation

struct ConversionOptions: Sendable, Hashable {
    enum Resolution: Int, CaseIterable, Identifiable, Sendable {
        case original = 0, p2160 = 2160, p1080 = 1080, p720 = 720, p480 = 480
        var id: Int { rawValue }
        var title: String { self == .original ? "Originale" : "\(rawValue)p" }
    }

    /// Longest side in pixels for raster output (nil = unchanged).
    var maxPixelSize: Int?
    var grayscale = false
    /// 0…1 for lossy encoders.
    var quality: Double = 0.9
    var resolution: Resolution = .original
    /// Number of equal parts for video split (1 = no split).
    var splitParts = 1
    /// Frames per second for GIF/APNG/WebP from video.
    var animationFPS = 12
    /// DPI for PDF → raster.
    var rasterDPI: Double = 150
    /// Frame rate used to time MicroDVD subtitles.
    var subtitleFPS: Double = 23.976
}

struct ConversionJob: Sendable {
    let input: URL
    let inputFormat: FileFormat
    let output: FileFormat
    let destinationFolder: URL
    let options: ConversionOptions

    /// Unique output URL `<folder>/<base>[suffix].<ext>`.
    func outputURL(suffix: String = "", extension ext: String? = nil) -> URL {
        let e = ext ?? output.preferredExtension
        let name = input.baseName + suffix + (e.isEmpty ? "" : "." + e)
        return FileSystemPaths.uniqueURL(for: destinationFolder.appending(path: name))
    }
}

enum ConversionError: LocalizedError {
    case unsupported(String)
    case failed(String)
    case toolMissing(LocalTool)

    var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Conversione non supportata: \(s)"
        case .failed(let s): return s
        case .toolMissing(let tool): return "Serve \(tool.displayName). Installa con: \(tool.installHint)"
        }
    }
}

/// Adapter contract: native Apple engines and local-tool adapters expose the same interface.
protocol ConverterEngineProtocol: Sendable {
    var id: String { get }
    var displayName: String { get }
    var isNative: Bool { get }
    /// Output format ids reachable from `input`.
    func outputs(for input: FileFormat) -> [String]
    /// Tool required for this route (nil when native or already installed).
    func missingTool(for input: FileFormat, output: FileFormat) -> LocalTool?
    func convert(_ job: ConversionJob) async throws -> [URL]
}

extension ConverterEngineProtocol {
    var isNative: Bool { true }
    func missingTool(for input: FileFormat, output: FileFormat) -> LocalTool? { nil }
}

struct ConversionRoute: Identifiable, Hashable, Sendable {
    var id: String { output.id }
    let output: FileFormat
    let engineID: String
    let engineName: String
    let isNative: Bool
    let missingTool: LocalTool?

    var isAvailable: Bool { missingTool == nil }
}

/// Picks the best engine per (input, output): native Apple frameworks first, then local tools.
final class ConversionRegistry: Sendable {
    static let shared = ConversionRegistry()

    let engines: [any ConverterEngineProtocol] = [
        NativeImageConverter(),
        LivePhotoConverter(),
        NativeAVConverter(),
        NativePDFConverter(),
        NativeDocumentConverter(),
        WebRenderConverter(),
        TabularConverter(),
        StructuredDataConverter(),
        SubtitleConverter(),
        Model3DConverter(),
        ArchiveConverter(),
        SpecialtyNativeConverter(),
        LocalToolAdapter(),
    ]

    func routes(for input: FileFormat) -> [ConversionRoute] {
        var seen: [String: ConversionRoute] = [:]
        var order: [String] = []
        for engine in engines {
            for outputID in engine.outputs(for: input) where outputID != input.id {
                let output = FormatCatalog.format(outputID)
                let missing = engine.missingTool(for: input, output: output)
                let route = ConversionRoute(output: output, engineID: engine.id, engineName: engine.displayName,
                                            isNative: engine.isNative, missingTool: missing)
                if let existing = seen[outputID] {
                    // Replace an unavailable route with an available one.
                    if !existing.isAvailable && route.isAvailable { seen[outputID] = route }
                } else {
                    seen[outputID] = route
                    order.append(outputID)
                }
            }
        }
        return order.compactMap { seen[$0] }
    }

    func convert(_ job: ConversionJob, route: ConversionRoute) async throws -> [URL] {
        guard let engine = engines.first(where: { $0.id == route.engineID }) else {
            throw ConversionError.unsupported(job.output.name)
        }
        if let tool = route.missingTool { throw ConversionError.toolMissing(tool) }
        try FileManager.default.createDirectory(at: job.destinationFolder, withIntermediateDirectories: true)
        return try await engine.convert(job)
    }
}

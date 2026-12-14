import Foundation

/// Optional local command-line tools. They are looked up in the app bundle first
/// (`Contents/Helpers`, for builds that embed them) and then in the standard install locations.
/// They are always executed offline, as short-lived child processes, never as daemons.
/// FFmpeg also has an embedded compact build, used when no full one is installed.
enum LocalTool: String, CaseIterable, Identifiable, Sendable {
    case ffmpeg, ffprobe, pandoc, soffice
    case ebookConvert = "ebook-convert"
    case magick, assimp, ogr2ogr, fonttools, gs, potrace, unar
    case dwg2dxf, dxf2dwg, wrestool, gpsbabel, qpdf, jpegtran, flac, mkvmerge, pdftocairo, inkscape, hwp5html

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ffmpeg: return "FFmpeg"
        case .ffprobe: return "FFprobe"
        case .pandoc: return "Pandoc"
        case .soffice: return "LibreOffice"
        case .ebookConvert: return "Calibre"
        case .magick: return "ImageMagick"
        case .assimp: return "Assimp"
        case .ogr2ogr: return "GDAL (ogr2ogr)"
        case .fonttools: return "FontTools"
        case .gs: return "Ghostscript"
        case .potrace: return "Potrace"
        case .unar: return "The Unarchiver (unar)"
        case .dwg2dxf: return "LibreDWG (dwg2dxf)"
        case .dxf2dwg: return "LibreDWG (dxf2dwg)"
        case .wrestool: return "icoutils (wrestool)"
        case .gpsbabel: return "GPSBabel"
        case .qpdf: return "qpdf"
        case .jpegtran: return "jpegtran"
        case .flac: return "FLAC"
        case .mkvmerge: return "MKVToolNix"
        case .pdftocairo: return "Poppler (pdftocairo)"
        case .inkscape: return "Inkscape"
        case .hwp5html: return "pyhwp"
        }
    }

    var installHint: String {
        switch self {
        case .ffmpeg, .ffprobe: return "brew install ffmpeg"
        case .pandoc: return "brew install pandoc"
        case .soffice: return "brew install --cask libreoffice"
        case .ebookConvert: return "brew install --cask calibre"
        case .magick: return "brew install imagemagick"
        case .assimp: return "brew install assimp"
        case .ogr2ogr: return "brew install gdal"
        case .fonttools: return "brew install fonttools"
        case .gs: return "brew install ghostscript"
        case .potrace: return "brew install potrace"
        case .unar: return "brew install unar"
        case .dwg2dxf, .dxf2dwg: return "brew install libredwg"
        case .wrestool: return "brew install icoutils"
        case .gpsbabel: return "brew install gpsbabel"
        case .qpdf: return "brew install qpdf"
        case .jpegtran: return "brew install jpeg-turbo"
        case .flac: return "brew install flac"
        case .mkvmerge: return "brew install mkvtoolnix"
        case .pdftocairo: return "brew install poppler"
        case .inkscape: return "brew install --cask inkscape"
        case .hwp5html: return "pip3 install pyhwp"
        }
    }

    private var executableNames: [String] {
        switch self {
        case .fonttools: return ["fonttools"]
        case .soffice: return ["soffice"]
        default: return [rawValue]
        }
    }

    private var extraLocations: [String] {
        switch self {
        case .soffice: return ["/Applications/LibreOffice.app/Contents/MacOS/soffice"]
        case .ebookConvert: return ["/Applications/calibre.app/Contents/MacOS/ebook-convert"]
        case .inkscape: return ["/Applications/Inkscape.app/Contents/MacOS/inkscape"]
        case .jpegtran: return ["/opt/homebrew/opt/jpeg-turbo/bin/jpegtran", "/usr/local/opt/jpeg-turbo/bin/jpegtran"]
        default: return []
        }
    }

    /// Resolved executable, or nil when the tool is not installed.
    var url: URL? { LocalToolCache.shared.resolve(self) }
    var isAvailable: Bool { url != nil }
    /// True when the resolved executable is the compact one shipped inside the app.
    var isEmbedded: Bool { url?.path(percentEncoded: false).hasPrefix(Bundle.main.bundlePath) ?? false }

    fileprivate func locate() -> URL? {
        var candidates = executableNames.map { Bundle.main.bundleURL.appending(path: "Contents/Helpers/\($0)").path(percentEncoded: false) }
        candidates += extraLocations
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", NSHomeDirectory() + "/.local/bin"] {
            candidates += executableNames.map { dir + "/" + $0 }
        }
        if self == .ffmpeg || self == .ffprobe, let embedded = EmbeddedHelpers.tool(rawValue) {
            candidates.append(embedded.path(percentEncoded: false))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }
}

/// Lookups are cached per launch; `refresh()` re-scans after the user installs a tool.
final class LocalToolCache: @unchecked Sendable {
    static let shared = LocalToolCache()
    private let lock = NSLock()
    private var cache: [LocalTool: URL?] = [:]

    func resolve(_ tool: LocalTool) -> URL? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[tool] { return cached }
        let found = tool.locate()
        cache[tool] = found
        return found
    }

    func refresh() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }
}

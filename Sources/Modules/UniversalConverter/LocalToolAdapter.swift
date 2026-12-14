import Foundation

/// Modular adapter for specialist formats: each route maps (inputs → outputs) onto an offline
/// command-line tool. Routes are listed even when the tool is missing, so the UI can say exactly
/// what to install; nothing is downloaded automatically.
struct LocalToolAdapter: ConverterEngineProtocol {
    let id = "local.tools"
    let displayName = "Strumenti locali"
    var isNative: Bool { false }

    struct Route: Sendable {
        let tool: LocalTool
        let inputs: Set<String>
        let outputs: [String]
    }

    static let videoIn: Set<String> = ["mp4", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpeg", "dat", "ts", "m2ts", "3gp", "ogv", "vob", "nov", "gif"]
    static let audioIn: Set<String> = ["mp3", "m4a", "aac", "wav", "w64", "flac", "ogg", "opus", "wma", "aiff", "caf", "amr", "ape", "wv", "tta", "dsd", "dts", "ac3", "eac3", "tracker"]
    static let officeText: Set<String> = ["docx", "doc", "odt", "fodt", "rtf", "wps", "wpd", "pages", "cwk", "mw", "602", "html", "hwp", "txt"]
    static let officeSheets: Set<String> = ["xlsx", "xls", "xlt", "ods", "ots", "fods", "csv", "tsv", "numbers", "et"]
    static let officeSlides: Set<String> = ["pptx", "ppt", "odp", "otp", "fodp", "key"]
    static let officeDraw: Set<String> = ["cdr", "vsd", "wmf", "emf", "cgm", "odg", "fodg"]
    static let markup: Set<String> = ["md", "html", "rst", "tex", "org", "typ", "wiki", "dbk", "ipynb", "textile", "man", "opml", "docx", "odt", "epub", "fb2", "rtf"]
    static let ebooks: Set<String> = ["epub", "kepub", "mobi", "azw3", "fb2", "cbz", "cbr", "cb7", "htmlz", "txtz", "lit", "lrf", "chm", "pdb", "docx", "txt", "html", "pdf"]
    static let geo: Set<String> = ["shp", "geojson", "kml", "kmz", "gpx", "geocsv", "csv", "osm"]
    static let exoticImages: Set<String> = ["webp", "avif", "jxl", "qoi", "dds", "pcx", "mng", "cur", "ani", "dcm", "fits", "jxr", "xcf", "tga", "ppm", "psd", "exr", "hdr", "bmp", "png", "jpg", "tiff", "gif", "heic", "ico", "raw", "jp2", "vtf"]

    static let routes: [Route] = [
        Route(tool: .ffmpeg, inputs: videoIn, outputs: ["mp4", "mp4-hevc", "mp4-av1", "webm", "mov", "mkv", "avi", "gif-anim", "webp-anim", "apng-anim", "mp3", "m4a", "flac", "wav", "ogg", "opus", "srt", "ass", "vtt"]),
        Route(tool: .ffmpeg, inputs: audioIn, outputs: ["mp3", "m4a", "alac", "m4r", "aac", "wav", "w64", "flac", "ogg", "opus", "wv", "tta", "ac3", "eac3", "aiff"]),
        Route(tool: .ffmpeg, inputs: ["srt", "ass", "vtt", "scc", "ttml", "smi", "sub"], outputs: ["scc", "srt", "ass", "vtt", "ttml"]),
        Route(tool: .magick, inputs: exoticImages, outputs: ["webp", "avif", "jxl", "qoi", "dds", "pcx", "tga", "ppm", "bmp", "png", "jpg", "tiff", "ico", "psd", "exr", "hdr", "jp2", "gif"]),
        Route(tool: .potrace, inputs: ["png", "jpg", "bmp", "tiff", "gif", "heic", "webp", "ppm"], outputs: ["svg", "eps", "pdf"]),
        Route(tool: .soffice, inputs: officeText, outputs: ["pdf", "docx", "doc", "odt", "fodt", "ott", "rtf", "html", "txt", "epub", "png"]),
        Route(tool: .soffice, inputs: officeSheets, outputs: ["pdf", "xlsx", "xls", "xlt", "ods", "ots", "fods", "csv", "html"]),
        Route(tool: .soffice, inputs: officeSlides, outputs: ["pdf", "pptx", "ppt", "odp", "otp", "fodp", "png", "html"]),
        Route(tool: .soffice, inputs: officeDraw.union(["svg", "eps", "ai"]), outputs: ["pdf", "svg", "png", "odg", "emf", "wmf"]),
        Route(tool: .pandoc, inputs: markup, outputs: ["md", "html", "rst", "tex", "org", "adoc", "typ", "wiki", "dbk", "ipynb", "textile", "man", "opml", "docx", "odt", "epub", "pptx", "fb2", "rtf", "txt"]),
        Route(tool: .ebookConvert, inputs: ebooks, outputs: ["epub", "kepub", "mobi", "azw3", "pdf", "docx", "txt", "htmlz", "fb2", "html"]),
        Route(tool: .gs, inputs: ["eps", "ps", "ai"], outputs: ["pdf", "png"]),
        Route(tool: .gs, inputs: ["pdf"], outputs: ["pdfa", "eps", "ps"]),
        Route(tool: .pdftocairo, inputs: ["pdf"], outputs: ["svg", "eps", "ps"]),
        Route(tool: .inkscape, inputs: ["svg", "svgz"], outputs: ["emf", "wmf", "eps", "ps", "dxf"]),
        Route(tool: .dwg2dxf, inputs: ["dwg"], outputs: ["dxf", "svg", "png", "pdf"]),
        Route(tool: .dxf2dwg, inputs: ["dxf"], outputs: ["dwg"]),
        Route(tool: .assimp, inputs: ["fbx", "obj", "stl", "ply", "glb", "gltf", "3mf"], outputs: ["obj", "stl", "ply", "glb", "gltf", "3mf"]),
        Route(tool: .ogr2ogr, inputs: geo, outputs: ["geojson", "kml", "kmz", "gpx", "shp", "geocsv", "xlsx", "json"]),
        Route(tool: .gpsbabel, inputs: ["fit"], outputs: ["gpx", "kml", "geocsv"]),
        Route(tool: .fonttools, inputs: ["ttf", "otf"], outputs: ["woff2"]),
        Route(tool: .fonttools, inputs: ["woff2"], outputs: ["ttf", "otf", "woff"]),
        Route(tool: .wrestool, inputs: ["exe"], outputs: ["ico", "png"]),
        Route(tool: .hwp5html, inputs: ["hwp"], outputs: ["html", "txt", "odt"]),
    ]

    func outputs(for input: FileFormat) -> [String] {
        var seen = Set<String>()
        return Self.routes.filter { $0.inputs.contains(input.id) }.flatMap(\.outputs).filter { seen.insert($0).inserted }
    }

    private func route(for input: FileFormat, output: FileFormat) -> Route? {
        let candidates = Self.routes.filter { $0.inputs.contains(input.id) && $0.outputs.contains(output.id) }
        return candidates.first { $0.tool.isAvailable } ?? candidates.first
    }

    func missingTool(for input: FileFormat, output: FileFormat) -> LocalTool? {
        guard let route = route(for: input, output: output) else { return nil }
        if route.tool == .ffmpeg, LocalTool.ffmpeg.isEmbedded, Self.needsFullFFmpeg.contains(output.id) { return .ffmpeg }
        return route.tool.isAvailable ? nil : route.tool
    }

    /// Encoders left out of the embedded FFmpeg (GPL or heavy): these need a full installation.
    static let needsFullFFmpeg: Set<String> = ["mp4-av1", "webm", "webp-anim", "ogg"]

    func convert(_ job: ConversionJob) async throws -> [URL] {
        guard let route = route(for: job.inputFormat, output: job.output) else { throw ConversionError.unsupported(job.output.name) }
        guard let tool = route.tool.url else { throw ConversionError.toolMissing(route.tool) }
        let input = job.input.path(percentEncoded: false)
        let output = job.outputURL()
        let out = output.path(percentEncoded: false)
        let scratch = try FileSystemPaths.makeScratchDirectory("tool")
        defer { FileSystemPaths.cleanupScratch(scratch) }

        switch route.tool {
        case .ffmpeg:
            try await ProcessRunner.runChecked(tool, arguments: ["-hide_banner", "-v", "error", "-y", "-i", input] + ffmpegArguments(job) + [out])
        case .magick:
            var args = [input + (job.inputFormat.id == "gif" ? "[0]" : "")]
            if let max = job.options.maxPixelSize { args += ["-resize", "\(max)x\(max)>"] }
            if job.options.grayscale { args += ["-colorspace", "Gray"] }
            args += ["-quality", "\(Int(job.options.quality * 100))", out]
            try await ProcessRunner.runChecked(tool, arguments: args)
        case .potrace:
            let bitmap = scratch.appending(path: "trace.bmp")
            var options = job.options
            options.grayscale = true
            try NativeImageConverter.convertRaster(job.input, to: bitmap, format: FormatCatalog.format("bmp"), options: options)
            let backend = ["svg": "svg", "eps": "eps", "pdf": "pdf"][job.output.id] ?? "svg"
            try await ProcessRunner.runChecked(tool, arguments: ["-b", backend, "-o", out, bitmap.path(percentEncoded: false)])
        case .soffice:
            // A private profile keeps LibreOffice from touching the user's configuration or other instances.
            let profile = scratch.appending(path: "lo-profile", directoryHint: .isDirectory)
            let target = ["ott": "ott", "otp": "otp", "ots": "ots", "xlt": "xlt:MS Excel 97 Vorlage/Template", "fodt": "fodt", "fods": "fods", "fodp": "fodp"][job.output.id] ?? job.output.preferredExtension
            try await ProcessRunner.runChecked(tool, arguments: ["-env:UserInstallation=\(profile.absoluteString)", "--headless", "--norestore",
                                                                 "--convert-to", target, "--outdir", scratch.path(percentEncoded: false), input])
            return try collect(from: scratch, expectingExtension: job.output.preferredExtension, job: job)
        case .pandoc:
            let writer = ["md": "gfm", "wiki": "mediawiki", "dbk": "docbook", "adoc": "asciidoc", "txt": "plain", "typ": "typst", "tex": "latex"][job.output.id] ?? job.output.id
            let reader = ["md": "markdown", "wiki": "mediawiki", "dbk": "docbook", "tex": "latex", "typ": "typst"][job.inputFormat.id] ?? job.inputFormat.id
            try await ProcessRunner.runChecked(tool, arguments: ["--standalone", "-f", reader, "-t", writer, "-o", out, input])
        case .ebookConvert:
            let target = job.output.id == "kepub" ? output.deletingPathExtension().appendingPathExtension("kepub.epub") : output
            try await ProcessRunner.runChecked(tool, arguments: [input, target.path(percentEncoded: false)])
            return [target]
        case .gs:
            let device: [String]
            switch job.output.id {
            case "png": device = ["-sDEVICE=png16m", "-r\(Int(job.options.rasterDPI))"]
            case "pdfa": device = ["-sDEVICE=pdfwrite", "-dPDFA=2", "-dPDFACompatibilityPolicy=1", "-sColorConversionStrategy=RGB"]
            case "eps": device = ["-sDEVICE=eps2write"]
            case "ps": device = ["-sDEVICE=ps2write"]
            default: device = ["-sDEVICE=pdfwrite", "-dEPSCrop"]
            }
            try await ProcessRunner.runChecked(tool, arguments: device + ["-dNOPAUSE", "-dBATCH", "-dSAFER", "-dQUIET", "-sOutputFile=\(out)", input])
        case .pdftocairo:
            try await ProcessRunner.runChecked(tool, arguments: ["-\(job.output.id)", input, out])
        case .inkscape:
            try await ProcessRunner.runChecked(tool, arguments: [input, "--export-filename=\(out)"])
        case .dwg2dxf:
            let dxf = job.output.id == "dxf" ? output : scratch.appending(path: "drawing.dxf")
            try await ProcessRunner.runChecked(tool, arguments: ["-y", "-o", dxf.path(percentEncoded: false), input])
            if job.output.id != "dxf" {
                let chained = ConversionJob(input: dxf, inputFormat: FormatCatalog.format("dxf"), output: job.output,
                                            destinationFolder: job.destinationFolder, options: job.options)
                let results = try await SpecialtyNativeConverter().convert(chained)
                return try results.map { url in
                    let renamed = FileSystemPaths.uniqueURL(for: job.destinationFolder.appending(path: job.input.baseName + "." + url.pathExtension))
                    try FileManager.default.moveItem(at: url, to: renamed)
                    return renamed
                }
            }
        case .dxf2dwg:
            try await ProcessRunner.runChecked(tool, arguments: ["-y", "-o", out, input])
        case .assimp:
            let formatID = ["glb": "glb2", "gltf": "gltf2", "obj": "obj", "stl": "stlb", "ply": "plyb", "3mf": "3mf"][job.output.id] ?? job.output.id
            try await ProcessRunner.runChecked(tool, arguments: ["export", input, out, "-f\(formatID)"])
        case .ogr2ogr:
            return try await geo(job, tool: tool, scratch: scratch)
        case .gpsbabel:
            let format = ["gpx": "gpx", "kml": "kml", "geocsv": "unicsv"][job.output.id] ?? "gpx"
            try await ProcessRunner.runChecked(tool, arguments: ["-i", "garmin_fit", "-f", input, "-o", format, "-F", out])
        case .fonttools:
            if job.output.id == "woff2" {
                try await ProcessRunner.runChecked(tool, arguments: ["ttLib.woff2", "compress", "-o", out, input])
            } else {
                let decompressed = scratch.appending(path: "font.sfnt")
                try await ProcessRunner.runChecked(tool, arguments: ["ttLib.woff2", "decompress", "-o", decompressed.path(percentEncoded: false), input])
                if job.output.id == "woff" { try WOFFCodec.encode(Data(contentsOf: decompressed)).write(to: output) }
                else { try FileManager.default.moveItem(at: decompressed, to: output) }
            }
        case .wrestool:
            try await ProcessRunner.runChecked(tool, arguments: ["-x", "-t", "14", "-o", scratch.path(percentEncoded: false), input])
            let icons = DirectorySizer.children(of: scratch).filter { $0.pathExtension.lowercased() == "ico" }
            guard !icons.isEmpty else { throw ConversionError.failed("Nessuna icona trovata nel file") }
            return try icons.enumerated().map { index, icon in
                let target = job.outputURL(suffix: icons.count > 1 ? "-\(index + 1)" : "")
                if job.output.id == "png" {
                    try NativeImageConverter.convertRaster(icon, to: target, format: job.output, options: job.options)
                } else {
                    try FileManager.default.copyItem(at: icon, to: target)
                }
                return target
            }
        case .hwp5html:
            let binary = tool.deletingLastPathComponent().appending(path: ["txt": "hwp5txt", "odt": "hwp5odt"][job.output.id] ?? "hwp5html")
            try await ProcessRunner.runChecked(binary, arguments: ["--output", out, input])
        default:
            throw ConversionError.unsupported(job.output.name)
        }
        guard output.fileExists else { throw ConversionError.failed("\(route.tool.displayName) non ha prodotto alcun file") }
        return [output]
    }

    private func ffmpegArguments(_ job: ConversionJob) -> [String] {
        var args: [String] = []
        // The embedded build has no x264: it uses Apple's hardware encoder instead.
        let h264 = LocalTool.ffmpeg.isEmbedded ? ["-c:v", "h264_videotoolbox", "-q:v", "65", "-allow_sw", "1", "-pix_fmt", "yuv420p"]
                                               : ["-c:v", "libx264", "-crf", "20", "-preset", "medium"]
        let scale = job.options.resolution == .original ? nil : "scale=-2:\(job.options.resolution.rawValue)"
        switch job.output.id {
        case "mp4": args = h264 + ["-c:a", "aac", "-b:a", "192k", "-c:s", "mov_text", "-movflags", "+faststart"]
        case "mp4-hevc": args = ["-c:v", "hevc_videotoolbox", "-q:v", "65", "-tag:v", "hvc1", "-c:a", "aac", "-c:s", "mov_text", "-movflags", "+faststart"]
        case "mp4-av1": args = ["-c:v", "libsvtav1", "-crf", "32", "-preset", "6", "-c:a", "aac", "-movflags", "+faststart"]
        case "webm": args = ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-c:a", "libopus", "-c:s", "webvtt"]
        case "mkv": args = ["-map", "0"] + h264 + ["-c:a", "aac", "-c:s", "copy"]
        case "mov": args = ["-c:v", "h264_videotoolbox", "-q:v", "65", "-c:a", "aac", "-c:s", "mov_text"]
        case "avi": args = ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame"]
        case "gif-anim": args = ["-vf", "fps=\(job.options.animationFPS),scale=\(job.options.maxPixelSize ?? 480):-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"]
        case "webp-anim": args = ["-vf", "fps=\(job.options.animationFPS),scale=\(job.options.maxPixelSize ?? 480):-1", "-c:v", "libwebp", "-loop", "0", "-q:v", "75"]
        case "apng-anim": args = ["-vf", "fps=\(job.options.animationFPS),scale=\(job.options.maxPixelSize ?? 480):-1", "-f", "apng", "-plays", "0"]
        case "mp3": args = ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
        case "m4a": args = ["-vn", "-c:a", "aac", "-b:a", "256k"]
        case "alac": args = ["-vn", "-c:a", "alac"]
        case "m4r": args = ["-vn", "-t", "40", "-c:a", "aac", "-b:a", "256k", "-f", "ipod"]
        case "aac": args = ["-vn", "-c:a", "aac", "-b:a", "256k", "-f", "adts"]
        case "wav": args = ["-vn", "-c:a", "pcm_s24le"]
        case "w64": args = ["-vn", "-c:a", "pcm_s24le", "-f", "w64"]
        case "aiff": args = ["-vn", "-c:a", "pcm_s24be"]
        case "flac": args = ["-vn", "-c:a", "flac", "-compression_level", "8"]
        case "ogg": args = ["-vn", "-c:a", "libvorbis", "-q:a", "6"]
        case "opus": args = ["-vn", "-c:a", "libopus", "-b:a", "160k"]
        case "wv": args = ["-vn", "-c:a", "wavpack"]
        case "tta": args = ["-vn", "-c:a", "tta"]
        case "ac3": args = ["-vn", "-c:a", "ac3", "-b:a", "448k"]
        case "eac3": args = ["-vn", "-c:a", "eac3", "-b:a", "640k"]
        case "srt", "ass", "vtt", "ttml", "scc": args = ["-map", "0:s:0?"]
        default: break
        }
        if let scale, job.output.category == .video, !job.output.id.hasSuffix("-anim") { args = ["-vf", scale] + args }
        return args
    }

    private func collect(from folder: URL, expectingExtension ext: String, job: ConversionJob) throws -> [URL] {
        let produced = DirectorySizer.children(of: folder).filter { !$0.isDirectoryURL && $0.lastPathComponent != "lo-profile" }
        guard !produced.isEmpty else { throw ConversionError.failed("LibreOffice non ha prodotto alcun file") }
        return try produced.map { file in
            let target = FileSystemPaths.uniqueURL(for: job.destinationFolder.appending(path: job.input.baseName + "." + file.pathExtension))
            try FileManager.default.moveItem(at: file, to: target)
            return target
        }
    }

    /// GDAL with automatic reprojection to WGS 84 (EPSG:4326) from any projected CRS (UTM, Web Mercator, Lambert, Albers…).
    private func geo(_ job: ConversionJob, tool: URL, scratch: URL) async throws -> [URL] {
        let driver = ["geojson": "GeoJSON", "kml": "KML", "kmz": "KML", "gpx": "GPX", "shp": "ESRI Shapefile", "geocsv": "CSV", "xlsx": "XLSX", "json": "GeoJSON"][job.output.id] ?? "GeoJSON"
        var extra: [String] = []
        if job.output.id == "geocsv" { extra = ["-lco", "GEOMETRY=AS_XY"] }
        if job.output.id == "gpx" { extra = ["-dsco", "GPX_USE_EXTENSIONS=YES"] }
        var input = job.input.path(percentEncoded: false)
        if job.inputFormat.id == "kmz" { input = "/vsizip/" + input }
        if job.output.id == "shp" {
            let folder = FileSystemPaths.uniqueURL(for: job.destinationFolder.appending(path: job.input.baseName + " shapefile", directoryHint: .isDirectory))
            try await ProcessRunner.runChecked(tool, arguments: ["-f", driver, "-t_srs", "EPSG:4326", folder.path(percentEncoded: false), input])
            return [folder]
        }
        if job.output.id == "kmz" {
            let kml = scratch.appending(path: "doc.kml")
            try await ProcessRunner.runChecked(tool, arguments: ["-f", "KML", "-t_srs", "EPSG:4326", kml.path(percentEncoded: false), input])
            var zip = ZipWriter()
            try zip.add(name: "doc.kml", data: Data(contentsOf: kml))
            let url = job.outputURL()
            try zip.finish().write(to: url, options: .atomic)
            return [url]
        }
        let url = job.outputURL(extension: job.output.id == "json" ? "geojson" : nil)
        try await ProcessRunner.runChecked(tool, arguments: ["-f", driver, "-t_srs", "EPSG:4326"] + extra + [url.path(percentEncoded: false), input])
        return [url]
    }
}

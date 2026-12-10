import Foundation
import UniformTypeIdentifiers

enum FormatCategory: String, CaseIterable, Identifiable, Sendable {
    case image, vector, pdf, document, spreadsheet, presentation, hwp, text, ebook, video, audio, subtitle
    case archive, cad, font, data, model3D, geo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: return "Immagini e Live Photo"
        case .vector: return "Vettoriali e Canvas"
        case .pdf: return "PDF"
        case .document: return "Documenti"
        case .spreadsheet: return "Fogli di calcolo"
        case .presentation: return "Presentazioni"
        case .hwp: return "HWP"
        case .text: return "Testo, codice e markup"
        case .ebook: return "E-book"
        case .video: return "Video"
        case .audio: return "Audio e moduli tracker"
        case .subtitle: return "Sottotitoli"
        case .archive: return "Archivi e pacchetti"
        case .cad: return "CAD, PCB e G-code"
        case .font: return "Font"
        case .data: return "Dati strutturati"
        case .model3D: return "Modelli 3D"
        case .geo: return "Dati geospaziali"
        }
    }

    var symbol: String {
        switch self {
        case .image: return "photo"
        case .vector: return "pencil.and.outline"
        case .pdf: return "doc.richtext"
        case .document: return "doc.text"
        case .spreadsheet: return "tablecells"
        case .presentation: return "rectangle.on.rectangle.angled"
        case .hwp: return "character.book.closed"
        case .text: return "chevron.left.forwardslash.chevron.right"
        case .ebook: return "book"
        case .video: return "film"
        case .audio: return "waveform"
        case .subtitle: return "captions.bubble"
        case .archive: return "archivebox"
        case .cad: return "ruler"
        case .font: return "textformat"
        case .data: return "curlybraces"
        case .model3D: return "cube"
        case .geo: return "map"
        }
    }
}

/// One entry of the format matrix: extensions, MIME type and (where the system knows it) UTType.
struct FileFormat: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let category: FormatCategory
    let extensions: [String]
    let mimeType: String

    var preferredExtension: String { extensions.first ?? id }
    var utType: UTType? { UTType(filenameExtension: preferredExtension) }
    var label: String { name == id.uppercased() ? name : "\(name)" }
}

/// Complete MIME/UTType table for the converter.
enum FormatCatalog {
    private static func f(_ id: String, _ name: String, _ category: FormatCategory, _ exts: [String]? = nil, _ mime: String) -> FileFormat {
        FileFormat(id: id, name: name, category: category, extensions: exts ?? [id], mimeType: mime)
    }

    static let all: [FileFormat] = [
        // 1. Images & Live / Motion photos
        f("jpg", "JPEG", .image, ["jpg", "jpeg", "jpe", "jfif"], "image/jpeg"),
        f("png", "PNG", .image, nil, "image/png"),
        f("webp", "WebP", .image, nil, "image/webp"),
        f("avif", "AVIF", .image, nil, "image/avif"),
        f("tiff", "TIFF", .image, ["tiff", "tif"], "image/tiff"),
        f("bmp", "BMP", .image, ["bmp", "dib"], "image/bmp"),
        f("gif", "GIF", .image, nil, "image/gif"),
        f("apng", "APNG", .image, nil, "image/apng"),
        f("ico", "ICO", .image, nil, "image/vnd.microsoft.icon"),
        f("icns", "ICNS", .image, nil, "image/icns"),
        f("jxl", "JPEG XL", .image, nil, "image/jxl"),
        f("jp2", "JPEG 2000", .image, ["jp2", "j2k", "jpf", "jpx"], "image/jp2"),
        f("psd", "Photoshop", .image, ["psd", "psb"], "image/vnd.adobe.photoshop"),
        f("tga", "TGA", .image, ["tga", "icb", "vda", "vst"], "image/x-tga"),
        f("ppm", "PPM/PNM", .image, ["ppm", "pgm", "pbm", "pnm"], "image/x-portable-anymap"),
        f("heic", "HEIC", .image, ["heic", "heif", "hif"], "image/heic"),
        f("qoi", "QOI", .image, nil, "image/qoi"),
        f("dds", "DirectDraw Surface", .image, nil, "image/vnd-ms.dds"),
        f("pcx", "PCX", .image, nil, "image/x-pcx"),
        f("mng", "MNG", .image, nil, "video/x-mng"),
        f("cur", "Cursore Windows", .image, nil, "image/x-win-bitmap"),
        f("ani", "Cursore animato", .image, nil, "application/x-navi-animation"),
        f("raw", "Camera RAW", .image, ["dng", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "orf", "rw2", "raf", "pef", "srw", "x3f", "3fr", "iiq", "erf", "mos", "raw"], "image/x-raw"),
        f("dcm", "DICOM", .image, ["dcm", "dicom"], "application/dicom"),
        f("exr", "OpenEXR", .image, nil, "image/x-exr"),
        f("hdr", "Radiance HDR", .image, ["hdr", "rgbe"], "image/vnd.radiance"),
        f("fits", "FITS", .image, ["fits", "fit", "fts"], "image/fits"),
        f("jxr", "JPEG XR", .image, ["jxr", "wdp", "hdp"], "image/jxr"),
        f("livp", "Live Photo (LIVP)", .image, nil, "application/x-livp"),
        f("livephoto", "Live Photo (HEIC + MOV)", .image, ["heic"], "image/heic"),
        f("motionphoto", "Motion Photo", .image, ["jpg"], "image/jpeg"),
        f("insp", "Insta360", .image, nil, "image/jpeg"),
        f("exe", "Eseguibile Windows (icone)", .image, ["exe", "dll", "ocx", "cpl", "scr"], "application/vnd.microsoft.portable-executable"),
        f("vtf", "Valve Texture", .image, nil, "image/x-vtf"),
        f("xcf", "GIMP XCF", .image, nil, "image/x-xcf"),
        f("pdn", "Paint.NET", .image, nil, "image/x-paintnet"),

        // 2. Vector & canvas
        f("svg", "SVG", .vector, nil, "image/svg+xml"),
        f("svgz", "SVGZ", .vector, nil, "image/svg+xml-compressed"),
        f("svg-embed", "SVG (raster incorporato)", .vector, ["svg"], "image/svg+xml"),
        f("emf", "EMF", .vector, nil, "image/emf"),
        f("wmf", "WMF", .vector, nil, "image/wmf"),
        f("ai", "Adobe Illustrator", .vector, nil, "application/illustrator"),
        f("eps", "EPS", .vector, ["eps", "epsf"], "application/postscript"),
        f("ps", "PostScript", .vector, nil, "application/postscript"),
        f("cdr", "CorelDRAW", .vector, nil, "application/vnd.corel-draw"),
        f("vsd", "Visio", .vector, ["vsd", "vsdx"], "application/vnd.visio"),
        f("cgm", "CGM", .vector, nil, "image/cgm"),
        f("odg", "OpenDocument Drawing", .vector, nil, "application/vnd.oasis.opendocument.graphics"),
        f("fodg", "Flat ODG", .vector, nil, "application/vnd.oasis.opendocument.graphics-flat-xml"),
        f("canvas", "Obsidian Canvas", .vector, nil, "application/json"),

        // 3. PDF
        f("pdf", "PDF", .pdf, nil, "application/pdf"),
        f("pdfa", "PDF/A", .pdf, ["pdf"], "application/pdf"),
        f("cbz", "Comic Book ZIP", .pdf, nil, "application/vnd.comicbook+zip"),

        // 4. Documents
        f("docx", "Word", .document, ["docx", "docm", "dotx"], "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        f("doc", "Word 97-2003", .document, ["doc", "dot"], "application/msword"),
        f("odt", "OpenDocument Text", .document, ["odt", "ott"], "application/vnd.oasis.opendocument.text"),
        f("fodt", "Flat ODT", .document, nil, "application/vnd.oasis.opendocument.text-flat-xml"),
        f("rtf", "RTF", .document, ["rtf", "rtfd"], "application/rtf"),
        f("eml", "E-mail (EML)", .document, nil, "message/rfc822"),
        f("msg", "Outlook MSG", .document, nil, "application/vnd.ms-outlook"),
        f("ofd", "OFD", .document, nil, "application/ofd"),
        f("wps", "WPS Writer", .document, nil, "application/vnd.ms-works"),
        f("wpd", "WordPerfect", .document, nil, "application/vnd.wordperfect"),
        f("pages", "Apple Pages", .document, nil, "application/vnd.apple.pages"),
        f("cwk", "ClarisWorks/AppleWorks", .document, nil, "application/x-appleworks"),
        f("mw", "MacWrite", .document, ["mw", "mcw"], "application/x-macwrite"),
        f("602", "T602", .document, nil, "application/x-t602"),
        f("html", "HTML", .document, ["html", "htm", "xhtml"], "text/html"),
        f("webarchive", "Web Archive", .document, nil, "application/x-webarchive"),

        // 5. Spreadsheets
        f("xlsx", "Excel", .spreadsheet, ["xlsx", "xlsm", "xltx"], "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        f("xls", "Excel 97-2003", .spreadsheet, nil, "application/vnd.ms-excel"),
        f("xlt", "Modello Excel 97-2003", .spreadsheet, nil, "application/vnd.ms-excel"),
        f("ods", "OpenDocument Spreadsheet", .spreadsheet, nil, "application/vnd.oasis.opendocument.spreadsheet"),
        f("ots", "Modello ODS", .spreadsheet, nil, "application/vnd.oasis.opendocument.spreadsheet-template"),
        f("fods", "Flat ODS", .spreadsheet, nil, "application/vnd.oasis.opendocument.spreadsheet-flat-xml"),
        f("csv", "CSV", .spreadsheet, nil, "text/csv"),
        f("tsv", "TSV", .spreadsheet, ["tsv", "tab"], "text/tab-separated-values"),
        f("numbers", "Apple Numbers", .spreadsheet, nil, "application/vnd.apple.numbers"),
        f("et", "WPS Spreadsheet", .spreadsheet, nil, "application/vnd.ms-excel"),

        // 6. Presentations
        f("pptx", "PowerPoint", .presentation, ["pptx", "pptm", "potx", "potm", "ppsx"], "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
        f("ppt", "PowerPoint 97-2003", .presentation, nil, "application/vnd.ms-powerpoint"),
        f("odp", "OpenDocument Presentation", .presentation, nil, "application/vnd.oasis.opendocument.presentation"),
        f("otp", "Modello ODP", .presentation, nil, "application/vnd.oasis.opendocument.presentation-template"),
        f("fodp", "Flat ODP", .presentation, nil, "application/vnd.oasis.opendocument.presentation-flat-xml"),
        f("key", "Apple Keynote", .presentation, nil, "application/vnd.apple.keynote"),

        // 7. HWP
        f("hwp", "Hangul HWP", .hwp, nil, "application/x-hwp"),
        f("hwpx", "Hangul HWPX", .hwp, nil, "application/hwp+zip"),

        // 8. Text, code & markup
        f("txt", "Testo UTF-8", .text, ["txt", "text", "log"], "text/plain"),
        f("source", "Codice sorgente", .text, ["py", "pac", "bat", "cmd", "command", "sh", "ino", "pde", "js", "swift", "c", "h", "cpp", "java", "rb", "go", "rs", "ps1"], "text/plain"),
        f("md", "Markdown", .text, ["md", "markdown", "mdown"], "text/markdown"),
        f("mhtml", "MHTML", .text, ["mhtml", "mht"], "multipart/related"),
        f("rst", "reStructuredText", .text, nil, "text/x-rst"),
        f("tex", "LaTeX", .text, ["tex", "latex"], "application/x-tex"),
        f("org", "Org mode", .text, nil, "text/org"),
        f("adoc", "AsciiDoc", .text, ["adoc", "asciidoc", "asc"], "text/asciidoc"),
        f("typ", "Typst", .text, nil, "text/typst"),
        f("wiki", "MediaWiki", .text, ["wiki", "mediawiki"], "text/x-wiki"),
        f("dbk", "DocBook", .text, ["dbk", "docbook"], "application/docbook+xml"),
        f("ipynb", "Jupyter Notebook", .text, nil, "application/x-ipynb+json"),
        f("textile", "Textile", .text, nil, "text/textile"),
        f("man", "man page", .text, ["man", "1", "2", "3", "4", "5", "6", "7", "8"], "text/troff"),
        f("opml", "OPML", .text, nil, "text/x-opml"),

        // 9. E-books
        f("epub", "EPUB", .ebook, nil, "application/epub+zip"),
        f("kepub", "Kobo KEPUB", .ebook, ["kepub"], "application/kepub+zip"),
        f("mobi", "Mobipocket", .ebook, ["mobi", "prc"], "application/x-mobipocket-ebook"),
        f("azw3", "Kindle AZW3", .ebook, ["azw3", "azw", "azw4"], "application/vnd.amazon.ebook"),
        f("fb2", "FictionBook", .ebook, nil, "application/x-fictionbook+xml"),
        f("cbr", "Comic Book RAR", .ebook, nil, "application/vnd.comicbook-rar"),
        f("cb7", "Comic Book 7z", .ebook, nil, "application/x-cb7"),
        f("htmlz", "HTMLZ", .ebook, nil, "application/x-htmlz"),
        f("txtz", "TXTZ", .ebook, nil, "application/x-txtz"),
        f("lit", "Microsoft LIT", .ebook, nil, "application/x-ms-reader"),
        f("lrf", "Sony LRF", .ebook, nil, "application/x-sony-bbeb"),
        f("chm", "CHM", .ebook, nil, "application/vnd.ms-htmlhelp"),
        f("pdb", "Palm PDB", .ebook, nil, "application/vnd.palm"),

        // 10. Video
        f("mp4", "MP4 (H.264)", .video, ["mp4", "m4v"], "video/mp4"),
        f("mp4-hevc", "MP4 (HEVC)", .video, ["mp4"], "video/mp4"),
        f("mp4-av1", "MP4 (AV1)", .video, ["mp4"], "video/mp4"),
        f("mov", "QuickTime", .video, nil, "video/quicktime"),
        f("mkv", "Matroska", .video, nil, "video/x-matroska"),
        f("webm", "WebM", .video, nil, "video/webm"),
        f("avi", "AVI", .video, nil, "video/x-msvideo"),
        f("wmv", "WMV", .video, ["wmv", "asf"], "video/x-ms-wmv"),
        f("flv", "FLV", .video, nil, "video/x-flv"),
        f("mpeg", "MPEG", .video, ["mpeg", "mpg", "m1v", "m2v"], "video/mpeg"),
        f("dat", "Video CD (DAT)", .video, nil, "video/mpeg"),
        f("ts", "MPEG-TS", .video, ["ts", "mts"], "video/mp2t"),
        f("m2ts", "M2TS", .video, nil, "video/mp2t"),
        f("3gp", "3GP", .video, ["3gp", "3g2"], "video/3gpp"),
        f("ogv", "Ogg Video", .video, nil, "video/ogg"),
        f("vob", "DVD VOB", .video, nil, "video/dvd"),
        f("nov", "Wisenet WAVE / Nx Witness", .video, nil, "video/x-nov"),
        f("gif-anim", "GIF animata", .video, ["gif"], "image/gif"),
        f("apng-anim", "APNG animata", .video, ["png"], "image/apng"),
        f("webp-anim", "WebP animata", .video, ["webp"], "image/webp"),

        // 11. Audio
        f("mp3", "MP3", .audio, nil, "audio/mpeg"),
        f("m4a", "M4A (AAC)", .audio, ["m4a"], "audio/mp4"),
        f("alac", "M4A (Apple Lossless)", .audio, ["m4a"], "audio/mp4"),
        f("m4r", "Suoneria iPhone", .audio, nil, "audio/x-m4r"),
        f("aac", "AAC (ADTS)", .audio, nil, "audio/aac"),
        f("wav", "WAV", .audio, nil, "audio/wav"),
        f("w64", "Sony Wave64", .audio, nil, "audio/x-w64"),
        f("flac", "FLAC", .audio, nil, "audio/flac"),
        f("ogg", "Ogg Vorbis", .audio, ["ogg", "oga"], "audio/ogg"),
        f("opus", "Opus", .audio, nil, "audio/opus"),
        f("wma", "WMA", .audio, nil, "audio/x-ms-wma"),
        f("aiff", "AIFF", .audio, ["aiff", "aif", "aifc"], "audio/aiff"),
        f("caf", "Core Audio", .audio, nil, "audio/x-caf"),
        f("amr", "AMR", .audio, nil, "audio/amr"),
        f("ape", "Monkey's Audio", .audio, nil, "audio/ape"),
        f("wv", "WavPack", .audio, nil, "audio/wavpack"),
        f("tta", "True Audio", .audio, nil, "audio/tta"),
        f("dsd", "DSD", .audio, ["dsf", "dff"], "audio/dsd"),
        f("dts", "DTS", .audio, nil, "audio/vnd.dts"),
        f("ac3", "Dolby AC-3", .audio, nil, "audio/ac3"),
        f("eac3", "Dolby E-AC-3", .audio, ["eac3", "ec3"], "audio/eac3"),
        f("tracker", "Modulo tracker", .audio, ["xm", "it", "s3m", "mod"], "audio/x-mod"),

        // 12. Subtitles
        f("srt", "SubRip", .subtitle, nil, "application/x-subrip"),
        f("ass", "ASS/SSA", .subtitle, ["ass", "ssa"], "text/x-ssa"),
        f("vtt", "WebVTT", .subtitle, nil, "text/vtt"),
        f("smi", "SAMI", .subtitle, ["smi", "sami"], "application/smil"),
        f("lrc", "LRC", .subtitle, nil, "text/x-lrc"),
        f("krc", "KRC (Kugou)", .subtitle, nil, "application/x-krc"),
        f("ttml", "TTML", .subtitle, ["ttml", "dfxp"], "application/ttml+xml"),
        f("sub", "MicroDVD", .subtitle, nil, "text/x-microdvd"),
        f("scc", "Scenarist SCC", .subtitle, nil, "text/x-scc"),

        // 13. Archives & packages
        f("zip", "ZIP", .archive, ["zip", "wbpz", "jar", "war", "nupkg", "apk", "apks", "xapk", "apkm", "aab", "zxp", "ipa", "xpi", "crx"], "application/zip"),
        f("7z", "7-Zip", .archive, nil, "application/x-7z-compressed"),
        f("rar", "RAR", .archive, nil, "application/vnd.rar"),
        f("tar", "TAR", .archive, nil, "application/x-tar"),
        f("tar.gz", "TAR.GZ", .archive, ["tar.gz", "tgz"], "application/gzip"),
        f("tar.bz2", "TAR.BZ2", .archive, ["tar.bz2", "tbz2"], "application/x-bzip2"),
        f("tar.xz", "TAR.XZ", .archive, ["tar.xz", "txz"], "application/x-xz"),
        f("gz", "GZip", .archive, nil, "application/gzip"),
        f("iso", "ISO (Joliet)", .archive, nil, "application/x-iso9660-image"),
        f("iso-udf", "ISO (UDF 2.01)", .archive, ["iso"], "application/x-iso9660-image"),
        f("cab", "Cabinet", .archive, nil, "application/vnd.ms-cab-compressed"),
        f("dmg", "Immagine disco", .archive, nil, "application/x-apple-diskimage"),
        f("alz", "ALZip", .archive, nil, "application/x-alz"),
        f("egg", "EGG", .archive, nil, "application/x-egg"),
        f("gma", "Garry's Mod", .archive, nil, "application/x-gma"),
        f("vpk", "Valve VPK", .archive, nil, "application/x-vpk"),
        f("bsp", "Mappa Source (BSP)", .archive, nil, "application/x-bsp"),
        f("folder", "Cartella estratta", .archive, [""], "inode/directory"),

        // 14. CAD, PCB & G-code
        f("dwg", "AutoCAD DWG", .cad, nil, "image/vnd.dwg"),
        f("dxf", "DXF", .cad, nil, "image/vnd.dxf"),
        f("gerber", "Gerber PCB", .cad, ["gbr", "gtl", "gbl", "gto", "gbo", "gts", "gbs", "gko", "ger"], "application/vnd.gerber"),
        f("gcode", "G-code", .cad, ["gcode", "gco", "ngc", "nc"], "text/x-gcode"),
        f("gcode-iso", "Anteprima isometrica (PNG)", .cad, ["png"], "image/png"),

        // 15. Fonts
        f("ttf", "TrueType", .font, nil, "font/ttf"),
        f("otf", "OpenType", .font, nil, "font/otf"),
        f("woff", "WOFF", .font, nil, "font/woff"),
        f("woff2", "WOFF2", .font, nil, "font/woff2"),
        f("eot", "Embedded OpenType", .font, nil, "application/vnd.ms-fontobject"),
        f("fon", "Font bitmap Windows", .font, ["fon", "fnt"], "application/x-font-fon"),

        // 16. Structured data
        f("json", "JSON", .data, nil, "application/json"),
        f("jsonl", "JSON Lines", .data, ["jsonl", "ndjson"], "application/jsonl"),
        f("yaml", "YAML", .data, ["yaml", "yml"], "application/yaml"),
        f("toml", "TOML", .data, nil, "application/toml"),
        f("xml", "XML", .data, nil, "application/xml"),
        f("vcf", "vCard", .data, ["vcf", "vcard"], "text/vcard"),
        f("ics", "iCalendar", .data, ["ics", "ical"], "text/calendar"),

        // 17. 3D models
        f("glb", "glTF binario", .model3D, nil, "model/gltf-binary"),
        f("gltf", "glTF", .model3D, nil, "model/gltf+json"),
        f("stl", "STL", .model3D, nil, "model/stl"),
        f("obj", "Wavefront OBJ", .model3D, nil, "model/obj"),
        f("3mf", "3MF", .model3D, nil, "model/3mf"),
        f("ply", "PLY", .model3D, nil, "model/ply"),
        f("fbx", "FBX", .model3D, nil, "application/octet-stream"),
        f("usdz", "USDZ", .model3D, ["usdz", "usd", "usda", "usdc"], "model/vnd.usdz+zip"),
        f("model-preview", "Anteprima render (PNG)", .model3D, ["png"], "image/png"),

        // 18. Geospatial
        f("shp", "Shapefile", .geo, nil, "application/x-esri-shape"),
        f("geojson", "GeoJSON", .geo, nil, "application/geo+json"),
        f("kml", "KML", .geo, nil, "application/vnd.google-earth.kml+xml"),
        f("kmz", "KMZ", .geo, nil, "application/vnd.google-earth.kmz"),
        f("gpx", "GPX", .geo, nil, "application/gpx+xml"),
        f("geocsv", "CSV con coordinate", .geo, ["csv"], "text/csv"),
        f("fit", "Garmin FIT", .geo, nil, "application/vnd.ant.fit"),
        f("osm", "OpenStreetMap", .geo, nil, "application/vnd.openstreetmap.data+xml"),
    ]

    static let byID: [String: FileFormat] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    static func format(_ id: String) -> FileFormat {
        byID[id] ?? FileFormat(id: id, name: id.uppercased(), category: .data, extensions: [id], mimeType: "application/octet-stream")
    }

    /// Output-only pseudo formats are excluded when detecting inputs.
    private static let outputOnly: Set<String> = ["mp4-hevc", "mp4-av1", "alac", "pdfa", "livephoto", "iso-udf", "gcode-iso",
                                                  "model-preview", "folder", "svg-embed", "gif-anim", "apng-anim", "webp-anim", "motionphoto", "geocsv"]

    /// Detects the input format from the extension, refined by content for ambiguous cases.
    static func detect(_ url: URL) -> FileFormat? {
        let ext = url.normalizedExtension
        if ext == "jpg" || ext == "jpeg", MotionPhoto.containsVideo(url) { return format("motionphoto") }
        return all.first { !outputOnly.contains($0.id) && $0.extensions.contains(ext) }
    }

    static func formats(in category: FormatCategory) -> [FileFormat] { all.filter { $0.category == category } }
}

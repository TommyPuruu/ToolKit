#if DEBUG
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Debug-only end-to-end check of the engines: `ToolKit --selftest <empty folder>`.
/// Generates sample files, runs lossless analysis, conversions, archives and a read-only junk scan.
@MainActor
enum DebugSelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--selftest"), flag + 1 < args.count else { return }
        let folder = URL(filePath: args[flag + 1], directoryHint: .isDirectory)
        let video = args.firstIndex(of: "--video").flatMap { $0 + 1 < args.count ? URL(filePath: args[$0 + 1]) : nil }
        Task {
            await run(in: folder, video: video)
            exit(0)
        }
    }

    private static func log(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func run(in root: URL, video: URL?) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let samples = root.appending(path: "samples", directoryHint: .isDirectory)
        let out = root.appending(path: "out", directoryHint: .isDirectory)
        try? fm.createDirectory(at: samples, withIntermediateDirectories: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)

        // ---- Samples
        let image = makeImage(width: 640, height: 400)
        let png = samples.appending(path: "gradient.png")
        let jpg = samples.appending(path: "photo.jpg")
        let tif = samples.appending(path: "scan.tiff")
        write(image, to: png, type: .png, properties: [:])
        write(image, to: tif, type: .tiff, properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]])
        write(image, to: jpg, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.9])
        injectJPEGComment(jpg)
        let svg = samples.appending(path: "logo.svg")
        try? """
        <?xml version="1.0"?>
        <!-- made by an editor -->
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" width="200" height="120" inkscape:version="1.3">
          <metadata><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/></metadata>
          <rect x="10" y="10" width="180" height="100" rx="16" fill="#0a84ff"/>
          <circle cx="100" cy="60" r="30" fill="#ffffff"/>
        </svg>
        """.write(to: svg, atomically: true, encoding: .utf8)
        let text = NSAttributedString(string: String(repeating: "ToolKit prova documento. ", count: 400),
                                      attributes: [.font: NSFont(name: "HelveticaNeue", size: 12)!])
        let docx = samples.appending(path: "lettera.docx")
        try? NativeDocumentConverter.writeFile(text, to: docx, format: "docx")
        let pdf = samples.appending(path: "relazione.pdf")
        try? PaginatedPDFWriter.write(text, to: pdf)
        let csv = samples.appending(path: "tabella.csv")
        try? "nome,età,città\nAnna,31,Roma\n\"Rossi, Luca\",45,Milano\n".write(to: csv, atomically: true, encoding: .utf8)
        let yaml = samples.appending(path: "config.yaml")
        try? """
        server:
          host: localhost
          port: 8080
          tags: [web, api]
        users:
          - name: anna
            admin: true
          - name: luca
            admin: false
        """.write(to: yaml, atomically: true, encoding: .utf8)
        let srt = samples.appending(path: "film.srt")
        try? "1\n00:00:01,000 --> 00:00:03,500\nCiao mondo\n\n2\n00:00:04,000 --> 00:00:06,000\nSeconda riga\n".write(to: srt, atomically: true, encoding: .utf8)
        let cp949 = samples.appending(path: "korean.smi")
        let korean = "<SAMI><BODY><SYNC Start=1000><P Class=KRCC>안녕하세요\n<SYNC Start=3000><P Class=KRCC>&nbsp;\n</BODY></SAMI>"
        let cp949Encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        try? korean.data(using: cp949Encoding)?.write(to: cp949)
        let obj = samples.appending(path: "cubo.obj")
        try? cubeOBJ.write(to: obj, atomically: true, encoding: .utf8)
        let gcode = samples.appending(path: "pezzo.gcode")
        try? "G21\nG90\nG0 X0 Y0 Z0.2\nG1 X40 Y0 E1\nG1 X40 Y40 E2\nG1 X0 Y40 E3\nG1 X0 Y0 E4\nG0 Z0.4\nG1 X20 Y20 E5\n".write(to: gcode, atomically: true, encoding: .utf8)
        let wav = samples.appending(path: "tono.wav")
        makeWAV(wav)
        let md = samples.appending(path: "note.md")
        try? "# Titolo\n\nTesto **grassetto** e *corsivo*.\n\n- uno\n- due\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".write(to: md, atomically: true, encoding: .utf8)
        var mp4: URL?
        if let video {
            let clip = samples.appending(path: "clip.mov")
            if let session = AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPreset1280x720) {
                session.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 3, preferredTimescale: 600))
                do { try await session.export(to: clip, as: .mov); mp4 = clip } catch { log("SAMPLE video FAILED \(error.localizedDescription)") }
            }
        }

        // ---- Module 2: lossless
        log("== Modulo 2: alleggerimento lossless")
        let candidates = [png, jpg, tif, svg, pdf, docx, wav] + (mp4.map { [$0] } ?? [])
        for outcome in await InPlaceOptimizerEngine.shared.analyze(candidates, options: OptimizationOptions()) {
            switch outcome {
            case .optimized(let c): log("OK   \(c.original.lastPathComponent): \(c.originalBytes) → \(c.optimizedBytes) (\(c.strategy): \(c.note))")
            case .noGain(let u, let why): log("=    \(u.lastPathComponent): \(why)")
            case .unsupported(let u, let why): log("--   \(u.lastPathComponent): \(why)")
            case .failed(let u, let why): log("FAIL \(u.lastPathComponent): \(why)")
            }
        }

        // ---- Module 3: conversions
        log("== Modulo 3: conversioni")
        let plan: [(URL, [String])] = [
            (png, ["jpg", "heic", "tiff", "gif", "bmp", "ico", "icns", "pdf", "svg-embed", "jp2"]),
            (jpg, ["png", "heic"]),
            (svg, ["pdf", "png", "svgz"]),
            (pdf, ["txt", "docx", "png", "cbz", "pptx", "epub", "xlsx"]),
            (docx, ["pdf", "odt", "rtf", "html", "md", "epub", "txt"]),
            (md, ["html", "pdf", "docx", "epub"]),
            (csv, ["xlsx", "json", "ods", "md", "yaml"]),
            (yaml, ["json", "toml", "xml", "csv"]),
            (srt, ["vtt", "ass", "smi", "lrc", "ttml", "sub", "krc"]),
            (cp949, ["srt"]),
            (obj, ["stl", "ply", "glb", "gltf", "3mf", "usdz", "model-preview"]),
            (gcode, ["png", "gcode-iso", "svg"]),
            (wav, ["m4a", "alac", "flac", "aiff", "caf", "m4r", "mp3", "opus", "wv", "ac3"]),
        ] + (mp4.map { [($0, ["mp4", "mp4-hevc", "gif-anim", "m4a", "livephoto", "motionphoto", "mkv", "avi"])] } ?? [])
        var produced: [URL: URL] = [:]
        for (input, outputs) in plan {
            guard let format = FormatCatalog.detect(input) else { log("FAIL detect \(input.lastPathComponent)"); continue }
            let routes = ConversionRegistry.shared.routes(for: format)
            log("\(input.lastPathComponent) [\(format.id)]: \(routes.count) uscite (\(routes.filter(\.isAvailable).count) disponibili)")
            for outputID in outputs {
                guard let route = routes.first(where: { $0.output.id == outputID }) else { log("  FAIL nessuna route → \(outputID)"); continue }
                let job = ConversionJob(input: input, inputFormat: format, output: route.output, destinationFolder: out, options: ConversionOptions())
                do {
                    let urls = try await ConversionRegistry.shared.convert(job, route: route)
                    let sizes = urls.map { "\($0.lastPathComponent) \($0.isDirectoryURL ? DirectorySizer.allocatedSize(of: $0) : $0.logicalFileSize)B" }
                    log("  OK   → \(outputID) via \(route.engineName): \(sizes.joined(separator: ", "))")
                    if let first = urls.first { produced[first] = input }
                } catch {
                    log("  FAIL → \(outputID) via \(route.engineName): \(error.localizedDescription)")
                }
            }
        }

        // Round trips that prove readers work on our own writers.
        log("== Round-trip")
        for file in produced.keys.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let ext = file.pathExtension.lowercased()
            guard ["xlsx", "json", "toml", "xml", "vtt", "ass", "krc", "glb", "3mf", "epub", "ods", "pptx", "docx"].contains(ext) else { continue }
            switch ext {
            case "xlsx":
                let sheets = (try? XLSXReader.read(file)) ?? []
                log("xlsx \(file.lastPathComponent): \(sheets.first?.rows.count ?? -1) righe, prima: \(sheets.first?.rows.first ?? [])")
            case "json", "toml", "xml":
                let value = try? StructuredDataConverter.read(file, format: ext)
                log("\(ext) rilettura: \(value.map { (try? JSONCodec.encode($0, pretty: false))?.prefix(140) ?? "" } ?? "FAIL")")
            case "vtt", "ass", "krc":
                let cues = (try? SubtitleConverter.read(file, format: ext, fps: 23.976)) ?? []
                log("\(ext) rilettura: \(cues.count) cue, prima: \(cues.first.map { "\($0.start)-\($0.end) \($0.text)" } ?? "FAIL")")
            case "glb", "3mf":
                let mesh = try? Model3DConverter.load(file, format: ext)
                log("\(ext) rilettura: \(mesh?.positions.count ?? -1) vertici, \((mesh?.indices.count ?? 0) / 3) triangoli")
            default:
                if let zip = try? ZipReader(url: file) {
                    let ok = zip.entries.allSatisfy { (try? zip.extract($0)) != nil }
                    log("\(ext) zip: \(zip.entries.count) voci, CRC \(ok ? "OK" : "FAIL"), prima voce \(zip.entries.first?.name ?? "")")
                }
            }
        }
        if let srtFromKorean = produced.first(where: { $0.value == cp949 })?.key {
            log("CP949 → UTF-8: \((try? String(contentsOf: srtFromKorean, encoding: .utf8))?.replacingOccurrences(of: "\n", with: " | ") ?? "FAIL")")
        }

        // ---- Archives
        log("== Archivi")
        for format in ArchiveFormat.allCases {
            let dest = out.appending(path: "pacchetto.\(format.fileExtension)")
            do {
                let url = try await ArchiveEngine.create([samples], format: format, destination: FileSystemPaths.uniqueURL(for: dest))
                let extracted = out.appending(path: "estratto-\(format.rawValue)", directoryHint: .isDirectory)
                try await ArchiveEngine.extract(url, to: extracted)
                let count = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: nil)?.allObjects.count ?? 0
                log("OK   \(format.title): \(url.logicalFileSize)B, estratti \(count) elementi")
            } catch {
                log("FAIL \(format.title): \(error.localizedDescription)")
            }
        }

        // ---- PDF tools
        log("== Strumenti PDF")
        do {
            let merged = out.appending(path: "unito.pdf")
            try PDFToolkit.merge(PDFToolkit.pages(of: pdf) + PDFToolkit.pages(of: png) + PDFToolkit.pages(of: pdf), to: merged)
            log("OK   merge: \(PDFDocument(url: merged)?.pageCount ?? -1) pagine")
            let parts = try PDFToolkit.split(merged, mode: .ranges("1-2, 3, 4-"), into: out)
            log("OK   split ranges: \(parts.map { "\($0.lastPathComponent)=\(PDFDocument(url: $0)?.pageCount ?? -1)" }.joined(separator: ", "))")
            let equal = try PDFToolkit.split(merged, mode: .equalParts(2), into: out)
            log("OK   split 2 parti: \(equal.map { PDFDocument(url: $0)?.pageCount ?? -1 })")
            let compressed = out.appending(path: "compresso.pdf")
            try await PDFToolkit.compress(merged, level: .light, to: compressed)
            log("OK   compress: \(merged.logicalFileSize) → \(compressed.logicalFileSize)")
        } catch { log("FAIL PDF: \(error.localizedDescription)") }

        // ---- Guard
        log("== FileSystemGuard")
        let probes: [(String, GuardContext)] = [
            ("/System/Library/Caches/x", .junkCleanup), (NSHomeDirectory() + "/Library/Keychains/login.keychain-db", .junkCleanup),
            (NSHomeDirectory() + "/Library/Caches/com.example.app", .junkCleanup), (NSHomeDirectory() + "/Library/Caches", .junkCleanup),
            (NSHomeDirectory() + "/Documents/tesi.docx", .junkCleanup), (NSHomeDirectory() + "/Documents/tesi.docx", .userSelection),
            ("/Applications/Safari.app/Contents/Resources/fr.lproj", .bundleMaintenance), ("/usr/bin/true", .userSelection),
            (NSHomeDirectory() + "/Library/Mobile Documents/x", .userSelection),
            ("/private/var/log/system.log.0.gz", .junkCleanup), ("/var/log/install.log.1", .junkCleanup), ("/private/var/db/x", .junkCleanup),
        ]
        for (path, context) in probes {
            log("\(FileSystemGuard.shared.check(URL(filePath: path), for: context) == .allowed ? "ALLOW" : "DENY ") \(context) \(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
        }

        // ---- Junk scan (read-only)
        log("== Scansione junk (sola lettura)")
        let context = await ScanContext.make()
        log("arch \(context.nativeArchitecture), app \(context.installedApps.count), FDA \(context.hasFullDiskAccess), lingue mantenute: \(context.keptLanguageFolders.sorted().prefix(12))")
        let scanners: [any JunkScanner] = [CacheScanner(), LogsScanner(), XcodeCleaner(), PreferencesAuditor(), LocalizationCleaner(),
                                           UniversalBinaryThinner(), MailAttachmentScanner(), UnifiedTrashScanner()]
        for scanner in scanners {
            let start = Date()
            let categories = await scanner.scan(context: context)
            let summary = categories.map { "\($0.title): \($0.items.count) el. \(ByteFormatter.string($0.totalBytes)) (sel. \(ByteFormatter.string($0.selectedBytes)))" }
            log("\(scanner.name) [\(String(format: "%.1f", Date().timeIntervalSince(start)))s]: " + summary.joined(separator: " · "))
        }
        let memory = MemoryPurger.snapshot()
        log("RAM: usata \(ByteFormatter.string(Int64(memory.used))), inattiva \(ByteFormatter.string(Int64(memory.inactive))), pressione \(Int(memory.pressure * 100))%")
        log("Budget: \(ThermalAwareTaskScheduler.currentBudget())")
        await runOperations(samples: samples, out: out)
        log("== FINE")
    }

    // MARK: Destructive paths, on throw-away files only

    static func runOperations(samples: URL, out: URL) async {
        let fm = FileManager.default
        log("== Operazioni su disco (solo file di prova)")
        // 1. Junk removal inside ~/Library/Caches, permanent mode.
        let cacheDir = FileSystemPaths.inHome("Library/Caches/app.toolkit.selftest-junk")
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? Data(count: 200_000).write(to: cacheDir.appending(path: "blob.bin"))
        var plan = ActionPlan(title: "t", summary: "", items: [PlanItem(title: "cache", detail: "", bytes: 200_000,
                                                                          operation: .removeItem(cacheDir, context: .junkCleanup))])
        var report = await FileOperator.execute(ConfirmationGatekeeper.approveForSelfTest(plan, mode: .deletePermanently))
        log("\(cacheDir.fileExists ? "FAIL" : "OK  ") rimozione cache: \(report.summary) \(report.failures)")

        // 2. Guard must block a forbidden item even inside an approved plan.
        plan.items = [PlanItem(title: "keychain", detail: "", bytes: 0,
                               operation: .removeItem(FileSystemPaths.inHome("Library/Keychains/login.keychain-db"), context: .junkCleanup))]
        report = await FileOperator.execute(ConfirmationGatekeeper.approveForSelfTest(plan, mode: .deletePermanently))
        log("\(report.completed == 0 && !report.failures.isEmpty ? "OK  " : "FAIL") guard su piano approvato: \(report.failures.first ?? "")")

        // 3. In-place optimisation commit (original goes to Trash, dates preserved).
        let work = FileSystemPaths.inHome(".toolkit-selftest")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        let target = work.appending(path: "ToolKit-selftest-\(UUID().uuidString.prefix(6)).png")
        try? fm.copyItem(at: samples.appending(path: "gradient.png"), to: target)
        let oldDate = Date(timeIntervalSince1970: 1_600_000_000)
        try? fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: target.path(percentEncoded: false))
        if case .optimized(let candidate) = await InPlaceOptimizerEngine.shared.analyze(target, options: OptimizationOptions()) {
            let approved = ConfirmationGatekeeper.approveForSelfTest(InPlaceOptimizerEngine.shared.plan(for: [candidate]), mode: .moveToTrash)
            report = await FileOperator.execute(approved)
            let fresh = URL(filePath: target.path(percentEncoded: false))   // URL caches resource values
            let date = (try? fm.attributesOfItem(atPath: target.path(percentEncoded: false))[.modificationDate] as? Date) ?? nil
            let verified = (try? PixelComparator.assertIdentical(samples.appending(path: "gradient.png"), target)) != nil
            log("\(report.failures.isEmpty && fresh.logicalFileSize == candidate.optimizedBytes && date == oldDate && verified ? "OK  " : "FAIL") sostituzione ottimizzata: \(report.summary), data conservata \(date == oldDate), pixel identici \(verified)")
        } else { log("FAIL analisi ottimizzazione") }

        // 4. Large & old files on a private folder.
        let big = work.appending(path: "grande.mov")
        try? Data(count: 60_000_000).write(to: big)
        let found = await LargeFilesIndexer.index(roots: [work])
        log("\(found.contains { $0.url.lastPathComponent == "grande.mov" } ? "OK  " : "FAIL") indice file grandi: \(found.count) file")
        report = await FileOperator.execute(ConfirmationGatekeeper.approveForSelfTest(
            ActionPlan(title: "t", summary: "", items: found.map { PlanItem(title: $0.url.lastPathComponent, detail: "", bytes: $0.bytes,
                                                                             operation: .removeItem($0.url, context: .userSelection)) }), mode: .deletePermanently))
        log("\(big.fileExists ? "FAIL" : "OK  ") eliminazione file selezionato: \(report.summary)")

        // 5. Media optimisation scanner on the sample folder.
        var media = MediaOptimizationScanner()
        media.roots = [samples]
        media.minimumSize = 1
        let mediaItems = await media.scan(context: ScanContext.make()).flatMap(\.items)
        log("\(mediaItems.isEmpty ? "FAIL" : "OK  ") scansione media ottimizzabili: \(mediaItems.count) file, \(ByteFormatter.string(mediaItems.reduce(0) { $0 + $1.bytes })) recuperabili")

        // 6. Universal binary thinning + ad-hoc signature on a COPY of a real fat binary.
        if let fat = ScanContext.enumerateApps().compactMap(\.executable).first(where: { (UniversalBinaryThinner.fatSlices(of: $0)?.count ?? 0) > 1 }) {
            let copy = work.appending(path: "fat-copy")
            try? fm.copyItem(at: fat, to: copy)
            let before = copy.logicalFileSize
            do {
                try await UniversalBinaryThinner.thin(copy, keeping: ScanContext.machineArchitecture())
                let archs = try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/lipo"), arguments: ["-archs", copy.path(percentEncoded: false)]).stdoutString
                log("OK   thinning di una copia di \(fat.lastPathComponent): \(before) → \(copy.logicalFileSize) byte, architetture: \(archs.trimmingCharacters(in: .whitespacesAndNewlines))")
                try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", copy.path(percentEncoded: false)])
                try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/codesign"), arguments: ["--verify", copy.path(percentEncoded: false)])
                log("OK   firma ad-hoc della copia verificata")
            } catch { log("FAIL thinning: \(error.localizedDescription)") }
            log("     firma originale: \(CodeSignInspector.inspect(fat.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()).summary)")
        }

        // 7. Running apps / memory / responsiveness probe.
        let apps = await MemoryPurger.userApps()
        log("\(apps.isEmpty ? "FAIL" : "OK  ") app in esecuzione: \(apps.count), la più pesante \(apps.first.map { "\($0.name) \(ByteFormatter.memory($0.memoryFootprint))" } ?? "-")")

        // 8. Graceful quit of a harmless app launched for the test (Chess).
        if let chess = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Chess"),
           let app = try? await NSWorkspace.shared.openApplication(at: chess, configuration: { let c = NSWorkspace.OpenConfiguration(); c.activates = false; return c }()) {
            try? await Task.sleep(for: .seconds(2))
            report = await FileOperator.execute(ConfirmationGatekeeper.approveForSelfTest(
                ActionPlan(title: "t", summary: "", items: [PlanItem(title: "Chess", detail: "", bytes: 0,
                                                                     operation: .terminateApp(pid: app.processIdentifier, name: "Chess", force: false))]), mode: .moveToTrash))
            try? await Task.sleep(for: .seconds(2))
            log("\(app.isTerminated ? "OK  " : "FAIL") chiusura controllata di Chess: \(report.summary)")
        }

        // 9. Lossless engine on every remaining strategy input produced earlier.
        let produced = DirectorySizer.children(of: out).filter { ["pptx", "xlsx", "epub", "odt", "ods", "heic", "m4a", "mp4", "flac", "tiff"].contains($0.pathExtension.lowercased()) }
        for outcome in await InPlaceOptimizerEngine.shared.analyze(produced, options: OptimizationOptions()) {
            switch outcome {
            case .optimized(let c): log("OK   ottimizza \(c.original.lastPathComponent): −\(Int(c.savedRatio * 100))%")
            case .noGain(let u, let why), .unsupported(let u, let why): log("=    \(u.lastPathComponent): \(why)")
            case .failed(let u, let why): log("FAIL ottimizza \(u.lastPathComponent): \(why)")
            }
        }
        try? fm.removeItem(at: work)
    }

    // MARK: Sample builders

    static func makeImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1), CGColor(red: 0.75, green: 0.35, blue: 0.95, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: width / 3, y: height / 4, width: width / 3, height: height / 2))
        return ctx.makeImage()!
    }

    static func write(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any]) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    /// Adds a COM segment and an XMP packet after SOI so the JPEG strategy has something to remove.
    static func injectJPEGComment(_ url: URL) {
        guard var data = try? Data(contentsOf: url) else { return }
        func segment(_ marker: UInt8, _ payload: Data) -> Data {
            var s = Data([0xFF, marker])
            let length = payload.count + 2
            s.append(contentsOf: [UInt8(length >> 8), UInt8(length & 0xFF)])
            return s + payload
        }
        let xmp = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(("<x:xmpmeta xmlns:x='adobe:ns:meta/'>" + String(repeating: " ", count: 6000) + "</x:xmpmeta>").utf8)
        data.insert(contentsOf: segment(0xFE, Data(String(repeating: "commento editor ", count: 200).utf8)) + segment(0xE1, xmp), at: 2)
        try? data.write(to: url)
    }

    static func makeWAV(_ url: URL) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200) else { return }
        buffer.frameLength = 88_200
        for c in 0..<2 {
            for i in 0..<88_200 { buffer.floatChannelData![c][i] = Float(sin(Double(i) * 2 * .pi * 440 / 44_100) * 0.4) }
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        if let file = try? AVAudioFile(forWriting: url, settings: settings) { try? file.write(from: buffer); file.close() }
        // Append a JUNK padding chunk as many recorders do.
        if var data = try? Data(contentsOf: url) {
            var junk = Data("JUNK".utf8)
            junk.appendLE(UInt32(4096))
            junk.append(Data(count: 4096))
            data.append(junk)
            let riffSize = UInt32(data.count - 8)
            data.replaceSubrange(4..<8, with: withUnsafeBytes(of: riffSize.littleEndian) { Data($0) })
            try? data.write(to: url)
        }
    }

    static let cubeOBJ = """
    v -1 -1 -1
    v 1 -1 -1
    v 1 1 -1
    v -1 1 -1
    v -1 -1 1
    v 1 -1 1
    v 1 1 1
    v -1 1 1
    f 1 2 3 4
    f 5 8 7 6
    f 1 5 6 2
    f 2 6 7 3
    f 3 7 8 4
    f 5 1 4 8
    """
}
#endif

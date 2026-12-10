import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

/// Renders SVG (and HTML snapshots) with an off-screen WebKit view. A content rule list blocks
/// every remote URL, so rendering never touches the network.
struct WebRenderConverter: ConverterEngineProtocol {
    let id = "native.webkit"
    let displayName = "Rendering vettoriale (nativo, offline)"

    func outputs(for input: FileFormat) -> [String] {
        switch input.id {
        case "svg", "svgz": return ["pdf", "png", "jpg", "tiff", "heic"]
        case "html": return ["png", "jpg"]
        default: return []
        }
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        var source = job.input
        var scratch: URL?
        if job.inputFormat.id == "svgz" {
            let dir = try FileSystemPaths.makeScratchDirectory("svgz")
            scratch = dir
            source = dir.appending(path: job.input.baseName + ".svg")
            try Zlib.inflate(Data(contentsOf: job.input), format: .gzip).write(to: source)
        }
        defer { if let scratch { FileSystemPaths.cleanupScratch(scratch) } }
        let output = job.outputURL()
        // AppKit renders SVG in-process as vectors: no WebKit GPU/content processes are started.
        if job.inputFormat.id != "html", try await Self.renderNatively(source, to: output, job: job) {
            return [output]
        }
        let renderer = await OfflineWebRenderer()
        if job.output.id == "pdf" {
            try await renderer.pdf(of: source).write(to: output)
        } else {
            let image = try await renderer.snapshot(of: source, maxPixelSize: job.options.maxPixelSize)
            let type: UTType = ["png": .png, "jpg": .jpeg, "tiff": .tiff, "heic": .heic][job.output.id] ?? .png
            try NativePDFConverter.encode(image, type: type, quality: job.options.quality).write(to: output)
        }
        return [output]
    }
}

extension WebRenderConverter {
    /// Returns false when AppKit cannot parse the SVG (e.g. CSS or scripting), so WebKit takes over.
    @MainActor
    static func renderNatively(_ svg: URL, to output: URL, job: ConversionJob) throws -> Bool {
        guard let image = NSImage(contentsOf: svg), image.size.width > 0, image.size.height > 0,
              image.representations.contains(where: { String(describing: type(of: $0)).contains("SVG") }) else { return false }
        if job.output.id == "pdf" {
            var box = CGRect(origin: .zero, size: image.size)
            guard let ctx = CGContext(output as CFURL, mediaBox: &box, nil) else { return false }
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: box)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            return true
        }
        let longest = max(image.size.width, image.size.height)
        let scale = Double(job.options.maxPixelSize ?? Int(longest * 2)) / Double(longest)
        let width = max(1, Int(image.size.width * scale)), height = max(1, Int(image.size.height * scale))
        let opaque = job.output.id == "jpg" || job.output.id == "heic"
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { return false }
        if opaque { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = ctx.makeImage() else { return false }
        let type: UTType = ["png": .png, "jpg": .jpeg, "tiff": .tiff, "heic": .heic][job.output.id] ?? .png
        try NativePDFConverter.encode(rendered, type: type, quality: job.options.quality).write(to: output)
        return true
    }
}

@MainActor
final class OfflineWebRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
    }

    private func load(_ url: URL) async throws {
        let rules = """
        [{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://.*"},"action":{"type":"block"}}]
        """
        if let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "toolkit.offline", encodedContentRuleList: rules) {
            webView.configuration.userContentController.add(list)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        // Size the view to the document's intrinsic size (SVG width/height or viewBox).
        let script = """
        (() => { const e = document.documentElement; let w = e.scrollWidth, h = e.scrollHeight;
          if (e.tagName.toLowerCase() === 'svg') { const b = e.getBoundingClientRect(); w = b.width || w; h = b.height || h; }
          return [Math.max(1, Math.ceil(w)), Math.max(1, Math.ceil(h))]; })()
        """
        if let size = try? await webView.evaluateJavaScript(script) as? [Double], size.count == 2 {
            webView.frame = CGRect(x: 0, y: 0, width: min(size[0], 16_384), height: min(size[1], 16_384))
        }
    }

    func pdf(of url: URL) async throws -> Data {
        try await load(url)
        let configuration = WKPDFConfiguration()
        configuration.rect = webView.bounds
        return try await webView.pdf(configuration: configuration)
    }

    func snapshot(of url: URL, maxPixelSize: Int?) async throws -> CGImage {
        try await load(url)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let longest = max(webView.bounds.width, webView.bounds.height)
        // Render vectors at 2x by default for crisp rasters.
        let target = Double(maxPixelSize ?? Int(longest * 2))
        let backing = Double(NSScreen.main?.backingScaleFactor ?? 2)
        configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width) * target / Double(max(longest, 1)) / backing)
        let image = try await webView.takeSnapshot(configuration: configuration)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ConversionError.failed("Snapshot non riuscito")
        }
        return cg
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.finish(nil) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.finish(ConversionError.failed(message)) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.finish(ConversionError.failed(message)) }
    }

    private func finish(_ error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }
}

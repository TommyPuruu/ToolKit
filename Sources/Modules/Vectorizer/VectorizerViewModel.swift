import AppKit
import Observation
import UniformTypeIdentifiers

extension VectorizerOptions.Style {
    var title: String {
        switch self {
        case .logo: return "Logo"
        case .illustration: return "Illustrazione"
        case .photo: return "Foto"
        case .blackAndWhite: return "Bianco e nero"
        }
    }

    var hint: String {
        switch self {
        case .logo: return "Per loghi, icone e scritte: pochi colori pieni e angoli netti."
        case .illustration: return "Per disegni e grafica con più sfumature di colore."
        case .photo: return "Per fotografie: il risultato è in stile poster, a zone di colore pieno."
        case .blackAndWhite: return "Per firme, timbri, schizzi e file da taglio o incisione."
        }
    }
}

@MainActor
@Observable
final class VectorizerViewModel {
    enum Display: String, CaseIterable, Identifiable {
        case compare, vector, outlines
        var id: String { rawValue }
        var title: String {
            switch self {
            case .compare: return "Confronto"
            case .vector: return "Vettoriale"
            case .outlines: return "Contorni"
            }
        }
    }

    private(set) var source: URL?
    private(set) var original: CGImage?
    private(set) var drawing: VectorDrawing?
    private(set) var preview: CGImage?
    private(set) var outlines: CGImage?
    private(set) var isWorking = false
    private(set) var error: String?
    private(set) var saved: URL?
    var display: Display = .compare
    var format: VectorDrawing.Format = .svg

    var options = VectorizerOptions.preset(.logo) {
        didSet { if options != oldValue { refresh(after: .milliseconds(250)) } }
    }

    /// Choosing a style also sets its recommended values.
    var style: VectorizerOptions.Style {
        get { options.style }
        set {
            guard newValue != options.style else { return }
            var preset = VectorizerOptions.preset(newValue)
            preset.removeBackground = options.removeBackground
            options = preset
        }
    }

    private var task: Task<Void, Never>?

    func open(_ url: URL) {
        source = url
        original = nil; drawing = nil; preview = nil; outlines = nil
        refresh(after: .zero)
    }

    func close() {
        task?.cancel()
        source = nil
        original = nil; drawing = nil; preview = nil; outlines = nil
        error = nil; saved = nil; isWorking = false
    }

    /// Restarts the work; a newer request cancels the one in progress.
    private func refresh(after delay: Duration) {
        guard let source else { return }
        task?.cancel()
        saved = nil
        isWorking = true
        let options = options, needsOriginal = original == nil
        task = Task {
            do {
                try await Task.sleep(for: delay)
                if needsOriginal {
                    let image = await Task.detached { Vectorizer.readImage(source, maxPixel: 2400)?.image }.value
                    try Task.checkCancellation()
                    original = image
                }
                let work = Task.detached(priority: ThermalAwareTaskScheduler.currentBudget().priority) {
                    let drawing = try Vectorizer.vectorize(source, options: options)
                    try Task.checkCancellation()
                    return (drawing, drawing.render(maxPixel: 2400), drawing.render(maxPixel: 2400, outlines: true))
                }
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                (drawing, preview, outlines) = result
                error = nil
                isWorking = false
            } catch {
                // A cancelled request has already been replaced by a newer one.
                guard !Task.isCancelled else { return }
                drawing = nil; preview = nil; outlines = nil
                self.error = error.localizedDescription
                isWorking = false
            }
        }
    }

    func save() async {
        guard let drawing, let source else { return }
        let format = format
        let panel = NSSavePanel()
        panel.title = "Salva vettoriale"
        panel.prompt = "Salva"
        panel.nameFieldLabel = "Nome:"
        panel.nameFieldStringValue = source.baseName + "." + format.rawValue
        panel.directoryURL = source.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .data]
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) {
            guard await panel.beginSheetModal(for: window) == .OK else { return }
        } else if panel.runModal() != .OK { return }
        guard let url = panel.url else { return }
        do {
            try await Task.detached { try drawing.data(as: format).write(to: url, options: .atomic) }.value
            saved = url
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

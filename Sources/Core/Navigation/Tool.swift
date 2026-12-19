import Foundation

enum ToolCategory: String, CaseIterable, Identifiable {
    case cleanup, compression, conversion, download, design, system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanup: return "Pulizia"
        case .compression: return "Compressione"
        case .conversion: return "Conversione"
        case .download: return "Download"
        case .design: return "Design"
        case .system: return "Sistema"
        }
    }
}

/// Every tool lives in the detail area of the single main window.
enum Tool: String, CaseIterable, Identifiable, Hashable {
    case overview
    case systemJunk, mailAttachments, trashBins, largeFiles, maintenance, mediaOptimization
    case losslessCompressor, archives
    case converter, vectorizer, pdfTools
    case videoDownloader
    case colorPicker
    case cleaningMode, permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Panoramica"
        case .systemJunk: return "Spazzatura di sistema"
        case .mailAttachments: return "Allegati Mail"
        case .trashBins: return "Cestini"
        case .largeFiles: return "File grandi e vecchi"
        case .maintenance: return "Memoria e processi"
        case .mediaOptimization: return "Media ottimizzabili"
        case .losslessCompressor: return "Alleggerimento in-place"
        case .archives: return "Archivi"
        case .converter: return "Convertitore universale"
        case .vectorizer: return "Da foto a vettoriale"
        case .pdfTools: return "Strumenti PDF"
        case .videoDownloader: return "Scarica video"
        case .colorPicker: return "Colori"
        case .cleaningMode: return "Pulizia"
        case .permissions: return "Privacy e permessi"
        }
    }

    var subtitle: String {
        switch self {
        case .overview: return "Stato del Mac e azioni rapide"
        case .systemJunk: return "Cache, log, lingue, binari universali, Xcode e preferenze"
        case .mailAttachments: return "Copie locali degli allegati di Apple Mail"
        case .trashBins: return "Cestino, dischi esterni, Mail e Foto"
        case .largeFiles: return "Indice dei file più pesanti, senza selezioni automatiche"
        case .maintenance: return "Libera la RAM inattiva e chiudi le app bloccate"
        case .mediaOptimization: return "Foto, video e documenti comprimibili senza perdita"
        case .losslessCompressor: return "File più leggeri nel loro formato originale"
        case .archives: return "Crea ed estrai ZIP, 7Z, TAR, DMG, ISO e altro"
        case .converter: return "Conversione offline tra centinaia di formati"
        case .vectorizer: return "Trasforma foto, loghi e disegni in SVG, PDF o EPS"
        case .pdfTools: return "Unisci, dividi e comprimi PDF"
        case .videoDownloader: return "Video, audio e sottotitoli da YouTube, nella qualità che scegli"
        case .colorPicker: return "Ruota, esagoni, rettangolo e contagocce, con tutti i dati di ogni colore"
        case .cleaningMode: return "Blocca la tastiera mentre pulisci il Mac"
        case .permissions: return "Accesso completo al disco, Gestione app, Accessibilità"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .systemJunk: return "gearshape.2.fill"
        case .mailAttachments: return "paperclip.circle.fill"
        case .trashBins: return "trash.fill"
        case .largeFiles: return "doc.viewfinder.fill"
        case .maintenance: return "memorychip.fill"
        case .mediaOptimization: return "wand.and.sparkles"
        case .losslessCompressor: return "arrow.down.right.and.arrow.up.left.circle.fill"
        case .archives: return "archivebox.fill"
        case .converter: return "arrow.triangle.2.circlepath.circle.fill"
        case .vectorizer: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        case .pdfTools: return "doc.on.doc.fill"
        case .videoDownloader: return "arrow.down.circle.fill"
        case .colorPicker: return "paintpalette.fill"
        case .cleaningMode: return "bubbles.and.sparkles.fill"
        case .permissions: return "hand.raised.fill"
        }
    }

    var category: ToolCategory? {
        switch self {
        case .overview: return nil
        case .systemJunk, .mailAttachments, .trashBins, .largeFiles, .mediaOptimization: return .cleanup
        case .losslessCompressor, .archives: return .compression
        case .converter, .vectorizer, .pdfTools: return .conversion
        case .videoDownloader: return .download
        case .colorPicker: return .design
        case .maintenance, .cleaningMode, .permissions: return .system
        }
    }

    static func tools(in category: ToolCategory) -> [Tool] { allCases.filter { $0.category == category } }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return title.lowercased().contains(q) || subtitle.lowercased().contains(q)
    }
}

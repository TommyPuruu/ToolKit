import Foundation

/// Non-destructive analysis of the user's heavy media/documents through Module 2. The optimized
/// copies stay in a scratch folder; originals are replaced only after explicit confirmation.
struct MediaOptimizationScanner: JunkScanner {
    let name = "Media ottimizzabili"
    var roots: [URL] = ["Desktop", "Documents", "Downloads", "Pictures"].map { FileSystemPaths.inHome($0) }
    var minimumSize: Int64 = 256 * 1024
    var maximumFiles = 250
    var options = OptimizationOptions()

    func scan(context: ScanContext) async -> [JunkCategory] {
        let engine = InPlaceOptimizerEngine.shared
        var candidates: [(URL, Int64)] = []
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isPackageKey],
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if Task.isCancelled { return [] }
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, Int64(values.fileSize ?? 0) >= minimumSize,
                      engine.isSupported(url) else { continue }
                candidates.append((url, Int64(values.fileSize ?? 0)))
            }
        }
        let selected = candidates.sorted { $0.1 > $1.1 }.prefix(maximumFiles).map(\.0)
        let outcomes = await engine.analyze(Array(selected), options: options)
        let items: [JunkItem] = outcomes.compactMap { outcome in
            guard case .optimized(let candidate) = outcome, candidate.savedRatio >= 0.01 else { return nil }
            return JunkItem(url: candidate.original,
                            detail: "\(ByteFormatter.string(candidate.originalBytes)) → \(ByteFormatter.string(candidate.optimizedBytes)) · \(candidate.note)",
                            bytes: candidate.savedBytes, action: .optimize(candidate), risk: .review)
        }.sorted { $0.bytes > $1.bytes }

        return [JunkCategory(id: "media.optimizable", section: .optimizable, title: "Foto, video e documenti",
                             subtitle: "Scrivania, Documenti, Download, Immagini", symbol: "wand.and.sparkles", items: items,
                             note: "Stesso formato, qualità identica (pixel, campioni e pagine verificati). Gli originali vanno nel Cestino solo dopo la tua conferma.")]
    }
}

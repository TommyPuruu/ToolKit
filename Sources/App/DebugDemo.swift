#if DEBUG
import Foundation

/// Made-up values for the screenshots in the README: `ToolKit --demo`. Nothing is read from the Mac
/// and the sample paths do not exist.
@MainActor
enum DebugDemo {
    nonisolated static let isOn = CommandLine.arguments.contains("--demo")

    static let disk: (free: Int64, total: Int64) = (412_000_000_000, 1_000_000_000_000)
    static let memory = MemoryPurger.MemorySnapshot(total: 16_000_000_000, active: 5_000_000_000, wired: 1_720_000_000)
    static let budget = ThermalAwareTaskScheduler.Budget(concurrency: 8, priority: .userInitiated, reason: "alimentato")
    static let cores = "8 prestazioni · 4 efficienza"

    static let categories: [JunkCategory] = {
        func item(_ name: String, _ megabytes: Double, _ detail: String, risk: RiskLevel = .safe) -> JunkItem {
            JunkItem(url: URL(filePath: "/Users/esempio/Library/\(name)"), title: name, detail: detail,
                     bytes: Int64(megabytes * 1_000_000), action: .readOnly, risk: risk)
        }
        return [
            JunkCategory(id: "demo-cache", section: .systemJunk, title: "Cache delle app", subtitle: "Si ricreano da sole quando servono", symbol: "shippingbox",
                         items: [item("Editor foto", 1840, "Anteprime"), item("Browser", 1260, "Pagine visitate"), item("Musica", 640, "Copertine")]),
            JunkCategory(id: "demo-xcode", section: .systemJunk, title: "Xcode", subtitle: "File di build e simulatori non usati", symbol: "hammer",
                         items: [item("App di esempio", 3920, "DerivedData"), item("Simulatore", 2100, "Versione precedente", risk: .review)]),
            JunkCategory(id: "demo-log", section: .systemJunk, title: "Log", subtitle: "Registri di app e sistema", symbol: "doc.text",
                         items: [item("Registri delle app", 310, "Più vecchi di 7 giorni"), item("Segnalazioni", 85, "Diagnostica")]),
            JunkCategory(id: "demo-lingue", section: .systemJunk, title: "Lingue inutilizzate", subtitle: "Traduzioni che non usi", symbol: "globe",
                         items: [item("Editor video", 420, "32 lingue", risk: .review), item("Presentazioni", 190, "28 lingue", risk: .review)]),
        ]
    }()
}
#endif

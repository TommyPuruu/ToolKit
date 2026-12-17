#if DEBUG
import AppKit
import ApplicationServices
import SwiftUI

/// Debug-only check of the keyboard lock: `ToolKit --selftest-cleaning [--cover] [--render <png>]`.
/// Synthetic F19 presses (a key that does nothing on a standard Mac) are posted while the tap is on.
/// `--cover` also shows the full-screen cover for about 2 seconds and checks the safety timer.
@MainActor
enum DebugCleaningTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.contains("--selftest-cleaning") else { return }
        Task { @MainActor in
            var failures = 0
            func check(_ ok: Bool, _ text: String) { if !ok { failures += 1 }; print((ok ? "OK   " : "FAIL ") + text) }
            func spin(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            func pressF19() {
                let source = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    CGEvent(keyboardEventSource: source, virtualKey: 0x50, keyDown: down)?.post(tap: .cgSessionEventTap)
                }
            }

            check(AXIsProcessTrusted(), "Accessibilità concessa")
            let blocker = KeyboardBlocker()
            var swallowed = 0
            blocker.onBlockedKey = { swallowed += 1 }
            check(blocker.start(), "event tap creato")
            for _ in 0..<5 { pressF19() }
            await spin(0.3)
            check(swallowed == 5, "5 pressioni di F19 bloccate: \(swallowed)")
            blocker.stop()
            check(!blocker.isActive, "event tap rimosso")
            pressF19()
            await spin(0.2)
            check(swallowed == 5, "dopo lo stop nessun tasto è più intercettato: \(swallowed)")

            if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
                let controller = CleaningModeController()
                for backdrop in CleaningModeController.Backdrop.allCases {
                    controller.backdrop = backdrop
                    let renderer = ImageRenderer(content: CleaningCoverView(controller: controller, showsControls: true).frame(width: 1000, height: 640))
                    renderer.scale = 1
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        let url = URL(fileURLWithPath: args[i + 1] + "-\(backdrop.rawValue).png")
                        try? png.write(to: url)
                        print("render: \(url.path)")
                    }
                }
                controller.backdrop = .black
            }

            if args.contains("--cover") {
                let controller = CleaningModeController()
                let savedTimer = controller.timerSeconds
                controller.timerSeconds = 2
                controller.start()
                await spin(0.3)
                let covers = NSApp.windows.filter { $0.level == .screenSaver && $0.isVisible }.count
                check(controller.isActive && covers == NSScreen.screens.count, "copertura su \(covers)/\(NSScreen.screens.count) schermi")
                pressF19()
                await spin(0.3)
                check(controller.blockedKeys == 1, "contatore tasti bloccati: \(controller.blockedKeys)")
                await spin(2.5)
                check(!controller.isActive, "sblocco automatico allo scadere del timer")
                let left = NSApp.windows.filter { $0.level == .screenSaver && $0.isVisible }.count
                check(left == 0 && !NSApp.presentationOptions.contains(.hideDock), "copertura chiusa e Dock ripristinato")
                controller.timerSeconds = savedTimer
            }
            print(failures == 0 ? "PULIZIA: TUTTO OK" : "PULIZIA: \(failures) ERRORI")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
#endif

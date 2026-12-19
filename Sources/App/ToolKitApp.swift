import AppKit
import SwiftUI

@main
struct ToolKitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        // `Window` (not `WindowGroup`) is the single-instance scene: macOS can never open a second copy.
        Window("ToolKit", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .windowList) {}
            CommandMenu("Strumenti") {
                ForEach(Tool.allCases) { tool in
                    Button(tool.title) { model.selection = tool }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Leftovers from an interrupted session are removed before anything else runs.
        FileSystemPaths.purgeAllScratch()
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        MainActor.assumeIsolated { DebugSelfTest.runIfRequested(); DebugDownloadTest.runIfRequested(); DebugColorTest.runIfRequested(); DebugCleaningTest.runIfRequested(); DebugVectorTest.runIfRequested() }
        #endif
    }

    /// Closing the window quits the app: no background process, no menu-bar agent.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessStreamer.terminateAll()   // an unfinished download must not outlive the app
        FileSystemPaths.purgeAllScratch()
    }
}

/// Shared state for the single window. View models are created once so that switching tools keeps results.
@MainActor
@Observable
final class AppModel {
    var selection: Tool? = .overview
    var searchText = ""

    let gatekeeper = ConfirmationGatekeeper()
    let permissions = PermissionManager()
    let junk: JunkCleanerViewModel
    let largeFiles: LargeFilesViewModel
    let maintenance: MaintenanceViewModel
    let compressor: CompressorViewModel
    let archives: ArchiveViewModel
    let converter: ConverterViewModel
    let pdfTools: PDFToolsViewModel
    let videoDownloader = VideoDownloadViewModel()
    let colorPicker = ColorPickerViewModel()
    let cleaning = CleaningModeController()
    let vectorizer = VectorizerViewModel()

    init() {
        junk = JunkCleanerViewModel(gatekeeper: gatekeeper)
        largeFiles = LargeFilesViewModel(gatekeeper: gatekeeper)
        maintenance = MaintenanceViewModel(gatekeeper: gatekeeper)
        compressor = CompressorViewModel(gatekeeper: gatekeeper)
        archives = ArchiveViewModel()
        converter = ConverterViewModel()
        pdfTools = PDFToolsViewModel()
    }
}

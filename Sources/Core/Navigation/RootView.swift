import AppKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            DetailRouter(tool: model.selection ?? .overview)
                // Detail content never dictates the window width: it adapts to whatever space is left.
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(model.selection)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
        }
        .navigationSplitViewStyle(.balanced)
        // Permissions granted in System Settings are picked up as soon as the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
        }
        .animation(.snappy(duration: 0.25), value: model.selection)
        .sheet(item: Binding(get: { model.gatekeeper.pending }, set: { if $0 == nil { model.gatekeeper.cancel() } })) { plan in
            ConfirmationSheetView(plan: plan, gatekeeper: model.gatekeeper)
                .interactiveDismissDisabled()
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            if Tool.overview.matches(model.searchText) {
                SidebarRow(tool: .overview).tag(Tool.overview)
            }
            ForEach(ToolCategory.allCases) { category in
                let tools = Tool.tools(in: category).filter { $0.matches(model.searchText) }
                if !tools.isEmpty {
                    Section(category.title) {
                        ForEach(tools) { tool in
                            SidebarRow(tool: tool).tag(tool)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Cerca strumenti")
    }
}

private struct SidebarRow: View {
    let tool: Tool
    var body: some View {
        Label {
            Text(tool.title)
        } icon: {
            Image(systemName: tool.symbol)
                .symbolRenderingMode(.hierarchical)
        }
    }
}

struct DetailRouter: View {
    @Environment(AppModel.self) private var model
    let tool: Tool

    var body: some View {
        Group {
            switch tool {
            case .overview: OverviewView()
            case .systemJunk: JunkSectionView(tool: .systemJunk, section: .systemJunk)
            case .mailAttachments: JunkSectionView(tool: .mailAttachments, section: .mailAttachments)
            case .trashBins: JunkSectionView(tool: .trashBins, section: .trashBins)
            case .mediaOptimization: JunkSectionView(tool: .mediaOptimization, section: .optimizable)
            case .largeFiles: LargeFilesView()
            case .maintenance: MaintenanceView()
            case .losslessCompressor: CompressorView()
            case .archives: ArchiveView()
            case .converter: ConverterView()
            case .vectorizer: VectorizerView()
            case .pdfTools: PDFToolsView()
            case .videoDownloader: VideoDownloadView()
            case .colorPicker: ColorPickerView()
            case .cleaningMode: CleaningModeView()
            case .permissions: PermissionsView()
            }
        }
        .navigationTitle(tool.title)
    }
}

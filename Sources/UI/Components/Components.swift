import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Header used by every tool page, in the style of System Settings panes.
struct ToolHeader: View {
    let tool: Tool
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: tool.symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title).font(.title2.weight(.semibold))
                Text(tool.subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.bottom, 4)
    }
}

/// Rounded grouped container, like a System Settings `Form` section.
struct SectionCard<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).font(.headline).padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.5)))
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }
}

/// Animated circular progress / size indicator.
struct ProgressRingView: View {
    var progress: Double
    var lineWidth: CGFloat = 8
    var label: String
    var caption: String? = nil

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.snappy, value: progress)
            VStack(spacing: 2) {
                Text(label)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .contentTransition(.numericText())
                    .animation(.snappy, value: label)
                if let caption {
                    Text(caption).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(lineWidth)
        }
    }
}

/// Drag-and-drop target that also opens an `NSOpenPanel` on click.
struct DropZone: View {
    var title: String = "Trascina qui i file"
    var subtitle: String = "oppure fai clic per sceglierli"
    var symbol: String = "square.and.arrow.down.on.square"
    var allowsFolders = true
    var onDrop: ([URL]) -> Void

    @State private var isTargeted = false

    var body: some View {
        Button {
            Task {
                let urls = await FolderAccessStore.pickFiles(message: title, allowsFolders: allowsFolders)
                if !urls.isEmpty { onDrop(urls) }
            }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 34))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .symbolEffect(.bounce, value: isTargeted)
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 130)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isTargeted ? AnyShapeStyle(.tint.opacity(0.08)) : AnyShapeStyle(.background.secondary))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.snappy, value: isTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            onDrop(files)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

/// One file row with Finder icon, name, location and trailing accessory.
struct FilePreviewRow<Accessory: View>: View {
    let url: URL
    var subtitle: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(for: url))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(subtitle ?? url.deletingLastPathComponent().path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Mostra nel Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// Finder icons cached by type (per file for apps and packages, which have their own icon).
@MainActor
enum IconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for url: URL) -> NSImage {
        let ext = url.pathExtension.lowercased()
        let perFile = ext == "app" || url.isDirectoryURL
        let key = (perFile ? url.path(percentEncoded: false) : "ext:" + ext) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let icon = perFile || ext.isEmpty
            ? NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
            : NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

/// Tri-state checkbox (nil = mixed).
struct TriStateToggle: View {
    let state: Bool?
    let action: (Bool) -> Void

    var body: some View {
        Button {
            action(state != true)
        } label: {
            Image(systemName: state == true ? "checkmark.square.fill" : (state == nil ? "minus.square.fill" : "square"))
                .foregroundStyle(state == false ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .contentTransition(.symbolEffect(.replace))
                .font(.body)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == true ? "Selezionato" : "Non selezionato")
    }
}

/// Inline banner for results, warnings and missing permissions.
struct InlineBanner: View {
    enum Style { case info, success, warning }
    let style: Style
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).symbolRenderingMode(.multicolor)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action).controlSize(.small)
            }
        }
        .padding(10)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var symbol: String {
        switch style {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch style {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        }
    }
}

extension OperationReport {
    var bannerStyle: InlineBanner.Style { failures.isEmpty ? .success : .warning }
    var bannerText: String {
        failures.isEmpty ? summary : summary + "\n" + failures.prefix(4).joined(separator: "\n")
    }
}

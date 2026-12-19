import AppKit
import SwiftUI

struct VectorizerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.vectorizer
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ToolHeader(tool: .vectorizer, trailing: vm.source == nil ? nil : AnyView(
                        Button("Chiudi immagine", systemImage: "xmark") { vm.close() }))
                    if let error = vm.error { InlineBanner(style: .warning, text: error) }
                    if let saved = vm.saved {
                        InlineBanner(style: .success, text: "Salvato: \(saved.lastPathComponent)", actionTitle: "Mostra nel Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([saved])
                        }
                    }
                    if vm.source == nil {
                        DropZone(title: "Trascina qui una foto, un logo o un disegno",
                                 subtitle: "JPEG, PNG, HEIC, TIFF, WebP, RAW… · l'originale non viene modificato",
                                 symbol: "photo.badge.arrow.down", allowsFolders: false) { vm.open($0[0]) }
                    } else {
                        previewCard
                    }
                    optionsCard
                }
                .padding(24)
                .animation(.snappy, value: vm.saved)
                .animation(.snappy, value: vm.error)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                vm.open(url)
                return true
            }
            HStack {
                Text(summary).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                Spacer()
                Picker("Formato", selection: $vm.format) {
                    ForEach(VectorDrawing.Format.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("Salva…", systemImage: "square.and.arrow.down") { Task { await vm.save() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(vm.drawing == nil || vm.isWorking)
            }
            .padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
        }
    }

    private var summary: String {
        let vm = model.vectorizer
        guard vm.source != nil else { return "Nessuna immagine" }
        if vm.isWorking { return "Elaborazione…" }
        guard let drawing = vm.drawing else { return "Nessun risultato" }
        return "\(drawing.layers.count) colori · \(drawing.shapeCount.formatted()) forme · \(drawing.nodeCount.formatted()) nodi"
    }

    private var previewCard: some View {
        @Bindable var vm = model.vectorizer
        return SectionCard(title: vm.source?.lastPathComponent) {
            VStack(spacing: 12) {
                Picker("Vista", selection: $vm.display) {
                    ForEach(VectorizerViewModel.Display.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                VectorPreview(vm: vm)
                    .frame(maxWidth: .infinity)
                    .frame(height: 330)
                    .overlay(alignment: .topTrailing) {
                        if vm.isWorking { ProgressView().controlSize(.small).padding(8).background(.regularMaterial, in: Circle()).padding(8) }
                    }
                if let drawing = vm.drawing { palette(drawing) }
            }
        }
    }

    private func palette(_ drawing: VectorDrawing) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(drawing.layers.enumerated()), id: \.offset) { _, layer in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(.sRGB, red: Double(layer.red) / 255, green: Double(layer.green) / 255, blue: Double(layer.blue) / 255))
                        .strokeBorder(.separator)
                        .frame(width: 20, height: 20)
                        .help(layer.hex)
                        .accessibilityLabel(layer.hex)
                }
            }
        }
    }

    private var optionsCard: some View {
        @Bindable var vm = model.vectorizer
        return SectionCard(title: "Opzioni", footer: vm.style.hint) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Stile", selection: $vm.style) {
                    ForEach(VectorizerOptions.Style.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    if vm.style == .blackAndWhite {
                        slider("Soglia del nero", $vm.options.threshold, "\(Int((vm.options.threshold * 100).rounded()))%")
                    } else {
                        GridRow {
                            Text("Colori massimi")
                            Slider(value: Binding(get: { Double(vm.options.colors) }, set: { vm.options.colors = Int($0.rounded()) }), in: 2...64)
                                .frame(width: 220).accessibilityLabel("Colori massimi")
                            Text("\(vm.options.colors)").monospacedDigit()
                        }
                    }
                    slider("Dettaglio", $vm.options.detail, "\(Int((vm.options.detail * 100).rounded()))%")
                    slider("Morbidezza delle curve", $vm.options.smoothness, "\(Int((vm.options.smoothness * 100).rounded()))%")
                }
                Toggle("Togli lo sfondo", isOn: $vm.options.removeBackground)
                    .help("Rende trasparente il colore che tocca i bordi dell'immagine")
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ text: String) -> some View {
        GridRow {
            Text(title)
            Slider(value: value, in: 0...1).frame(width: 220).accessibilityLabel(title)
            Text(text).monospacedDigit()
        }
    }
}

/// Original on the left of the handle, vector on the right; or one of the two other views.
private struct VectorPreview: View {
    let vm: VectorizerViewModel
    @State private var split = 0.5

    var body: some View {
        GeometryReader { geo in
            if let reference = vm.original ?? vm.preview {
                let scale = min(geo.size.width / CGFloat(reference.width), geo.size.height / CGFloat(reference.height))
                let size = CGSize(width: CGFloat(reference.width) * scale, height: CGFloat(reference.height) * scale)
                ZStack(alignment: .leading) {
                    Checkerboard()
                    switch vm.display {
                    case .compare:
                        picture(vm.preview, size)
                            .mask(alignment: .trailing) { Rectangle().frame(width: size.width * (1 - split)) }
                        picture(vm.original, size)
                            .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                        handle(size)
                    case .vector: picture(vm.preview, size)
                    case .outlines:
                        Color.white
                        picture(vm.outlines, size)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    if vm.display == .compare { split = max(0, min(1, drag.location.x / size.width)) }
                })
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Anteprima del risultato")
    }

    @ViewBuilder private func picture(_ image: CGImage?, _ size: CGSize) -> some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height)
        }
    }

    private func handle(_ size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2).shadow(radius: 2)
            Image(systemName: "arrow.left.and.right")
                .font(.caption.weight(.bold)).padding(7)
                .background(.regularMaterial, in: Circle())
        }
        .frame(width: 30, height: size.height)
        .offset(x: size.width * split - 15)
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let step: CGFloat = 10
            for row in 0...Int(size.height / step) {
                for column in 0...Int(size.width / step) where (row + column) % 2 == 1 {
                    context.fill(Path(CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step, width: step, height: step)), with: .color(.gray.opacity(0.25)))
                }
            }
        }
    }
}

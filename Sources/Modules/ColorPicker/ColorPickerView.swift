import AppKit
import SwiftUI

extension ColorValue {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

struct ColorPickerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.colorPicker
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ToolHeader(tool: .colorPicker, trailing: AnyView(
                    Button("Contagocce", systemImage: "eyedropper.halffull") { vm.sampleScreen() }
                        .buttonStyle(.borderedProminent)
                        .help("Prendi il colore di qualsiasi punto dello schermo")
                        .keyboardShortcut("e", modifiers: .command)))
                // Side by side when there is room, stacked in a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        pickerCard
                        controls.frame(minWidth: 380)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        pickerCard
                        controls
                    }
                }
                SectionCard(title: "Armonie", footer: "Fai clic su un colore per sceglierlo.") { HarmonyList(vm: vm) }
                SectionCard(title: "Tutti i dati del colore", footer: "Fai clic su un valore per copiarlo.") { DataGrid(vm: vm) }
                if !vm.recent.isEmpty {
                    SectionCard(title: "Recenti") {
                        HStack {
                            SwatchRow(colors: vm.recent, size: 30, vm: vm)
                            Spacer()
                            Button("Svuota") { vm.clearRecent() }.controlSize(.small)
                        }
                    }
                }
            }
            .padding(24)
        }
        .overlay(alignment: .bottom) {
            if let copied = vm.copied {
                Label("Copiato: \(copied)", systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: vm.copied)
    }

    private var pickerCard: some View {
        @Bindable var vm = model.colorPicker
        return SectionCard {
                        VStack(spacing: 14) {
                            Picker("Forma", selection: $vm.style.animation(.snappy)) {
                                ForEach(ColorPickerViewModel.Style.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            Group {
                                switch vm.style {
                                case .wheel: ColorWheel(vm: vm)
                                case .hexagons: HexagonPalette(vm: vm)
                                case .rectangle: SaturationBrightnessSquare(vm: vm)
                                }
                            }
                            .frame(width: 300, height: 300)
                            .transition(.opacity)
                            if vm.style == .rectangle {
                                ChannelSlider(title: "Tinta", value: $vm.hue, range: 0...360, unit: "°", stops: hueStops, vm: vm)
                            } else {
                                ChannelSlider(title: "Luminosità", value: $vm.brightness, range: 0...1, unit: "%",
                                              stops: [.black, ColorValue(h: vm.hue, s: vm.saturation, v: 1).swiftUI], vm: vm)
                            }
                            ChannelSlider(title: "Opacità", value: $vm.alpha, range: 0...1, unit: "%",
                                          stops: [ColorValue(h: vm.hue, s: vm.saturation, v: vm.brightness, a: 0).swiftUI,
                                                  ColorValue(h: vm.hue, s: vm.saturation, v: vm.brightness).swiftUI], checkerboard: true, vm: vm)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(width: 360)
    }

    private var controls: some View {
        let vm = model.colorPicker
        return VStack(alignment: .leading, spacing: 16) {
                        PreviewCard(vm: vm)
                        SectionCard(title: "Regolazioni") { SliderPanel(vm: vm) }
                    }
    }

    private var hueStops: [Color] { stride(from: 0.0, through: 360, by: 30).map { ColorValue(h: $0, s: 1, v: 1).swiftUI } }
}

// MARK: - Shapes

/// Hue around the circle, saturation from the centre; brightness is the slider below.
private struct ColorWheel: View {
    let vm: ColorPickerViewModel

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height), radius = side / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Circle().fill(AngularGradient(colors: stride(from: 0.0, through: 360, by: 15).map { ColorValue(h: $0, s: 1, v: 1).swiftUI }, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().fill(.black.opacity(1 - vm.brightness))
                Circle().strokeBorder(.separator)
                let angle = vm.hue * .pi / 180
                Indicator(color: vm.color)
                    .position(x: center.x + cos(angle) * vm.saturation * radius, y: center.y + sin(angle) * vm.saturation * radius)
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let dx = drag.location.x - radius, dy = drag.location.y - radius
                var degrees = atan2(dy, dx) * 180 / .pi
                if degrees < 0 { degrees += 360 }
                vm.hue = degrees
                vm.saturation = min(1, (dx * dx + dy * dy).squareRoot() / radius)
            }.onEnded { _ in vm.remember() })
            .accessibilityElement()
            .accessibilityLabel("Ruota dei colori")
            .accessibilityValue("Tinta \(Int(vm.hue)) gradi, saturazione \(Int(vm.saturation * 100)) per cento")
        }
    }
}

/// Honeycomb palette: hue by direction, saturation by distance from the centre, plus a grey scale.
private struct HexagonPalette: View {
    let vm: ColorPickerViewModel

    private struct Cell { let center: CGPoint; let hue: Double?; let saturation: Double; let gray: Double? }
    private static let rings = 6

    private func cells(in size: CGSize) -> (cells: [Cell], radius: CGFloat) {
        let n = Self.rings
        let r = min(size.width / (CGFloat(2 * n + 1) * 1.732), size.height * 0.80 / (CGFloat(3 * n + 2))) // hex circumradius
        let w = r * 1.732
        let origin = CGPoint(x: size.width / 2, y: size.height * 0.42)
        var cells: [Cell] = []
        for q in -n...n {
            for s in max(-n, -q - n)...min(n, -q + n) {
                let x = w * (CGFloat(q) + CGFloat(s) / 2), y = r * 1.5 * CGFloat(s)
                let ring = max(abs(q), abs(s), abs(q + s))
                var degrees = atan2(y, x) * 180 / .pi
                if degrees < 0 { degrees += 360 }
                cells.append(Cell(center: CGPoint(x: origin.x + x, y: origin.y + y), hue: ring == 0 ? nil : degrees,
                                  saturation: Double(ring) / Double(n), gray: nil))
            }
        }
        let grays = 2 * n + 1, rowY = origin.y + r * 1.5 * CGFloat(n) + r * 2.6
        for i in 0..<grays {
            cells.append(Cell(center: CGPoint(x: origin.x + w * (CGFloat(i) - CGFloat(n)), y: rowY), hue: nil, saturation: 0, gray: 1 - Double(i) / Double(grays - 1)))
        }
        return (cells, r)
    }

    private func color(_ cell: Cell) -> ColorValue {
        if let gray = cell.gray { return ColorValue(h: vm.hue, s: 0, v: gray) }
        return ColorValue(h: cell.hue ?? vm.hue, s: cell.saturation, v: vm.brightness)
    }

    private func hexagon(_ center: CGPoint, _ r: CGFloat) -> Path {
        Path { path in
            for i in 0..<6 {
                let a = Double(i) * .pi / 3 - .pi / 2
                let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            path.closeSubpath()
        }
    }

    var body: some View {
        GeometryReader { geo in
            let layout = cells(in: geo.size)
            let current = vm.color
            let selected = layout.cells.indices.min { color(layout.cells[$0]).distance(to: current) < color(layout.cells[$1]).distance(to: current) }
            Canvas { context, _ in
                for (index, cell) in layout.cells.enumerated() {
                    let shape = hexagon(cell.center, layout.radius - 0.8)
                    context.fill(shape, with: .color(color(cell).swiftUI))
                    if index == selected, color(cell).distance(to: current) < 3 {
                        context.stroke(hexagon(cell.center, layout.radius - 1.5), with: .color(current.prefersDarkText ? .black : .white), lineWidth: 3)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard let cell = layout.cells.min(by: { hypot($0.center.x - drag.location.x, $0.center.y - drag.location.y) < hypot($1.center.x - drag.location.x, $1.center.y - drag.location.y) }),
                      hypot(cell.center.x - drag.location.x, cell.center.y - drag.location.y) <= layout.radius else { return }
                if let gray = cell.gray {
                    vm.saturation = 0; vm.brightness = gray
                } else {
                    if let hue = cell.hue { vm.hue = hue }
                    vm.saturation = cell.saturation
                    if vm.brightness < 0.05 { vm.brightness = 1 }
                }
            }.onEnded { _ in vm.remember() })
            .accessibilityElement()
            .accessibilityLabel("Tavolozza esagonale")
        }
    }
}

/// Saturation horizontally, brightness vertically, for the hue set by the slider below.
private struct SaturationBrightnessSquare: View {
    let vm: ColorPickerViewModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [.white, ColorValue(h: vm.hue, s: 1, v: 1).swiftUI], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                Indicator(color: vm.color).position(x: vm.saturation * geo.size.width, y: (1 - vm.brightness) * geo.size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                vm.saturation = (drag.location.x / geo.size.width).clamped01
                vm.brightness = 1 - (drag.location.y / geo.size.height).clamped01
            }.onEnded { _ in vm.remember() })
            .accessibilityElement()
            .accessibilityLabel("Saturazione e luminosità")
        }
    }
}

private struct Indicator: View {
    let color: ColorValue
    var body: some View {
        Circle().fill(color.swiftUI)
            .frame(width: 22, height: 22)
            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.45), radius: 3)
            .allowsHitTesting(false)
    }
}

// MARK: - Sliders

/// A slider whose track shows the colours it produces, with an editable number.
private struct ChannelSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    let stops: [Color]
    var checkerboard = false
    let vm: ColorPickerViewModel

    private var shown: Double { unit == "%" ? value * 100 : value }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 82, alignment: .leading).foregroundStyle(.secondary)
            GeometryReader { geo in
                let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    if checkerboard { Checkerboard().clipShape(Capsule()) }
                    Capsule().fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    Capsule().strokeBorder(.separator)
                    Circle().fill(.white).frame(width: 18, height: 18).shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: fraction * (geo.size.width - 18))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let t = ((drag.location.x - 9) / (geo.size.width - 18)).clamped01
                    value = range.lowerBound + t * (range.upperBound - range.lowerBound)
                }.onEnded { _ in vm.remember() })
            }
            .frame(height: 18)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue("\(Int(shown.rounded()))\(unit)")
            .accessibilityAdjustableAction { direction in
                let step = (range.upperBound - range.lowerBound) / 100
                value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
            }
            TextField(title, value: Binding(get: { shown.rounded() }, set: { new in
                value = min(range.upperBound, max(range.lowerBound, unit == "%" ? new / 100 : new))
                vm.remember()
            }), format: .number.precision(.fractionLength(0)))
            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 48).textFieldStyle(.roundedBorder)
            Text(unit).frame(width: 14, alignment: .leading).foregroundStyle(.secondary)
        }
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 6
            for row in 0..<Int(size.height / cell + 1) {
                for column in 0..<Int(size.width / cell + 1) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)), with: .color(.gray.opacity(0.35)))
                }
            }
        }
        .background(.white)
    }
}

/// Every model edits the same colour: moving a slider updates the others live.
private struct SliderPanel: View {
    enum Model: String, CaseIterable, Identifiable { case hsb = "HSB", rgb = "RGB", hsl = "HSL", cmyk = "CMYK"; var id: String { rawValue } }
    let vm: ColorPickerViewModel
    @State private var model: Model = .hsb

    private func binding(_ get: @escaping (ColorValue) -> Double, _ set: @escaping (ColorValue, Double) -> ColorValue) -> Binding<Double> {
        Binding(get: { get(vm.color) }, set: { vm.set(set(vm.color, $0), remember: false) })
    }

    var body: some View {
        @Bindable var vm = vm
        VStack(alignment: .leading, spacing: 10) {
            Picker("Modello", selection: $model) { ForEach(Model.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            let c = vm.color
            switch model {
            case .hsb:
                ChannelSlider(title: "Tinta", value: $vm.hue, range: 0...360, unit: "°",
                              stops: stride(from: 0.0, through: 360, by: 30).map { ColorValue(h: $0, s: vm.saturation, v: vm.brightness).swiftUI }, vm: vm)
                ChannelSlider(title: "Saturazione", value: $vm.saturation, range: 0...1, unit: "%",
                              stops: [ColorValue(h: vm.hue, s: 0, v: vm.brightness).swiftUI, ColorValue(h: vm.hue, s: 1, v: vm.brightness).swiftUI], vm: vm)
                ChannelSlider(title: "Luminosità", value: $vm.brightness, range: 0...1, unit: "%",
                              stops: [.black, ColorValue(h: vm.hue, s: vm.saturation, v: 1).swiftUI], vm: vm)
            case .rgb:
                ChannelSlider(title: "Rosso", value: binding({ $0.r * 255 }, { ColorValue(r: $1 / 255, g: $0.g, b: $0.b, a: $0.a) }), range: 0...255, unit: "",
                              stops: [ColorValue(r: 0, g: c.g, b: c.b).swiftUI, ColorValue(r: 1, g: c.g, b: c.b).swiftUI], vm: vm)
                ChannelSlider(title: "Verde", value: binding({ $0.g * 255 }, { ColorValue(r: $0.r, g: $1 / 255, b: $0.b, a: $0.a) }), range: 0...255, unit: "",
                              stops: [ColorValue(r: c.r, g: 0, b: c.b).swiftUI, ColorValue(r: c.r, g: 1, b: c.b).swiftUI], vm: vm)
                ChannelSlider(title: "Blu", value: binding({ $0.b * 255 }, { ColorValue(r: $0.r, g: $0.g, b: $1 / 255, a: $0.a) }), range: 0...255, unit: "",
                              stops: [ColorValue(r: c.r, g: c.g, b: 0).swiftUI, ColorValue(r: c.r, g: c.g, b: 1).swiftUI], vm: vm)
            case .hsl:
                let hsl = c.hsl
                ChannelSlider(title: "Tinta", value: $vm.hue, range: 0...360, unit: "°",
                              stops: stride(from: 0.0, through: 360, by: 30).map { ColorValue(h: $0, s: hsl.s, l: hsl.l).swiftUI }, vm: vm)
                ChannelSlider(title: "Saturazione", value: binding({ $0.hsl.s }, { [hue = vm.hue] c, v in ColorValue(h: hue, s: v, l: c.hsl.l, a: c.a) }), range: 0...1, unit: "%",
                              stops: [ColorValue(h: vm.hue, s: 0, l: hsl.l).swiftUI, ColorValue(h: vm.hue, s: 1, l: hsl.l).swiftUI], vm: vm)
                ChannelSlider(title: "Luminanza", value: binding({ $0.hsl.l }, { [hue = vm.hue] c, v in ColorValue(h: hue, s: c.hsl.s, l: v, a: c.a) }), range: 0...1, unit: "%",
                              stops: [.black, ColorValue(h: vm.hue, s: hsl.s, l: 0.5).swiftUI, .white], vm: vm)
            case .cmyk:
                let k = c.cmyk
                ChannelSlider(title: "Ciano", value: binding({ $0.cmyk.c }, { ColorValue(c: $1, m: $0.cmyk.m, y: $0.cmyk.y, k: $0.cmyk.k, a: $0.a) }), range: 0...1, unit: "%",
                              stops: [ColorValue(c: 0, m: k.m, y: k.y, k: k.k).swiftUI, ColorValue(c: 1, m: k.m, y: k.y, k: k.k).swiftUI], vm: vm)
                ChannelSlider(title: "Magenta", value: binding({ $0.cmyk.m }, { ColorValue(c: $0.cmyk.c, m: $1, y: $0.cmyk.y, k: $0.cmyk.k, a: $0.a) }), range: 0...1, unit: "%",
                              stops: [ColorValue(c: k.c, m: 0, y: k.y, k: k.k).swiftUI, ColorValue(c: k.c, m: 1, y: k.y, k: k.k).swiftUI], vm: vm)
                ChannelSlider(title: "Giallo", value: binding({ $0.cmyk.y }, { ColorValue(c: $0.cmyk.c, m: $0.cmyk.m, y: $1, k: $0.cmyk.k, a: $0.a) }), range: 0...1, unit: "%",
                              stops: [ColorValue(c: k.c, m: k.m, y: 0, k: k.k).swiftUI, ColorValue(c: k.c, m: k.m, y: 1, k: k.k).swiftUI], vm: vm)
                ChannelSlider(title: "Nero", value: binding({ $0.cmyk.k }, { ColorValue(c: $0.cmyk.c, m: $0.cmyk.m, y: $0.cmyk.y, k: $1, a: $0.a) }), range: 0...1, unit: "%",
                              stops: [ColorValue(c: k.c, m: k.m, y: k.y, k: 0).swiftUI, .black], vm: vm)
            }
        }
    }
}

// MARK: - Preview, data, harmonies

private struct PreviewCard: View {
    let vm: ColorPickerViewModel
    @State private var hexText = ""
    @FocusState private var editing: Bool

    var body: some View {
        let c = vm.color
        SectionCard {
            HStack(spacing: 16) {
                HStack(spacing: 0) {
                    ZStack { Checkerboard(); vm.original.swiftUI }
                        .onTapGesture { vm.set(vm.original) }
                        .help("Colore di partenza: fai clic per tornarci")
                    ZStack { Checkerboard(); c.swiftUI }
                }
                .frame(width: 150, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
                VStack(alignment: .leading, spacing: 8) {
                    Text(c.nearestName.name.capitalized).font(.title3.weight(.semibold))
                    HStack {
                        TextField("HEX", text: $hexText)
                            .textFieldStyle(.roundedBorder).font(.body.monospaced()).frame(width: 130)
                            .focused($editing)
                            .onSubmit { if let parsed = ColorValue(text: hexText) { vm.set(parsed) } else { hexText = c.hex } }
                        Button("Copia", systemImage: "doc.on.doc") { vm.copy(c.a < 1 ? c.hexWithAlpha : c.hex) }.labelStyle(.iconOnly)
                    }
                    Text("Incolla HEX o rgb(), poi Invio").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .onAppear { hexText = c.a < 1 ? c.hexWithAlpha : c.hex }
        .onChange(of: c) { _, new in if !editing { hexText = new.a < 1 ? new.hexWithAlpha : new.hex } }
    }
}

private struct DataGrid: View {
    let vm: ColorPickerViewModel
    var body: some View {
        let rows = vm.rows
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                Button { vm.copy(row.value) } label: {
                    HStack(spacing: 8) {
                        Text(row.label).foregroundStyle(.secondary).frame(width: 140, alignment: .leading)
                        Text(row.value).font(.callout.monospaced()).lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 4)
                        Image(systemName: "doc.on.doc").foregroundStyle(.tertiary).font(.caption)
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copia \(row.value)")
            }
        }
    }
}

private struct HarmonyList: View {
    let vm: ColorPickerViewModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(vm.harmonies) { harmony in
                HStack(spacing: 12) {
                    Text(harmony.id).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                    SwatchRow(colors: harmony.colors, size: 28, vm: vm)
                }
            }
        }
    }
}

private struct SwatchRow: View {
    let colors: [ColorValue]
    let size: CGFloat
    let vm: ColorPickerViewModel
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                Button { vm.set(color) } label: {
                    ZStack { Checkerboard(); color.swiftUI }
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator))
                }
                .buttonStyle(.plain)
                .help(color.hex)
                .accessibilityLabel(color.hex)
            }
        }
    }
}

import SwiftUI

struct CleaningModeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var vm = model.cleaning
        let granted = model.permissions.hasAccessibility
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ToolHeader(tool: .cleaningMode)

                SectionCard {
                    VStack(spacing: 14) {
                        Image(systemName: "keyboard.fill")
                            .font(.system(size: 54))
                            .foregroundStyle(.tint)
                            .symbolRenderingMode(.hierarchical)
                        Text("Quando la avvii, tutti i tasti smettono di funzionare, compresi volume, luminosità e tasti multimediali, e lo schermo si copre. Così puoi passare il panno sulla tastiera senza scrivere o aprire niente.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 520)
                        Button {
                            vm.start()
                        } label: {
                            Label("Avvia pulizia", systemImage: "bubbles.and.sparkles.fill")
                                .font(.title3.weight(.semibold))
                                .padding(.horizontal, 18).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(!granted || vm.isActive)
                        if let error = vm.lastError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }

                if !granted {
                    SectionCard(footer: "macOS consente di bloccare i tasti solo alle app con il permesso Accessibilità. Dopo averlo concesso torna qui: il pulsante si attiva da solo.") {
                        HStack {
                            Label("Accessibilità non concessa", systemImage: "exclamationmark.lock.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Apri impostazioni Accessibilità") { model.permissions.openAccessibilitySettings() }
                        }
                    }
                }

                SectionCard(title: "Opzioni") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Sblocco automatico dopo")
                            Spacer()
                            Picker("", selection: $vm.timerSeconds) {
                                ForEach(CleaningModeController.timerChoices, id: \.self) { Text(CleaningModeController.describe($0)).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Divider()
                        HStack {
                            Text("Colore dello schermo")
                            Spacer()
                            Picker("", selection: $vm.backdrop) {
                                ForEach(CleaningModeController.Backdrop.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }
                        Text("Lo sfondo \(vm.backdrop.title.lowercased()) \(vm.backdrop.hint).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                SectionCard(title: "Come si sblocca") {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Tieni premuto il pulsante «Sblocca» per 3 secondi con il mouse o il trackpad", systemImage: "hand.tap.fill")
                        Label("Oppure aspetta il timer di sicurezza, se l'hai impostato", systemImage: "timer")
                        Label("Se chiudi ToolKit la tastiera torna a funzionare da sola", systemImage: "lock.open.fill")
                        Label("Il tasto di accensione e Touch ID restano attivi: li gestisce l'hardware", systemImage: "power")
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            .padding(24)
        }
    }
}

/// Full-screen cover shown on every display while the keyboard is locked.
struct CleaningCoverView: View {
    let controller: CleaningModeController
    let showsControls: Bool

    @State private var pressing = false
    @State private var progress: Double = 0
    private let holdSeconds = 3.0

    private var foreground: Color { controller.backdrop == .black ? .white : .black }

    var body: some View {
        ZStack {
            (controller.backdrop == .black ? Color.black : Color.white).ignoresSafeArea()
            if showsControls { controls }
        }
    }

    private var controls: some View {
        VStack(spacing: 22) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 64, weight: .light))
                .symbolRenderingMode(.hierarchical)
            Text("Tastiera bloccata").font(.largeTitle.weight(.semibold))
            Text("Puoi pulire la tastiera e lo schermo.")
                .font(.title3).opacity(0.6)
            HStack(spacing: 28) {
                stat(value: "\(controller.blockedKeys)", caption: "tasti bloccati")
                if let left = controller.remaining {
                    stat(value: String(format: "%d:%02d", left / 60, left % 60), caption: "sblocco automatico")
                }
            }
            .padding(.top, 6)
            if controller.secureInputWarning {
                Label("Un'altra app ha attivato l'immissione sicura: alcuni tasti potrebbero passare.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            unlockButton.padding(.top, 14)
            Text(pressing ? "Continua a tenere premuto…" : "Tieni premuto 3 secondi per sbloccare")
                .font(.callout).opacity(0.5)
        }
        .foregroundStyle(foreground)
        .contentTransition(.numericText())
        .animation(.snappy, value: controller.blockedKeys)
    }

    private func stat(value: String, caption: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(caption).font(.caption).opacity(0.55)
        }
    }

    private var unlockButton: some View {
        ZStack {
            Circle().stroke(foreground.opacity(0.15), lineWidth: 6)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 4) {
                Image(systemName: pressing ? "lock.open.fill" : "lock.fill").font(.system(size: 28))
                Text("Sblocca").font(.headline)
            }
        }
        .frame(width: 120, height: 120)
        .contentShape(Circle())
        .scaleEffect(pressing ? 0.96 : 1)
        .onLongPressGesture(minimumDuration: holdSeconds, maximumDistance: 30) {
            controller.stop()
        } onPressingChanged: { isPressing in
            pressing = isPressing
            if isPressing {
                withAnimation(.linear(duration: holdSeconds)) { progress = 1 }
            } else {
                withAnimation(.snappy) { progress = 0 }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Sblocca la tastiera")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { controller.stop() }
    }
}

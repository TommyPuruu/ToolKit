import AppKit
import Observation
import SwiftUI

/// "Pulizia": locks the keyboard while the Mac is being cleaned physically.
/// A full-screen cover on every display hides the desktop (dust and smudges stand out on it);
/// the only ways out are holding the on-screen button with the pointer, or the safety timer.
@MainActor
@Observable
final class CleaningModeController {
    enum Backdrop: String, CaseIterable, Identifiable {
        case black, white
        var id: String { rawValue }
        var title: String { self == .black ? "Nero" : "Bianco" }
        var hint: String { self == .black ? "fa risaltare polvere e briciole" : "fa risaltare aloni e impronte" }
    }

    /// 0 = no limit.
    static let timerChoices: [Int] = [60, 180, 300, 600, 0]

    var backdrop: Backdrop = Backdrop(rawValue: UserDefaults.standard.string(forKey: "cleaning.backdrop") ?? "") ?? .black {
        didSet { UserDefaults.standard.set(backdrop.rawValue, forKey: "cleaning.backdrop") }
    }
    var timerSeconds: Int = UserDefaults.standard.object(forKey: "cleaning.timer") as? Int ?? 300 {
        didSet { UserDefaults.standard.set(timerSeconds, forKey: "cleaning.timer") }
    }

    private(set) var isActive = false
    private(set) var blockedKeys = 0
    private(set) var remaining: Int?
    private(set) var secureInputWarning = false
    private(set) var lastError: String?

    private let blocker = KeyboardBlocker()
    private var windows: [NSWindow] = []
    private var countdown: Task<Void, Never>?
    private var savedPresentation: NSApplication.PresentationOptions = []

    init() {
        blocker.onBlockedKey = { [weak self] in self?.blockedKeys += 1 }
    }

    static func describe(_ seconds: Int) -> String {
        seconds == 0 ? "Nessun limite" : seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
    }

    func start() {
        guard !isActive else { return }
        lastError = nil
        guard blocker.start() else {
            lastError = "macOS non permette di bloccare la tastiera: concedi Accessibilità a ToolKit in Impostazioni di Sistema, poi riprova."
            return
        }
        isActive = true
        blockedKeys = 0
        showCover()
        // The cover is ours: the app comes forward so no other app keeps a password field focused.
        NSApp.activate()
        secureInputWarning = KeyboardBlocker.secureInputIsOn
        if timerSeconds > 0 {
            remaining = timerSeconds
            countdown = Task { [weak self] in
                while let self, let left = self.remaining, left > 0 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, self.isActive else { return }
                    self.remaining = left - 1
                    self.secureInputWarning = KeyboardBlocker.secureInputIsOn
                }
                self?.stop()
            }
        } else {
            remaining = nil
        }
    }

    func stop() {
        countdown?.cancel()
        countdown = nil
        blocker.stop()
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        if isActive { NSApp.presentationOptions = savedPresentation }
        isActive = false
        remaining = nil
        secureInputWarning = false
    }

    // MARK: Cover windows

    private func showCover() {
        savedPresentation = NSApp.presentationOptions
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        let main = NSScreen.main ?? NSScreen.screens.first
        for screen in NSScreen.screens {
            let window = CoverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            window.backgroundColor = backdrop == .black ? .black : .white
            window.hasShadow = false
            window.animationBehavior = .none
            window.contentView = NSHostingView(rootView: CleaningCoverView(controller: self, showsControls: screen == main))
            window.setFrame(screen.frame, display: true)
            window.alphaValue = 0
            window.orderFrontRegardless()
            window.animator().alphaValue = 1
            if screen == main { window.makeKey() }
            windows.append(window)
        }
    }
}

/// Borderless windows normally refuse key status; the cover takes it so it sits above everything.
private final class CoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Swallows every keyboard event of the login session through an active Quartz event tap:
/// letters, modifiers, function keys and the media/brightness keys (system-defined events).
///
/// The tap exists only while cleaning mode is on and lives on the main run loop, so nothing
/// keeps running when the mode is off. If the app quits or crashes, macOS removes the tap with
/// the process, so the keyboard can never stay locked. Needs the Accessibility permission.
@MainActor
final class KeyboardBlocker {
    /// NX_SYSDEFINED: volume, brightness, play/pause, keyboard backlight, Mission Control keys.
    nonisolated static let systemDefinedType: UInt32 = 14
    private nonisolated static let mask: CGEventMask =
        (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) |
        (1 << CGEventType.flagsChanged.rawValue) | (1 << systemDefinedType)

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Called on the main thread for every swallowed key press (not for releases).
    var onBlockedKey: (() -> Void)?

    var isActive: Bool { tap != nil }

    /// Returns false when macOS refuses the tap, which means Accessibility is not granted.
    func start() -> Bool {
        guard tap == nil else { return true }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: Self.mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                // The tap always runs on the main run loop (see `start`).
                let kind = type.rawValue
                let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let specialDown = kind == KeyboardBlocker.systemDefinedType ? KeyboardBlocker.isSpecialKeyDown(event) : false
                let swallow = MainActor.assumeIsolated {
                    Unmanaged<KeyboardBlocker>.fromOpaque(refcon).takeUnretainedValue()
                        .handle(kind: kind, autorepeat: autorepeat, specialDown: specialDown)
                }
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: refcon)
        else { return false }
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = runLoopSource
        return true
    }

    func stop() {
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        tap = nil
        source = nil
    }

    /// True = the event is dropped.
    private func handle(kind: UInt32, autorepeat: Bool, specialDown: Bool) -> Bool {
        switch kind {
        case CGEventType.tapDisabledByTimeout.rawValue, CGEventType.tapDisabledByUserInput.rawValue:
            // macOS turns a slow tap off; turn it straight back on so no key slips through.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case CGEventType.keyDown.rawValue:
            if !autorepeat { onBlockedKey?() }
            return true
        case CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue:
            return true
        case Self.systemDefinedType:
            if specialDown { onBlockedKey?() }
            return true
        default:
            return false
        }
    }

    /// Subtype 8 carries the special keys; in data1, bits 8-15 are 0x0A on press, 0x0B on release.
    nonisolated static func isSpecialKeyDown(_ event: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        return (ns.data1 & 0xFF00) >> 8 == 0x0A
    }

    /// A password field or Terminal's Secure Keyboard Entry hides keys from every event tap.
    static var secureInputIsOn: Bool { IsSecureEventInputEnabled() }
}

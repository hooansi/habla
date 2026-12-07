import AppKit

/// Watches for the USER's own paste shortcut (Cmd+V, or Cmd+Shift+V for paste-and-match-style)
/// while a transcript sits borrowed on the clipboard. An ACTIVE tap (`.defaultTap`), though
/// the event is always passed on untouched: only an active tap holds the event until the
/// callback returns, so the handler runs BEFORE the front app reads the pasteboard for that
/// very paste. A listen-only tap looks equivalent but its callback races the app's own
/// handling - the VM test pasted the dictation a second time while the restore landed a
/// beat later. Armed only while a restore is pending (a few seconds per dictation), never
/// as a standing key listener. Needs Accessibility, like every event tap; when the tap
/// cannot be created the caller simply keeps the timer-based restore.
final class PasteShortcutTap {
    /// Called synchronously on the main thread when the user presses the paste shortcut.
    /// Keep it fast: the event stream waits for the callback to return.
    var onPasteShortcut: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// ANSI keycode for V. Layouts that move V (Dvorak and friends) are covered by the
    /// character check below; either signal counts.
    private static let vKeyCode: Int64 = 0x09

    func start() {
        guard tap == nil else { return }
        let mask = 1 << CGEventType.keyDown.rawValue
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<PasteShortcutTap>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handle(type: type, event: event)
            },
            userInfo: selfPtr) else { return }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        runLoopSource = nil
        tap = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables taps that stall; re-enable and pass the event on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        // Never react to the app's own synthetic paste keystroke.
        guard event.getIntegerValueField(.eventSourceUserData) != BareKeyTap.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }
        // A held shortcut autorepeats; the first press already restored.
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
            return Unmanaged.passUnretained(event)
        }
        // Most keys are not shortcuts at all; only pay for the character lookup then.
        guard event.flags.contains(.maskCommand) else { return Unmanaged.passUnretained(event) }
        if Self.isPasteShortcut(flags: event.flags,
                                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                characters: NSEvent(cgEvent: event)?.charactersIgnoringModifiers) {
            onPasteShortcut?()
        }
        return Unmanaged.passUnretained(event)
    }

    /// Command+V, with Shift allowed (paste and match style). Control or Option in the
    /// combo makes it some other shortcut. When the produced character is known it decides:
    /// it names the labeled V key on any layout, while the bare ANSI keycode would also
    /// match whatever character lives at the V position elsewhere (Cmd+"." on Dvorak is
    /// Cancel, not Paste). The keycode is the fallback for events with no character.
    static func isPasteShortcut(flags: CGEventFlags, keyCode: Int64, characters: String?) -> Bool {
        guard flags.contains(.maskCommand) else { return false }
        let others = flags.intersection([.maskControl, .maskAlternate])
        guard others.isEmpty else { return false }
        if let characters { return characters.lowercased() == "v" }
        return keyCode == vKeyCode
    }

    deinit { stop() }
}

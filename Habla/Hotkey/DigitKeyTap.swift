import AppKit

/// While dictation runs, bare number keys 1-9 select the post-processing mode for the
/// finished transcript. The tap swallows only those keys. All other keys pass through.
final class DigitKeyTap {
    var onDigit: ((Int) -> Void)?

    /// Modifier flags a push-to-talk trigger holds down while you dictate (Right Command,
    /// or the modifiers in a chord like Control-Option-Space). These are subtracted before
    /// the bare-key check so a digit pressed mid-sentence still switches modes even though
    /// the trigger key is physically held.
    var heldModifiers: CGEventFlags = []

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// ANSI keycodes for the digit row, 1...9, plus the numeric keypad
    /// (83...92). Keypad 0 (82) selects no mode and still types.
    private static let digitCodes: [Int64: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 91: 6, 89: 7, 90: 8, 92: 9,
    ]

    /// The digit a press selects. Nil sends the press to the focused app.
    static func digit(forKeyCode keyCode: Int64, flags: CGEventFlags, heldModifiers: CGEventFlags) -> Int? {
        let mods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        return flags.intersection(mods).subtracting(heldModifiers).isEmpty ? digitCodes[keyCode] : nil
    }

    /// Returns false when the tap cannot be created (no Accessibility
    /// trust): digits then type into the target app instead of switching
    /// modes, so the caller logs it instead of failing silently.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<DigitKeyTap>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handle(type: type, event: event)
            },
            userInfo: selfPtr) else { return false }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        runLoopSource = nil
        tap = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable if the system paused the tap (timeout / user input protection).
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
        // Our own synthetic events (live typing, paste keystrokes) must pass straight through -
        // otherwise a live-typed digit would be swallowed as a mode-switch.
        guard event.getIntegerValueField(.eventSourceUserData) != BareKeyTap.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let digit = Self.digit(forKeyCode: keyCode, flags: event.flags,
                                     heldModifiers: heldModifiers)
        else { return Unmanaged.passUnretained(event) }
        if type == .keyDown {
            let d = digit
            DispatchQueue.main.async { [weak self] in self?.onDigit?(d) }
        }
        return nil   // swallow both down and up so nothing reaches the focused app
    }
}

import AppKit

/// Escape cancel for hold-mode dictation. The Carbon bare-Escape hotkey matches
/// modifiers exactly, so it never fires while a push-to-talk trigger (Right
/// Command, a held chord) is down. This tap covers only that case: Escape
/// pressed with modifiers held, where every held modifier belongs to the
/// trigger. Bare Escape stays with Carbon, which also receives synthetic
/// session-level posts this HID tap cannot see.
final class EscapeKeyTap {
    var onEscape: (() -> Void)?
    /// Modifier flags the push-to-talk trigger holds (see DigitKeyTap).
    var heldModifiers: CGEventFlags = []

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    static let escapeKeyCode: Int64 = 53

    /// True when this tap owns the press: Escape, a trigger modifier held, and
    /// no other modifier. Bare Escape returns false (Carbon's job); Escape with
    /// an unrelated modifier returns false (the focused app's business).
    static func handlesEscape(keyCode: Int64, flags: CGEventFlags, heldModifiers: CGEventFlags) -> Bool {
        guard keyCode == escapeKeyCode else { return false }
        let mods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let held = flags.intersection(mods)
        guard !held.isEmpty else { return false }
        return held.subtracting(heldModifiers).isEmpty
    }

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
                let monitor = Unmanaged<EscapeKeyTap>.fromOpaque(refcon).takeUnretainedValue()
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
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
        guard event.getIntegerValueField(.eventSourceUserData) != BareKeyTap.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard Self.handlesEscape(keyCode: keyCode, flags: event.flags, heldModifiers: heldModifiers) else {
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown {
            // A held Escape autorepeats; only the first press counts.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            DispatchQueue.main.async { [weak self] in self?.onEscape?() }
        }
        return nil   // swallow down and up, as with the digit tap
    }

    deinit { stop() }
}

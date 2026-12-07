import AppKit

final class PasteShortcutTap {

    var onPasteShortcut: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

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

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        guard event.getIntegerValueField(.eventSourceUserData) != BareKeyTap.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }

        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
            return Unmanaged.passUnretained(event)
        }

        guard event.flags.contains(.maskCommand) else { return Unmanaged.passUnretained(event) }
        if Self.isPasteShortcut(flags: event.flags,
                                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                characters: NSEvent(cgEvent: event)?.charactersIgnoringModifiers) {
            onPasteShortcut?()
        }
        return Unmanaged.passUnretained(event)
    }

    static func isPasteShortcut(flags: CGEventFlags, keyCode: Int64, characters: String?) -> Bool {
        guard flags.contains(.maskCommand) else { return false }
        let others = flags.intersection([.maskControl, .maskAlternate])
        guard others.isEmpty else { return false }
        if let characters { return characters.lowercased() == "v" }
        return keyCode == vKeyCode
    }

    deinit { stop() }
}

import AppKit
import Carbon.HIToolbox

@MainActor
enum TextInserter {
    static var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

    enum DeliveryOutcome: Equatable {

        case inserted

        case copied

        case copiedNoPasteTarget
    }

    enum Route: Equatable {

        case copyOnly

        case typeIn

        case pasteIn
    }

    static func route(method: InsertionMethod, secureInput: Bool) -> Route {
        switch method {
        case .clipboardOnly: return .copyOnly
        case .type: return .typeIn
        case .paste: return secureInput ? .typeIn : .pasteIn
        }
    }

    @discardableResult
    static func deliver(_ text: String,
                        target: OutputTarget,
                        method: InsertionMethod,
                        restoreClipboard: Bool,
                        presurround: InsertionContext.Surround? = nil) async -> DeliveryOutcome {
        guard !text.isEmpty else { return .copied }
        guard target != .clipboardOnly else { setClipboard(text); return .copied }
        return await insert(text, method: method, restoreClipboard: restoreClipboard,
                            submit: target == .sendAndSubmit, presurround: presurround)
    }

    static func setClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static var adaptToSurroundings: () -> Bool = { false }

    static private(set) var lastDelivered: String?

    private static func insert(_ text: String, method: InsertionMethod, restoreClipboard: Bool, submit: Bool, presurround: InsertionContext.Surround? = nil) async -> DeliveryOutcome {

        if method != .clipboardOnly, !isSecureInputActive,
           InsertionContext.pasteDestination() == .notEditable {
            yapdiag("insert: no editable focus in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") - copied to clipboard instead")
            setClipboard(text)
            lastDelivered = text
            return .copiedNoPasteTarget
        }

        let text = adaptToSurroundings() ? await InsertionContext.adapted(text, presurround: presurround) : text

        lastDelivered = text
        switch route(method: method, secureInput: isSecureInputActive) {
        case .copyOnly:
            setClipboard(text)
            return .copied
        case .typeIn:
            if method == .paste { yapdiag("insert: paste->typeString (SecureInput ON)") }
            typeString(text)
        case .pasteIn:
            yapdiag("insert: paste (AXTrusted=\(AXIsProcessTrusted()))")
            paste(text, restoreClipboard: restoreClipboard)
        }
        if submit { pressReturn() }
        return .inserted
    }

    nonisolated(unsafe) static var ownWriteChangeCount: Int = -1
    nonisolated static func noteOwnWrite(_ pb: NSPasteboard) { ownWriteChangeCount = pb.changeCount }

    final class ClipboardLoan {
        let snapshot: PasteboardSnapshot
        let text: String
        let token: Int
        let pastedAt = Date()

        init(snapshot: PasteboardSnapshot, text: String, token: Int) {
            self.snapshot = snapshot
            self.text = text
            self.token = token
        }

        var stillBorrowed: Bool {
            let pb = NSPasteboard.general
            return Self.stillBorrowed(changeCount: pb.changeCount, token: token,
                                      currentString: pb.string(forType: .string), text: text)
        }

        static func stillBorrowed(changeCount: Int, token: Int, currentString: String?, text: String) -> Bool {
            changeCount == token || currentString == text
        }

        static let earlyFloor: TimeInterval = 0.35
        var canRestoreEarly: Bool {
            Self.canRestoreEarly(elapsed: Date().timeIntervalSince(pastedAt), stillBorrowed: stillBorrowed)
        }
        static func canRestoreEarly(elapsed: TimeInterval, stillBorrowed: Bool) -> Bool {
            stillBorrowed && elapsed >= earlyFloor
        }
    }

    private static let restoreDelay: TimeInterval = 1.5
    private static var loan: ClipboardLoan?

    private static let pasteShortcutTap = PasteShortcutTap()
    private static var pasteShortcutTapWired = false

    private static func openLoan(_ new: ClipboardLoan) {
        loan = new
        if !pasteShortcutTapWired {
            pasteShortcutTapWired = true

            pasteShortcutTap.onPasteShortcut = { MainActor.assumeIsolated { restoreEarlyForUserPaste() } }
        }
        pasteShortcutTap.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            attemptTimedRestore(new, retry: true)
        }
    }

    @discardableResult
    private static func settle(_ l: ClipboardLoan, write: Bool) -> Bool {
        guard loan === l else { return false }
        loan = nil
        pasteShortcutTap.stop()
        if write { l.snapshot.write(to: .general) }
        return true
    }

    private static func restoreEarlyForUserPaste() {
        guard let l = loan, l.canRestoreEarly, settle(l, write: true) else { return }
        yapdiag("insert: clipboard restored early on the user's paste shortcut")
    }

    private static func attemptTimedRestore(_ l: ClipboardLoan, retry: Bool) {
        guard loan === l else { return }
        if l.stillBorrowed {
            settle(l, write: true)
        } else if retry {

            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                attemptTimedRestore(l, retry: false)
            }
        } else {
            settle(l, write: false)
        }
    }

    private static func paste(_ text: String, restoreClipboard: Bool) {
        let pb = NSPasteboard.general

        let snapshot = restoreClipboard ? PasteboardSnapshot.capture(pb) : nil
        pb.clearContents()
        pb.setString(text, forType: .string)

        if pb.string(forType: .string) != text {
            pb.clearContents()
            pb.setString(text, forType: .string)
            yapdiag("insert: clipboard was clobbered before paste - re-asserted the transcript")
        }
        let borrowedToken = pb.changeCount
        noteOwnWrite(pb)
        postKey(0x09, flags: .maskCommand)
        if let snapshot {

            let thisLoan = ClipboardLoan(snapshot: snapshot, text: text, token: borrowedToken)
            openLoan(thisLoan)

            if InsertionContext.isBrowser(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") {
                var repasted = false
                func watch(_ left: Int) {

                    guard left > 0, !repasted, loan === thisLoan else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        let pb = NSPasteboard.general

                        if pb.changeCount != borrowedToken, pb.string(forType: .string) == "" {
                            repasted = true
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                            noteOwnWrite(pb)
                            postKey(0x09, flags: .maskCommand)
                            yapdiag("insert: clipboard was wiped by a late empty copy after the paste - pasted again")
                            return
                        }
                        watch(left - 1)
                    }
                }
                watch(24)
            }
        }
    }

    static func typeLive(_ delta: String) {
        guard !delta.isEmpty else { return }
        typeString(delta)
    }

    private static func typeString(_ text: String) {
        guard !text.isEmpty else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            postPair(source: source, unicode: Array(units[index..<min(index + 20, units.count)]))
            index += 20
        }
    }

    static func deleteBackward(count: Int) {
        guard count > 0 else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<count {
            postPair(source: source, key: 0x33)
            usleep(3_000)
        }
    }

    static func postCopy() { postKey(0x08, flags: .maskCommand) }

    private static func pressReturn() { postKey(0x24, flags: []) }

    static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {

        postPair(source: CGEventSource(stateID: .combinedSessionState),
                 key: keyCode, flags: flags, betweenMicros: 8_000)
    }

    private static func postPair(source: CGEventSource?, key: CGKeyCode = 0,
                                 flags: CGEventFlags = [], unicode: [UniChar]? = nil,
                                 betweenMicros: useconds_t = 0) {
        for down in [true, false] {
            if !down, betweenMicros > 0 { usleep(betweenMicros) }
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            e.flags = flags
            if let unicode {
                e.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode)
            }
            e.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
    }
}

import AppKit
import Carbon.HIToolbox

/// Delivers final text to the focused app. Default path is a synthesized Cmd+V paste
/// with clipboard save/restore (works in terminals, editors, Electron). Falls back to
/// character typing when Secure Input is active (e.g. password fields) or when the user
/// prefers it.
@MainActor
enum TextInserter {
    static var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

    /// What a delivery actually did, so callers can report it honestly.
    enum DeliveryOutcome: Equatable {
        /// The text went out as keystrokes (paste or typing) to the focused app.
        case inserted
        /// The text is on the clipboard, as asked (clipboard-only target or method).
        case copied
        /// Insertion was asked for, but focus sits on a non-text surface (the
        /// desktop, a web page with no input focused), where a paste inserts
        /// nothing. The text is on the clipboard instead, and it STAYS there:
        /// no clipboard restore may follow, or the text exists nowhere.
        case copiedNoPasteTarget
    }

    /// How text physically goes out, after target, method, and Secure Input are
    /// resolved. One decision, made once (see `route`), instead of a switch per layer.
    enum Route: Equatable {
        /// Clipboard only; no keys are posted.
        case copyOnly
        /// Character typing (also the paste fallback while Secure Input is on).
        case typeIn
        /// Clipboard borrow + synthetic Cmd+V.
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

    // MARK: - Private

    /// Set by the app at launch; read at insert time so the adapt step is user-controlled.
    static var adaptToSurroundings: () -> Bool = { false }
    /// The exact text the last insert put on screen (post-adaptation). Main-actor only.
    static private(set) var lastDelivered: String?

    private static func insert(_ text: String, method: InsertionMethod, restoreClipboard: Bool, submit: Bool, presurround: InsertionContext.Surround? = nil) async -> DeliveryOutcome {
        // NOWHERE-TO-PASTE GATE, before any key is posted: when focus positively sits
        // on a non-text surface (desktop, a page with no input clicked, a file list),
        // Cmd+V inserts nothing and typing is worse (it drives type-selection in a
        // list). Worse still, the clipboard restore after a "paste" then removes the
        // transcript from the clipboard, so the words exist only in History. Keep the
        // text on the clipboard and let the caller say so. `.unknown` destinations
        // (no focused element, odd Electron surfaces) paste exactly as before, and a
        // Secure Input field, whose AX surface may be unreadable, is never gated.
        if method != .clipboardOnly, !isSecureInputActive,
           InsertionContext.pasteDestination() == .notEditable {
            yapdiag("insert: no editable focus in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") - copied to clipboard instead")
            setClipboard(text)
            lastDelivered = text
            return .copiedNoPasteTarget
        }
        // CONTEXT-AWARE INSERTION: fit the transcript into the sentence it lands in
        // (lowercase mid-sentence starts, spacing, trailing period) - deterministic AX
        // read of the focused field, no-op when the app exposes no text. Async: the
        // sandbox key-sim read awaits instead of blocking, so the panel keeps animating.
        let text = adaptToSurroundings() ? await InsertionContext.adapted(text, presurround: presurround) : text
        // What actually landed, AFTER adaptation - the only string a later "scratch that"
        // can delete by length (adapt can add or drop a space or a period).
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

    /// changeCount of the last pasteboard write THIS app made (a transcript going out, or
    /// the user's clipboard being restored moments later). Selection capture ignores a
    /// change that is merely one of ours, so a delayed restore can never pass for a copy.
    nonisolated(unsafe) static var ownWriteChangeCount: Int = -1
    nonisolated static func noteOwnWrite(_ pb: NSPasteboard) { ownWriteChangeCount = pb.changeCount }

    // MARK: - Clipboard restore

    /// The transcript currently borrowed against the user's clipboard: their snapshot,
    /// taken just before the paste, to write back once the paste has surely landed. One
    /// loan at a time; object identity is the "still current" test, so a stale timer
    /// from a superseded paste can never restore.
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

        /// True while the pasteboard still holds the borrowed transcript. A changed
        /// changeCount alone does not mean a user copy - many apps rewrite the
        /// pasteboard while handling the paste itself.
        var stillBorrowed: Bool {
            let pb = NSPasteboard.general
            return Self.stillBorrowed(changeCount: pb.changeCount, token: token,
                                      currentString: pb.string(forType: .string), text: text)
        }

        static func stillBorrowed(changeCount: Int, token: Int, currentString: String?, text: String) -> Bool {
            changeCount == token || currentString == text
        }

        /// An early (user-shortcut) restore never fires sooner than this after the
        /// paste: the target still needs a beat to read the board for OUR paste.
        static let earlyFloor: TimeInterval = 0.35
        var canRestoreEarly: Bool {
            Self.canRestoreEarly(elapsed: Date().timeIntervalSince(pastedAt), stillBorrowed: stillBorrowed)
        }
        static func canRestoreEarly(elapsed: TimeInterval, stillBorrowed: Bool) -> Bool {
            stillBorrowed && elapsed >= earlyFloor
        }
    }

    /// The timer restore waits this long after the paste (see `paste` for why).
    private static let restoreDelay: TimeInterval = 1.5
    private static var loan: ClipboardLoan?

    /// Watches for the user's own paste shortcut while a loan is open. Set up on first
    /// use; started and stopped around each loan.
    private static let pasteShortcutTap = PasteShortcutTap()
    private static var pasteShortcutTapWired = false

    private static func openLoan(_ new: ClipboardLoan) {
        loan = new
        if !pasteShortcutTapWired {
            pasteShortcutTapWired = true
            // The tap callback runs on the main thread (its source sits on the main
            // runloop), so entering the main actor synchronously is sound - and must
            // be synchronous, or the keystroke reaches the app before the restore.
            pasteShortcutTap.onPasteShortcut = { MainActor.assumeIsolated { restoreEarlyForUserPaste() } }
        }
        pasteShortcutTap.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            attemptTimedRestore(new, retry: true)
        }
    }

    /// Settle `l` if it is still the open loan: write the user's clipboard back when
    /// `write` (the board still holds our text), close either way. false = superseded.
    @discardableResult
    private static func settle(_ l: ClipboardLoan, write: Bool) -> Bool {
        guard loan === l else { return false }
        loan = nil
        pasteShortcutTap.stop()
        if write { l.snapshot.write(to: .general) }
        return true
    }

    /// The user pressed Cmd+V while a loan was open: restore inline in the tap
    /// callback, before that keystroke's paste reads the board. When the board is no
    /// longer borrowed (they copied something new), their paste already does what they
    /// mean and the timer stays in charge of the rest.
    private static func restoreEarlyForUserPaste() {
        guard let l = loan, l.canRestoreEarly, settle(l, write: true) else { return }
        yapdiag("insert: clipboard restored early on the user's paste shortcut")
    }

    private static func attemptTimedRestore(_ l: ClipboardLoan, retry: Bool) {
        guard loan === l else { return }
        if l.stillBorrowed {
            settle(l, write: true)
        } else if retry {
            // One second chance: the target may still be mid-paste-normalization.
            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                attemptTimedRestore(l, retry: false)
            }
        } else {
            settle(l, write: false)   // the user copied something new - leave it
        }
    }

    private static func paste(_ text: String, restoreClipboard: Bool) {
        let pb = NSPasteboard.general
        // Snapshot the WHOLE clipboard (images, files, RTF, every type) - not just plain text -
        // so restoring can't drop a copied picture or file the way a text-only save does.
        let snapshot = restoreClipboard ? PasteboardSnapshot.capture(pb) : nil
        pb.clearContents()
        pb.setString(text, forType: .string)
        // VERIFY before pressing paste. If a stray synthetic Cmd+C from the surround read
        // lands in this window it silently replaces our transcript with the target's own
        // selection, and Cmd+V then pastes that. Cheap to re-assert; catastrophic to skip.
        if pb.string(forType: .string) != text {
            pb.clearContents()
            pb.setString(text, forType: .string)
            yapdiag("insert: clipboard was clobbered before paste - re-asserted the transcript")
        }
        let borrowedToken = pb.changeCount
        noteOwnWrite(pb)
        postKey(0x09, flags: .maskCommand)   // Cmd+V
        if let snapshot {
            // REAL DATA ON THE PASTEBOARD, ALWAYS. Promised data (NSPasteboardItemDataProvider)
            // is the only way to learn the exact moment a paste lands, and it was tried twice
            // for that reason. It costs too much: the pasting app has to call BACK into this
            // process for the bytes instead of reading what is already there, so every paste
            // waits on our main thread and the delay is plainly felt. Handing the transcript
            // over as real bytes keeps pasting instant, which matters far more than shaving a
            // second off returning the clipboard.
            //
            // The timer restore waits 1.5s, not 0.3s: a busy target app (Electron, or the CPU
            // still hot from transcription) can read the pasteboard AFTER a 0.3s restore and
            // paste the OLD clipboard - the classic "sometimes it just doesn't paste". But a
            // flat 1.5s window has its own tell: paste within it and you get your dictation
            // again instead of the thing you copied (2026-12-07 report, T3 Code). So the
            // user's OWN paste shortcut restores early, inline before that keystroke's paste
            // reads the board; the timer stays as the backstop for menu pastes and for
            // users who never paste at all.
            let thisLoan = ClipboardLoan(snapshot: snapshot, text: text, token: borrowedToken)
            openLoan(thisLoan)
            // A browser can service a leftover Cmd+C from the surround read AFTER the
            // transcript was loaded: its empty copy wipes the clipboard, and the Cmd+V it
            // handles next pastes nothing (Gmail in Safari 2026-10-21; Chrome reports). An
            // EMPTY clipboard this soon after our paste can only be that, so put the
            // transcript back and paste once more: the first paste put nothing in.
            if InsertionContext.isBrowser(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") {
                var repasted = false
                func watch(_ left: Int) {
                    // Stop once this paste's loan has settled (early, timed, or
                    // superseded): an empty string from the RESTORED clipboard is the
                    // user's own content, not a wiped transcript to paste again.
                    guard left > 0, !repasted, loan === thisLoan else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        let pb = NSPasteboard.general
                        // Exactly an empty STRING: a copied image or file (no string at all)
                        // is the user's own copy and must never trigger a second paste.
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
                watch(24)   // ~1.2 s, inside the 1.5 s restore window
            }
        }
    }

    /// Type a literal string by posting keyboard events whose characters are set with
    /// keyboardSetUnicodeString, in 20-UTF-16-unit chunks (the API's per-event limit). This is
    /// the same approach as a per-character input simulator - posting per-character instead drops
    /// and reorders characters under load, which is why fast typing came out garbled. Chunking
    /// keeps capitals, symbols, emoji, and non-Latin text intact because the characters bypass
    /// keycode translation entirely.
    /// Live typing: type a small newly-finalized delta at the cursor WHILE dictation continues.
    /// Uses the character-typing path (no clipboard involvement, so the user's clipboard is
    /// never churned mid-sentence). Deltas are short, so per-event cost stays negligible.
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

    /// Delete `count` characters behind the cursor (quick edit: "scratch that"). Posted as
    /// individual Delete presses with a short gap so target apps register every one; capped
    /// by callers to keep the worst case brief.
    static func deleteBackward(count: Int) {
        guard count > 0 else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<count {
            postPair(source: source, key: 0x33)   // Delete
            usleep(3_000)
        }
    }

    /// Post Cmd-C to copy the current selection (used by the selection editor).
    static func postCopy() { postKey(0x08, flags: .maskCommand) }   // Cmd+C

    private static func pressReturn() { postKey(0x24, flags: []) }   // Return

    /// Internal (not private): InsertionContext's sandbox-safe context read drives the
    /// caret with these to select-and-copy the words around the cursor.
    static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        // A real keypress has width. Zero-interval synthetic down/up pairs get coalesced or
        // dropped by some apps' event loops; 8 ms between the pair makes it unmissable.
        postPair(source: CGEventSource(stateID: .combinedSessionState),
                 key: keyCode, flags: flags, betweenMicros: 8_000)
    }

    /// One stamped key down/up pair: every synthetic key this app posts goes through
    /// here, so the hotkey taps' synthetic marker and posting location exist once.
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


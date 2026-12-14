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
        /// Insertion was asked for, but Accessibility trust is missing.
        /// macOS drops synthetic keys without trust, so no paste or type
        /// can land in another app. The text is on the clipboard instead,
        /// and it STAYS there: no restore may follow. This case names the
        /// cause; `.copiedNoPasteTarget` blames the target surface.
        case copiedNeedsAccessibility
    }

    @discardableResult
    static func deliver(_ text: String,
                        target: OutputTarget,
                        method: InsertionMethod,
                        restoreClipboard: Bool,
                        presurround: InsertionContext.Surround? = nil,
                        expectedFrontmostPID: Int32? = nil) async -> DeliveryOutcome {
        guard !text.isEmpty else { return .copied }
        switch target {
        case .clipboardOnly:
            setClipboard(text)
            return .copied
        case .insertAtCursor:
            return await insert(text, method: method, restoreClipboard: restoreClipboard, submit: false, presurround: presurround, expectedFrontmostPID: expectedFrontmostPID)
        case .sendAndSubmit:
            return await insert(text, method: method, restoreClipboard: restoreClipboard, submit: true, presurround: presurround, expectedFrontmostPID: expectedFrontmostPID)
        }
    }

    /// Whether keys may be posted right now, as a pure pid decision — the
    /// post-time twin of `DictationController.canPaste`. With an expected
    /// target, exactly that app must be frontmost; without one, any app but
    /// Habla itself may receive the keys. Callers verify focus BEFORE
    /// delivery prep, but prep awaits (the paste-destination probe, the
    /// surround adapt) can run long — the probe alone stalled 12–97 s in
    /// the QA4 lane — so the check that counts is the one at posting time.
    nonisolated static func frontmostAllowsPost(frontmostPID: Int32?, expectedPID: Int32?, selfPID: Int32) -> Bool {
        if let expectedPID { return frontmostPID == expectedPID }
        guard let frontmostPID else { return false }
        return frontmostPID != selfPID
    }

    /// Whether synthetic keys may land at all, as a pure trust decision.
    /// Without Accessibility trust macOS silently drops posted keys, so a
    /// paste or a type delivers nothing while looking delivered. A
    /// clipboard-only method posts no keys and needs no trust.
    nonisolated static func canPostKeys(accessibilityTrusted: Bool, method: InsertionMethod) -> Bool {
        method == .clipboardOnly || accessibilityTrusted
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

    private static func insert(_ text: String, method: InsertionMethod, restoreClipboard: Bool, submit: Bool, presurround: InsertionContext.Surround? = nil, expectedFrontmostPID: Int32? = nil) async -> DeliveryOutcome {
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
            yapdiag("insert: no editable focus in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) expected=\(expectedFrontmostPID ?? -1) - copied to clipboard instead")
            setClipboard(text)
            lastDelivered = text
            return .copiedNoPasteTarget
        }
        // CONTEXT-AWARE INSERTION: fit the transcript into the sentence it lands in
        // (lowercase mid-sentence starts, spacing, trailing period) - deterministic AX
        // read of the focused field, no-op when the app exposes no text. Async: the
        // sandbox key-sim read awaits instead of blocking, so the panel keeps animating.
        let text = adaptToSurroundings() ? await InsertionContext.adapted(text, presurround: presurround) : text
        // POST-TIME FRONTMOST GATE: every await above (the destination probe,
        // the adapt read) is time in which focus can drift — the probe alone
        // stalled for over a minute in the QA4 lane. Callers verified focus
        // before delivery; this re-checks at the moment keys would post, so a
        // drifted focus keeps the text on the clipboard (no restore follows on
        // this path) instead of posting into the wrong window and recording
        // "pasted". Clipboard-only delivery posts no keys and skips the gate.
        if method != .clipboardOnly,
           !frontmostAllowsPost(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                expectedPID: expectedFrontmostPID,
                                selfPID: ProcessInfo.processInfo.processIdentifier) {
            yapdiag("insert: frontmost drifted before posting (front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil") pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) expected=\(expectedFrontmostPID ?? -1)) - copied to clipboard instead")
            setClipboard(text)
            lastDelivered = text
            return .copiedNoPasteTarget
        }
        // ACCESSIBILITY GATE: without trust, macOS drops the posted keys.
        // The paste or type below would land nowhere, yet this path used
        // to return `.inserted` and the caller recorded `pasted` (QA7 M1:
        // Insert Last into TextEdit, diag `AXTrusted=false`, document
        // unchanged, outcome flipped to pasted). `finish()` gated before
        // delivery and stayed honest; the re-insert paths did not. Gate
        // here, at the source, so every caller is honest. The text stays
        // on the clipboard; no restore follows on this path.
        if !canPostKeys(accessibilityTrusted: AXIsProcessTrusted(), method: method) {
            yapdiag("insert: no Accessibility trust; keys would be dropped - copied to clipboard instead")
            setClipboard(text)
            lastDelivered = text
            return .copiedNeedsAccessibility
        }
        // POST-TIME REACTIVATION (QA9 classic2): every await above (the surround
        // read, the settle, the destination probe) is time in which the target
        // can stay frontmost-app yet lose its live key window; keys posted then
        // land nowhere while the delivery still records "pasted" (lane proof:
        // classic read keys landed, the paste after them did not, helper keys
        // landed throughout; the palette path landed because it posts within
        // ~45 ms of its own activation). Re-assert activation immediately
        // before posting, for a known non-self target only, with the palette
        // settle, so the keystrokes post into the re-asserted window. The
        // frontmost gate above already refused on drift, so this never
        // activates a wrong app.
        if method != .clipboardOnly, let expectedFrontmostPID,
           let targetApp = NSRunningApplication(processIdentifier: expectedFrontmostPID),
           targetApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: targetApp) }
            targetApp.activate(options: [.activateIgnoringOtherApps])
            try? await Task.sleep(nanoseconds: 40_000_000)
            yapdiag("insert: post-time reactivation pid=\(expectedFrontmostPID)")
        }
        // What actually landed, AFTER adaptation - the only string a later "scratch that"
        // can delete by length (adapt can add or drop a space or a period).
        lastDelivered = text
        switch method {
        case .clipboardOnly:
            setClipboard(text)
            return .copied
        case .type:
            typeString(text)
            if submit { pressReturn() }
            return .inserted
        case .paste:
            if isSecureInputActive {
                yapdiag("insert: paste->typeString (SecureInput ON)")
                typeString(text)          // paste is unreliable while Secure Input is on
            } else {
                yapdiag("insert: paste (AXTrusted=\(AXIsProcessTrusted()))")
                paste(text, restoreClipboard: restoreClipboard, expectedFrontmostPID: expectedFrontmostPID)
            }
            if submit { pressReturn() }
            return .inserted
        }
    }

    /// changeCount of the last pasteboard write THIS app made (a transcript going out, or
    /// the user's clipboard being restored moments later). Selection capture ignores a
    /// change that is merely one of ours, so a delayed restore can never pass for a copy.
    nonisolated(unsafe) static var ownWriteChangeCount: Int = -1
    nonisolated static func noteOwnWrite(_ pb: NSPasteboard) { ownWriteChangeCount = pb.changeCount }

    // MARK: - Clipboard restore

    /// A clipboard restore waiting to happen: the snapshot taken just before a paste put
    /// the transcript on the pasteboard, to be written back once the paste has surely
    /// landed. At most one is pending; a new paste supersedes the old one.
    private struct PendingRestore {
        let id: Int
        let snapshot: PasteboardSnapshot
        let text: String
        let borrowedToken: Int
        let pastedAt: Date
    }
    private static var pendingRestore: PendingRestore?
    private static var nextRestoreID = 0

    /// Watches for the user's own paste shortcut while a restore is pending. Set up on
    /// first use; started and stopped around each pending restore.
    private static let pasteShortcutTap = PasteShortcutTap()
    private static var pasteShortcutTapWired = false

    /// The timer restore waits this long after the paste (see `paste` for why).
    private static let restoreDelay: TimeInterval = 1.5
    /// An early, shortcut-triggered restore never fires sooner than this after the paste:
    /// the target app still needs a beat to read the pasteboard for OUR paste. A user who
    /// presses Cmd+V has seen the text land, which is itself proof the read happened, so
    /// past this floor restoring first is safe (tested: 0.3 s unconditional was not).
    static let earlyRestoreFloor: TimeInterval = 0.35

    /// True when the pasteboard still holds the borrowed transcript, so writing the
    /// snapshot back cannot clobber anything the user copied in the meantime. SMART on
    /// purpose: a changed changeCount alone does not mean a user copy - many apps rewrite
    /// the pasteboard while handling the paste itself.
    static func clipboardStillBorrowed(changeCount: Int, borrowedToken: Int, currentString: String?, text: String) -> Bool {
        changeCount == borrowedToken || currentString == text
    }

    /// One tick of the post-paste empty-copy watch. `paste()` runs this
    /// for up to 24 ticks. `.repaste` is the only step that posts a second
    /// Cmd+V. `.wait` stays armed. `.stop` ends the watch.
    enum LateEmptyCopyAction: Equatable {
        case stop
        case wait
        case repaste
    }

    /// True when a wiped clipboard should receive the transcript again.
    /// A browser writes an empty string for a copy with no selection, and
    /// that write can land after the transcript is on the pasteboard.
    /// Other apps do not get a second paste. An Electron editor can clear
    /// the pasteboard after a paste that already landed, and a second
    /// Cmd+V then removes that text (T3 Code, 2026-12-13). A nil string is
    /// a copied image or file, not an empty copy.
    nonisolated static func shouldRepasteWipedClipboard(isBrowser: Bool, changeCount: Int, borrowedToken: Int, currentString: String?) -> Bool {
        guard isBrowser, changeCount != borrowedToken else { return false }
        return currentString == ""
    }

    /// The decision one watch tick makes. `paste()` calls this both before
    /// it schedules the tick and after it reads the pasteboard, so a test
    /// can walk the same steps the app walks.
    nonisolated static func lateEmptyCopyAction(
        ticksLeft: Int,
        alreadyRepasted: Bool,
        restoreStillThisPaste: Bool,
        isBrowser: Bool,
        changeCount: Int,
        borrowedToken: Int,
        currentString: String?,
        frontmostAllowsPost: Bool
    ) -> LateEmptyCopyAction {
        guard ticksLeft > 0, !alreadyRepasted, restoreStillThisPaste else { return .stop }
        guard shouldRepasteWipedClipboard(
            isBrowser: isBrowser, changeCount: changeCount,
            borrowedToken: borrowedToken, currentString: currentString) else { return .wait }
        // Focus moved. Stay armed and try the next tick. A second paste
        // into the wrong app is worse than a missed retry.
        return frontmostAllowsPost ? .repaste : .wait
    }

    /// An early restore needs a pending entry old enough to be past the floor, with the
    /// clipboard still borrowed. Anything else leaves the timer restore in charge.
    static func canRestoreEarly(elapsed: TimeInterval, stillBorrowed: Bool, hasPending: Bool) -> Bool {
        hasPending && stillBorrowed && elapsed >= earlyRestoreFloor
    }

    /// The user pressed Cmd+V themselves while a restore was pending: restore NOW, inline
    /// in the event-tap callback, so the paste that keystroke is about to cause reads
    /// their own clipboard - not the transcript they dictated seconds ago. When the
    /// clipboard is no longer borrowed (they copied something new), their paste already
    /// does what they mean; the timer path stays in charge of the rest.
    private static func restoreEarlyForUserPaste() {
        guard let pending = pendingRestore else { return }
        let pb = NSPasteboard.general
        let stillBorrowed = clipboardStillBorrowed(
            changeCount: pb.changeCount, borrowedToken: pending.borrowedToken,
            currentString: pb.string(forType: .string), text: pending.text)
        guard canRestoreEarly(elapsed: Date().timeIntervalSince(pending.pastedAt),
                              stillBorrowed: stillBorrowed, hasPending: true) else { return }
        pendingRestore = nil
        pasteShortcutTap.stop()
        pending.snapshot.write(to: pb)
        yapdiag("insert: clipboard restored early on the user's paste shortcut")
    }

    /// Timer attempt for one pending restore. `id` ties the closure to its entry: a newer
    /// paste supersedes, and a superseded timer must never restore its stale snapshot.
    private static func attemptTimedRestore(id: Int, retry: Bool) {
        guard let pending = pendingRestore, pending.id == id else { return }
        let pb = NSPasteboard.general
        let stillBorrowed = clipboardStillBorrowed(
            changeCount: pb.changeCount, borrowedToken: pending.borrowedToken,
            currentString: pb.string(forType: .string), text: pending.text)
        if stillBorrowed {
            pendingRestore = nil
            pasteShortcutTap.stop()
            pending.snapshot.write(to: pb)
        } else if retry {
            // One second chance: the target may still be mid-paste-normalization.
            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                attemptTimedRestore(id: id, retry: false)
            }
        } else {
            // The user genuinely copied something new - leave it alone for good.
            pendingRestore = nil
            pasteShortcutTap.stop()
        }
    }

    private static func paste(_ text: String, restoreClipboard: Bool, expectedFrontmostPID: Int32? = nil) {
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
        flushEventTapChain()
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
            nextRestoreID += 1
            let restoreID = nextRestoreID
            pendingRestore = PendingRestore(
                id: restoreID, snapshot: snapshot, text: text,
                borrowedToken: borrowedToken, pastedAt: Date())
            if !pasteShortcutTapWired {
                pasteShortcutTapWired = true
                // The tap callback runs on the main thread (its source sits on the main
                // runloop), so entering the main actor synchronously is sound - and must
                // be synchronous, or the keystroke reaches the app before the restore.
                pasteShortcutTap.onPasteShortcut = {
                    MainActor.assumeIsolated { restoreEarlyForUserPaste() }
                }
            }
            pasteShortcutTap.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                attemptTimedRestore(id: restoreID, retry: true)
            }
            // A browser can service a leftover Cmd+C from the surround read after
            // the transcript is on the pasteboard. That empty copy wipes the
            // clipboard, and the Cmd+V that follows pastes nothing (Gmail in
            // Safari 2026-10-21; Chrome). Put the transcript back and paste once
            // more. Limit this to browsers. An Electron editor such as T3 Code
            // rewrites the pasteboard while it handles a paste that already
            // landed, and a second Cmd+V then removes that text (2026-12-13).
            // The re-post checks frontmost. When focus has moved, that tick
            // waits and the watch stays armed.
            let isBrowserTarget = InsertionContext.isBrowser(
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
            if isBrowserTarget {
                var repasted = false
                func watch(_ left: Int) {
                    // Stop once this paste's restore has resolved (early, timed, or
                    // superseded): an empty string from the RESTORED clipboard is the
                    // user's own content, not a wiped transcript to paste again.
                    // The pasteboard values here are the pre-read sentinel: same
                    // change count, no string. That combination never repastes.
                    guard lateEmptyCopyAction(
                        ticksLeft: left, alreadyRepasted: repasted,
                        restoreStillThisPaste: pendingRestore?.id == restoreID,
                        isBrowser: isBrowserTarget,
                        changeCount: borrowedToken, borrowedToken: borrowedToken,
                        currentString: nil, frontmostAllowsPost: true) == .wait else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        let pb = NSPasteboard.general
                        let allows = frontmostAllowsPost(
                            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                            expectedPID: expectedFrontmostPID,
                            selfPID: ProcessInfo.processInfo.processIdentifier)
                        switch lateEmptyCopyAction(
                            ticksLeft: left, alreadyRepasted: repasted,
                            restoreStillThisPaste: pendingRestore?.id == restoreID,
                            isBrowser: isBrowserTarget,
                            changeCount: pb.changeCount, borrowedToken: borrowedToken,
                            currentString: pb.string(forType: .string),
                            frontmostAllowsPost: allows) {
                        case .stop:
                            return
                        case .wait:
                            watch(left - 1)
                        case .repaste:
                            repasted = true
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                            noteOwnWrite(pb)
                            postKey(0x09, flags: .maskCommand)
                            yapdiag("insert: clipboard was wiped by a late empty copy after the paste - pasted again")
                        }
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
            let chunk = Array(units[index..<min(index + 20, units.count)])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                down.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                up.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
                up.post(tap: .cghidEventTap)
            }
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
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true) {
                down.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) {
                up.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
                up.post(tap: .cghidEventTap)
            }
            usleep(3_000)
        }
    }

    // QA9 classic2 lane proof: creating and enabling a HEAD-INSERT tap right
    // before the paste made the classic paste land (the only run in the matrix
    // that landed without helper keys); without it the posted Cmd+V entered
    // the HID stream (tap-verified) yet never reached the target text view,
    // while read keys and palette pastes landed. Creating the tap flushes
    // the tap chain ahead of the paste keystroke. Silent pass-through,
    // removed after a short window; the paste-shortcut tap below is the
    // standing mechanism for restore, this one only unsticks delivery.
    private static var flushTapPort: CFMachPort?
    private static var flushTapSource: CFRunLoopSource?
    private static func flushEventTapChain() {
        guard flushTapPort == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: CGEventMask(mask),
            callback: { _, _, event, _ in
                Unmanaged.passUnretained(event)
            }, userInfo: nil) else { return }
        flushTapPort = tap
        flushTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let flushTapSource { CFRunLoopAddSource(CFRunLoopGetMain(), flushTapSource, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if let flushTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), flushTapSource, .commonModes) }
            if let flushTapPort { CGEvent.tapEnable(tap: flushTapPort, enable: false) }
            flushTapSource = nil
            flushTapPort = nil
        }
    }

    /// Post Cmd-C to copy the current selection (used by the selection editor).
    static func postCopy() { postKey(0x08, flags: .maskCommand) }   // Cmd+C

    private static func pressReturn() { postKey(0x24, flags: []) }   // Return

    /// Internal (not private): InsertionContext's sandbox-safe context read drives the
    /// caret with these to select-and-copy the words around the cursor.
    static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
            down.post(tap: .cghidEventTap)
        }
        // A real keypress has width. Zero-interval synthetic down/up pairs get coalesced or
        // dropped by some apps' event loops; 8ms makes the pair unmissable.
        usleep(8_000)
        if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.setIntegerValueField(.eventSourceUserData, value: BareKeyTap.syntheticMarker)
            up.post(tap: .cghidEventTap)
        }
    }
}

/// A deep copy of everything on a pasteboard: every item and every type representation it
/// carries. Capturing the concrete data (not the live `NSPasteboardItem`s, which the system
/// invalidates on `clearContents()`) is what lets us restore images, files, and rich text -
/// the content a plain-text save silently loses. Lazily-promised data (e.g. some file promises)
/// can't be read ahead of time, so those types are skipped; everything with real bytes survives.
///
/// The snapshot holds plain data, never `NSPasteboardItem`s: an item can be written to a
/// pasteboard only once, and a second `writeObjects` with it raises NSInvalidArgumentException
/// ("already associated with another pasteboard"). Intelligent Insert restores the same
/// snapshot twice when a slow app answers its copy late (the read's own restore, then
/// settleUnansweredRead), and that exception, swallowed by AppKit mid-task, left the main
/// thread's concurrency state broken until the next main-actor check crashed (1.5.3, Gmail
/// in Safari). Every write therefore builds fresh items.
struct PasteboardSnapshot {
    /// One entry per pasteboard item, each holding every type that had real bytes, in order.
    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    /// The plain text the clipboard held when the snapshot was taken, if any.
    var string: String? {
        for item in items {
            if let data = item.first(where: { $0.type == .string })?.data,
               let s = String(data: data, encoding: .utf8) { return s }
        }
        return nil
    }

    static func capture(_ pb: NSPasteboard) -> PasteboardSnapshot {
        var copies: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
        for item in pb.pasteboardItems ?? [] {
            let entries = item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
            if !entries.isEmpty { copies.append(entries) }
        }
        return PasteboardSnapshot(items: copies)
    }

    var isEmpty: Bool { items.isEmpty }

    /// Restore the captured content, replacing whatever is currently on the pasteboard.
    /// Safe to call any number of times.
    func write(to pb: NSPasteboard) {
        pb.clearContents()
        if !items.isEmpty {
            pb.writeObjects(items.map { entries in
                let item = NSPasteboardItem()
                for entry in entries { item.setData(entry.data, forType: entry.type) }
                return item
            })
        }
        TextInserter.noteOwnWrite(pb)
    }
}

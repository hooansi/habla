import AppKit
import ApplicationServices

/// Context-aware insertion: reads the text AROUND the cursor in the focused field (via
/// the same Accessibility permission pasting already uses) and adapts the transcript to
/// fit - deterministically, no AI involved:
///
/// - Mid-sentence (the text before the cursor doesn't end a sentence): the transcript's
///   leading capital is lowercased, sparing "I", "I'll"-style contractions, and
///   acronyms/proper-looking words (second letter uppercase).
/// - The transcript's trailing period is dropped when the existing sentence continues
///   right after the cursor (next visible character is lowercase or joining punctuation).
/// - Spacing: exactly one space is guaranteed against the character before the cursor
///   (unless it's whitespace or an opening bracket/quote) and before the character after
///   it (when the text continues with a letter or digit).
///
/// Apps that don't expose their text through AX (some Electron surfaces, secure fields)
/// simply return `available: false` and the transcript inserts unchanged.
enum InsertionContext {
    /// What one surroundings read learned. A union, not a flag bag: a read either
    /// failed, found a live selection to replace, or brought back context - the old
    /// struct also allowed impossible mixes (unavailable AND replacing, context AND
    /// probe-unanswered) that every consumer had to rule out by convention.
    enum Surround {
        /// No surroundings. `retryAtDelivery`: worth one more, quiet read at delivery
        /// time - the read got an ANSWER to its copy but an empty one (the app serves
        /// Cmd+C, it just had not moved its selection yet: Gmail in Safari 2026-09-16),
        /// or an app that has answered before went silent this time. `probeUnanswered`:
        /// the selection check itself went unanswered, no selection keys were sent, so
        /// a live selection is still intact and the retry must re-run the check first.
        case unavailable(retryAtDelivery: Bool, probeUnanswered: Bool)
        /// The dictation REPLACES this selected text. Its surroundings cannot be read
        /// (the selection dance would destroy the selection), but the selection's own
        /// shape says what fits (see `adaptReplacing`).
        case replacing(selection: String)
        /// Text on both sides of the caret. `retryAtDelivery`: one side answered empty
        /// mid-sentence, so the picture may be half wrong; re-read quietly at delivery.
        case context(before: String, after: String, retryAtDelivery: Bool)

        static let none: Surround = .unavailable(retryAtDelivery: false, probeUnanswered: false)

        var before: String { if case let .context(b, _, _) = self { return b }; return "" }
        var after: String { if case let .context(_, a, _) = self { return a }; return "" }
        var available: Bool { if case .context = self { return true }; return false }
        var replacingSelection: String? { if case let .replacing(s) = self { return s }; return nil }
        var retryAtDelivery: Bool {
            switch self {
            case let .unavailable(r, _), let .context(_, _, r): return r
            case .replacing: return false
            }
        }
        var probeUnanswered: Bool {
            if case let .unavailable(_, p) = self { return p }; return false
        }
    }

    /// The system-wide focused element, or the AX error that refused it (the sandbox
    /// answers kAXErrorCannotComplete - the normal case in the shipped build).
    enum Focus { case element(AXUIElement), refused(AXError) }
    static func focusedElement() -> Focus {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &ref)
        guard err == .success, let any = ref, CFGetTypeID(any) == AXUIElementGetTypeID() else {
            return .refused(err)
        }
        return .element(unsafeDowncast(any as AnyObject, to: AXUIElement.self))
    }

    /// Read up to `maxChars` on each side of the cursor/selection in the focused element.
    /// Must run AFTER the target app is frontmost (the focused element must be theirs).
    static func read(maxChars: Int = 120) -> Surround {
        let element: AXUIElement
        switch focusedElement() {
        case let .element(el): element = el
        case let .refused(err):
            yapdiag("insertctx: focused element unavailable err=\(err.rawValue)")
            return .none
        }

        var rangeRef: CFTypeRef?
        let rangeErr = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef)
        guard rangeErr == .success,
              let rangeAny = rangeRef, CFGetTypeID(rangeAny) == AXValueGetTypeID() else {
            yapdiag("insertctx: no selected-range attr err=\(rangeErr.rawValue)")
            return .none
        }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(rangeAny as AnyObject, to: AXValue.self), .cfRange, &range) else { return .none }

        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let text = valueRef as? String else { return .none }

        let ns = text as NSString
        let caret = min(max(0, range.location), ns.length)
        let beforeStart = max(0, caret - maxChars)
        let before = ns.substring(with: NSRange(location: beforeStart, length: caret - beforeStart))
        let selEnd = min(ns.length, caret + max(0, range.length))
        let after = ns.substring(with: NSRange(location: selEnd, length: min(maxChars, ns.length - selEnd)))
        return .context(before: before, after: after, retryAtDelivery: false)
    }

    private enum ProbeOutcome { case noSelection, selection(String), starved }

    /// Probe for a live selection: copying RIGHT NOW yields its text, and the read
    /// must not destroy it with selection keys. Two traps, both dated: browsers
    /// answer an empty-selection copy with an EMPTY string (only non-empty text is a
    /// selection - Reddit), and some Electron editors re-write the current clipboard,
    /// indistinguishable from a just-copied selection (Gmail, 2026-09-16) - hence the
    /// sentinel: a re-write returns it, a selection returns its text.
    @MainActor
    private static func probeSelection(_ copier: BoardCopier, patient: Bool, retry: Bool,
                                       probeOnRetry: Bool, answers: Bool, bundle: String?) async -> ProbeOutcome {
        lastSyntheticKeyAt = Date()   // the probe Cmd+C is posted inside copy
        guard !retry || probeOnRetry else { return .noSelection }
        let pb = copier.pb
        let sentinel = "\u{E000}"
        pb.clearContents(); pb.setString(sentinel, forType: .string)
        // An app that answers this check gets longer: the pre-read runs beside the
        // decode, which starves such apps (Gmail in Safari, 2026-10-21 19:35).
        let wait: TimeInterval = retry ? 0.5 : (answers ? (patient ? 0.6 : 0.2) : (patient ? 0.15 : 0.1))
        var probe = await copier.copy(wait)
        if probe != nil { recordProbeAnswer(bundleID: bundle) }
        // A web app's copy handler lags a selection change: Gmail answered empty for
        // ~500 ms after a word was selected (2026-10-21 19:56). Confirm empty twice.
        if answers, let first = probe, first.isEmpty || first == sentinel {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !retry { pb.clearContents(); pb.setString(sentinel, forType: .string) }
            if let again = await copier.copy(0.3) {
                if !again.isEmpty, again != sentinel { yapdiag("insertctx: selection check answered empty first, then with text - a selection after all") }
                probe = again
            }
        }
        switch probe {
        case nil: return answers ? .starved : .noSelection   // starved, not incapable
        case sentinel?:
            yapdiag("insertctx: probe re-wrote the clipboard - no selection")
            return .noSelection
        case let text? where !isBlank(text): return .selection(text)
        default: return .noSelection
        }
    }

    /// Extra re-copy rounds for the before side. Patient (pre-read, hidden behind the
    /// decode): one late copy, then - for an app known to answer - four more over
    /// ~1.5 s (loaded Mac, 2026-09-18). Retry (at delivery, in the user's face): at
    /// most two; seconds of re-asking here were most slow inserts (2026-10-21).
    private static func beforeRounds(patient: Bool, retry: Bool, answers: Bool) -> [(UInt64, TimeInterval)] {
        if retry { return Array(repeating: (300_000_000, 0.25), count: answers ? 2 : 1) }
        guard patient else { return [] }
        var rounds: [(UInt64, TimeInterval)] = [(220_000_000, 0.4)]
        if hasAnswered(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
            rounds += Array(repeating: (350_000_000, 0.3), count: 4)
        }
        return rounds
    }

    private static func afterRounds(patient: Bool, retry: Bool) -> [(UInt64, TimeInterval)] {
        guard patient || retry else { return [] }
        return Array(repeating: (300_000_000, 0.25), count: patient && !retry ? 4 : 1)
    }

    /// Which side of the caret a read dances on: selection key, presses, and the
    /// collapse key that puts the caret back all follow from the side.
    private enum Side {
        case before, after
        var selectKey: CGKeyCode { self == .before ? 0x7B : 0x7C }
        var collapseKey: CGKeyCode { self == .before ? 0x7C : 0x7B }
        var presses: Int { self == .before ? 3 : 2 }
        var label: String { self == .before ? "before-read" : "after-read" }
    }

    /// How patient one read may be, resolved once per read from patient/retry.
    private struct Timing {
        let settleNs: UInt64
        let copyWait: TimeInterval
        init(patient: Bool, retry: Bool) {
            settleNs = retry ? 120_000_000 : (patient ? 240_000_000 : 30_000_000)
            copyWait = retry ? 0.22 : (patient ? 0.5 : 0.18)
        }
    }

    /// One side of the caret dance: select words with Opt+Shift+arrow, copy, then
    /// collapse to the caret edge - ONLY when the copy answered, because with no
    /// selection a bare arrow WALKS the caret one character on every silent read.
    @MainActor
    private static func readSide(_ copier: BoardCopier, _ side: Side, timing: Timing,
                                 rounds: [(UInt64, TimeInterval)]) async -> String? {
        for _ in 0..<side.presses { TextInserter.postKey(side.selectKey, flags: [.maskAlternate, .maskShift]) }
        try? await Task.sleep(nanoseconds: timing.settleNs)
        lastSyntheticKeyAt = Date()
        var value = await copier.copy(timing.copyWait)
        if value == "" { value = await copier.recopy(value, rounds: rounds, label: side.label) }
        if value != nil { TextInserter.postKey(side.collapseKey, flags: []); lastSyntheticKeyAt = Date() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        return value
    }

    /// SANDBOX-SAFE surroundings read: the sandbox rejects the AX read with -25204, so
    /// read the only way left - briefly select words on each side of the caret with
    /// synthetic keys, copy them, put the caret back, clipboard snapshot-restored
    /// around it. ONE attempt even when patient (each fires ~9 key events and flashes
    /// the Edit menu); reliability comes from settle + re-copy rounds, which send no
    /// further selection keys. `retry` = the delivery-time second chance, quieter Mac.
    /// Aborts (transcript inserts unchanged): Secure Input; a live selection exists
    /// (the probe) - dictating over it must REPLACE it, which the dance would destroy.
    @MainActor
    private static func keyRead(patient: Bool, retry: Bool = false, probeOnRetry: Bool = false) async -> (s: Surround, appAnswered: Bool) {
        guard !TextInserter.isSecureInputActive else { return (.none, false) }
        let copier = BoardCopier { InsertionContext.lastSyntheticKeyAt = Date() }
        let pb = copier.pb
        let snapshot = PasteboardSnapshot.capture(pb)
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        defer { snapshot.write(to: pb) }
        let answers = appAnswersProbes(bundleID: bundle)

        switch await probeSelection(copier, patient: patient, retry: retry,
                                    probeOnRetry: probeOnRetry, answers: answers, bundle: bundle) {
        case .noSelection:
            break
        case let .selection(text):
            yapdiag("insertctx: live selection (\(text.prefix(24).debugDescription)) - replacing, adapting to its shape")
            // Deliberate stop, not a capability failure - reported unanswered so the
            // outcome stays neutral and no strike is recorded.
            return (.replacing(selection: text), false)
        case .starved:
            // Selection keys now could destroy a selection the starved app has not
            // told us about. Hand the check to delivery, where silence = unadapted.
            unansweredRead = UnansweredRead(snapshot: snapshot, at: Date(), keysSent: false)
            if retry {
                yapdiag("insertctx: selection check still unanswered at delivery - inserting unadapted, no selection keys")
                return (.none, false)
            }
            yapdiag("insertctx: selection check unanswered (starved) - no selection keys, checking again at delivery")
            return (.unavailable(retryAtDelivery: true, probeUnanswered: true), false)
        }

        // Settle (in Timing): how long the target gets to ACT on the selection keys
        // before the copy. 30 ms suits a native field; a canvas web editor runs JS key
        // handling and had not moved the selection yet - the copy came back EMPTY.
        let timing = Timing(patient: patient, retry: retry)
        let before = await readSide(copier, .before, timing: timing,
                                    rounds: beforeRounds(patient: patient, retry: retry, answers: answers))
        // AFTER-SIDE ECONOMY: after-context matters only MID-sentence. At a sentence
        // start skip it - 4 of ~10 synthetic keys, and its copy is an empty-selection
        // copy at text end, exactly what apps refuse with a beep (GitHub issue 4).
        let visibleBefore = (before ?? "").trimmingCharacters(in: .whitespaces)
        let atSentenceStart = isBlank(before)
            || visibleBefore.last.map({ ".!?".contains($0) }) == true
            || (before ?? "").hasSuffix("\n")
        var after: String?
        if atSentenceStart {
            yapdiag("insertctx: after-read skipped (caret at sentence start)")
        } else {
            after = await readSide(copier, .after, timing: timing,
                                   rounds: afterRounds(patient: patient, retry: retry))
        }

        if before == "" || after == "" { recordProbeAnswer(bundleID: bundle) }
        // After side starved like before (Gmail, 2026-09-16): flag the delivery retry.
        if !retry, !isBlank(before), after == "", !atSentenceStart {
            yapdiag("insertctx: key-sim read before=\((before ?? "").suffix(30).debugDescription) after answered empty - will retry at delivery")
            return (.context(before: before ?? "", after: "", retryAtDelivery: true), true)
        }
        unansweredRead = before == nil ? UnansweredRead(snapshot: snapshot, at: Date(), keysSent: true) : nil
        guard !isBlank(before) || !isBlank(after) else {
            // Reported UNANSWERED on purpose: a blank read scores neutral and never
            // bans - banning is how the feature silently died in the main app once.
            yapdiag("insertctx: read came back blank (before=\(before == nil ? "unanswered" : "empty"))\(retry ? " on the retry" : "") - inserting unadapted")
            return (.unavailable(retryAtDelivery: before != nil && !retry, probeUnanswered: false), false)
        }
        unansweredRead = nil
        yapdiag("insertctx: key-sim read before=\((before ?? "").suffix(30).debugDescription) after=\((after ?? "").prefix(30).debugDescription)")
        return (.context(before: before ?? "", after: after ?? "", retryAtDelivery: false), true)
    }

    // PER-APP CAPABILITY MEMORY: some apps never answer the key-sim read (games, some
    // Electron surfaces, terminals) - every dictation there paid the full timeout budget
    // and inserted unadapted anyway. After 5 consecutive failures the read is skipped
    // in that app, with a re-probe every 10th dictation so an app that starts
    // cooperating gets rediscovered. Persisted per bundle id in UserDefaults; the raw
    // values are the on-disk key names and must not change.
    private enum Cap: String {
        case fail, answered, probeAnswers = "probeanswers", blank, skips
        func key(_ b: String) -> String { "insertctx.\(rawValue).\(b)" }
    }
    private static func flag(_ cap: Cap, _ b: String?) -> Bool {
        b.map { UserDefaults.standard.bool(forKey: cap.key($0)) } ?? false
    }
    private static func count(_ cap: Cap, _ b: String) -> Int {
        UserDefaults.standard.integer(forKey: cap.key(b))
    }
    private static func set(_ cap: Cap, _ b: String, _ v: Int) {
        UserDefaults.standard.set(v, forKey: cap.key(b))
    }
    private static func set(_ cap: Cap, _ b: String, _ v: Bool) {
        UserDefaults.standard.set(v, forKey: cap.key(b))
    }

    /// Has this app EVER answered a key-sim read? Silence from such an app is a starved
    /// or busy moment, not an inability, and earns the delivery-time retry.
    static func hasAnswered(bundleID: String?) -> Bool { flag(.answered, bundleID) }
    /// Has this app ever answered the selection check? Browsers and Electron apps bump
    /// the pasteboard even on an empty selection; native views stay silent, so their
    /// silence means nothing.
    static func probeAnswers(bundleID: String?) -> Bool { flag(.probeAnswers, bundleID) }
    /// Browsers count as probe-answering from the first dictation; any other app
    /// counts once it has answered a copy with an EMPTY string.
    static func appAnswersProbes(bundleID: String?) -> Bool {
        guard let b = bundleID else { return false }
        return isBrowser(b) || probeAnswers(bundleID: b)
    }
    private static func recordProbeAnswer(bundleID: String?) {
        guard let b = bundleID, !flag(.probeAnswers, b) else { return }
        set(.probeAnswers, b, true)
    }

    /// Web browsers are never remembered as silent: whether a read answers depends on the
    /// PAGE, not the app. Eight quiet reads on pages with no text field banned Safari for
    /// the next 25 dictations, including the ones typed into a real form.
    private static let browserIDs: Set<String> = [
        "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]
    static func isBrowser(_ b: String) -> Bool {
        b.hasPrefix("com.apple.Safari") || b.hasPrefix("com.google.Chrome.") || browserIDs.contains(b)
    }

    /// Apps where reading the surroundings is DESTRUCTIVE rather than merely useless.
    ///
    /// The read works by sending Opt+Shift+Left/Right to select the words around the cursor.
    /// In a normal text field those are selection keys. In a terminal they are handed to
    /// whatever full-screen program is running, which treats them as its own shortcuts:
    /// GitHub issue #5 had Microsoft Copilot CLI opening its sessions sidebar on every
    /// dictation, after which the text landed nowhere. There is nothing to adapt to at a
    /// shell prompt anyway, so skipping costs nothing and saves the timeout.
    ///
    /// Matched on the TERMINAL's bundle id, because a TUI has no bundle id of its own.
    static let readIsDestructive: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp-Preview",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "com.termius.mac",
    ]

    /// The user's per-app choice, falling back to the built-in list. Set from AppDelegate so
    /// this file stays free of a settings dependency.
    nonisolated(unsafe) static var adaptOverrideLookup: (String) -> Bool? = { _ in nil }

    static func adaptIsAllowed(bundleID: String?) -> Bool {
        guard let b = bundleID else { return true }
        if let pinned = adaptOverrideLookup(b) { return pinned }
        return !readIsDestructive.contains(b)
    }

    private static func shouldSkipRead(bundleID: String?) -> Bool {
        migrateBansOnce()
        guard let b = bundleID else { return false }
        if isBrowser(b) {
            if count(.fail, b) != 0 { set(.fail, b, 0); set(.blank, b, 0) }
            return false
        }
        guard count(.fail, b) >= 5 else { return false }
        let skips = count(.skips, b) + 1
        // Re-probe every 10th dictation: a wrongly banned app otherwise came back far
        // too slowly, and a re-probe costs one read.
        if skips >= 10 {
            set(.skips, b, 0)
            set(.fail, b, 4)   // one strike from re-banning
            yapdiag("insertctx: re-probing \(b) after 10 skipped reads")
            return false
        }
        set(.skips, b, skips)
        return true
    }

    private enum ReadOutcome { case success, failure, neutral }

    private static func recordReadOutcome(bundleID: String?, _ outcome: ReadOutcome) {
        guard let b = bundleID else { return }
        switch outcome {
        case .success:
            set(.answered, b, true); set(.fail, b, 0); set(.skips, b, 0); set(.blank, b, 0)
        case .failure:
            set(.fail, b, count(.fail, b) + 1)
        case .neutral:
            // Total silence is ambiguous (dead app OR empty composer) and must never
            // ban: banning at eight blanks killed smart insert in the user's main chat
            // app twice - every new message starts in an empty composer. Counted for
            // diagnostics only; a never-answering app keeps costing its keystrokes,
            // which is the lesser harm next to a working app going dark.
            set(.blank, b, count(.blank, b) + 1)
        }
    }

    /// One-time: clear every ban the old blank-strike rule handed out, so an app that
    /// was silenced under 1.3.1 or 1.4 comes back on the first launch of this build.
    private static var migrated = false
    private static func migrateBansOnce() {
        guard !migrated else { return }
        migrated = true
        let ud = UserDefaults.standard
        let flag = "insertctx.migrated.blankban"
        guard !ud.bool(forKey: flag) else { return }
        var cleared = 0
        for key in ud.dictionaryRepresentation().keys where key.hasPrefix("insertctx.") {
            ud.removeObject(forKey: key); cleared += 1
        }
        ud.set(true, forKey: flag)
        if cleared > 0 { yapdiag("insertctx: cleared \(cleared) inherited capability entries") }
    }

    /// When keyRead last posted a synthetic key event, so delivery can drain exactly the
    /// remainder of the settle window instead of a fixed 140ms - and nothing at all when
    /// the read never posted (skipped app, Secure Input, AX answered). Main actor only.
    static private(set) var lastSyntheticKeyAt: Date?
    /// The last key-sim read ended with its Cmd+C still unanswered: the target has our
    /// selection keys and copy queued and may service them any moment. Delivery must wait
    /// for that before it loads the clipboard, or the late copy overwrites the dictation and
    /// the paste puts the target's own words back (Gmail in Safari under load, 2026-09-18
    /// 10:59: "nothing happened"). `snapshot` is the user's clipboard from before the read.
    /// `keysSent` is false when only the selection check went out: a late answer then
    /// carries a live selection's text, which must stay selected (no collapse).
    struct UnansweredRead {
        let snapshot: PasteboardSnapshot
        let at: Date
        let keysSent: Bool
    }
    static private(set) var unansweredRead: UnansweredRead?

    /// Read the surroundings NOW (AX when the process may, key-simulation inside the
    /// sandbox), with the per-app skip. Separated from adapt() so the read can run
    /// CONCURRENTLY with AI cleanup - its latency hides behind the model's.
    @MainActor
    static func readSurroundings(patient: Bool = false, retry: Bool = false, probeOnRetry: Bool = false) async -> Surround {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if !adaptIsAllowed(bundleID: bundle) {
            yapdiag("insertctx: adapt off for \(bundle ?? "?") (destructive or pinned off)")
            return .none
        }
        if shouldSkipRead(bundleID: bundle) {
            yapdiag("insertctx: skipping read for \(bundle ?? "?") (never answers)")
            return .none
        }
        var s = read()
        var appAnswered = true          // the AX path answering IS an answer
        if !s.available {
            let key = await keyRead(patient: patient, retry: retry, probeOnRetry: probeOnRetry)
            s = key.s
            appAnswered = key.appAnswered
            // Silence from an app that has answered before: retry once at delivery.
            if !retry, !appAnswered, !TextInserter.isSecureInputActive, hasAnswered(bundleID: bundle),
               case let .unavailable(retryAtDelivery: false, probeUnanswered: probe) = s {
                s = .unavailable(retryAtDelivery: true, probeUnanswered: probe)
            }
        }
        let outcome: ReadOutcome = s.available ? .success : (appAnswered ? .failure : .neutral)
        recordReadOutcome(bundleID: bundle, outcome)
        return s
    }

    /// Delivery-time guard for a read the target never answered: watch the clipboard for
    /// the late copy for up to `budget` seconds. If it lands with text, the selection keys
    /// were applied too, so collapse the stranded selection, hand the text back as context,
    /// and restore the user's clipboard that the late copy just overwrote.
    @MainActor
    static func settleUnansweredRead(budget: TimeInterval = 1.5) async -> Surround? {
        guard let pending = unansweredRead else { return nil }
        unansweredRead = nil
        let pb = NSPasteboard.general
        let base = pb.changeCount
        let deadline = Date().addingTimeInterval(budget)
        while Date() < deadline {
            if pb.changeCount != base {
                let late = pb.string(forType: .string) ?? ""
                pending.snapshot.write(to: pb)
                if !pending.keysSent {
                    // Only the selection check was sent, so this is its answer: the live
                    // selection's text, or a browser's empty copy. The selection is intact
                    // and must stay that way; the delivery-time check handles it.
                    yapdiag(String(format: "insertctx: selection check answered %.1fs late (%@) - leaving the selection alone", Date().timeIntervalSince(pending.at), late.isEmpty ? "empty" : "text"))
                    return nil
                }
                if !late.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    TextInserter.postKey(0x7C, flags: [])   // Right: collapse the late selection to the caret
                    lastSyntheticKeyAt = Date()
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    yapdiag(String(format: "insertctx: late answer %.1fs after the read, before=%@", Date().timeIntervalSince(pending.at), late.suffix(30).debugDescription))
                    return .context(before: late, after: "", retryAtDelivery: false)
                }
                yapdiag("insertctx: late answer was empty - clipboard restored, inserting unadapted")
                return nil
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        yapdiag(String(format: "insertctx: read still unanswered after %.1fs - inserting", budget))
        return nil
    }

    /// The one-call entry the inserter uses when no pre-read is available.
    @MainActor
    static func adapted(_ text: String, presurround: Surround? = nil,
                        allowInsertTimeRead: Bool = false) async -> String {
        var s: Surround
        if presurround == nil, !allowInsertTimeRead {
            // No pre-read (focus changed mid-cleanup, or adaptation was off when the
            // session started): insert unadapted rather than driving the caret while the
            // paste is milliseconds away - synthetic selection keys racing a Cmd+V is how
            // text ends up replaced instead of inserted.
            return text
        }
        if let presurround {
            // A completed pre-read is authoritative - it already ran patiently in the
            // frontmost target during cleanup. Re-reading here would repeat the whole
            // caret dance on the critical path for the same answer.
            s = presurround
        } else {
            s = await readSurroundings()
        }
        if let sel = s.replacingSelection { return adaptReplacing(text, selection: sel) }
        guard s.available, !(s.before.isEmpty && s.after.isEmpty) else { return text }
        return adapt(text, before: s.before, after: s.after)
    }
}

import AppKit
import ApplicationServices

enum InsertionContext {

    enum Surround {

        case unavailable(retryAtDelivery: Bool, probeUnanswered: Bool)

        case replacing(selection: String)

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

    @MainActor
    private static func probeSelection(_ copier: BoardCopier, patient: Bool, retry: Bool,
                                       probeOnRetry: Bool, answers: Bool, bundle: String?) async -> ProbeOutcome {
        lastSyntheticKeyAt = Date()
        guard !retry || probeOnRetry else { return .noSelection }
        let pb = copier.pb
        let sentinel = "\u{E000}"
        pb.clearContents(); pb.setString(sentinel, forType: .string)

        let wait: TimeInterval = retry ? 0.5 : (answers ? (patient ? 0.6 : 0.2) : (patient ? 0.15 : 0.1))
        var probe = await copier.copy(wait)
        if probe != nil { recordProbeAnswer(bundleID: bundle) }

        if answers, let first = probe, first.isEmpty || first == sentinel {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !retry { pb.clearContents(); pb.setString(sentinel, forType: .string) }
            if let again = await copier.copy(0.3) {
                if !again.isEmpty, again != sentinel { yapdiag("insertctx: selection check answered empty first, then with text - a selection after all") }
                probe = again
            }
        }
        switch probe {
        case nil: return answers ? .starved : .noSelection
        case sentinel?:
            yapdiag("insertctx: probe re-wrote the clipboard - no selection")
            return .noSelection
        case let text? where !isBlank(text): return .selection(text)
        default: return .noSelection
        }
    }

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

    private enum Side {
        case before, after
        var selectKey: CGKeyCode { self == .before ? 0x7B : 0x7C }
        var collapseKey: CGKeyCode { self == .before ? 0x7C : 0x7B }
        var presses: Int { self == .before ? 3 : 2 }
        var label: String { self == .before ? "before-read" : "after-read" }
    }

    private struct Timing {
        let settleNs: UInt64
        let copyWait: TimeInterval
        init(patient: Bool, retry: Bool) {
            settleNs = retry ? 120_000_000 : (patient ? 240_000_000 : 30_000_000)
            copyWait = retry ? 0.22 : (patient ? 0.5 : 0.18)
        }
    }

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

            return (.replacing(selection: text), false)
        case .starved:

            unansweredRead = UnansweredRead(snapshot: snapshot, at: Date(), keysSent: false)
            if retry {
                yapdiag("insertctx: selection check still unanswered at delivery - inserting unadapted, no selection keys")
                return (.none, false)
            }
            yapdiag("insertctx: selection check unanswered (starved) - no selection keys, checking again at delivery")
            return (.unavailable(retryAtDelivery: true, probeUnanswered: true), false)
        }

        let timing = Timing(patient: patient, retry: retry)
        let before = await readSide(copier, .before, timing: timing,
                                    rounds: beforeRounds(patient: patient, retry: retry, answers: answers))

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

        if !retry, !isBlank(before), after == "", !atSentenceStart {
            yapdiag("insertctx: key-sim read before=\((before ?? "").suffix(30).debugDescription) after answered empty - will retry at delivery")
            return (.context(before: before ?? "", after: "", retryAtDelivery: true), true)
        }
        unansweredRead = before == nil ? UnansweredRead(snapshot: snapshot, at: Date(), keysSent: true) : nil
        guard !isBlank(before) || !isBlank(after) else {

            yapdiag("insertctx: read came back blank (before=\(before == nil ? "unanswered" : "empty"))\(retry ? " on the retry" : "") - inserting unadapted")
            return (.unavailable(retryAtDelivery: before != nil && !retry, probeUnanswered: false), false)
        }
        unansweredRead = nil
        yapdiag("insertctx: key-sim read before=\((before ?? "").suffix(30).debugDescription) after=\((after ?? "").prefix(30).debugDescription)")
        return (.context(before: before ?? "", after: after ?? "", retryAtDelivery: false), true)
    }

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

    static func hasAnswered(bundleID: String?) -> Bool { flag(.answered, bundleID) }

    static func probeAnswers(bundleID: String?) -> Bool { flag(.probeAnswers, bundleID) }

    static func appAnswersProbes(bundleID: String?) -> Bool {
        guard let b = bundleID else { return false }
        return isBrowser(b) || probeAnswers(bundleID: b)
    }
    private static func recordProbeAnswer(bundleID: String?) {
        guard let b = bundleID, !flag(.probeAnswers, b) else { return }
        set(.probeAnswers, b, true)
    }

    private static let browserIDs: Set<String> = [
        "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]
    static func isBrowser(_ b: String) -> Bool {
        b.hasPrefix("com.apple.Safari") || b.hasPrefix("com.google.Chrome.") || browserIDs.contains(b)
    }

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

        if skips >= 10 {
            set(.skips, b, 0)
            set(.fail, b, 4)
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

            set(.blank, b, count(.blank, b) + 1)
        }
    }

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

    static private(set) var lastSyntheticKeyAt: Date?

    struct UnansweredRead {
        let snapshot: PasteboardSnapshot
        let at: Date
        let keysSent: Bool
    }
    static private(set) var unansweredRead: UnansweredRead?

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
        var appAnswered = true
        if !s.available {
            let key = await keyRead(patient: patient, retry: retry, probeOnRetry: probeOnRetry)
            s = key.s
            appAnswered = key.appAnswered

            if !retry, !appAnswered, !TextInserter.isSecureInputActive, hasAnswered(bundleID: bundle),
               case let .unavailable(retryAtDelivery: false, probeUnanswered: probe) = s {
                s = .unavailable(retryAtDelivery: true, probeUnanswered: probe)
            }
        }
        let outcome: ReadOutcome = s.available ? .success : (appAnswered ? .failure : .neutral)
        recordReadOutcome(bundleID: bundle, outcome)
        return s
    }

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

                    yapdiag(String(format: "insertctx: selection check answered %.1fs late (%@) - leaving the selection alone", Date().timeIntervalSince(pending.at), late.isEmpty ? "empty" : "text"))
                    return nil
                }
                if !late.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    TextInserter.postKey(0x7C, flags: [])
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

    @MainActor
    static func adapted(_ text: String, presurround: Surround? = nil,
                        allowInsertTimeRead: Bool = false) async -> String {
        var s: Surround
        if presurround == nil, !allowInsertTimeRead {

            return text
        }
        if let presurround {

            s = presurround
        } else {
            s = await readSurroundings()
        }
        if let sel = s.replacingSelection { return adaptReplacing(text, selection: sel) }
        guard s.available, !(s.before.isEmpty && s.after.isEmpty) else { return text }
        return adapt(text, before: s.before, after: s.after)
    }
}

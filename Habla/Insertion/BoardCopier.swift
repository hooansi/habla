import AppKit

/// True for nil, empty, or whitespace-only text - the shape of "no answer yet" in
/// every clipboard poll below.
func isBlank(_ v: String?) -> Bool {
    (v ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

/// Posts Cmd+C and polls for the answer, numbering copies within one read. Every
/// answer is logged with its delay: a web app can answer seconds late, and a late
/// answer to an EARLIER copy is indistinguishable from a fresh one by content
/// alone (Gmail, 2026-10-21). Waits are async - blocking froze the panel.
/// `stamp` records each synthetic key for the caller's settle bookkeeping.
@MainActor
final class BoardCopier {
    let pb = NSPasteboard.general
    private let stamp: () -> Void
    private var index = 0

    init(stamp: @escaping () -> Void) { self.stamp = stamp }

    func copy(_ timeout: TimeInterval) async -> String? {
        let token = pb.changeCount
        let posted = Date()
        index += 1
        TextInserter.postCopy()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pb.changeCount != token {
                var text = Self.answerText(pb)
                // WebKit declares types first, data a moment later: rich types
                // with no text yet mean the data is still on its way (answers
                // read within 90 ms were empty, after 100 ms had the text).
                if text.isEmpty, let types = pb.types,
                   types.contains(where: { $0 == .html || $0 == .rtf || $0.rawValue == "com.apple.webarchive" }) {
                    let filled = Date()
                    while text.isEmpty, Date().timeIntervalSince(filled) < 0.3 {
                        try? await Task.sleep(nanoseconds: 20_000_000)
                        text = Self.answerText(pb)
                    }
                    if !text.isEmpty { yapdiag(String(format: "insertctx:   data arrived %.0f ms after the types", Date().timeIntervalSince(filled) * 1000)) }
                }
                yapdiag(String(format: "insertctx: copy #%d answered after %.0f ms (%d chars)", index, Date().timeIntervalSince(posted) * 1000, text.count))
                if text.isEmpty {
                    let types = (pb.types ?? []).map { $0.rawValue }.joined(separator: " ")
                    yapdiag("insertctx:   empty answer carried types: \(types.isEmpty ? "none" : types)")
                }
                return text
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        yapdiag(String(format: "insertctx: copy #%d unanswered after %.0f ms", index, timeout * 1000))
        return nil
    }

    /// Re-copy while the answer stays blank, one round per (sleep, copy timeout).
    /// An EMPTY answer means the app bumped the board before moving its selection -
    /// an Electron renderer starved by the decode (~1 read in 4). The selection
    /// keys are already queued; asking again costs one Cmd+C and no keys.
    func recopy(_ current: String?, rounds: [(UInt64, TimeInterval)], label: String) async -> String? {
        var value = current
        let started = Date()
        for (sleepNs, wait) in rounds where isBlank(value) {
            try? await Task.sleep(nanoseconds: sleepNs)
            stamp()
            if let again = await copy(wait), !isBlank(again) {
                yapdiag(String(format: "insertctx: %@ answered after %.1fs of extra waiting", label, Date().timeIntervalSince(started)))
                value = again
            }
        }
        return value
    }

    /// The plain text of a copy. A web app's copy handler can write rich types only
    /// (HTML, RTF) with no plain-text entry; convert those when the string is missing.
    private static func answerText(_ pb: NSPasteboard) -> String {
        if let s = pb.string(forType: .string), !s.isEmpty { return s }
        if let html = pb.data(forType: .html),
           let a = try? NSAttributedString(data: html, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil),
           !a.string.isEmpty { return a.string }
        if let rtf = pb.data(forType: .rtf),
           let a = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil),
           !a.string.isEmpty { return a.string }
        return pb.string(forType: .string) ?? ""
    }
}

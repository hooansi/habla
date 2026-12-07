import AppKit
import ApplicationServices

/// Deterministic text shaping: fit a transcript to the sentence it lands in.
/// Pure functions of the transcript and its surroundings - no AX, no clipboard.
extension InsertionContext {
    /// Lowercase the leading capital for a mid-sentence landing, sparing "I", its
    /// contractions, and acronyms or names whose second letter is a capital.
    private static func lowerLead(_ t: String) -> String {
        guard let first = t.first, first.isUppercase else { return t }
        let firstWord = t.prefix(while: { $0.isLetter || $0 == "'" })
        let spared = firstWord == "I" || firstWord.hasPrefix("I'")
            || (t.dropFirst().first?.isUppercase ?? false)
        return spared ? t : first.lowercased() + t.dropFirst()
    }

    private static func upperLead(_ t: String) -> String {
        guard let first = t.first, first.isLowercase else { return t }
        return first.uppercased() + t.dropFirst()
    }

    /// Adapt a dictation that replaces `selection`: match its case, its end mark, and its
    /// edge spaces. Selecting "feelings" and saying "hearing aids" used to land "Hearing
    /// aids." in the middle of the sentence (caught live, 2026-09-16).
    static func adaptReplacing(_ text: String, selection: String) -> String {
        let hadTrailingSpace = text.hasSuffix(" ")
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return text }
        let selCore = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selFirst = selCore.first(where: { $0.isLetter || $0.isNumber }) else { return text }
        // A selection that starts lowercase is mid-sentence; a capital starts one.
        if selFirst.isLowercase { t = lowerLead(t) } else if selFirst.isUppercase { t = upperLead(t) }
        // End mark: keep the selection's, not the dictation's. A word or phrase with no
        // mark takes none; a selection that ended a sentence keeps that same mark.
        let selMark = selCore.last.flatMap { ".!?,;:".contains($0) ? $0 : nil }
        while let last = t.last, ".!?,;:".contains(last) { t.removeLast() }
        if let selMark { t.append(selMark) }
        // Edge spaces: a double-click selection often carries its trailing space; give it back.
        if selection.hasPrefix(" ") { t = " " + t }
        if selection.hasSuffix(" ") || hadTrailingSpace { t += " " }
        return t
    }

    /// Deterministic adaptation of `text` to its surroundings. Pure function - testable.
    static func adapt(_ text: String, before: String, after: String) -> String {
        // A trailing space the caller added on purpose ("Add a space after insertions")
        // must survive: trimming both ends silently cancelled that setting.
        let hadTrailingSpace = text.hasSuffix(" ")
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return text }

        // Where does the preceding text leave us? Empty field / fresh line / after a
        // sentence end = sentence start; anything else = mid-sentence.
        let visibleBefore = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let atSentenceStart = visibleBefore.last.map({ ".!?".contains($0) }) ?? true
            || before.hasSuffix("\n") || before.hasSuffix("\n ")

        let entry = Self.entry(text: t, after: after, atSentenceStart: atSentenceStart)
        let firstWordLower = t.prefix(while: { $0.isLetter || $0 == "'" }).lowercased()
        if entry == .midSentence || entry == .extendsPrevious { t = lowerLead(t) }

        // The sentence continues right after the cursor: the transcript must not close it.
        // And when a terminator ALREADY sits right after the cursor, the sentence is
        // closed without our help - keeping the transcript's own period printed ".."
        // (dictating just before an existing period doubled it).
        if let nextVisible = after.first(where: { !$0.isWhitespace }) {
            let continues = nextVisible.isLowercase || ",;:)]".contains(nextVisible)
            let alreadyClosed = ".!?\u{2026}".contains(nextVisible)
            if continues || alreadyClosed, t.hasSuffix(".") { t.removeLast() }
        }

        // Spacing against the neighbors: one space where words would otherwise collide.
        switch entry {
        case .closesPrevious:
            t = ". " + t   // "...condition. And dictation tools..." with the old mark closing the new sentence
        case .extendsPrevious:
            // "...beautiful app, which includes..."; a subordinate "because" takes no comma.
            t = (Self.noCommaOpeners.contains(firstWordLower) ? " " : ", ") + t
        case .sentenceStart, .midSentence:
            if let lastRaw = before.last, !lastRaw.isWhitespace,
               !"([{\u{201C}\u{2018}\"'/-".contains(lastRaw) {
                t = " " + t
            }
        }
        return trailingSpaced(t, after: after, hadTrailingSpace: hadTrailingSpace)
    }

    /// The gap AFTER the insertion: one space before a continuing word, and the
    /// caller's deliberate trailing space restored - except before a mark that hugs
    /// the last word ("quick edit." never "quick edit .").
    private static func trailingSpaced(_ t: String, after: String, hadTrailingSpace: Bool) -> String {
        var t = t
        if let firstAfter = after.first, firstAfter.isLetter || firstAfter.isNumber {
            t += " "
        }
        let nextHugs = after.first.map({ ".,!?;:)]}\u{2026}".contains($0) }) ?? false
        if hadTrailingSpace, !t.hasSuffix(" "), !(after.first?.isWhitespace ?? false), !nextHugs {
            t += " "
        }
        if nextHugs, t.hasSuffix(" ") { t = String(t.dropLast()) }
        return t
    }

    /// Where the dictation lands, relative to the sentence around the caret.
    private enum Entry { case sentenceStart, closesPrevious, extendsPrevious, midSentence }

    /// Caret parked just BEFORE the mark that closes the previous sentence
    /// ("...condition|. ") and a whole sentence dictated there: a new sentence, not a
    /// clause - close the old one first and keep the capital (the dictation's own
    /// period drops; the existing mark closes it). A short phrase (three words or
    /// fewer) is still a continuation. A joining opener ("which includes...",
    /// "because...") EXTENDS the old sentence with a comma and lowercase instead. An
    /// acronym ("WHO reported...") is not the word "who", and a question or
    /// exclamation is a sentence of its own, never a clause.
    private static func entry(text t: String, after: String, atSentenceStart: Bool) -> Entry {
        if atSentenceStart { return .sentenceStart }
        let afterVisible = after.drop(while: { $0 == " " })
        let rest = afterVisible.dropFirst().first
        let beforeClosingMark = afterVisible.first.map({ ".!?".contains($0) }) == true
            && (rest.map({ $0.isWhitespace || $0.isNewline }) ?? true)
            && t.split(whereSeparator: { $0.isWhitespace }).count >= 4
        guard beforeClosingMark else { return .midSentence }
        let firstWord = t.prefix(while: { $0.isLetter || $0 == "'" })
        let isOpener = !(firstWord.count >= 2 && firstWord.allSatisfy { $0.isUppercase })
            && !t.hasSuffix("?") && !t.hasSuffix("!")
            && clauseOpeners.contains(firstWord.lowercased())
        return isOpener ? .extendsPrevious : .closesPrevious
    }

    /// Words that open a clause rather than a sentence when dictated just before the mark
    /// that closes the previous sentence. Deliberately short: "so", "since", "while",
    /// "although", "plus", "that", "when", and "where" start real sentences far too often.
    private static let clauseOpeners: Set<String> = [
        "which", "who", "whom", "whose", "and", "but", "or", "nor", "because",
    ]
    private static let noCommaOpeners: Set<String> = ["because"]
}

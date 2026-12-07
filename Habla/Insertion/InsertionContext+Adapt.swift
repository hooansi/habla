import AppKit
import ApplicationServices

extension InsertionContext {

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

    static func adaptReplacing(_ text: String, selection: String) -> String {
        let hadTrailingSpace = text.hasSuffix(" ")
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return text }
        let selCore = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selFirst = selCore.first(where: { $0.isLetter || $0.isNumber }) else { return text }

        if selFirst.isLowercase { t = lowerLead(t) } else if selFirst.isUppercase { t = upperLead(t) }

        let selMark = selCore.last.flatMap { ".!?,;:".contains($0) ? $0 : nil }
        while let last = t.last, ".!?,;:".contains(last) { t.removeLast() }
        if let selMark { t.append(selMark) }

        if selection.hasPrefix(" ") { t = " " + t }
        if selection.hasSuffix(" ") || hadTrailingSpace { t += " " }
        return t
    }

    static func adapt(_ text: String, before: String, after: String) -> String {

        let hadTrailingSpace = text.hasSuffix(" ")
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return text }

        let visibleBefore = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let atSentenceStart = visibleBefore.last.map({ ".!?".contains($0) }) ?? true
            || before.hasSuffix("\n") || before.hasSuffix("\n ")

        let entry = Self.entry(text: t, after: after, atSentenceStart: atSentenceStart)
        let firstWordLower = t.prefix(while: { $0.isLetter || $0 == "'" }).lowercased()
        if entry == .midSentence || entry == .extendsPrevious { t = lowerLead(t) }

        if let nextVisible = after.first(where: { !$0.isWhitespace }) {
            let continues = nextVisible.isLowercase || ",;:)]".contains(nextVisible)
            let alreadyClosed = ".!?\u{2026}".contains(nextVisible)
            if continues || alreadyClosed, t.hasSuffix(".") { t.removeLast() }
        }

        switch entry {
        case .closesPrevious:
            t = ". " + t
        case .extendsPrevious:

            t = (Self.noCommaOpeners.contains(firstWordLower) ? " " : ", ") + t
        case .sentenceStart, .midSentence:
            if let lastRaw = before.last, !lastRaw.isWhitespace,
               !"([{\u{201C}\u{2018}\"'/-".contains(lastRaw) {
                t = " " + t
            }
        }
        return trailingSpaced(t, after: after, hadTrailingSpace: hadTrailingSpace)
    }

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

    private enum Entry { case sentenceStart, closesPrevious, extendsPrevious, midSentence }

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

    private static let clauseOpeners: Set<String> = [
        "which", "who", "whom", "whose", "and", "but", "or", "nor", "because",
    ]
    private static let noCommaOpeners: Set<String> = ["because"]
}

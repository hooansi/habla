import Foundation

/// A one-shot AI transformation you run on whatever text is selected in any app: "Improve
/// Writing", "Fix Grammar", "Summarize", etc. Like a mode, but it acts on your current
/// selection instead of on dictation, and replaces it in place.
struct AIAction: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var iconSystemName: String
    var instructions: String
    var isBuiltIn: Bool = false

    /// The card subtitle: the first line of this action's own instructions,
    /// so each card says what its rewrite does (QA6 L3). One shared line
    /// read as a placeholder on every card. Long lines cut at a word.
    var cardSubtitle: String {
        let firstLine = instructions.components(separatedBy: .newlines).first ?? ""
        let collapsed = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else {
            return String(localized: "No instructions yet. Open Instructions below to add the rewrite prompt.")
        }
        let limit = 110
        guard collapsed.count > limit else { return collapsed }
        let cut = collapsed.prefix(limit)
        if let lastSpace = cut.lastIndex(of: " ") {
            return String(cut[..<lastSpace]) + "…"
        }
        return String(cut) + "…"
    }
}

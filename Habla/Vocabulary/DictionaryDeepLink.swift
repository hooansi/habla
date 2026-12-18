import Foundation

/// `habla://dictionary/add?from=…&to=…` — the write path for outside tools
/// (see the bundled AGENTS.md). The app adds through `VocabularyStore`, so
/// validation, save, and priming stay in one place.
enum DictionaryDeepLink {
    enum Result: Equatable {
        case added(heard: String, written: String), duplicate(heard: String), invalid, ignored
    }

    static func handle(_ url: URL, vocabulary: VocabularyStore) -> Result {
        guard url.scheme?.lowercased() == "habla", url.host?.lowercased() == "dictionary",
              url.path == "/add" else { return .ignored }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let heard = value("from"), let written = value("to"),
              !heard.isEmpty, !written.isEmpty, heard != written, heard.count <= 200, written.count <= 200
        else { return .invalid }
        return vocabulary.addReplacement(Replacement(from: heard, to: written))
            ? .added(heard: heard, written: written) : .duplicate(heard: heard)
    }
}

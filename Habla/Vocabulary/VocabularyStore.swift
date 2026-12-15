import Foundation
import Observation

/// A single find-and-replace applied to transcripts (fixes names, casing, homophones).
struct Replacement: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var from: String
    var to: String
    var caseSensitive: Bool = false
    var wholeWord: Bool = true
}

/// A mishear the user has corrected by voice ("replace X with Y") - tracked so a REPEATED
/// correction can be offered as a permanent dictionary entry (which then primes Whisper).
struct LearnedCorrection: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var from: String
    var to: String
    var count: Int = 1
}

/// A named, toggleable set of substitutions. Users can keep several (e.g. "Work", "Medical").
struct VocabDictionary: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var enabled: Bool = true
    var replacements: [Replacement] = []
}

/// Owns the user's vocabulary dictionaries. `apply(to:)` runs every enabled dictionary's
/// substitutions over a transcript, in order.
@Observable
final class VocabularyStore {
    private(set) var dictionaries: [VocabDictionary]

    /// Last rejection or rename note. Views show it. Nil after a clean save.
    var validationMessage: String?
    /// Repeated voice corrections, counted. When one hits the threshold it becomes a suggestion.
    private(set) var learned: [LearnedCorrection] = []
    /// A correction the user has made enough times to be worth making permanent. The UI watches
    /// this and offers "add it to your dictionary?" - transient, never persisted.
    var pendingSuggestion: LearnedCorrection?

    @ObservationIgnored private static let fileName = "vocabulary.json"
    @ObservationIgnored private static let suggestThreshold = 2

    struct Snapshot: Codable {
        var dictionaries: [VocabDictionary]
        /// One-shot migration marker: v2 added the multi-word "mac os" fixes to EXISTING
        /// installs (starters only seed brand-new ones).
        var migratedMacOSFix: Bool? = nil
        var learned: [LearnedCorrection]? = nil
    }
    private struct LegacySnapshot: Codable { var replacements: [Replacement]; var vocabularyHints: [String]? }

    /// Starter substitutions every user actually benefits from: brand casings the speech models
    /// reliably lowercase. Seeded ONLY when the user has no replacements of their own, so app
    /// updates can never disturb an existing library.
    static let starterReplacements: [Replacement] = [
        Replacement(from: "iphone", to: "iPhone"),
        Replacement(from: "ipad", to: "iPad"),
        Replacement(from: "imac", to: "iMac"),
        Replacement(from: "airpods", to: "AirPods"),
        Replacement(from: "macos", to: "macOS"),
        Replacement(from: "mac os", to: "macOS"),   // recognizers say it as two words
        Replacement(from: "mac o s", to: "macOS"),
        Replacement(from: "youtube", to: "YouTube"),
        Replacement(from: "wifi", to: "Wi-Fi"),
    ]

    init() {
        // The strict snapshot is read once; its migration marker is reused
        // below instead of a second load (QA19 M1 salvage keeps the same
        // marker rule for salvaged files).
        let strictSnap = Persistence.load(Snapshot.self, from: VocabularyStore.fileName)
        var migrated = strictSnap?.migratedMacOSFix ?? false
        if let snap = strictSnap, !snap.dictionaries.isEmpty {
            dictionaries = snap.dictionaries
            learned = snap.learned ?? []
        } else if let legacy = Persistence.load(LegacySnapshot.self, from: VocabularyStore.fileName) {
            // Migrate the old flat replacement list into a default dictionary.
            dictionaries = [VocabDictionary(name: String(localized: "General"), enabled: true, replacements: legacy.replacements)]
        } else if let salvaged = VocabularyStore.salvageVocabularyFile() {
            // Lossy salvage (QA19 M1): valid dictionaries/replacements
            // survive; the original file is quarantine-copied in there.
            dictionaries = salvaged.dictionaries
            learned = salvaged.learned
            migrated = salvaged.migratedMacOSFix
        } else {
            // True first run: start with the useful examples, which double as a demonstration
            // of what dictionaries are for.
            dictionaries = [VocabDictionary(name: String(localized: "General"), enabled: true,
                                            replacements: VocabularyStore.starterReplacements)]
        }
        // An install that has NEVER added a replacement gets the starters too (they lose
        // nothing); anyone with even one replacement of their own is left completely alone.
        if dictionaries.allSatisfy({ $0.replacements.isEmpty }), !dictionaries.isEmpty {
            dictionaries[0].replacements = VocabularyStore.starterReplacements
            save()
        }
        // v2 migration for EXISTING installs: the recognizer says "Mac OS" as two words, which
        // the one-word "macos" starter never matched. Add the multi-word forms once, only where
        // nothing already covers them; the marker keeps a user's deliberate delete deleted.
        if !migrated, !dictionaries.isEmpty {
            let covered = Set(dictionaries.flatMap { $0.replacements.map { $0.from.lowercased() } })
            for fix in [Replacement(from: "mac os", to: "macOS"), Replacement(from: "mac o s", to: "macOS")]
            where !covered.contains(fix.from) {
                dictionaries[0].replacements.append(fix)
            }
            save()
        }
    }

    private struct SalvagedVocabulary {
        var dictionaries: [VocabDictionary]
        var learned: [LearnedCorrection]
        var migratedMacOSFix: Bool
    }

    /// Lossy salvage of vocabulary.json (QA19 M1). Dictionaries decode
    /// element-wise; a dictionary with one bad replacement keeps its valid
    /// replacements. The legacy flat shape salvages the same way. When
    /// anything drops (or the file is not a JSON object), the original
    /// bytes are quarantine-copied before any save overwrites them.
    /// Returns nil when nothing usable survives (or no file exists).
    private static func salvageVocabularyFile() -> SalvagedVocabulary? {
        let (data, object) = Persistence.rawObject(from: VocabularyStore.fileName)
        guard let data else { return nil }
        func quarantineCorrupt() {
            let backup = Persistence.backupCorruptFile(named: VocabularyStore.fileName, data: data)
            yapdiag("persistence: quarantine \(VocabularyStore.fileName) dropped=undecodable kept=0 backup=\(backup?.path ?? "none")")
        }
        func quarantineSalvage(dropped: Int, kept: Int) {
            let backup = Persistence.backupCorruptFile(named: VocabularyStore.fileName, data: data)
            yapdiag("persistence: salvage \(VocabularyStore.fileName) dropped=\(dropped) kept=\(kept) backup=\(backup?.path ?? "none")")
        }
        func decodeElement<T: Decodable>(_ type: T.Type, _ element: Any) -> T? {
            guard let elementData = try? JSONSerialization.data(withJSONObject: element),
                  let value = try? JSONDecoder().decode(type, from: elementData) else { return nil }
            return value
        }
        guard let object else {
            quarantineCorrupt()
            return nil
        }
        // Legacy flat shape: salvage its replacement list element-wise.
        if object["dictionaries"] == nil, let elements = object["replacements"] as? [Any] {
            let decoded = Persistence.decodeLossyElements(Replacement.self, elements: elements)
            if decoded.dropped > 0 {
                quarantineSalvage(dropped: decoded.dropped, kept: decoded.values.count)
            }
            guard !decoded.values.isEmpty else { return nil }
            return SalvagedVocabulary(
                dictionaries: [VocabDictionary(name: String(localized: "General"), enabled: true,
                                               replacements: decoded.values)],
                learned: [], migratedMacOSFix: false)
        }
        guard let elements = object["dictionaries"] as? [Any] else {
            quarantineCorrupt()
            return nil
        }
        var dictionaries: [VocabDictionary] = []
        var dropped = 0
        for element in elements {
            if let dictionary = decodeElement(VocabDictionary.self, element) {
                dictionaries.append(dictionary)
                continue
            }
            // One bad replacement must not lose the whole dictionary:
            // keep the replacements that decode, then rebuild the entry.
            guard var dictObject = element as? [String: Any],
                  let replacementElements = dictObject["replacements"] as? [Any]
            else {
                dropped += 1
                continue
            }
            let surviving = Persistence.decodeLossyElements(Replacement.self, elements: replacementElements)
            guard let replacementData = try? JSONEncoder().encode(surviving.values),
                  let replacementObject = (try? JSONSerialization.jsonObject(with: replacementData)) as? [Any]
            else {
                dropped += 1
                continue
            }
            dictObject["replacements"] = replacementObject
            guard let rebuiltData = try? JSONSerialization.data(withJSONObject: dictObject),
                  let dictionary = try? JSONDecoder().decode(VocabDictionary.self, from: rebuiltData)
            else {
                dropped += 1
                continue
            }
            dictionaries.append(dictionary)
            dropped += surviving.dropped
        }
        var learned: [LearnedCorrection] = []
        if let learnedElements = object["learned"] as? [Any] {
            let decoded = Persistence.decodeLossyElements(LearnedCorrection.self, elements: learnedElements)
            learned = decoded.values
            dropped += decoded.dropped
        }
        if dropped > 0 {
            quarantineSalvage(dropped: dropped, kept: dictionaries.count)
        }
        guard !dictionaries.isEmpty else { return nil }
        return SalvagedVocabulary(
            dictionaries: dictionaries, learned: learned,
            migratedMacOSFix: (object["migratedMacOSFix"] as? NSNumber)?.boolValue ?? false)
    }

    func apply(to text: String) -> String {
        apply(to: text, dictionaryIDs: nil)
    }

    /// A Whisper INITIAL-PROMPT built from the user's own vocabulary - the exact spellings the
    /// model should hear (names, jargon, brand casings). Priming the decoder with these makes it
    /// recognize the words in the FIRST place, instead of the post-hoc `apply` substitution only
    /// catching a mishear AFTER it happened ("grade the chips" for "gray the chips"). The same
    /// dictionary selection as `apply` (mode-pinned list, else all enabled). Returns nil when
    /// there's nothing worth priming. Length-capped well under Whisper's ~224-token prompt budget.
    func primingPrompt(dictionaryIDs: [UUID]?) -> String? {
        let selected: [VocabDictionary]
        if let dictionaryIDs {
            let idSet = Set(dictionaryIDs)
            selected = dictionaries.filter { idSet.contains($0.id) }
        } else {
            selected = dictionaries.filter { $0.enabled }
        }
        var seen = Set<String>()
        var terms: [String] = []
        for dict in selected {
            for r in dict.replacements {
                let term = r.to.trimmingCharacters(in: .whitespacesAndNewlines)
                // Skip empties, single chars, and long phrases (those aren't vocabulary the
                // decoder needs primed - they're reformattings the substitution handles).
                guard term.count >= 2, term.count <= 40 else { continue }
                if seen.insert(term.lowercased()).inserted { terms.append(term) }
            }
        }
        guard !terms.isEmpty else { return nil }
        var kept: [String] = []
        var budget = 0
        for t in terms {
            if budget + t.count + 2 > 200 { break }   // ~200 chars stays safely inside the window
            kept.append(t); budget += t.count + 2
        }
        // A glossary framing is the established way to bias Whisper toward specific words.
        return "Glossary: " + kept.joined(separator: ", ") + "."
    }

    /// Apply substitutions. When `dictionaryIDs` is nil, every enabled dictionary runs (the
    /// global default). When a mode supplies its own list, exactly those dictionaries run
    /// (whether or not they're globally enabled), so a mode can pin its own vocabulary.
    func apply(to text: String, dictionaryIDs: [UUID]?) -> String {
        let selected: [VocabDictionary]
        if let dictionaryIDs {
            let idSet = Set(dictionaryIDs)
            selected = dictionaries.filter { idSet.contains($0.id) }
        } else {
            selected = dictionaries.filter { $0.enabled }
        }
        var result = text
        for dict in selected {
            for r in dict.replacements where !r.from.isEmpty {
                result = VocabularyStore.applyReplacement(r, to: result)
            }
        }
        return result
    }

    static func applyReplacement(_ r: Replacement, to text: String) -> String {
        let options: NSRegularExpression.Options = r.caseSensitive ? [] : [.caseInsensitive]
        // Multi-word phrases match across any run of whitespace, so "as per say" catches the
        // spoken phrase however the recognizer spaced it - several heard words can collapse
        // into one replacement.
        let escaped = r.from.split(whereSeparator: { $0.isWhitespace })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        let pattern: String
        if r.wholeWord {
            func isWordChar(_ c: Character?) -> Bool {
                guard let c else { return false }
                return c.isLetter || c.isNumber || c == "_"
            }
            let lead = isWordChar(r.from.first) ? "\\b" : ""
            let trail = isWordChar(r.from.last) ? "\\b" : ""
            pattern = lead + escaped + trail
        } else {
            pattern = escaped
        }
        guard let regex = cachedRegex(pattern, caseSensitive: r.caseSensitive, options: options) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let template = NSRegularExpression.escapedTemplate(for: r.to)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    /// Compiled-regex cache keyed on (pattern, case-sensitivity). Both the pattern and the options
    /// derive entirely from the immutable fields of a Replacement, so an entry is always valid for
    /// its key and needs no invalidation. Removes redundant ICU compiles (applyReplacement runs
    /// ~2x per AI dictation, scaling with dictionary size) from the main-actor path.
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]
    private static let regexCacheLock = NSLock()
    private static func cachedRegex(_ pattern: String, caseSensitive: Bool,
                                    options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = (caseSensitive ? "1\u{0}" : "0\u{0}") + pattern
        regexCacheLock.lock(); defer { regexCacheLock.unlock() }
        if let hit = regexCache[key] { return hit }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        regexCache[key] = compiled
        return compiled
    }

    // MARK: Dictionaries

    /// Compare names and heard phrases with case and space runs removed.
    static func normalizedKey(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    func dictionaryNameConflict(_ name: String, excludingID: UUID? = nil) -> Bool {
        let key = VocabularyStore.normalizedKey(name)
        guard !key.isEmpty else { return false }
        return dictionaries.contains { $0.id != excludingID && VocabularyStore.normalizedKey($0.name) == key }
    }

    func uniqueDictionaryName(_ base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed
        var suffix = 2
        while dictionaryNameConflict(candidate) {
            candidate = "\(trimmed) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    /// Add a dictionary. A taken name gets a number suffix that the user sees in the list.
    @discardableResult
    func addDictionary(name: String) -> VocabDictionary {
        let base = name.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Dictionary") : name
        let unique = uniqueDictionaryName(base)
        if unique != base {
            validationMessage = String(localized: "A dictionary named \u{201C}\(base)\u{201D} already exists. The new dictionary is called \u{201C}\(unique)\u{201D}.")
        }
        let dict = VocabDictionary(name: unique)
        dictionaries.append(dict)
        save()
        return dict
    }

    @discardableResult
    func rename(_ dict: VocabDictionary, to name: String) -> Bool {
        guard let i = index(of: dict) else { return false }
        guard !dictionaryNameConflict(name, excludingID: dict.id) else {
            validationMessage = String(localized: "A dictionary named \u{201C}\(name)\u{201D} already exists. Pick a different name.")
            return false
        }
        dictionaries[i].name = name
        validationMessage = nil
        save()
        return true
    }

    func setEnabled(_ dict: VocabDictionary, _ enabled: Bool) {
        guard let i = index(of: dict) else { return }
        dictionaries[i].enabled = enabled
        save()
    }

    func deleteDictionary(_ dict: VocabDictionary) {
        dictionaries.removeAll { $0.id == dict.id }
        if dictionaries.isEmpty { dictionaries = [VocabDictionary(name: String(localized: "General"))] }
        save()
    }

    // MARK: Replacements

    /// True when `from` already stands in the dictionary. The heard phrase is the key:
    /// two entries with one heard phrase fight, and the first one wins.
    private func heardPhraseTaken(_ from: String, in dictID: UUID, excludingID: UUID? = nil) -> Bool {
        let key = VocabularyStore.normalizedKey(from)
        guard !key.isEmpty else { return false }
        guard let d = dictionaries.first(where: { $0.id == dictID }) else { return false }
        return d.replacements.contains { $0.id != excludingID && VocabularyStore.normalizedKey($0.from) == key }
    }

    @discardableResult
    func addReplacement(_ r: Replacement, to dictID: UUID) -> Bool {
        guard let i = dictionaries.firstIndex(where: { $0.id == dictID }) else { return false }
        guard !heardPhraseTaken(r.from, in: dictID) else {
            validationMessage = String(localized: "\u{201C}\(r.from)\u{201D} is already in this dictionary. Each heard phrase can appear once.")
            return false
        }
        dictionaries[i].replacements.append(r)
        validationMessage = nil
        save()
        return true
    }

    /// Edit an existing substitution in place, keyed by its stable ID.
    @discardableResult
    func updateReplacement(_ r: Replacement, in dictID: UUID) -> Bool {
        guard let d = dictionaries.firstIndex(where: { $0.id == dictID }),
              let i = dictionaries[d].replacements.firstIndex(where: { $0.id == r.id }) else { return false }
        guard !heardPhraseTaken(r.from, in: dictID, excludingID: r.id) else {
            validationMessage = String(localized: "\u{201C}\(r.from)\u{201D} is already in this dictionary. Each heard phrase can appear once.")
            return false
        }
        dictionaries[d].replacements[i] = r
        validationMessage = nil
        save()
        return true
    }

    /// Insert a copy of `r` right below it - handy for building families of similar fixes.
    /// The copy starts as a duplicate. The view warns the user to change its heard phrase.
    func duplicateReplacement(_ r: Replacement, in dictID: UUID) {
        guard let d = dictionaries.firstIndex(where: { $0.id == dictID }),
              let i = dictionaries[d].replacements.firstIndex(where: { $0.id == r.id }) else { return }
        var copy = r
        copy.id = UUID()
        dictionaries[d].replacements.insert(copy, at: i + 1)
        validationMessage = String(localized: "Duplicate created. Change the heard phrase. Each heard phrase can appear once in a dictionary.")
        save()
    }

    /// Reorder by drag: move the dragged replacement so it sits before `targetID`.
    /// Order matters - substitutions run top to bottom.
    func moveReplacement(id: UUID, before targetID: UUID, in dictID: UUID) {
        guard id != targetID,
              let d = dictionaries.firstIndex(where: { $0.id == dictID }),
              let from = dictionaries[d].replacements.firstIndex(where: { $0.id == id }) else { return }
        let item = dictionaries[d].replacements.remove(at: from)
        if let to = dictionaries[d].replacements.firstIndex(where: { $0.id == targetID }) {
            dictionaries[d].replacements.insert(item, at: to)
        } else {
            dictionaries[d].replacements.insert(item, at: from)
        }
        save()
    }

    func deleteReplacement(_ r: Replacement, in dictID: UUID) {
        guard let i = dictionaries.firstIndex(where: { $0.id == dictID }) else { return }
        dictionaries[i].replacements.removeAll { $0.id == r.id }
        save()
    }

    /// Convenience: add to the first dictionary (used for quick adds and by tests).
    @discardableResult
    func addReplacement(_ r: Replacement) -> Bool {
        if dictionaries.isEmpty { dictionaries = [VocabDictionary(name: String(localized: "General"))] }
        return addReplacement(r, to: dictionaries[0].id)
    }

    private func index(of dict: VocabDictionary) -> Int? {
        dictionaries.firstIndex { $0.id == dict.id }
    }

    private func save() {
        // The migration marker is stamped on EVERY save, so the mac-os fix runs exactly once
        // per install and a deliberate user delete stays deleted.
        Persistence.save(Snapshot(dictionaries: dictionaries, migratedMacOSFix: true, learned: learned),
                         to: VocabularyStore.fileName)
    }

    // MARK: - Learning from corrections

    /// Record a voice correction ("replace X with Y"). When the SAME mishear is corrected enough
    /// times, `pendingSuggestion` is raised so the UI can offer to make it permanent - which, once
    /// accepted, both fixes it automatically AND primes Whisper to hear it right next time.
    func noteCorrection(from rawFrom: String, to rawTo: String) {
        let from = rawFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = rawTo.trimmingCharacters(in: .whitespacesAndNewlines)
        // Learn only word-level fixes (not sentence rewrites), a real change, sane lengths.
        guard from.count >= 2, from.count <= 40, !to.isEmpty, to.count <= 40,
              from.lowercased() != to.lowercased(),
              from.split(separator: " ").count <= 3 else { return }
        let key = from.lowercased()
        // Already covered by a substitution? Nothing to learn.
        if dictionaries.contains(where: { $0.replacements.contains { $0.from.lowercased() == key } }) { return }
        if let i = learned.firstIndex(where: { $0.from.lowercased() == key }) {
            learned[i].count += 1
            learned[i].to = to   // remember the most recent target
            if learned[i].count >= VocabularyStore.suggestThreshold { pendingSuggestion = learned[i] }
        } else {
            learned.append(LearnedCorrection(from: from, to: to))
        }
        save()
    }

    /// Accept the pending suggestion: add it as a permanent substitution in a "Learned" dictionary.
    func acceptSuggestion() {
        guard let s = pendingSuggestion else { return }
        let replacement = Replacement(from: s.from, to: s.to)
        if let i = dictionaries.firstIndex(where: { $0.name == "Learned" }) {
            // The same heard phrase must not stand twice. Skip the second copy.
            if !heardPhraseTaken(s.from, in: dictionaries[i].id) {
                dictionaries[i].replacements.append(replacement)
            }
        } else {
            dictionaries.append(VocabDictionary(name: "Learned", enabled: true, replacements: [replacement]))
        }
        learned.removeAll { $0.from.lowercased() == s.from.lowercased() }
        pendingSuggestion = nil
        save()
    }

    /// Dismiss the suggestion and stop counting this pair, so it never nags again.
    func dismissSuggestion() {
        if let s = pendingSuggestion { learned.removeAll { $0.from.lowercased() == s.from.lowercased() } }
        pendingSuggestion = nil
        save()
    }
}

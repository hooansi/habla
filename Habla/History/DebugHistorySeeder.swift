import Foundation

#if DEBUG
/// Fake history for debug runs and end-to-end checks. The
/// `yap.debug.seedhistory` hook inserts these records so the Home and
/// History lists hold rows to act on. The records carry no audio files,
/// so no run through them can reach the audio-kept-for-undo path.
enum DebugHistorySeeder {
    /// How many records the hook adds when no count arrives.
    static let defaultCount = 6

    /// Texts for the fake records. The list repeats with a suffix when
    /// the caller asks for more records than texts.
    static let texts: [String] = [
        "Send the quarterly numbers to Maria before Friday and attach the latest forecast.",
        "Remind me to book the dentist appointment next Tuesday morning.",
        "The new onboarding flow looks good. Ship it after one more review pass.",
        "Draft a short reply to thank the team for the release help this week.",
        "Buy tickets for the train to the design workshop on Thursday.",
        "Summarize the call notes and share the action items with the group.",
        "Move the planning meeting to three o'clock and tell the whole team.",
        "Write a short note about the battery test results from yesterday."
    ]

    private static let modeNames = ["Clean Up", "Raw Transcription", "Message", "Note"]
    private static let appNames: [String?] = ["Mail", "Notes", "Slack", nil]

    /// Read the record count from the hook object. No object, or text
    /// that is not a number, gives `defaultCount`.
    static func count(from object: String?) -> Int {
        Int(object ?? "") ?? defaultCount
    }

    /// Insert fake records into a store, newest first. Returns how
    /// many records landed (retention off lands none).
    @discardableResult
    static func seed(count: Int, into store: HistoryStore, now: Date = Date()) -> Int {
        let before = store.records.count
        // Newest first: add() puts each record at the front, so insert oldest first.
        for record in makeRecords(count: count, now: now).reversed() { store.add(record) }
        return store.records.count - before
    }

    /// Make fake records, newest first. The count stays in 0...50.
    static func makeRecords(count: Int, now: Date = Date()) -> [DictationRecord] {
        let clamped = min(max(count, 0), 50)
        return (0..<clamped).map { index in
            let cycle = index / texts.count
            let base = texts[index % texts.count]
            let text = cycle == 0 ? base : "\(base) (\(cycle + 1))"
            return DictationRecord(
                date: now.addingTimeInterval(-Double(index) * 3_600 - Double(index) * 37),
                rawText: text, finalText: text,
                modeName: modeNames[index % modeNames.count],
                durationSeconds: Double(6 + (index * 3) % 20),
                appName: appNames[index % appNames.count],
                appBundleID: nil,
                localeIdentifier: "en_US",
                usedAI: index % 2 == 0,
                outcome: "pasted")
        }
    }
}
#endif

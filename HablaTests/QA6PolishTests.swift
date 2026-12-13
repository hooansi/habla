import XCTest
@testable import Habla

/// QA6 low-polish: Statistics median population (L2) and AI Actions card
/// subtitles (L3). M3 was a rig artifact (lane-verified, no code change);
/// L1 keeps the PR #98 rail policy (pinned in PopoverNavTests).
final class QA6PolishTests: XCTestCase {

    // MARK: L2 - Statistics describe delivered dictations only

    private func record(words: Int, outcome: String?, hoursAgo: Int = 1, seconds: Double = 30) -> DictationRecord {
        let date = Date().addingTimeInterval(Double(-hoursAgo) * 3600)
        let text = Array(repeating: "word", count: words).joined(separator: " ")
        return DictationRecord(date: date, rawText: text, finalText: text,
                               modeName: "Auto", durationSeconds: seconds,
                               localeIdentifier: "en_US", usedAI: false,
                               outcome: outcome)
    }

    func testDeliveredExcludesOnlyCancelled() {
        XCTAssertFalse(record(words: 0, outcome: "cancelled").isDelivered)
        XCTAssertFalse(record(words: 12, outcome: "cancelled").isDelivered)
        XCTAssertTrue(record(words: 9, outcome: "pasted").isDelivered)
        XCTAssertTrue(record(words: 9, outcome: "copied to clipboard").isDelivered)
        XCTAssertTrue(record(words: 9, outcome: nil).isDelivered)
    }

    func testMedianExcludesCancelledAndSilenceEntries() {
        // The QA6 shape: 18 words over delivered dictations, plus cancelled
        // silence (empty text) and a cancelled partial that never landed.
        let stats = Stats(records: [
            record(words: 9, outcome: "pasted", hoursAgo: 1),
            record(words: 9, outcome: "pasted", hoursAgo: 2),
            record(words: 0, outcome: "cancelled", hoursAgo: 3, seconds: 5),
            record(words: 0, outcome: "cancelled", hoursAgo: 4, seconds: 5),
            record(words: 0, outcome: "cancelled", hoursAgo: 5, seconds: 5),
            record(words: 30, outcome: "cancelled", hoursAgo: 6, seconds: 20),
        ])
        XCTAssertEqual(stats.count, 2)
        XCTAssertEqual(stats.totalWords, 18)
        XCTAssertEqual(stats.medianWords, 9)
    }

    func testMedianSkipsZeroWordDeliveredEntries() {
        // Legacy rows carry no outcome. An empty legacy row is silence, not
        // a typical dictation, so it stays out of the median only.
        let stats = Stats(records: [
            record(words: 10, outcome: nil, hoursAgo: 1),
            record(words: 20, outcome: "pasted", hoursAgo: 2),
            record(words: 30, outcome: "pasted", hoursAgo: 3),
            record(words: 40, outcome: "pasted", hoursAgo: 4),
            record(words: 0, outcome: nil, hoursAgo: 5, seconds: 4),
        ])
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.totalWords, 100)
        XCTAssertEqual(stats.medianWords, 30)
    }

    func testAllCancelledStatsAreEmpty() {
        let stats = Stats(records: [
            record(words: 0, outcome: "cancelled", seconds: 5),
            record(words: 4, outcome: "cancelled", seconds: 5),
        ])
        XCTAssertEqual(stats.count, 0)
        XCTAssertEqual(stats.totalWords, 0)
        XCTAssertEqual(stats.medianWords, 0)
    }

    // MARK: L3 - each AI Action card carries its own subtitle

    func testDefaultActionSubtitlesDifferAndAreTruthful() {
        let subtitles = AIActionStore.defaults.map(\.cardSubtitle)
        XCTAssertEqual(Set(subtitles).count, subtitles.count, "every default needs its own subtitle: \(subtitles)")
        for action in AIActionStore.defaults {
            XCTAssertFalse(action.cardSubtitle.isEmpty)
            XCTAssertNotEqual(action.cardSubtitle,
                              "A general rewrite prompt. It runs on the cleanup model your current mode uses.")
            // The subtitle leads with the action's own first instruction line.
            let firstLine = action.instructions.components(separatedBy: .newlines).first ?? ""
            XCTAssertTrue(action.cardSubtitle.hasPrefix(String(firstLine.prefix(24))),
                          "\(action.name): \(action.cardSubtitle)")
        }
    }

    func testSubtitleUsesFirstInstructionLineOnly() {
        let action = AIAction(name: "Probe", iconSystemName: "wand.and.stars",
                              instructions: "  First   line here.\nSecond line follows.")
        XCTAssertEqual(action.cardSubtitle, "First line here.")
    }

    func testSubtitleFallsBackWhenInstructionsAreEmpty() {
        let blank = AIAction(name: "Probe", iconSystemName: "wand.and.stars", instructions: "  \n  ")
        XCTAssertFalse(blank.cardSubtitle.isEmpty)
        XCTAssertTrue(blank.cardSubtitle.localizedCaseInsensitiveContains("instructions"))
    }

    func testSubtitleTruncatesLongInstructions() {
        let long = (0..<40).map { _ in "word" }.joined(separator: " ")
        let action = AIAction(name: "Probe", iconSystemName: "wand.and.stars", instructions: long)
        XCTAssertTrue(action.cardSubtitle.hasSuffix("…"))
        XCTAssertLessThanOrEqual(action.cardSubtitle.count, 111)
    }
}

import XCTest
@testable import Habla

/// QA11 consistency: Home Today tiles and Statistics must describe one
/// delivered population. Cancelled rows stay in History only. Duration
/// text must keep seconds on both surfaces (118 s reads 1:58, not 1m).
/// The debug goto hook must restore a closed main window (L2).
final class QA11ConsistencyTests: XCTestCase {

    // MARK: Seeded mix helpers

    private func record(date: Date, words: Int, seconds: Double, outcome: String?) -> DictationRecord {
        let text = Array(repeating: "word", count: words).joined(separator: " ")
        return DictationRecord(date: date, rawText: text, finalText: text,
                               modeName: "Auto", durationSeconds: seconds,
                               localeIdentifier: "en_US", usedAI: false,
                               outcome: outcome)
    }

    /// Twelve delivered rows (44 words, 75 s) plus four cancelled rows
    /// (12 words in one partial, 43 s). All rows carry today's date, so
    /// the Today derivation and the all-time derivation see one set.
    private func seededMix(now: Date) -> [DictationRecord] {
        var rows: [DictationRecord] = []
        let deliveredWords = [4, 4, 4, 4, 4, 4, 4, 4, 3, 3, 3, 3]
        let deliveredOutcomes: [String?] = [
            "pasted", "pasted", "pasted", "pasted", "pasted", "pasted",
            "pasted", "pasted", "pasted", "pasted", "copied to clipboard", nil,
        ]
        for index in deliveredWords.indices {
            let seconds = index == deliveredWords.count - 1 ? 9.0 : 6.0
            rows.append(record(date: now, words: deliveredWords[index],
                               seconds: seconds, outcome: deliveredOutcomes[index]))
        }
        rows.append(record(date: now, words: 0, seconds: 10, outcome: "cancelled"))
        rows.append(record(date: now, words: 0, seconds: 10, outcome: "cancelled"))
        rows.append(record(date: now, words: 0, seconds: 10, outcome: "cancelled"))
        rows.append(record(date: now, words: 12, seconds: 13, outcome: "cancelled"))
        return rows
    }

    // MARK: One delivered population on both derivations

    func testTodayAndStatisticsAgreeOnSeededMix() {
        let now = Date()
        let rows = seededMix(now: now)
        let today = TodayStats(records: rows, now: now)
        let stats = Stats(records: rows)

        XCTAssertEqual(today.dictations, 12)
        XCTAssertEqual(stats.count, 12)
        XCTAssertEqual(today.words, 44)
        XCTAssertEqual(stats.totalWords, 44)
        XCTAssertEqual(today.speakingMinutes * 60 + today.speakingSeconds, 75)
        XCTAssertEqual(Int(stats.totalSeconds), 75)
        XCTAssertEqual(today.paceWPM, 35)
        XCTAssertEqual(stats.wpm, 35)
        XCTAssertEqual(today.dictations, stats.count)
        XCTAssertEqual(today.words, stats.totalWords)
        XCTAssertEqual(Double(today.speakingMinutes * 60 + today.speakingSeconds),
                       stats.totalSeconds, accuracy: 0.001)
        XCTAssertEqual(today.paceWPM, stats.wpm)
    }

    func testCancelledOnlyTodayIsZeroOnBothDerivations() {
        let now = Date()
        let rows = [
            record(date: now, words: 0, seconds: 5, outcome: "cancelled"),
            record(date: now, words: 4, seconds: 5, outcome: "cancelled"),
        ]
        let today = TodayStats(records: rows, now: now)
        let stats = Stats(records: rows)
        XCTAssertEqual(today.dictations, 0)
        XCTAssertEqual(today.words, 0)
        XCTAssertEqual(today.speakingMinutes, 0)
        XCTAssertEqual(today.speakingSeconds, 0)
        XCTAssertEqual(today.paceWPM, 0)
        XCTAssertEqual(stats.count, 0)
        XCTAssertEqual(stats.totalWords, 0)
    }

    // MARK: Duration text keeps seconds

    func testDurationKeepsSeconds() {
        XCTAssertEqual(Stats.duration(0), "0:00")
        XCTAssertEqual(Stats.duration(45), "0:45")
        XCTAssertEqual(Stats.duration(59), "0:59")
        XCTAssertEqual(Stats.duration(60), "1:00")
        XCTAssertEqual(Stats.duration(65), "1:05")
        XCTAssertEqual(Stats.duration(118), "1:58")
        XCTAssertEqual(Stats.duration(118.1), "1:58")
        XCTAssertEqual(Stats.duration(3599), "59:59")
        XCTAssertEqual(Stats.duration(3600), "1:00:00")
        XCTAssertEqual(Stats.duration(3661), "1:01:01")
        XCTAssertEqual(Stats.duration(4520), "1:15:20")
    }

    func testTodaySplitFeedsTheSameDurationText() {
        let now = Date()
        let rows = [record(date: now, words: 44, seconds: 118.1, outcome: "pasted")]
        let today = TodayStats(records: rows, now: now)
        XCTAssertEqual(today.speakingMinutes, 1)
        XCTAssertEqual(today.speakingSeconds, 58)
        XCTAssertEqual(Stats.duration(Double(today.speakingMinutes * 60 + today.speakingSeconds)), "1:58")
        XCTAssertEqual(Stats.duration(Stats(records: rows).totalSeconds), "1:58")
    }

    // MARK: Debug goto restores a closed window (L2)

    /// The goto hook must hand restore plus navigate to showMainWindow,
    /// as the popover Open window path does. A manual reopen call loops
    /// over no windows and recreates nothing.
    func testDebugGotoDelegatesToShowMainWindow() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/App/AppDelegate.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        guard let start = source.range(of: "yap.debug.goto"),
              let end = source.range(of: "yap.debug.hidewindow") else {
            XCTFail("debug goto block not found")
            return
        }
        let block = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(block.contains("showMainWindow(destination:"),
                      "goto must restore via showMainWindow: \(block)")
        XCTAssertFalse(block.contains("applicationShouldHandleReopen"),
                       "a manual reopen call recreates no closed window")
        XCTAssertFalse(block.contains("orderFront(nil)"),
                       "orderFront on a destroyed window restores nothing")
    }
}

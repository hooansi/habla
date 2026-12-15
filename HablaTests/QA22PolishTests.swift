import XCTest
@testable import Habla

/// QA round 22 low-polish pins.
///
/// - L1: Home showed a pace at 0:10 while Statistics showed a dash
///   for the same delivered speech. One gate now decides both:
///   `Stats.meetsPaceGate`, read by `Stats` and by `TodayStats`.
///   Under it both tiles dash and carry the same hint; past it both
///   show the computed pace. QA8 keeps its Statistics pins (30 s
///   strict, hint text, delivered-only) and QA11 keeps its 75 s
///   agreement pin, deliberately unchanged: the threshold, the tile
///   math, and the delivered-only populations did not move. Only
///   Home stopped using its own seconds>0 gate.
/// - L2: A Utility Transform run never sets the dictation phase, so
///   the shell header kept the prior dictation word (Transcribing)
///   or Ready for the whole run. The header word now comes from
///   `UtilityStore.headerBusyWord`, read in the parent body and
///   passed down like phase (QA10 L1 pattern). The QA10 and QA13
///   source pins gained that input deliberately.
final class QA22PolishTests: XCTestCase {

    // MARK: L1 - one pace gate for Home and Statistics

    private func record(date: Date, words: Int, seconds: Double, outcome: String?) -> DictationRecord {
        let text = Array(repeating: "word", count: words).joined(separator: " ")
        return DictationRecord(date: date, rawText: text, finalText: text,
                               modeName: "Auto", durationSeconds: seconds,
                               localeIdentifier: "en_US", usedAI: false,
                               outcome: outcome)
    }

    func testSharedPaceGateTableHomeEqualsStatistics() {
        let now = Date()
        for seconds in [0.0, 10, 29, 30, 31, 60] {
            let rows = [record(date: now, words: 60, seconds: seconds, outcome: "pasted")]
            let today = TodayStats(records: rows, now: now)
            let stats = Stats(records: rows)
            XCTAssertEqual(today.paceWPM, stats.wpm,
                           "Home and Statistics must agree at \(seconds)s")
            XCTAssertEqual(today.paceHint,
                           StatsView.paceHint(wpm: stats.wpm, totalSeconds: stats.totalSeconds),
                           "both surfaces carry the same hint state at \(seconds)s")
            if seconds <= Stats.paceMinSeconds {
                XCTAssertEqual(today.paceWPM, 0, "under the gate Home dashes at \(seconds)s")
                XCTAssertTrue(today.paceHint?.contains("30s") == true,
                              "the Home dash names its gate at \(seconds)s: \(today.paceHint ?? "nil")")
            } else {
                XCTAssertGreaterThan(today.paceWPM, 0, "past the gate Home shows a pace at \(seconds)s")
                XCTAssertNil(today.paceHint, "past the gate no hint at \(seconds)s")
            }
        }
    }

    func testCancelledSpeechFeedsNeitherPaceGate() {
        // Delivered-only populations unchanged (QA11): a long cancelled
        // record must not open the gate on either surface.
        let now = Date()
        let rows = [
            record(date: now, words: 600, seconds: 600, outcome: "cancelled"),
            record(date: now, words: 1, seconds: 1, outcome: "pasted"),
        ]
        let today = TodayStats(records: rows, now: now)
        let stats = Stats(records: rows)
        XCTAssertEqual(today.totalSeconds, 1)
        XCTAssertEqual(today.paceWPM, 0)
        XCTAssertEqual(stats.wpm, 0)
        XCTAssertNotNil(today.paceHint)
    }

    // MARK: L2 - honest header word during a Utility run

    @MainActor
    func testUtilityBusyWordOverridesStaleDictationPhase() {
        // The QA22 case: phase still names the last dictation stage
        // while Transform runs. The Utility word wins.
        XCTAssertEqual(LiveState(phase: .transcribing, isPaused: false, utilityBusyWord: "Cleaning up"),
                       .busy("Cleaning up"))
        XCTAssertEqual(LiveState(phase: .transforming, isPaused: false, utilityBusyWord: "Cleaning up").word,
                       "Cleaning up")
        // At rest the header must not read Ready during the run.
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, utilityBusyWord: "Cleaning up").word,
                       "Cleaning up")
        // Run over, word gone: Ready returns.
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, utilityBusyWord: nil).word, "Ready")
    }

    @MainActor
    func testLiveDictationStatesStillWinOverUtilityWord() {
        XCTAssertEqual(LiveState(phase: .recording, isPaused: false, utilityBusyWord: "Cleaning up"),
                       .listening, "a live mic reads Listening, never the Utility word")
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: false, utilityBusyWord: "Cleaning up"),
                       .error("boom"))
        XCTAssertEqual(LiveState(phase: .recording, isPaused: true, utilityBusyWord: "Cleaning up"),
                       .paused)
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, isStarting: true, utilityBusyWord: "Cleaning up"),
                       .starting)
    }

    @MainActor
    func testUtilityStoreHeaderBusyWordTable() {
        let store = UtilityStore()
        XCTAssertNil(store.headerBusyWord)
        store.transformBusy = true
        XCTAssertEqual(store.headerBusyWord, "Cleaning up")
        store.transformBusy = false
        store.actionBusy = true
        XCTAssertEqual(store.headerBusyWord, "Cleaning up")
        store.actionBusy = false
        store.fileBusy = true
        store.fileStage = .transcribing
        XCTAssertEqual(store.headerBusyWord, "Transcribing")
        store.fileStage = .polishing
        XCTAssertEqual(store.headerBusyWord, "Cleaning up")
        store.fileBusy = false
        store.fileStage = .idle
        XCTAssertNil(store.headerBusyWord, "completion or cancel restores the dictation state")
    }

    // MARK: L2 wiring pin

    private enum Source {
        static let contentView = read("Habla/UI/ContentView.swift")
        static let shellBars = read("Habla/UI/ShellBars.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The parent shell must read the Utility busy word itself and
    /// pass it down, as it does for phase (QA10 L1). A child-only
    /// read could stick on the prior dictation word (QA22 L2).
    func testShellReadsUtilityBusyWordInParentBody() {
        XCTAssertEqual(Source.count("let utilityBusyWord = state.utility.headerBusyWord",
                                    in: Source.contentView), 1,
                       "ContentView body must read the busy word it passes down")
        XCTAssertEqual(Source.count("utilityBusyWord: utilityBusyWord",
                                    in: Source.contentView), 1,
                       "the bar must take the busy word as a value input")
        XCTAssertEqual(Source.count("var utilityBusyWord: String?",
                                    in: Source.shellBars), 1,
                       "the bar must store the passed busy word")
    }
}

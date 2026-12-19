import XCTest
@testable import Habla

/// QA13 polish pins.
///
/// L2: the Quick Edit listening card must name the stop affordance
/// for the trigger in use. Toggle mode ends on a second press;
/// push-to-talk ends on key release.
/// L3: export carries delivered dictations only. Cancelled rows
/// stay in History and out of the Markdown file. An export whose
/// shown rows are all cancelled reads as nothing to export.
/// L4: the sidebar History badge counts every row, cancelled
/// included. Its accessibility label must say so. Home counts
/// delivered dictations only and needs no change.
/// L5: while a session arms, status reads Starting, not Ready
/// and not Listening. Paused and error keep their words.
@MainActor
final class QA13PolishTests: XCTestCase {

    // MARK: L2 Quick Edit listening detail

    func testListeningDetailNamesToggleStopAffordance() {
        XCTAssertEqual(QuickEditPopupView.listeningDetail(trigger: .toggle, liveText: ""),
                       "Say what to change, then press the key again to finish.")
    }

    func testListeningDetailKeepsReleaseCopyForPushToTalk() {
        XCTAssertEqual(QuickEditPopupView.listeningDetail(trigger: .pushToTalk, liveText: ""),
                       "Say what to change, then release the key.")
    }

    /// Only push-to-talk gets the release copy. Any other trigger
    /// value, off included, names the press-again stop.
    func testListeningDetailGivesReleaseCopyOnlyToPushToTalk() {
        XCTAssertEqual(QuickEditPopupView.listeningDetail(trigger: .off, liveText: ""),
                       "Say what to change, then press the key again to finish.")
    }

    func testListeningDetailQuotesLiveText() {
        XCTAssertEqual(QuickEditPopupView.listeningDetail(trigger: .toggle, liveText: "capitalize this"),
                       "\u{201C}capitalize this\u{201D}")
        XCTAssertEqual(QuickEditPopupView.listeningDetail(trigger: .pushToTalk, liveText: "  capitalize this  "),
                       "\u{201C}capitalize this\u{201D}")
    }

    // MARK: L3 export filtering

    private func record(text: String, outcome: String?) -> DictationRecord {
        DictationRecord(date: Date(timeIntervalSince1970: 1_700_000_000),
                        rawText: text, finalText: text, modeName: "Auto",
                        durationSeconds: 5, localeIdentifier: "en_US",
                        usedAI: false, outcome: outcome)
    }

    func testExportableRecordsSkipCancelled() {
        let delivered = record(text: "first words", outcome: "pasted")
        let blankCancelled = record(text: "", outcome: "cancelled")
        let copied = record(text: "second words", outcome: "copied to clipboard")
        let legacy = record(text: "old words", outcome: nil)
        let spokenCancelled = record(text: "partial words", outcome: "cancelled")

        let exportable = HistorySettingsView.exportableRecords(
            [delivered, blankCancelled, copied, legacy, spokenCancelled])

        XCTAssertEqual(exportable, [delivered, copied, legacy])
    }

    /// Kept records keep the old byte format exactly. Cancelled
    /// rows contribute no section at all.
    func testExportMarkdownExcludesCancelledByteIdenticalForKept() {
        let delivered = record(text: "first words", outcome: "pasted")
        let cancelled = record(text: "", outcome: "cancelled")
        let copied = record(text: "second words", outcome: "copied")

        func section(_ row: DictationRecord) -> String {
            "### \(row.modeName) (\(row.date.formatted()))\n\n\(row.finalText)\n"
        }
        let expected = [section(delivered), section(copied)].joined(separator: "\n")

        XCTAssertEqual(HistorySettingsView.exportMarkdown([delivered, cancelled, copied]), expected)
        XCTAssertEqual(HistorySettingsView.exportMarkdown([delivered, copied]), expected)
    }

    func testExportMarkdownIsEmptyWhenOnlyCancelled() {
        XCTAssertEqual(HistorySettingsView.exportMarkdown([record(text: "", outcome: "cancelled")]), "")
        XCTAssertEqual(HistorySettingsView.exportMarkdown([]), "")
    }

    func testExportEmptyMessageNamesTheEmptyCase() {
        XCTAssertEqual(HistorySettingsView.exportEmptyMessage(totalCount: 0, resultCount: 0),
                       "Dictate something first. Your exports will appear here.")
        XCTAssertEqual(HistorySettingsView.exportEmptyMessage(totalCount: 4, resultCount: 0),
                       "No dictations match the current filters. Clear the filters to export more.")
        XCTAssertEqual(HistorySettingsView.exportEmptyMessage(totalCount: 4, resultCount: 2),
                       "No delivered dictations to export. Cancelled dictations stay in History but are left out of exports.")
    }

    func testExportHelpTextFollowsExportableCount() {
        XCTAssertEqual(HistorySettingsView.exportHelpText(resultCount: 3, exportableCount: 2),
                       "Export the dictations shown here as Markdown.")
        XCTAssertEqual(HistorySettingsView.exportHelpText(resultCount: 0, exportableCount: 0),
                       "No dictations to export yet. Dictate something first, or clear the filters.")
        XCTAssertEqual(HistorySettingsView.exportHelpText(resultCount: 2, exportableCount: 0),
                       "No delivered dictations to export here. Cancelled dictations are left out of exports.")
    }

    // MARK: L4 History badge label

    func testHistoryBadgeLabelSaysItIncludesCancelled() {
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .history, count: 7),
                       "History, 7 recordings including cancelled")
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .history, count: 1),
                       "History, 1 recording including cancelled")
    }

    func testRailLabelWithoutBadgeStaysPlain() {
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .history, count: nil), "History")
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .history, count: 0), "History")
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .modes, count: 5), "Modes")
        XCTAssertEqual(ContentView.railAccessibilityLabel(for: .home, count: nil), "Home")
    }

    // MARK: L5 starting state

    func testStartingWinsOverIdleAndRecordingWords() {
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, isStarting: true), .starting)
        XCTAssertEqual(LiveState(phase: .recording, isPaused: false, isStarting: true), .starting)
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, isStarting: true).word,
                       "Starting\u{2026}")
    }

    /// Arm ends, then the phase word returns: Ready at rest,
    /// Listening once the session is live.
    func testPhaseWordsReturnWhenNotStarting() {
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false, isStarting: false), .idle)
        XCTAssertEqual(LiveState(phase: .recording, isPaused: false, isStarting: false), .listening)
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false).word, "Ready")
        XCTAssertEqual(LiveState(phase: .recording, isPaused: false).word, "Listening")
    }

    /// A failed arm keeps the error surface. A paused mic keeps
    /// its word. Starting never hides either.
    func testStartingNeverHidesErrorOrPaused() {
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: false, isStarting: true),
                       .error("boom"))
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: false, isStarting: true).word,
                       "Needs attention")
        XCTAssertEqual(LiveState(phase: .recording, isPaused: true, isStarting: true), .paused)
    }

    func testStartingDotIsCalmAndStill() {
        let starting = LiveState(phase: .recording, isPaused: false, isStarting: true)
        XCTAssertEqual(starting.dotColor, NothingColor.soft)
        XCTAssertFalse(starting.pulses)
    }

    // MARK: View wiring pins

    private enum Source {
        static let contentView = read("Habla/UI/ContentView.swift")
        static let shellBars = read("Habla/UI/ShellBars.swift")
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let quickEditWindow = read("Habla/UI/QuickEditWindow.swift")
        static let historySettings = read("Habla/Settings/HistorySettingsView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The shell must read the starting flag in its parent body
    /// and pass it down, as it does for phase and pause (QA10 L1).
    func testShellReadsStartingInParentBody() {
        XCTAssertEqual(Source.count("let starting = state.controller.isStarting",
                                    in: Source.contentView), 1,
                       "ContentView body must read the starting flag it passes down")
        // QA22 L2 adds the Utility busy word input, read and passed
        // the same way. The pin gains it deliberately.
        XCTAssertEqual(Source.count("ShellStatusBar(state: state, modeName: modeName, phase: phase, isPaused: paused, isStarting: starting, utilityBusyWord: utilityBusyWord, modeBackTitle: modeBackTitle, onModeBack: { modePath.removeLast() })",
                                    in: Source.contentView), 1,
                       "the bar must take the starting flag as a value input")
        XCTAssertEqual(Source.count("var phase: DictationController.Phase\n    var isPaused: Bool\n    var isStarting: Bool",
                                    in: Source.shellBars), 1,
                       "the bar must store the passed starting flag")
        XCTAssertEqual(Source.count("var utilityBusyWord: String?",
                                    in: Source.shellBars), 1,
                       "the bar must store the passed Utility busy word (QA22 L2)")
    }

    /// The controller must feed the flag into its LiveState, so
    /// the panel, the strip, and the menu read the same word.
    func testControllerFeedsStartingIntoLiveState() {
        XCTAssertEqual(Source.count("var isStarting: Bool { startInFlight }",
                                    in: Source.controller), 1,
                       "isStarting must mirror the in-flight start flag")
        XCTAssertEqual(Source.count("init(phase: controller.phase, isPaused: controller.isPaused, isStarting: controller.isStarting)",
                                    in: Source.shellBars), 1,
                       "the controller mapping must carry the starting flag")
    }

    /// The listening card must derive its detail from the trigger
    /// in settings, not from one fixed copy line.
    func testQuickEditDetailDerivesFromTrigger() {
        XCTAssertEqual(Source.count("settings?.quickEditTrigger ?? .toggle",
                                    in: Source.quickEditWindow), 1,
                       "the card must read the Quick Edit trigger from settings")
    }

    /// Export must build its file from the exportable rows only.
    func testExportUsesExportableRows() {
        XCTAssertEqual(Source.count("let exportable = Self.exportableRecords(results)",
                                    in: Source.historySettings), 1,
                       "export must filter cancelled rows before the empty guard")
        XCTAssertEqual(Source.count("Self.exportMarkdown(exportable)",
                                    in: Source.historySettings), 1,
                       "the file must come from the exportable rows")
    }
}

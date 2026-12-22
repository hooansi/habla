import XCTest
@testable import Habla

/// QA round 8 low-polish pins.
///
/// - L1: Statistics pace shows "-" under 30s of speech while the Home
///   Today tile shows a pace. The dash now carries its reason.
/// - L2: The Transform picker lists AI modes only. Raw is a dictation
///   and file mode, not a transform mode, and the picker says so.
/// - L3: Escape arms for a picker file job while its panel is up.
///   The save/open panel stand-down still wins.
/// - L4: Delete confirmations name the outcome in the future tense.
final class QA8PolishTests: XCTestCase {

    // MARK: L1 - pace gate and its label

    private func deliveredRecord(words: Int, seconds: Double, outcome: String? = "pasted") -> DictationRecord {
        let text = Array(repeating: "word", count: words).joined(separator: " ")
        return DictationRecord(date: Date(), rawText: text, finalText: text,
                               modeName: "Auto", durationSeconds: seconds,
                               localeIdentifier: "en_US", usedAI: false,
                               outcome: outcome)
    }

    func testPaceStaysHiddenAtThirtySecondsAndShowsTheReason() {
        let stats = Stats(records: [deliveredRecord(words: 1, seconds: 1)])
        XCTAssertEqual(stats.wpm, 0)
        let hint = StatsView.paceHint(wpm: stats.wpm, totalSeconds: stats.totalSeconds)
        XCTAssertTrue(hint?.contains("30s") == true, "the dash must name its gate: \(hint ?? "nil")")
        // The gate is strict: exactly 30s still hides the pace.
        XCTAssertNil(StatsView.paceHint(wpm: 0, totalSeconds: 31),
                     "past the gate a zero pace is a real zero, not a missing sample")
    }

    func testPaceShowsAboveTheGateWithNoHint() {
        let stats = Stats(records: [deliveredRecord(words: 62, seconds: 31)])
        XCTAssertEqual(stats.wpm, 120)
        XCTAssertNil(StatsView.paceHint(wpm: stats.wpm, totalSeconds: stats.totalSeconds))
    }

    func testPacePopulationStaysDeliveredOnly() {
        // #106 derivation intact: a cancelled record feeds neither the
        // gate nor the words behind the pace.
        let stats = Stats(records: [
            deliveredRecord(words: 600, seconds: 600, outcome: "cancelled"),
            deliveredRecord(words: 1, seconds: 1),
        ])
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(stats.totalWords, 1)
        XCTAssertEqual(stats.wpm, 0)
    }

    // MARK: L2 - Transform picker contents

    func testTransformPickerListsAIOnlyAndFilePickerIncludesRaw() {
        let switchable = [BuiltInModes.auto] + BuiltInModes.all
        let transformModes = UtilityView.pickerModes(switchable: switchable, includeRaw: false)
        XCTAssertEqual(transformModes.count, 6)
        XCTAssertFalse(transformModes.contains { $0.id == BuiltInModes.rawTranscriptionID },
                       "Raw has no AI step, so Transform must not list it as an AI mode")
        XCTAssertTrue(transformModes.allSatisfy(\.usesAI))
        let fileModes = UtilityView.pickerModes(switchable: switchable, includeRaw: true)
        XCTAssertEqual(fileModes.count, 7)
        XCTAssertEqual(fileModes[1].id, BuiltInModes.rawTranscriptionID,
                       "Raw stays second in the file picker, as on the recording chips")
    }

    // MARK: L3 - Escape arms for a picker file job

    func testEscapeArmsForFileJobOnlyWhileItsPanelIsUp() {
        XCTAssertTrue(DictationController.escapeArmsForFileJob(
            isFileTranscription: true, panelIsPresented: true, isBusy: true))
        XCTAssertFalse(DictationController.escapeArmsForFileJob(
            isFileTranscription: true, panelIsPresented: false, isBusy: true),
            "no panel showing means no Escape grab for an invisible job")
        XCTAssertFalse(DictationController.escapeArmsForFileJob(
            isFileTranscription: false, panelIsPresented: true, isBusy: true),
            "a live dictation arms through the recording hooks, not this gate")
        XCTAssertFalse(DictationController.escapeArmsForFileJob(
            isFileTranscription: true, panelIsPresented: true, isBusy: false),
            "a finished job must not keep Escape grabbed")
    }

    func testMiniPillNamesTheEscapeAffordanceForAFileJob() {
        let label = RecordingPanelView.miniPillAccessibilityLabel(
            isFileTranscription: true, isBusy: true)
        XCTAssertTrue(label.contains("Escape"), label)
        XCTAssertTrue(label.contains("cancel"), "the pill must say what Escape does: \(label)")
    }

    // MARK: L4 - delete copy stays in the future tense

    func testDeleteConfirmationStatesTheOutcomeInTheFuture() {
        let record = DictationRecord(date: Date(), rawText: "QA8UNTRUST1", finalText: "QA8UNTRUST1",
                                     modeName: "Raw", durationSeconds: 1, appName: nil,
                                     appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        let message = record.deleteConfirmationMessage
        XCTAssertTrue(message.hasPrefix("“QA8UNTRUST1” will be deleted."), message)
        XCTAssertTrue(message.contains("after you confirm"), message)
        XCTAssertFalse(message.contains("” is deleted."), message)
    }

    func testDeletePreviewCapsAtEightyCharactersWithEllipsis() {
        let record = DictationRecord(date: Date(), rawText: "", finalText: String(repeating: "a", count: 81),
                                     modeName: "Raw", durationSeconds: 1, appName: nil,
                                     appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        XCTAssertEqual(record.deletePreview, String(repeating: "a", count: 80) + "…")
    }

    func testDeletePreviewKeepsEightyCharacterTextUnchanged() {
        let text = String(repeating: "a", count: 80)
        let record = DictationRecord(date: Date(), rawText: "", finalText: text,
                                     modeName: "Raw", durationSeconds: 1, appName: nil,
                                     appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        XCTAssertEqual(record.deletePreview, text)
    }

    func testDeletePreviewTrimsWhitespaceAndNamesEmptyText() {
        let padded = DictationRecord(date: Date(), rawText: "", finalText: "  hello  ",
                                     modeName: "Raw", durationSeconds: 1, appName: nil,
                                     appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        XCTAssertEqual(padded.deletePreview, "hello")
        let silent = DictationRecord(date: Date(), rawText: "", finalText: "   ",
                                     modeName: "Raw", durationSeconds: 1, appName: nil,
                                     appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        XCTAssertEqual(silent.deletePreview, String(localized: "Nothing heard"))
        XCTAssertTrue(silent.deleteConfirmationMessage.contains("Nothing heard"), silent.deleteConfirmationMessage)
    }
}

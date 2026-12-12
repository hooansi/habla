import XCTest
@testable import Habla

/// Regression tests for the QA history bugs: the AI-only filter flag and the
/// statistics header grammar.
final class QAHistoryRegressionTests: XCTestCase {

    // MARK: usedAI recording (bug 1)

    /// A Clean Up dictation cleaned by the bundled GGUF model must record
    /// usedAI=true. The old rule also required Apple Intelligence, so every
    /// GGUF-cleaned entry was recorded false and AI only showed 0 of 2.
    func testRecordedUsedAIGGUFApplied() {
        XCTAssertTrue(DictationController.recordedUsedAI(
            modeUsesAI: true, cleanupModel: "Phi-3.5 Mini", cleanupApplied: true))
    }

    func testRecordedUsedAIAppleApplied() {
        XCTAssertTrue(DictationController.recordedUsedAI(
            modeUsesAI: true, cleanupModel: "Apple Intelligence", cleanupApplied: true))
    }

    /// No cleanup engine ran: the flag stays false even for an AI mode.
    func testRecordedUsedAINoEngine() {
        XCTAssertFalse(DictationController.recordedUsedAI(
            modeUsesAI: true, cleanupModel: nil, cleanupApplied: false))
    }

    /// Cleanup ran but its output was discarded by a guard: the delivered
    /// text is the raw transcript, so the flag stays false.
    func testRecordedUsedAICleanupDiscarded() {
        XCTAssertFalse(DictationController.recordedUsedAI(
            modeUsesAI: true, cleanupModel: "Phi-3.5 Mini", cleanupApplied: false))
    }

    /// A non-AI mode never records the flag, even with stale cleanup state.
    func testRecordedUsedAIRawMode() {
        XCTAssertFalse(DictationController.recordedUsedAI(
            modeUsesAI: false, cleanupModel: nil, cleanupApplied: false))
        XCTAssertFalse(DictationController.recordedUsedAI(
            modeUsesAI: false, cleanupModel: "Phi-3.5 Mini", cleanupApplied: true))
    }

    /// The AI-only filter keeps exactly the records the resolver marks.
    func testAIOnlyFilterKeepsAppliedRecords() {
        let applied = DictationRecord(
            date: Date(), rawText: "raw words", finalText: "Clean words.",
            modeName: "Clean Up", durationSeconds: 3, localeIdentifier: "en",
            usedAI: DictationController.recordedUsedAI(
                modeUsesAI: true, cleanupModel: "Phi-3.5 Mini", cleanupApplied: true))
        let raw = DictationRecord(
            date: Date(), rawText: "raw words", finalText: "raw words",
            modeName: "Raw Transcription", durationSeconds: 3, localeIdentifier: "en",
            usedAI: DictationController.recordedUsedAI(
                modeUsesAI: false, cleanupModel: nil, cleanupApplied: false))
        let aiOnly = [applied, raw].filter { $0.usedAI }
        XCTAssertEqual(aiOnly.map(\.id), [applied.id])
    }

    // MARK: Statistics grammar (bug 4)

    func testStatsSinceLabelSingular() {
        let label = StatsView.sinceLabel(count: 1, since: Date())
        XCTAssertTrue(label.contains("1 dictation since"), label)
        XCTAssertFalse(label.contains("1 dictations"), label)
    }

    func testStatsSinceLabelPlural() {
        let label = StatsView.sinceLabel(count: 2, since: Date())
        XCTAssertTrue(label.contains("2 dictations since"), label)
    }
}

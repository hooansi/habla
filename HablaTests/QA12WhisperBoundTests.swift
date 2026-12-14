import XCTest
@testable import Habla

/// QA round 12 pin. A dictation transcription could spin silently and
/// without bound: a noise clip that passed the raw-voice gate ran an
/// adaptive beam decode with no deadline, no token cap, and no progress
/// line after the stop press. The header stayed on Transcribing until
/// the user pressed Escape.
///
/// Required behavior:
/// - The dictation budget scales with clip length, with a floor, so a
///   legitimately long dictation on slow hardware never trips it.
/// - An abandoned transcription reads as empty: the status names the
///   timeout, and the History decision treats it like the silent gate
///   (an honest cancelled entry at most, never a success).
final class QA12WhisperBoundTests: XCTestCase {

    // MARK: Scaled budget

    func testBudgetFloorCoversShortClips() {
        XCTAssertEqual(DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 0),
                       DictationController.dictationTranscriptionFloorSeconds)
        XCTAssertEqual(DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 5),
                       DictationController.dictationTranscriptionFloorSeconds)
        XCTAssertEqual(DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 10),
                       DictationController.dictationTranscriptionFloorSeconds)
    }

    func testBudgetScalesWithClipLength() {
        // The QA12 shape: a ~35 s clip gets minutes, not a fixed cap.
        XCTAssertEqual(DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 35),
                       175, accuracy: 0.001)
        // A five-minute dictation scales past any fixed budget.
        XCTAssertEqual(DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 300),
                       1500, accuracy: 0.001)
    }

    func testBudgetNeverShrinksAsClipGrows() {
        var previous = DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: 0)
        for clip in stride(from: 5.0, through: 300.0, by: 5.0) {
            let budget = DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: clip)
            XCTAssertGreaterThanOrEqual(budget, previous)
            previous = budget
        }
    }

    func testBudgetStaysGenerousAgainstClipLength() {
        // At every length the allowance is at least the floor and at
        // least a generous multiple of the clip itself.
        for clip in [1.0, 10.0, 35.0, 120.0, 300.0] {
            let budget = DictationController.dictationTranscriptionBudgetSeconds(clipSeconds: clip)
            XCTAssertGreaterThanOrEqual(budget, DictationController.dictationTranscriptionFloorSeconds)
            XCTAssertGreaterThanOrEqual(budget, clip * 4)
        }
    }

    // MARK: Honest abandon

    func testAbandonedEmptyMessageNamesTheTimeout() {
        let message = DictationController.emptyTranscriptMessage(transcriptionAbandoned: true)
        XCTAssertTrue(message.contains("timed out"),
                      "the status must name the timeout, got: \(message)")
    }

    func testUnabandonedEmptyMessageStaysTheNoVoiceCopy() {
        let message = DictationController.emptyTranscriptMessage(transcriptionAbandoned: false)
        XCTAssertTrue(message.contains("Nothing was transcribed"))
        XCTAssertFalse(message.contains("timed out"))
    }

    func testAbandonedEmptyRecordsLikeTheSilentGate() {
        // The finish path passes the abandon through the same decision
        // as the silence gate: a cancelled entry only when the user
        // keeps cancelled dictations and history is on.
        XCTAssertTrue(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: true,
            isToolSession: false, silenceGateTripped: true))
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: false, saveHistory: true,
            isToolSession: false, silenceGateTripped: true))
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: false,
            isToolSession: false, silenceGateTripped: true))
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: true,
            isToolSession: true, silenceGateTripped: true))
    }
}

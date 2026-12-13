import XCTest
@testable import Habla

/// QA round 5 cancel regressions.
///
/// - B1: Esc-cancel and silence produced no History entry in a silent VM.
///   The copy promises a saved cancelled entry when "Keep canceled
///   dictations" is on. Three paths dropped the record: the recording
///   drain required non-empty text, a cancel during transcription never
///   archived, and a silence-gated stop took the never-save timing.
///   Fixes pinned here: archiving covers recording and processing
///   phases, a cancelled drain saves even with empty text, and a
///   silence-gated stop saves a cancelled entry. Delivery still never
///   happens for silent audio: recording a cancelled entry is not
///   delivering invented words.
///
/// - M6: a digit pressed mid-dictation typed into the target document.
///   The digit tap armed only when the phase became .recording, after
///   the mic-permission await and the synchronous start prologue.
///   Fix pinned here: the tap arms at the start attempt, and a digit
///   switches modes only while recording.
final class QA5CancelTests: XCTestCase {

    // MARK: B1 archive predicate covers every cancel phase

    func testArchiveCancelledCoversRecordingPhase() {
        XCTAssertTrue(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .recording,
            hasEngine: true, isScratchpad: false))
    }

    func testArchiveCancelledCoversProcessingPhases() {
        XCTAssertTrue(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .transcribing,
            hasEngine: true, isScratchpad: false),
            "Esc during transcription must save the cancelled entry the copy promises")
        XCTAssertTrue(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .transforming,
            hasEngine: true, isScratchpad: false))
    }

    func testArchiveCancelledRequiresSettingEngineAndMicSession() {
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: false, phase: .recording,
            hasEngine: true, isScratchpad: false),
            "setting off: cancel discards truly")
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: false, phase: .transcribing,
            hasEngine: true, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .recording,
            hasEngine: false, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .recording,
            hasEngine: true, isScratchpad: true),
            "scratchpad tool input never enters History")
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .idle,
            hasEngine: true, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(
            recordCancelledDictations: true, phase: .error("x"),
            hasEngine: true, isScratchpad: false))
    }

    // MARK: B1 silent audio still records when archiving is on

    func testCancelledDrainSavesEvenWhenTextIsEmpty() {
        // The predicate takes no text at all: emptiness cannot block the
        // save. A silent cancel drains to empty text and still records.
        XCTAssertTrue(DictationController.shouldRecordCancelled(
            saveHistory: true, archiveCancelled: true))
        XCTAssertFalse(DictationController.shouldRecordCancelled(
            saveHistory: false, archiveCancelled: true))
        XCTAssertFalse(DictationController.shouldRecordCancelled(
            saveHistory: true, archiveCancelled: false))
    }

    func testSilentStopRecordsCancelledWhenArchiving() {
        XCTAssertTrue(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: true,
            isToolSession: false, silenceGateTripped: true),
            "a silence-gated stop records a cancelled entry; it delivers nothing")
    }

    func testSilentStopDiscardsWhenArchivingIsOff() {
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: false, saveHistory: true,
            isToolSession: false, silenceGateTripped: true),
            "setting off: true discard, as the copy says")
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: false,
            isToolSession: false, silenceGateTripped: true))
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: true,
            isToolSession: true, silenceGateTripped: true),
            "scratchpad tool input never enters History")
        XCTAssertFalse(DictationController.shouldRecordSilentCancelled(
            recordCancelledDictations: true, saveHistory: true,
            isToolSession: false, silenceGateTripped: false),
            "an empty transcript with voice present keeps the old no-save path")
    }

    // MARK: M6 digit tap arming window

    func testDigitTapArmsAtStartAttemptNotOnlyAtRecordingPhase() {
        XCTAssertTrue(DictationController.digitTapArmed(
            isPreviewInstance: false, startInFlight: true, isRecording: false),
            "the start prologue window must be covered or digits leak into the document")
        XCTAssertTrue(DictationController.digitTapArmed(
            isPreviewInstance: false, startInFlight: true, isRecording: true))
        XCTAssertTrue(DictationController.digitTapArmed(
            isPreviewInstance: false, startInFlight: false, isRecording: true))
    }

    func testDigitTapDisarmsOutsideStartAndRecording() {
        XCTAssertFalse(DictationController.digitTapArmed(
            isPreviewInstance: false, startInFlight: false, isRecording: false),
            "after stop the keyboard belongs to the user again")
        XCTAssertFalse(DictationController.digitTapArmed(
            isPreviewInstance: true, startInFlight: true, isRecording: true),
            "preview panels are inert and must not arm global key taps")
    }

    func testDigitSwitchAppliesOnlyWhileRecording() {
        XCTAssertTrue(DictationController.digitSwitchApplies(isRecording: true))
        XCTAssertFalse(DictationController.digitSwitchApplies(isRecording: false),
                       "a digit in the start window is swallowed, never typed and never switching early")
    }
}

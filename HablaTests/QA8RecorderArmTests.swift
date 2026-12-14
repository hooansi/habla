import XCTest
@testable import Habla

/// QA round 8 recorder arm finding (Medium).
///
/// Diag on a cold route read: prepare took 4598 ms, the first start
/// failed, the fresh-engine retry started in 35 ms, and the session
/// still threw the unavailable error. One 5 s budget spanned prepare,
/// start, and the retry. The retry success was discarded for total
/// elapsed time, not for its own cost.
///
/// Fix rule: each attempt carries its own prepare budget and start
/// budget. A retry that succeeds inside its own budgets is accepted
/// even when the total time passes the old 5 s mark. A total budget
/// still stops endless retries. A failed arm cleans up its engine
/// and its IO on every throw path.
final class QA8RecorderArmTests: XCTestCase {

    // MARK: QA8 acceptance (retry success inside its own budgets)

    /// QA8 numbers: attempt 1 spent 4598 ms in prepare and then failed
    /// at start. Attempt 2 (fresh engine) finished prepare and start
    /// in 35 ms total. The old cumulative 5 s budget threw the session
    /// away 8 ms after the retry succeeded. The new rule accepts it.
    func testRetrySuccessAcceptedAfterSlowFirstPrepare() {
        let firstPrepare: TimeInterval = 4.598
        let retryPrepare: TimeInterval = 0.020
        let retryStart: TimeInterval = 0.015
        // QA8 threw at the 5 s mark, 8 ms after the retry success line.
        // The failed start plus the retire span the rest of the time.
        let cumulativeAtRetrySuccess = firstPrepare + 0.767 + retryPrepare + retryStart

        XCTAssertTrue(AudioRecorder.armPrepareAccepted(firstPrepare),
                      "the cold first prepare must stay inside its own budget")
        XCTAssertTrue(AudioRecorder.armSuccessAccepted(prepareSeconds: retryPrepare,
                                                       startSeconds: retryStart,
                                                       generationCurrent: true),
                      "a fast retry success must be accepted (QA8)")
        XCTAssertGreaterThan(cumulativeAtRetrySuccess, 5.0,
                             "QA8 cumulative time passed the old 5 s budget")
        XCTAssertTrue(AudioRecorder.armTotalAllowsAnotherAttempt(totalElapsed: cumulativeAtRetrySuccess),
                      "the total budget must still allow the retry attempt")
    }

    /// A superseded arm (the caller already timed out and aborted it)
    /// must never be accepted, even when its steps were fast. The
    /// stale thread cleans up its own engine instead of going live.
    func testSupersededArmSuccessIsRejected() {
        XCTAssertFalse(AudioRecorder.armSuccessAccepted(prepareSeconds: 0.020,
                                                        startSeconds: 0.015,
                                                        generationCurrent: false),
                       "an aborted arm that finishes late must clean up, not go live")
    }

    // MARK: Per-attempt budgets

    func testPrepareOverBudgetIsRejected() {
        XCTAssertFalse(AudioRecorder.armPrepareAccepted(6.0),
                       "a prepare past its budget fails the attempt; a fresh retry follows")
        XCTAssertFalse(AudioRecorder.armAttemptAccepted(prepareSeconds: 6.0, startSeconds: 0.01))
    }

    func testStartOverBudgetIsRejected() {
        XCTAssertFalse(AudioRecorder.armStartAccepted(6.0),
                       "a start past its budget fails the attempt; a fresh retry follows")
        XCTAssertFalse(AudioRecorder.armAttemptAccepted(prepareSeconds: 0.01, startSeconds: 6.0))
    }

    func testAttemptInsideBothBudgetsIsAccepted() {
        XCTAssertTrue(AudioRecorder.armAttemptAccepted(prepareSeconds: 0.05, startSeconds: 0.05))
    }

    func testDirectAttemptUsesCombinedBudget() {
        let combined = AudioRecorder.armPrepareBudgetSeconds + AudioRecorder.armStartBudgetSeconds
        XCTAssertTrue(AudioRecorder.armDirectAccepted(totalSeconds: combined - 0.1))
        XCTAssertFalse(AudioRecorder.armDirectAccepted(totalSeconds: combined + 1.0),
                       "a direct start past the combined budget must stop its unit and fail")
    }

    // MARK: Bounded total

    func testTotalBudgetStopsEndlessRetries() {
        XCTAssertTrue(AudioRecorder.armTotalAllowsAnotherAttempt(totalElapsed: 4.9),
                      "QA8 retry point: a new attempt may still start")
        XCTAssertFalse(AudioRecorder.armTotalAllowsAnotherAttempt(totalElapsed: AudioRecorder.armTotalBudgetSeconds + 1),
                       "past the total budget no new attempt starts; the arm fails honestly")
    }

    // MARK: Cleanup on failed arm

    /// A fresh recorder that never ran a session must accept the
    /// failed-arm cleanup without a session, without a run, and
    /// without the direct unit. Cleanup marks the next start fresh,
    /// so no half-started engine is ever reused.
    func testCleanupFailedArmOnFreshRecorder() {
        let recorder = AudioRecorder()
        recorder.cleanupFailedArm()
        XCTAssertFalse(recorder.isRunning)
        XCTAssertFalse(recorder.usingDirectInput)
        XCTAssertTrue(recorder.startFreshNextSession,
                      "cleanup must force a fresh engine on the next start")
        // Idempotent: a second cleanup (timeout path, then throw path) is safe.
        recorder.cleanupFailedArm()
        XCTAssertFalse(recorder.isRunning)
        XCTAssertTrue(recorder.startFreshNextSession)
    }

    /// The timeout path in the controller must release the recorder
    /// through the failed-arm cleanup, not through stop() alone.
    /// stop() returns at once when no session went live, and that
    /// left a timed-out arm's engine running in QA8.
    func testControllerUsesFailedArmCleanupAndTotalBudget() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Dictation/DictationController.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("cleanupFailedArm()"),
                      "the recorder-start catch must clean up the failed arm (QA8)")
        XCTAssertTrue(source.contains("armTotalBudgetSeconds"),
                      "the outer arm timeout must use the recorder total budget (QA8)")
        XCTAssertFalse(source.contains("withArmTimeout(seconds: 5)"),
                       "the cumulative 5 s recorder budget must be gone (QA8)")
    }
}

import XCTest
@testable import Habla

/// QA9 polish pins.
///
/// L1: one mic-denial sentence serves the dictation path, the file path
/// error, and the welcome strip. The Settings route in the sentence is
/// the same pane the dictation path opens.
/// L2: user-started AI work runs on a progress-aware interactive budget.
/// The soft window extends only while tokens flow, up to a hard cap.
/// The caller can cancel. Dictation cleanup keeps its fixed 30s budget.
final class QA9PolishTests: XCTestCase {

    // MARK: L1 shared denial sentence

    func testFilePathDenialUsesSharedSentence() throws {
        let description = try XCTUnwrap(TranscriptionError.microphoneDenied.errorDescription)
        XCTAssertEqual(description, PermissionsManager.microphoneDeniedMessage,
                       "the file path error must carry the shared denial sentence")
        XCTAssertTrue(description.contains("Privacy & Security > Microphone"), description)
    }

    func testSharedSentenceIsTheDictationWording() {
        XCTAssertEqual(PermissionsManager.microphoneDeniedMessage,
                       "Microphone access is needed. Enable it in System Settings > Privacy & Security > Microphone.")
    }

    // MARK: L2 budget constants

    func testDictationBudgetStaysThirtySeconds() {
        XCTAssertEqual(DictationController.cleanupBudgetSeconds, 30,
                       "dictation cleanup keeps its fixed budget (#104)")
    }

    func testInteractiveBudgetHasStatedSoftWindowAndHardCap() {
        XCTAssertEqual(DictationController.interactiveBudgetSeconds, 60)
        XCTAssertEqual(DictationController.interactiveHardCapSeconds, 300)
        XCTAssertGreaterThan(DictationController.interactiveHardCapSeconds,
                             DictationController.interactiveBudgetSeconds)
    }

    func testInteractiveTimeoutReasonStatesElapsedSeconds() {
        let reason = DictationController.aiActionTimeoutReason(seconds: 60)
        XCTAssertTrue(reason.contains("timed out after 60s"), reason)
        XCTAssertTrue(reason.contains("generation stopped"), reason)
        let hardReason = DictationController.aiActionTimeoutReason(seconds: 300)
        XCTAssertTrue(hardReason.contains("timed out after 300s"), hardReason)
    }

    // MARK: L2 extension decision table

    func testExtendOnlyWithSourceProgressAndRoom() {
        let soft = 60.0
        let cap = 300.0
        // No progress source (Apple path): never extend past one window.
        XCTAssertFalse(DictationController.shouldExtendBudget(
            elapsed: soft, softSeconds: soft, hardCapSeconds: cap,
            hasProgressSource: false, progressAdvanced: true))
        // Source present but stalled: stop at the soft deadline.
        XCTAssertFalse(DictationController.shouldExtendBudget(
            elapsed: soft, softSeconds: soft, hardCapSeconds: cap,
            hasProgressSource: true, progressAdvanced: false))
        // Tokens flowing with room left: extend one more window.
        XCTAssertTrue(DictationController.shouldExtendBudget(
            elapsed: soft, softSeconds: soft, hardCapSeconds: cap,
            hasProgressSource: true, progressAdvanced: true))
        XCTAssertTrue(DictationController.shouldExtendBudget(
            elapsed: 240, softSeconds: soft, hardCapSeconds: cap,
            hasProgressSource: true, progressAdvanced: true))
        // At the hard cap: stop even while tokens flow.
        XCTAssertFalse(DictationController.shouldExtendBudget(
            elapsed: cap, softSeconds: soft, hardCapSeconds: cap,
            hasProgressSource: true, progressAdvanced: true))
    }

    // MARK: L2 progress counter

    func testProgressCounterAccumulatesAcrossChunkResets() {
        let counter = DictationController.ProgressCounter()
        counter.record(10)
        counter.record(25)
        XCTAssertEqual(counter.value, 25)
        // A fresh chunk restarts its own count. Deltas still accumulate.
        counter.record(5)
        counter.record(12)
        XCTAssertEqual(counter.value, 32)
        // A repeat report adds nothing.
        counter.record(12)
        XCTAssertEqual(counter.value, 32)
    }

    // MARK: L2 budgeted outcome behavior

    func testBudgetCompletesPastSoftWindowWhileProgressFlows() async {
        let counter = DictationController.ProgressCounter()
        let outcome = await DictationController.budgetedOutcome(
            seconds: 0.25, hardCapSeconds: 2.0, progress: { counter.value }) {
            for step in 1...8 {
                try await Task.sleep(nanoseconds: 100_000_000)
                counter.record(step * 10)
            }
            return "done"
        }
        guard case .value(let value) = outcome else {
            return XCTFail("progress past the soft window must complete, got \(outcome)")
        }
        XCTAssertEqual(value, "done")
    }

    func testBudgetTimesOutWhenProgressStalls() async {
        let counter = DictationController.ProgressCounter()
        let started = Date()
        let outcome = await DictationController.budgetedOutcome(
            seconds: 0.25, hardCapSeconds: 5.0, progress: { counter.value }) {
            counter.record(10)
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return "late"
        }
        guard case .timedOut = outcome else {
            return XCTFail("a stalled run must time out at the soft window, got \(outcome)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3,
                          "a stall must stop near the soft window, not the hard cap")
    }

    func testBudgetStopsAtHardCapWhileProgressFlows() async {
        let counter = DictationController.ProgressCounter()
        let started = Date()
        let outcome = await DictationController.budgetedOutcome(
            seconds: 0.2, hardCapSeconds: 0.55, progress: { counter.value }) {
            for step in 1...40 {
                try await Task.sleep(nanoseconds: 100_000_000)
                counter.record(step * 10)
            }
            return "late"
        }
        guard case .timedOut = outcome else {
            return XCTFail("the hard cap must stop a flowing run, got \(outcome)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2,
                          "the hard cap must stop the run near 0.55s")
    }

    func testOuterCancellationReturnsCancelledPromptly() async {
        let task = Task {
            await DictationController.budgetedOutcome(seconds: 30) {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "late"
            }
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        task.cancel()
        let outcome = await task.value
        guard case .cancelled = outcome else {
            return XCTFail("caller cancellation must return .cancelled, got \(outcome)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3,
                          "cancellation must land fast, not at the deadline")
    }

    // MARK: Wiring pins

    private enum Source {
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let transcriptionUpdate = read("Habla/Transcription/TranscriptionUpdate.swift")
        static let welcomeView = read("Habla/UI/WelcomeView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// All three denial surfaces must read the one shared sentence. The
    /// old file-path wording must be gone, not merely unused.
    func testAllDenialSurfacesUseSharedMessage() {
        XCTAssertGreaterThanOrEqual(
            Source.count("PermissionsManager.microphoneDeniedMessage", in: Source.controller), 1,
            "the dictation denial branch must use the shared sentence")
        XCTAssertGreaterThanOrEqual(
            Source.count("PermissionsManager.microphoneDeniedMessage", in: Source.welcomeView), 1,
            "the welcome denial strip must use the shared sentence")
        XCTAssertEqual(
            Source.count("Microphone access was denied", in: Source.transcriptionUpdate), 0,
            "the divergent file-path wording must be deleted")
    }

    /// Interactive work must route through the interactive budget, and
    /// the Utility cards must offer cancel while a run is busy.
    func testInteractiveWiringPins() {
        XCTAssertGreaterThanOrEqual(
            Source.count("interactiveBudgetSeconds", in: Source.controller), 2,
            "cleanup preview and AI actions must use the interactive budget")
        XCTAssertEqual(Source.count("func cancelActionRun", in: Source.utilityView), 1,
                       "the AI action card needs a cancel path")
        XCTAssertEqual(Source.count("func cancelTransformRun", in: Source.utilityView), 1,
                       "the Transform card needs a cancel path")
        XCTAssertGreaterThanOrEqual(
            Source.count("AIActionError.cancelled", in: Source.utilityView), 1,
            "a cancelled AI action must keep the input and say so")
    }
}

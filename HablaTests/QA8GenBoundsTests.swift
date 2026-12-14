import XCTest
@testable import Habla

/// QA8 generation bounds. A warm generation that passes its deadline must
/// stop its caller waiting and mark the engine wedged with a reason, so
/// later calls fail fast with that reason instead of queueing silently.
/// Model-backed AI actions run inside the interactive budget (QA9 L2
/// supersedes the shared 30s bound), with the timeout reason shown.
final class QA8GenBoundsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        LlamaEngine.clearWedgedStateForTesting()
    }

    override func tearDown() {
        LlamaEngine.clearWedgedStateForTesting()
        super.tearDown()
    }

    private func waitsFor(_ description: String, _ condition: @escaping () -> Bool) -> Bool {
        let done = expectation(description: description)
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if condition() { done.fulfill(); return }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return XCTWaiter.wait(for: [done], timeout: 25) == .completed
    }

    // MARK: Wedged health state

    func testWedgedDescriptionNamesReasonAndRestartRoute() throws {
        let error = LlamaEngine.LlamaError.wedged(reason: "a generation did not stop")
        let description = try XCTUnwrap(error.errorDescription)
        XCTAssertTrue(description.contains("a generation did not stop"), description)
        XCTAssertTrue(description.contains("Restart Habla"), description)
    }

    func testCompleteFailsFastWhileWedged() {
        let generation = LlamaEngine.nextGenerationID()
        LlamaEngine.markWedged(reason: "test wedge", generation: generation)
        XCTAssertTrue(LlamaEngine.isWedged)
        XCTAssertEqual(LlamaEngine.wedgedReason, "test wedge")
        XCTAssertThrowsError(try LlamaEngine.complete(modelPath: "/nonexistent/qa8.bin",
                                                      system: "s", user: "u")) { error in
            guard let llamaError = error as? LlamaEngine.LlamaError,
                  case .wedged(let reason) = llamaError else {
                return XCTFail("expected .wedged, got \(error)")
            }
            XCTAssertEqual(reason, "test wedge")
        }
        XCTAssertFalse(LlamaEngine.isGenerationInFlight,
                       "a wedged rejection must not leak a generation count")
    }

    func testOnlyTheWedgedGenerationClearsTheState() {
        let owner = LlamaEngine.nextGenerationID()
        let other = LlamaEngine.nextGenerationID()
        LlamaEngine.markWedged(reason: "test wedge", generation: owner)
        LlamaEngine.clearWedged(generation: other)
        XCTAssertTrue(LlamaEngine.isWedged, "a later generation must not clear the wedge")
        LlamaEngine.clearWedged(generation: owner)
        XCTAssertFalse(LlamaEngine.isWedged, "the parked generation clears the wedge when it exits")
    }

    func testEvictionSkipsWhileWedgedGenerationIsParked() {
        let generation = LlamaEngine.nextGenerationID()
        LlamaEngine.beginGeneration()
        LlamaEngine.markWedged(reason: "test wedge", generation: generation)
        XCTAssertFalse(LlamaEngine.evictCachedModel(),
                       "eviction must not free the model under a parked decode")
        LlamaEngine.clearWedged(generation: generation)
        LlamaEngine.endGeneration()
        XCTAssertTrue(LlamaEngine.evictCachedModel(),
                      "no generation parked: eviction proceeds again")
    }

    // MARK: Abandon watchdog

    func testWatchdogMarksWedgedWhenCancelledGenerationDoesNotStop() {
        let generation = LlamaEngine.nextGenerationID()
        let token = LlamaEngine.CancellationToken()
        let finished = LlamaEngine.CompletionFlag()
        LlamaEngine.armAbandonWatchdog(token: token, grace: 0.2, hardLimit: nil,
                                       isFinished: { finished.isDone }, generation: generation)
        token.cancel()
        XCTAssertTrue(waitsFor("engine wedged") { LlamaEngine.isWedged })
        finished.markDone()
        LlamaEngine.clearWedged(generation: generation)
        XCTAssertFalse(LlamaEngine.isWedged)
    }

    func testWatchdogStaysQuietWhenGenerationStops() {
        let generation = LlamaEngine.nextGenerationID()
        let token = LlamaEngine.CancellationToken()
        let finished = LlamaEngine.CompletionFlag()
        LlamaEngine.armAbandonWatchdog(token: token, grace: 0.2, hardLimit: nil,
                                       isFinished: { finished.isDone }, generation: generation)
        token.cancel()
        finished.markDone()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(LlamaEngine.isWedged,
                       "a generation that stops after cancel must not wedge the engine")
    }

    // MARK: Warm bound

    func testFullWarmWithShortDeadlineEndsItsCountWithoutWedging() {
        LlamaEngine.fullWarm(modelPath: "/nonexistent/qa8-warm.bin", deadlineSeconds: 0.2)
        XCTAssertTrue(waitsFor("warm count cleared") { !LlamaEngine.isGenerationInFlight })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(LlamaEngine.isWedged,
                       "a fast-failing warm must not mark the engine wedged")
    }

    // MARK: AI action budget wiring

    private enum Source {
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let utilityStore = read("Habla/UI/UtilityStore.swift")
        static let llamaEngine = read("Habla/Transformation/LlamaEngine.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// applyAIAction must run the model inside the interactive budget and
    /// turn a timeout into the typed error its callers surface. The error
    /// carries the elapsed seconds, so the shown reason states the bound
    /// that actually stopped the run (QA9 L2).
    func testAIActionRunsInsideCleanupBudget() {
        XCTAssertEqual(Source.count("case notAnEdit, declined, timedOut(seconds: Double), cancelled",
                                    in: Source.controller), 1,
                       "AIActionError needs timedOut and cancelled cases")
        XCTAssertEqual(Source.count("throw AIActionError.timedOut", in: Source.controller), 1,
                       "a budget timeout in applyAIAction must throw the typed error")
        XCTAssertEqual(Source.count("static func aiActionTimeoutReason(seconds:", in: Source.controller), 1,
                       "the timeout reason helper is defined once on the controller")
    }

    /// The Utility Run card must show the input plus the reason on timeout,
    /// never a silent empty result.
    func testUtilityRunShowsTimeoutReason() {
        XCTAssertEqual(Source.count("utility.actionFallback = DictationController.aiActionTimeoutReason(seconds: seconds)",
                                    in: Source.utilityView), 1,
                       "runAction must store the timeout reason for the caption")
        XCTAssertEqual(Source.count("var actionFallbackCaption", in: Source.utilityStore), 1,
                       "the store must expose the action fallback caption")
    }

    /// fullWarm must pass a cancellation token and cancel it at the deadline.
    func testFullWarmPassesDeadlineToken() {
        XCTAssertEqual(Source.count("static func fullWarm(modelPath: String, deadlineSeconds: Double = warmBudgetSeconds)",
                                    in: Source.llamaEngine), 1,
                       "fullWarm needs a stated deadline with the warm budget as default")
        XCTAssertEqual(Source.count("llama warm: deadline reached", in: Source.llamaEngine), 1,
                       "fullWarm must cancel its token at the deadline and log the abandon")
    }
}

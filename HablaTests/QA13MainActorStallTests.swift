import XCTest
@testable import Habla

/// QA13 MainActor stall. A parked llama generation must never park a
/// main-actor entry with it: toggle, start, stop, cancel, and status
/// answer with honest busy/wedged state, and the delivery-time
/// surround pre-read wait is bounded. The parked decode itself may
/// keep burning CPU; the app stays responsive around it.
final class QA13MainActorStallTests: XCTestCase {

    override func setUp() {
        super.setUp()
        LlamaEngine.clearWedgedStateForTesting()
    }

    override func tearDown() {
        LlamaEngine.clearWedgedStateForTesting()
        super.tearDown()
    }

    // MARK: Non-blocking health snapshot

    func testHealthSnapshotReportsWedgeAndBusy() {
        var snapshot = LlamaEngine.healthSnapshotNonBlocking()
        XCTAssertNil(snapshot.wedgedReason)
        // No idle assert: warm generations from other suites may still
        // be in flight; the snapshot must simply not block or lie.

        let generation = LlamaEngine.nextGenerationID()
        LlamaEngine.beginGeneration()
        snapshot = LlamaEngine.healthSnapshotNonBlocking()
        XCTAssertTrue(snapshot.generationInFlight,
                      "a generation in flight must read as busy")
        LlamaEngine.endGeneration()

        LlamaEngine.markWedged(reason: "test wedge", generation: generation)
        snapshot = LlamaEngine.healthSnapshotNonBlocking()
        XCTAssertEqual(snapshot.wedgedReason, "test wedge",
                       "the wedged reason must surface without blocking")
        LlamaEngine.clearWedged(generation: generation)
        XCTAssertNil(LlamaEngine.healthSnapshotNonBlocking().wedgedReason)
    }

    // MARK: Wedged status copy

    func testWedgedStatusTextNamesReasonAndRestartRoute() {
        let text = DictationController.wedgedStatusText(reason: "a generation made no progress for 40s")
        XCTAssertTrue(text.contains("a generation made no progress for 40s"), text)
        XCTAssertTrue(text.contains("Restart Habla"), text)
    }

    // MARK: Budget race resolves while work never returns

    func testBudgetedOutcomeResolvesWhileWorkHangs() async {
        let outcome = await DictationController.budgetedOutcome(seconds: 0.2) {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return "late"
        }
        guard case .timedOut = outcome else {
            return XCTFail("a hanging run must resolve as timedOut at the deadline, got \(outcome)")
        }
    }

    // MARK: Source wiring

    private enum Source {
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let appDelegate = read("Habla/App/AppDelegate.swift")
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

    /// No classification stage may gate the stop path: Auto mode is
    /// gone, so the controller holds no classifier or verdict code.
    func testNoClassifierGatesStopPath() {
        XCTAssertEqual(Source.count("classifyForAutoMode", in: Source.controller), 0,
                       "the Auto classifier must be gone")
        XCTAssertEqual(Source.count("AutoContext", in: Source.controller), 0,
                       "Auto routing must be gone from the controller")
    }

    /// The delivery-time pre-read wait in finish() must be budgeted: a
    /// wedged surround read cannot hold delivery (and the session that
    /// feeds Quick Edit) open.
    func testFinishSurroundWaitIsBounded() {
        XCTAssertEqual(Source.count("static let surroundPreReadBudgetSeconds", in: Source.controller), 1,
                       "the surround wait budget is defined once")
        XCTAssertEqual(Source.count("Self.surroundPreReadBudgetSeconds", in: Source.controller), 1,
                       "finish must bound the pre-read wait by the budget")
        XCTAssertEqual(Source.count("work: { await task.value }", in: Source.controller), 1,
                       "the pre-read task must be awaited only inside the budget race")
    }

    /// Toggle must answer while wedged: flash the wedged status both on
    /// the ignored-press path (work in flight) and before a new start.
    func testToggleFlashesWedgedStatus() {
        XCTAssertEqual(Source.count("flashStatus(Self.wedgedStatusText(reason: reason))",
                                    in: Source.controller), 2,
                       "toggle must surface the wedged status on the busy press and on start")
        XCTAssertEqual(Source.count("nonisolated static func wedgedStatusText(reason: String)",
                                    in: Source.controller), 1,
                       "the wedged copy helper is defined once")
    }

    /// The status hook reports engine health through the non-blocking
    /// snapshot, so the hook itself can never wait behind the engine.
    func testStatusHookReportsEngineHealthNonBlocking() {
        XCTAssertEqual(Source.count("static func healthSnapshotNonBlocking", in: Source.llamaEngine), 1,
                       "the non-blocking snapshot is defined once on the engine")
        XCTAssertEqual(Source.count("healthSnapshotNonBlocking", in: Source.appDelegate), 2,
                       "the status hook and the Quick Edit guard must read health through the non-blocking snapshot")
    }
}

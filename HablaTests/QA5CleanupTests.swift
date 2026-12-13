import XCTest
@testable import Habla

/// QA5 cleanup findings: a timed-out generation must stop, and the UI must
/// name the cleanup model that actually runs.
final class QA5CleanupTests: XCTestCase {

    // MARK: Budget outcomes

    func testBudgetOutcomeValue() async {
        let outcome = await DictationController.budgetedOutcome(seconds: 5) { "cleaned" }
        guard case .value(let value) = outcome else {
            return XCTFail("expected .value, got \(outcome)")
        }
        XCTAssertEqual(value, "cleaned")
    }

    func testBudgetOutcomeTimedOut() async {
        let outcome: DictationController.BudgetOutcome<String> =
            await DictationController.budgetedOutcome(seconds: 0.1) {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "late"
            }
        guard case .timedOut = outcome else {
            return XCTFail("expected .timedOut, got \(outcome)")
        }
    }

    func testBudgetOutcomeFailed() async {
        struct Boom: Error {}
        let outcome: DictationController.BudgetOutcome<String> =
            await DictationController.budgetedOutcome(seconds: 5) { throw Boom() }
        guard case .failed = outcome else {
            return XCTFail("expected .failed, got \(outcome)")
        }
    }

    // MARK: Llama cancellation token

    func testCancellationTokenStartsClearAndLatches() {
        let token = LlamaEngine.CancellationToken()
        XCTAssertFalse(token.isCancelled)
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        token.cancel()
        XCTAssertTrue(token.isCancelled)
    }

    // MARK: Effective cleanup model derivation

    private func effectiveName(modeID: String? = nil,
                               resolvedID: String,
                               appleAvailable: Bool,
                               onDisk: [String: String],
                               fallback: String? = nil) -> String? {
        DictationController.effectiveCleanupModelName(
            modeLanguageModelID: modeID,
            resolvedID: resolvedID,
            appleAvailable: appleAvailable,
            ggufName: { onDisk[$0] },
            fallbackGGUFName: fallback)
    }

    /// QA5 M4 core case: Phi selected and on disk, Apple Intelligence off.
    /// The effective name is Phi. It must never read as Apple Intelligence.
    func testPhiSelectedWithAppleOffNamesPhi() {
        let name = effectiveName(
            resolvedID: "phi-3.5-mini-instruct-q4",
            appleAvailable: false,
            onDisk: ["phi-3.5-mini-instruct-q4": "Phi-3.5 Mini Instruct"])
        XCTAssertEqual(name, "Phi-3.5 Mini Instruct")
    }

    func testAppleAvailableNamesAppleIntelligence() {
        let name = effectiveName(resolvedID: "apple-foundation", appleAvailable: true, onDisk: [:])
        XCTAssertEqual(name, "Apple Intelligence")
    }

    /// Apple selected and off, but a GGUF is on disk: the fallback runs and
    /// its name is effective. The editor must not claim raw insertion.
    func testAppleOffFallsBackToDownloadedGGUF() {
        let name = effectiveName(
            resolvedID: "apple-foundation",
            appleAvailable: false,
            onDisk: [:],
            fallback: "Phi-3.5 Mini Instruct")
        XCTAssertEqual(name, "Phi-3.5 Mini Instruct")
    }

    /// A mode pinned to a GGUF that is not on disk falls through to Apple
    /// Intelligence when Apple Intelligence is available.
    func testMissingPinnedGGUFOnDiskFallsThroughToApple() {
        let name = effectiveName(
            modeID: "llama-3.2-1b",
            resolvedID: "phi-3.5-mini-instruct-q4",
            appleAvailable: true,
            onDisk: [:])
        XCTAssertEqual(name, "Apple Intelligence")
    }

    func testNoEngineAvailableReturnsNil() {
        let name = effectiveName(
            resolvedID: "phi-3.5-mini-instruct-q4",
            appleAvailable: false,
            onDisk: [:],
            fallback: nil)
        XCTAssertNil(name)
    }

    func testUnavailableNoteNamesRequestedModel() {
        let note = DictationController.cleanupUnavailableNote(requestedName: "Phi-3.5 Mini Instruct")
        XCTAssertTrue(note.contains("Phi-3.5 Mini Instruct"), "note must name the requested model: \(note)")
        XCTAssertTrue(note.contains("raw transcript"), "note must state the raw fallback: \(note)")
    }
}

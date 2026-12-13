import XCTest
@testable import Habla

/// The cleanup budget: a generation that hangs must release the caller
/// at the deadline with nil, never pin the dictation at Cleaning.
final class CleanupBudgetTests: XCTestCase {

    func testFastWorkReturnsItsValue() async {
        let value = await DictationController.budgeted(seconds: 5) { "cleaned" }
        XCTAssertEqual(value, "cleaned")
    }

    func testSlowWorkTimesOutAsNil() async {
        let started = Date()
        let value: String? = await DictationController.budgeted(seconds: 0.1) {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return "late"
        }
        XCTAssertNil(value)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// QA5 M3: a timed-out cleanup must stop the work, not abandon it running.
    /// Cooperative work observes cancellation through its task handler. The
    /// budget must cancel that task at the deadline, so the flag sets fast.
    func testTimeoutCancelsCooperativeWork() async {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var cancelled = false
            var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
            func markCancelled() { lock.lock(); cancelled = true; lock.unlock() }
        }
        let box = Box()
        let value: String? = await DictationController.budgeted(seconds: 0.1) {
            try await withTaskCancellationHandler {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "late"
            } onCancel: {
                box.markCancelled()
            }
        }
        XCTAssertNil(value)
        let deadline = Date().addingTimeInterval(3)
        while !box.isCancelled, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(box.isCancelled, "timed-out work must be cancelled, not left running detached")
    }

    func testThrowingWorkReturnsNil() async {
        struct Boom: Error {}
        let value: String? = await DictationController.budgeted(seconds: 5) {
            throw Boom()
        }
        XCTAssertNil(value)
    }
}

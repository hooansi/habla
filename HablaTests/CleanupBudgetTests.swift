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

    func testThrowingWorkReturnsNil() async {
        struct Boom: Error {}
        let value: String? = await DictationController.budgeted(seconds: 5) {
            throw Boom()
        }
        XCTAssertNil(value)
    }
}

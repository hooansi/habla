import XCTest
@testable import Habla

/// Pins for the QA polish fixes. Pure helpers only; visual items are
/// verified by VM captures and say so in the PR.
final class QAPolishTests: XCTestCase {

    // MARK: Item 3 — the Current badge follows the effective mode

    func testEffectiveModeIsAutoWhileAutoRoutingIsOn() {
        XCTAssertEqual(
            BuiltInModes.effectiveModeID(activeID: BuiltInModes.rawTranscriptionID, autoContextMode: true),
            BuiltInModes.auto.id)
    }

    func testEffectiveModeIsStoredSelectionWhileAutoRoutingIsOff() {
        XCTAssertEqual(
            BuiltInModes.effectiveModeID(activeID: BuiltInModes.rawTranscriptionID, autoContextMode: false),
            BuiltInModes.rawTranscriptionID)
    }
}

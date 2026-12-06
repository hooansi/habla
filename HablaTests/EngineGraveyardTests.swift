import XCTest
@testable import Habla

final class EngineGraveyardTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testNoReleaseWhileRouteIsFresh() {
        // Buried just now, last change just now: a burst may still be in flight.
        XCTAssertFalse(EngineGraveyard.shouldRelease(now: start, lastChange: start, firstBuried: start))
    }

    func testReleaseAfterQuietWindow() {
        let now = start.addingTimeInterval(EngineGraveyard.quietSeconds)
        XCTAssertTrue(EngineGraveyard.shouldRelease(now: now, lastChange: start, firstBuried: start))
    }

    func testNoReleaseJustBeforeQuietWindow() {
        let now = start.addingTimeInterval(EngineGraveyard.quietSeconds - 0.1)
        XCTAssertFalse(EngineGraveyard.shouldRelease(now: now, lastChange: start, firstBuried: start))
    }

    func testCapReleasesDespiteRepeatedChanges() {
        // Changes keep landing every few seconds, so the quiet window never fills.
        // Once the batch hits its total cap and the last change is past the burst
        // window, the release goes ahead.
        let buried = start
        let lastChange = start.addingTimeInterval(EngineGraveyard.maxHoldSeconds - 4)
        let now = start.addingTimeInterval(EngineGraveyard.maxHoldSeconds)
        XCTAssertTrue(EngineGraveyard.shouldRelease(now: now, lastChange: lastChange, firstBuried: buried))
    }

    func testCapNeverReleasesInsideAFreshBurst() {
        // At the cap, but a device change landed a second ago: wait for the burst.
        let buried = start
        let now = start.addingTimeInterval(EngineGraveyard.maxHoldSeconds)
        let lastChange = now.addingTimeInterval(-1)
        XCTAssertFalse(EngineGraveyard.shouldRelease(now: now, lastChange: lastChange, firstBuried: buried))
    }

    func testHoldIsShorterThanTheOldQuietMinute() {
        // The regression this layer fixes: a retired engine held the Bluetooth
        // route for a full quiet minute after dictation.
        XCTAssertLessThan(EngineGraveyard.quietSeconds, 60)
        XCTAssertLessThanOrEqual(EngineGraveyard.maxHoldSeconds, EngineGraveyard.quietSeconds * 3)
    }
}

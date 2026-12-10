import XCTest
@testable import Habla

/// A meter that never started must read unavailable, not as a silent room.
final class MicHealthTests: XCTestCase {

    func testNotRunningIsUnavailableRegardlessOfSnr() {
        XCTAssertEqual(MicHealth.from(snrDB: nil, isRunning: false), .unavailable)
        XCTAssertEqual(MicHealth.from(snrDB: 30, isRunning: false), .unavailable)
    }

    func testRunningWithoutSignalIsUnknown() {
        XCTAssertEqual(MicHealth.from(snrDB: nil, isRunning: true), .unknown)
    }

    func testRunningThresholdsUnchanged() {
        XCTAssertEqual(MicHealth.from(snrDB: 30, isRunning: true), .excellent)
        XCTAssertEqual(MicHealth.from(snrDB: 20, isRunning: true), .good)
        XCTAssertEqual(MicHealth.from(snrDB: 15, isRunning: true), .fair)
        XCTAssertEqual(MicHealth.from(snrDB: 5, isRunning: true), .poor)
    }
}

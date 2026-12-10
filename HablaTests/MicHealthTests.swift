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
        XCTAssertEqual(MicHealth.from(snrDB: nil), .unknown)
    }

    func testRunningThresholdsUnchanged() {
        XCTAssertEqual(MicHealth.from(snrDB: 30), .excellent)
        XCTAssertEqual(MicHealth.from(snrDB: 20), .good)
        XCTAssertEqual(MicHealth.from(snrDB: 15), .fair)
        XCTAssertEqual(MicHealth.from(snrDB: 5), .poor)
    }
}

import XCTest
@testable import Habla

/// The panel dot wave quantizes the shared envelope into lit half-heights:
/// silence lights only the centre row, full energy lights every row, and
/// non-finite input reads as silence.
final class PanelDotWaveTests: XCTestCase {
    func testSilenceLightsCentreRowOnly() {
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 0, ampScale: 1, maxHalf: 2), 0)
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 0, ampScale: 2.2, maxHalf: 1), 0)
    }

    func testFullEnergyLightsEveryRow() {
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 1.35, ampScale: 1, maxHalf: 2), 2)
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 1.35, ampScale: 1, maxHalf: 1), 1)
    }

    func testMidEnergyQuantizesBetweenCentreAndFull() {
        let mid = WaveformView.dotHalfHeight(env: 0.25, ampScale: 1, maxHalf: 2)
        XCTAssertEqual(mid, 1)
    }

    func testNonFiniteReadsAsSilence() {
        XCTAssertEqual(WaveformView.dotHalfHeight(env: .nan, ampScale: 1, maxHalf: 2), 0)
        XCTAssertEqual(WaveformView.dotHalfHeight(env: .infinity, ampScale: 1, maxHalf: 2), 0)
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 1, ampScale: .nan, maxHalf: 2), 0)
    }

    func testNegativeAndOversizedClamp() {
        XCTAssertEqual(WaveformView.dotHalfHeight(env: -3, ampScale: 1, maxHalf: 2), 0)
        XCTAssertEqual(WaveformView.dotHalfHeight(env: 99, ampScale: 99, maxHalf: 2), 2)
    }
}

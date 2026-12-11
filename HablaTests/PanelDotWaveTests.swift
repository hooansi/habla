import XCTest
@testable import Habla

/// The panel dot wave uses the status-bar dot wave's exact lit-row rule
/// (DotWaveReadout): silence lights only the centre row, a loud level lights
/// every row, and non-finite input reads as silence.
final class PanelDotWaveTests: XCTestCase {
    func testSilenceLightsCentreRowOnly() {
        XCTAssertEqual(WaveformView.dotLit(level: 0, centre: 2), 0)
        XCTAssertEqual(WaveformView.dotLit(level: 0, centre: 1), 0)
    }

    func testFullLevelLightsEveryRow() {
        XCTAssertEqual(WaveformView.dotLit(level: 1, centre: 2), 2)
        XCTAssertEqual(WaveformView.dotLit(level: 1, centre: 1), 1)
    }

    func testMidLevelQuantizesBetweenCentreAndFull() {
        XCTAssertEqual(WaveformView.dotLit(level: 0.2, centre: 2), 1)
        XCTAssertEqual(WaveformView.dotLit(level: 0.45, centre: 2), 1)
        XCTAssertEqual(WaveformView.dotLit(level: 0.5, centre: 2), 2)
    }

    func testNonFiniteReadsAsSilence() {
        XCTAssertEqual(WaveformView.dotLit(level: .nan, centre: 2), 0)
        XCTAssertEqual(WaveformView.dotLit(level: .infinity, centre: 2), 0)
        XCTAssertEqual(WaveformView.dotLit(level: -.infinity, centre: 2), 0)
    }

    func testNegativeAndOversizedClamp() {
        XCTAssertEqual(WaveformView.dotLit(level: -3, centre: 2), 0)
        XCTAssertEqual(WaveformView.dotLit(level: 99, centre: 2), 2)
    }
}

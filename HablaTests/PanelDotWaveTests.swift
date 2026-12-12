import XCTest
@testable import Habla

/// Every recording surface draws SpectrumDotWave: 13 peak-relative targets
/// from MenuBarIcon, eased, then interpolated across the drawn columns,
/// with a travelling loading ribbon while transcribing or cleaning up.
final class PanelDotWaveTests: XCTestCase {
    // MARK: Shared spectrum rule (SpectrumDotWave)

    /// At the menu bar's own column count the spread is the identity.
    func testInterpolatedAmpsIdentityAt13() {
        let amps = [Float](repeating: 0, count: 13)
            .enumerated().map { Float($0.offset) / 12 }
        let got = SpectrumDotWave.interpolatedAmps(amps, columns: 13)
        for (first, second) in zip(got, amps) {
            XCTAssertEqual(Double(first), Double(second), accuracy: 0.0001)
        }
    }

    /// Wider than 13: the ends clamp to the edge amps, the middle lerps.
    func testInterpolatedAmpsEndpointsAndMidpoint() {
        let got = SpectrumDotWave.interpolatedAmps([0, 1], columns: 3)
        XCTAssertEqual(got.count, 3)
        XCTAssertEqual(Double(got[0]), 0, accuracy: 0.0001)
        XCTAssertEqual(Double(got[1]), 0.5, accuracy: 0.0001)
        XCTAssertEqual(Double(got[2]), 1, accuracy: 0.0001)

        var wide = [Float](repeating: 0.25, count: 13)
        wide[12] = 1
        let spread = SpectrumDotWave.interpolatedAmps(wide, columns: 52)
        XCTAssertEqual(Double(spread.first!), 0.25, accuracy: 0.0001)
        XCTAssertEqual(Double(spread.last!), 1, accuracy: 0.0001)
    }

    func testInterpolatedAmpsEmptyAndGuards() {
        XCTAssertEqual(SpectrumDotWave.interpolatedAmps([], columns: 4), [0, 0, 0, 0])
        XCTAssertEqual(SpectrumDotWave.interpolatedAmps([0.5], columns: 0), [])
        let got = SpectrumDotWave.interpolatedAmps([.nan, 1], columns: 3)
        XCTAssertEqual(got.count, 3)
        XCTAssertEqual(Double(got[0]), 0, accuracy: 0.0001)
        XCTAssertEqual(Double(got[1]), 0.5, accuracy: 0.0001)
        XCTAssertEqual(Double(got[2]), 1, accuracy: 0.0001)
    }

    /// Contrast shaping deepens valleys but preserves the frame peak, so
    /// quiet speech keeps its height while loud ranges stop saturating
    /// into one block: [0.9, 0.7, 0.5] quantizes to half-heights
    /// [3, 2, 2] raw and [3, 1, 1] shaped.
    func testShapedAmpsPreservesPeakDeepensValleys() {
        let loud = SpectrumDotWave.shapedAmps([0.9, 0.7, 0.5])
        for (got, want) in zip(loud, [0.9, 0.480155, 0.207043]) {
            XCTAssertEqual(Double(got), want, accuracy: 0.0001)
        }
        XCTAssertEqual(MenuBarIcon.dotHalfHeights(loud), [3, 1, 1])

        let quiet = SpectrumDotWave.shapedAmps([0.125, 0.25, 0.5])
        XCTAssertEqual(Double(quiet.last!), 0.5, accuracy: 0.0001)
        XCTAssertEqual(Double(quiet[1]), 0.088388, accuracy: 0.0001)
    }

    func testShapedAmpsGuards() {
        XCTAssertEqual(SpectrumDotWave.shapedAmps([]), [])
        XCTAssertEqual(SpectrumDotWave.shapedAmps([0, 0]), [0, 0])
        let got = SpectrumDotWave.shapedAmps([.nan, 1])
        XCTAssertEqual(Double(got[0]), 0, accuracy: 0.0001)
        XCTAssertEqual(Double(got[1]), 1, accuracy: 0.0001)
    }

    /// Loading ribbon: sin(column * 2pi * 1.75 / 13 - spin * 3.75). The
    /// per-column step is the menu icon's, so one period spans about 7.4
    /// columns at any panel width. Column 0 sits at zero height at spin 0
    /// and at the bottom after a quarter spin turn (spin * 3.75 = pi/2).
    func testLoadingCurve() {
        XCTAssertEqual(SpectrumDotWave.loadingCurve(column: 0, spin: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingCurve(column: 0, spin: .pi / 7.5), -1, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingCurve(column: 1, spin: 0), 0.748511, accuracy: 0.0001)
        // 13 columns are the icon's full width: 1.75 periods, phase 3.5pi.
        XCTAssertEqual(SpectrumDotWave.loadingCurve(column: 13, spin: 0), -1, accuracy: 0.0001)
    }

    /// The ribbon runs only in the menu icon's processing phases. Inserting
    /// just lets the voice rows decay, as the icon does.
    // MARK: Cold-show processing chrome (RecordingPanel)
    //
    // A panel first shown while already processing (file transcription, the
    // debug stagepanel hook) has no recording->transcribing transition to run
    // the condense choreography, so show() renders the condensed pill chrome
    // directly. The pill must land centered on the wave band: QA2 shots
    // 026/027 showed the wave floating over an empty pill instead.

    private func waveCenterFromCardTop(width: CGFloat) -> CGFloat {
        11 * (width / 380) + SpectrumDotWave.height / 2
    }

    func testColdProcessingChromeExpandedBottomCenterLandsOnWave() {
        let full: CGFloat = 200
        let cold = RecordingPanel.coldProcessingChrome(style: .expanded, alignment: .bottom,
                                                       lastExpandedHeight: full, width: 336)
        XCTAssertEqual(cold.size.width, 336, accuracy: 0.001)
        XCTAssertEqual(cold.size.height, 54, accuracy: 0.001)
        // Anchored to the card's bottom edge, the pill's center sits
        // (full - 27)pt below the card top before the slide offset.
        XCTAssertEqual(full - 27 + cold.offset.height, waveCenterFromCardTop(width: 336), accuracy: 0.001)
    }

    func testColdProcessingChromeExpandedTopCenterLandsOnWave() {
        let full: CGFloat = 200
        let cold = RecordingPanel.coldProcessingChrome(style: .expanded, alignment: .top,
                                                       lastExpandedHeight: full, width: 336)
        // Anchored to the top edge, the pill's center sits 27pt below the card
        // top before the slide offset.
        XCTAssertEqual(27 + cold.offset.height, waveCenterFromCardTop(width: 336), accuracy: 0.001)
    }

    func testColdProcessingChromeCompactNeedsNoSlide() {
        let cold = RecordingPanel.coldProcessingChrome(style: .compact, alignment: .bottom,
                                                       lastExpandedHeight: 200, width: 336)
        XCTAssertEqual(cold.size.width, 336, accuracy: 0.001)
        XCTAssertEqual(cold.size.height, 54, accuracy: 0.001)
        XCTAssertEqual(cold.offset.height, 0, accuracy: 0.001)
    }

    func testShowsLoadingCurvePhases() {
        XCTAssertTrue(SpectrumDotWave.showsLoadingCurve(phase: .transcribing))
        XCTAssertTrue(SpectrumDotWave.showsLoadingCurve(phase: .transforming))
        XCTAssertFalse(SpectrumDotWave.showsLoadingCurve(phase: .recording))
        XCTAssertFalse(SpectrumDotWave.showsLoadingCurve(phase: .inserting))
        XCTAssertFalse(SpectrumDotWave.showsLoadingCurve(phase: .idle))
        XCTAssertFalse(SpectrumDotWave.showsLoadingCurve(phase: .error("x")))
    }
}

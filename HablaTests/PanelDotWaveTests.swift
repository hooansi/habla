import XCTest
@testable import Habla

/// Every recording surface draws SpectrumDotWave: 13 peak-relative targets
/// from MenuBarIcon, eased, then interpolated across the drawn columns,
/// with a heartbeat loading pulse while transcribing or cleaning up.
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

    /// Heartbeat: a tall beat, a shorter beat, then a rest, once per
    /// 1.5 s cycle. The first beat peaks higher than the second, and
    /// the rest point between cycles stays near zero.
    func testHeartbeatPulseBeatsAndRest() {
        let tall = SpectrumDotWave.heartbeatPulse(time: 0.14)
        let short = SpectrumDotWave.heartbeatPulse(time: 0.46)
        let rest = SpectrumDotWave.heartbeatPulse(time: 1.08)
        XCTAssertGreaterThan(tall, 0.9)
        XCTAssertGreaterThan(short, 0.4)
        XCTAssertLessThan(short, tall)
        XCTAssertLessThan(rest, 0.05)
        // The cycle repeats: one full cycle later the tall beat returns.
        XCTAssertEqual(SpectrumDotWave.heartbeatPulse(time: 0.14 + SpectrumDotWave.heartbeatCycle),
                       tall, accuracy: 0.0001)
        // Non-finite time reads as the rest point.
        XCTAssertEqual(SpectrumDotWave.heartbeatPulse(time: .nan), 0)
        XCTAssertEqual(SpectrumDotWave.heartbeatPulse(time: .infinity), 0)
    }

    /// Half-height follows the pulse: tall beat two rows each way,
    /// shorter beat one row, rest on the centre row alone.
    func testHeartbeatHalfHeight() {
        XCTAssertEqual(SpectrumDotWave.heartbeatHalfHeight(time: 0.14), 2)
        XCTAssertEqual(SpectrumDotWave.heartbeatHalfHeight(time: 0.46), 1)
        XCTAssertEqual(SpectrumDotWave.heartbeatHalfHeight(time: 1.08), 0)
    }

    /// Row strength grows and shrinks in steps, not jumps: at a height
    /// of 0.6 the first side row sits at partial strength and the
    /// second row has not started. At full height both rows read full.
    func testLoadingRowStrengthFadesBetweenRows() {
        let rise = SpectrumDotWave.loadingRowStrength(row: 1, height: 0.6)
        XCTAssertEqual(rise, 0.6, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingRowStrength(row: 2, height: 0.6), 0, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingRowStrength(row: 0, height: 0), 1, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingRowStrength(row: 1, height: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingRowStrength(row: 2, height: 2), 1, accuracy: 0.0001)
        XCTAssertEqual(SpectrumDotWave.loadingRowStrength(row: -2, height: 2), 1, accuracy: 0.0001)
        // A small step in height moves the strength by no more than
        // that step, at every point of the growth.
        for step in stride(from: 0.0, through: 1.9, by: 0.1) {
            let first = SpectrumDotWave.loadingRowStrength(row: 2, height: step)
            let second = SpectrumDotWave.loadingRowStrength(row: 2, height: step + 0.1)
            XCTAssertLessThanOrEqual(abs(second - first), 0.1 + 0.0001,
                                     "row 2 strength must not jump at height \(step)")
        }
        // The continuous height itself stays in range across the cycle.
        for step in 0..<30 {
            let height = SpectrumDotWave.heartbeatHeight(time: Double(step) * 0.05)
            XCTAssertGreaterThanOrEqual(height, 0)
            XCTAssertLessThanOrEqual(height, 2)
        }
    }

    /// Shine: one bright band sweeps left to right per cycle. Early in
    /// the cycle the left end is brightest; late in the cycle the right
    /// end is. The band peak beats the dim edge at the same instant.
    func testShimmerSweepsLeftToRight() {
        let columns = 13
        let early = SpectrumDotWave.shimmerBrightness(column: 0, columns: columns, time: 0.3)
        let earlyRight = SpectrumDotWave.shimmerBrightness(column: columns - 1, columns: columns, time: 0.3)
        XCTAssertGreaterThan(early, earlyRight)
        let late = SpectrumDotWave.shimmerBrightness(column: columns - 1, columns: columns, time: 1.35)
        let lateLeft = SpectrumDotWave.shimmerBrightness(column: 0, columns: columns, time: 1.35)
        XCTAssertGreaterThan(late, lateLeft)
        // A one-column row has no travel to show.
        XCTAssertEqual(SpectrumDotWave.shimmerBrightness(column: 0, columns: 1, time: 0.3), 0)
    }

    /// Dot strength stays in range at every point of the cycle, and the
    /// shine peak at the tall beat reads brighter than the rest point.
    func testLoadingDotAlphaRangeAndContrast() {
        for step in 0..<30 {
            let time = Double(step) * 0.05
            for column in 0..<13 {
                let alpha = SpectrumDotWave.loadingDotAlpha(column: column, columns: 13, time: time)
                XCTAssertGreaterThanOrEqual(alpha, 0)
                XCTAssertLessThanOrEqual(alpha, 1)
            }
        }
        // At the tall beat the shine centre sits near the left third.
        let peak = SpectrumDotWave.loadingDotAlpha(column: 2, columns: 13, time: 0.14)
        let rest = SpectrumDotWave.loadingDotAlpha(column: 2, columns: 13, time: 1.08)
        XCTAssertGreaterThan(peak, rest)
    }

    /// The pulse runs only in the menu icon's processing phases. Inserting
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

    /// Compact clock text: locked reads the frozen value, live reads
    /// the running clock or the Paused word. The clock stays mounted
    /// while recording, paused, or locked, so its fade has a stable
    /// view to animate instead of a swap.
    func testCompactClockTextAndVisibility() {
        XCTAssertEqual(RecordingPanelView.compactClockText(locked: true, isPaused: false,
                                                           elapsed: 99, frozen: 65),
                       "1:05")
        XCTAssertEqual(RecordingPanelView.compactClockText(locked: false, isPaused: false,
                                                           elapsed: 65, frozen: 99),
                       "1:05")
        XCTAssertEqual(RecordingPanelView.compactClockText(locked: false, isPaused: true,
                                                           elapsed: 65, frozen: 99),
                       RecordingPanelView.compactStatusLabel(isPaused: true, elapsed: 65))
        XCTAssertTrue(RecordingPanelView.compactClockVisible(isRecording: true, isPaused: false, locked: false))
        XCTAssertTrue(RecordingPanelView.compactClockVisible(isRecording: false, isPaused: true, locked: false))
        XCTAssertTrue(RecordingPanelView.compactClockVisible(isRecording: false, isPaused: false, locked: true))
        XCTAssertFalse(RecordingPanelView.compactClockVisible(isRecording: false, isPaused: false, locked: false))
        // One soft duration drives the lock fade in both directions.
        XCTAssertGreaterThanOrEqual(RecordingPanelView.compactLockTransitionDuration, 0.3)
    }

    /// Compact lock: the trailing clock and stop button freeze while
    /// processing runs. Recording never locks; idle never locks.
    func testCompactControlsLocked() {
        XCTAssertTrue(RecordingPanelView.compactControlsLocked(isBusy: true, isRecording: false))
        XCTAssertFalse(RecordingPanelView.compactControlsLocked(isBusy: true, isRecording: true))
        XCTAssertFalse(RecordingPanelView.compactControlsLocked(isBusy: false, isRecording: false))
        XCTAssertFalse(RecordingPanelView.compactControlsLocked(isBusy: false, isRecording: true))
    }

    /// Expanded close choice: the big-card collapse runs only while the
    /// chrome is still a big card. The condensed processing pill is full
    /// width (336 pt) but short (54 pt), so width cannot tell the two
    /// apart. On the pill the collapse shrank the glass to a dot while
    /// the dot line stayed full width, so the line outlived the card.
    /// The pill takes the plain fade instead, where glass and content
    /// fade on the same clock.
    func testExpandedCloseUsesBigCardCollapse() {
        XCTAssertTrue(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .expanded, chromeHeight: 170))
        XCTAssertFalse(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .expanded, chromeHeight: 54))
        XCTAssertFalse(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .expanded, chromeHeight: 44))
        XCTAssertFalse(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .expanded, chromeHeight: 0))
        XCTAssertFalse(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .compact, chromeHeight: 170))
        XCTAssertFalse(RecordingPanel.expandedCloseUsesBigCardCollapse(style: .mini, chromeHeight: 170))
    }

    /// Dot pull-in on close: the line leaves with the card. Compact and
    /// mini keep the condensed line in place, because their close fades
    /// glass and content together at full size. The expanded close can
    /// shrink the glass under a condensed line (a close that lands
    /// mid-condense), so the expanded line pulls in either way.
    func testWavePullsInOnClose() {
        XCTAssertTrue(RecordingPanelView.wavePullsInOnClose(style: .expanded, condensed: true))
        XCTAssertTrue(RecordingPanelView.wavePullsInOnClose(style: .expanded, condensed: false))
        XCTAssertFalse(RecordingPanelView.wavePullsInOnClose(style: .compact, condensed: true))
        XCTAssertTrue(RecordingPanelView.wavePullsInOnClose(style: .compact, condensed: false))
        XCTAssertFalse(RecordingPanelView.wavePullsInOnClose(style: .mini, condensed: true))
        XCTAssertTrue(RecordingPanelView.wavePullsInOnClose(style: .mini, condensed: false))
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

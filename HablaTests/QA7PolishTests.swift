import XCTest
import AppKit
@testable import Habla

/// QA round 7 polish pins.
///
/// - M2: the debug level probe hung the main thread in a device start.
///   The start now runs off the main actor. A wedged start degrades to
///   unavailable instead of freezing the app.
/// - L-a: Escape cancelled a dictation while a Save panel was key.
///   Escape now stands down for a modal save or open panel.
/// - L-b: a file job showed the wide pill for minutes. A file job
///   shows the mini pill only. The status bar also doubled the word
///   "mode" for a mode name that already ends in "Mode".
/// - L-c: cancel during file polish did not stop delivery. A file
///   job now checks its session before it delivers or records.
final class QA7PolishTests: XCTestCase {

    // MARK: M2 probe start degradation

    func testProbeStartDegradesOnlyWhenUnfinishedPastTimeout() {
        guard #available(macOS 14.2, *) else { return }
        let limit = AudioLevelProbe.probeStartTimeout
        XCTAssertFalse(AudioLevelProbe.shouldDegradeProbeStart(elapsed: 0.1, finished: true))
        XCTAssertFalse(AudioLevelProbe.shouldDegradeProbeStart(elapsed: limit + 60, finished: true),
                       "a start that finished, even late, is not degraded by the watchdog")
        XCTAssertFalse(AudioLevelProbe.shouldDegradeProbeStart(elapsed: limit / 2, finished: false),
                       "a start inside the limit still has time to finish")
        XCTAssertTrue(AudioLevelProbe.shouldDegradeProbeStart(elapsed: limit + 0.1, finished: false),
                      "an unfinished start past the limit must degrade, not freeze the app")
    }

    func testProbeStartAcceptsOnlyCurrentAttemptWhenNotWedged() {
        guard #available(macOS 14.2, *) else { return }
        XCTAssertTrue(AudioLevelProbe.canAcceptProbeStart(attempt: 3, currentAttempt: 3, wedged: false))
        XCTAssertFalse(AudioLevelProbe.canAcceptProbeStart(attempt: 2, currentAttempt: 3, wedged: false),
                       "a superseded attempt must not install its taps")
        XCTAssertFalse(AudioLevelProbe.canAcceptProbeStart(attempt: 3, currentAttempt: 3, wedged: true),
                       "a wedged attempt that finishes late must be discarded")
    }

    // MARK: L-a Escape stands down for a modal panel

    func testEscapeStandsDownForSaveAndOpenPanelsOnly() {
        XCTAssertTrue(AppDelegate.isSavePanelWindow(NSSavePanel()))
        XCTAssertTrue(AppDelegate.isSavePanelWindow(NSOpenPanel()),
                      "an open panel is a save panel subclass and must also receive Escape")
        let plain = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                             styleMask: [.titled, .closable], backing: .buffered, defer: true)
        XCTAssertFalse(AppDelegate.isSavePanelWindow(plain),
                       "a normal window keeps the bare-Escape cancel")
        XCTAssertFalse(AppDelegate.isSavePanelWindow(nil))
    }

    // MARK: L-b file job pill and status copy

    func testModeLabelNeverDoublesMode() {
        XCTAssertEqual(ShellStatusBar.modeLabel("QA7 Mode"), "QA7 Mode")
        XCTAssertEqual(ShellStatusBar.modeLabel("deep mode"), "deep mode")
        XCTAssertEqual(ShellStatusBar.modeLabel("Auto"), "Auto mode")
        XCTAssertEqual(ShellStatusBar.modeLabel("  Notes  "), "Notes mode")
    }

    func testColdFileJobChromeIsMiniPillCenteredOnWave() {
        let width: CGFloat = 336
        let full: CGFloat = 200
        let cold = RecordingPanel.coldProcessingChrome(style: .expanded, alignment: .bottom,
                                                       lastExpandedHeight: full, width: width,
                                                       fileJob: true)
        XCTAssertEqual(cold.size.width, width * 0.42, accuracy: 0.001,
                       "a file job shows the mini pill only, not the wide pill")
        XCTAssertEqual(cold.size.height, 44, accuracy: 0.001)
        let waveCenter = 11 * (width / 380) + SpectrumDotWave.height / 2
        XCTAssertEqual(full - cold.size.height / 2 + cold.offset.height, waveCenter, accuracy: 0.001,
                       "the mini pill center must land on the wave band")
    }

    func testColdLiveChromeStaysWidePill() {
        let cold = RecordingPanel.coldProcessingChrome(style: .expanded, alignment: .bottom,
                                                       lastExpandedHeight: 200, width: 336,
                                                       fileJob: false)
        XCTAssertEqual(cold.size.width, 336, accuracy: 0.001,
                       "a live dictation keeps the wide processing pill")
        XCTAssertEqual(cold.size.height, 54, accuracy: 0.001)
    }

    // MARK: L-c file job cancel stops delivery

    func testFileJobDeliversOnlyWhileItsSessionIsCurrent() {
        XCTAssertTrue(DictationController.fileJobStillLive(fileSession: 7, currentSession: 7))
        XCTAssertFalse(DictationController.fileJobStillLive(fileSession: 7, currentSession: 8),
                       "cancel bumps the session, so the file job must not deliver or record")
    }
}

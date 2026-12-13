import XCTest
@testable import Habla

/// QA round 4 delivery regressions:
///
/// - B1: History still recorded "pasted" while nothing landed. Lane trace
///   (insertlast probe into TextEdit): `deliver()`'s first step, the
///   synchronous system-wide AX paste-destination probe, blocked the main
///   thread 12–97 s (kAXErrorCannotComplete on return) AFTER callers had
///   verified frontmost focus. The #93 gate therefore went stale before
///   Cmd+V posted: a focus change during the stall (e.g. clicking back
///   into Habla to watch the panel) sent the paste into the wrong window,
///   and `deliver()` still returned `.inserted` unconditionally. Two more
///   divergences: `finish()` mapped the outcome from `deliveryTarget`, so
///   a `.copied` delivery (clipboard-only method) recorded "pasted"; and
///   nothing re-checked frontmost at post time, after the adapt await.
///   Fixes pinned here: post-time frontmost gate (`frontmostAllowsPost`),
///   outcome strings mapped from the actual `DeliveryOutcome`, and the
///   sandbox skip for the AX probe (`axProbeAllowed`).
///
/// - M1: Esc / panel "Cancel and discard" saved History entries with no
///   visible cancelled marker. Decision: keep the archive setting, make
///   the label honest (dynamic cancel label) and badge cancelled rows.
///
/// - M2: History Insert into a terminated app hid Habla, copied the text
///   to wherever the desktop paste went, and gave no feedback. Fix: a
///   not-running plan that copies, stays frontmost, and names the app.
final class QA4DeliveryTests: XCTestCase {

    // MARK: B1 post-time frontmost gate

    func testPostGateWithExpectedTargetNeedsExactFrontmost() {
        XCTAssertTrue(TextInserter.frontmostAllowsPost(frontmostPID: 42, expectedPID: 42, selfPID: 7))
        XCTAssertFalse(TextInserter.frontmostAllowsPost(frontmostPID: 7, expectedPID: 42, selfPID: 7),
                       "Habla in front at post time must not receive the paste")
        XCTAssertFalse(TextInserter.frontmostAllowsPost(frontmostPID: 99, expectedPID: 42, selfPID: 7))
        XCTAssertFalse(TextInserter.frontmostAllowsPost(frontmostPID: nil, expectedPID: 42, selfPID: 7))
    }

    /// Walk the same tick function `paste()` runs, for the full 24-tick
    /// window. Each `.repaste` is one extra Cmd+V.
    private func walkLateEmptyCopy(
        bundleID: String,
        changeCount: Int = 8,
        borrowedToken: Int = 3,
        currentString: String? = "",
        frontmost: [Bool] = [true]
    ) -> (repastes: Int, waits: Int, stopped: Bool) {
        var ticks = 24
        var already = false
        var restoreStill = true
        var repastes = 0
        var waits = 0
        var tickIndex = 0
        while true {
            let allows = frontmost[min(tickIndex, frontmost.count - 1)]
            let action = TextInserter.lateEmptyCopyAction(
                ticksLeft: ticks, alreadyRepasted: already,
                restoreStillThisPaste: restoreStill,
                isBrowser: InsertionContext.isBrowser(bundleID),
                changeCount: changeCount, borrowedToken: borrowedToken,
                currentString: currentString, frontmostAllowsPost: allows)
            switch action {
            case .repaste:
                repastes += 1
                already = true
                ticks -= 1
                tickIndex += 1
            case .wait:
                waits += 1
                ticks -= 1
                tickIndex += 1
            case .stop:
                return (repastes, waits, true)
            }
            if ticks < -1 { return (repastes, waits, false) }
        }
    }

    func testTextEditEmptyClipboardNeverRepastesAcrossTheWatch() {
        // TextEdit ships with macOS. It is not a browser, so an empty
        // clipboard after paste must not draw a second Cmd+V. The walk
        // uses the bundle id only. It does not launch TextEdit.
        XCTAssertFalse(InsertionContext.isBrowser("com.apple.TextEdit"))
        let result = walkLateEmptyCopy(bundleID: "com.apple.TextEdit")
        XCTAssertEqual(result.repastes, 0)
        XCTAssertEqual(result.waits, 24)
        XCTAssertTrue(result.stopped)
    }

    func testBrowserEmptyCopyRepastesOnceThenStops() {
        XCTAssertTrue(InsertionContext.isBrowser("com.apple.Safari"))
        let result = walkLateEmptyCopy(bundleID: "com.apple.Safari")
        XCTAssertEqual(result.repastes, 1)
        XCTAssertEqual(result.waits, 0)
        XCTAssertTrue(result.stopped)
    }

    func testBrowserEmptyCopyWaitsUntilFocusReturns() {
        // The first ticks see a drifted focus. The watch stays armed.
        // The later tick, with the target back in front, repastes once.
        let result = walkLateEmptyCopy(
            bundleID: "com.apple.Safari",
            frontmost: [false, false, true])
        XCTAssertEqual(result.repastes, 1)
        XCTAssertEqual(result.waits, 2)
        XCTAssertTrue(result.stopped)
    }

    func testEmptyCopyWatchIgnoresOwnWriteImagesAndRealCopies() {
        let ownWrite = walkLateEmptyCopy(
            bundleID: "com.apple.Safari", changeCount: 3, borrowedToken: 3)
        XCTAssertEqual(ownWrite.repastes, 0)
        XCTAssertEqual(ownWrite.waits, 24)
        let image = walkLateEmptyCopy(bundleID: "com.apple.Safari", currentString: nil)
        XCTAssertEqual(image.repastes, 0)
        let kept = walkLateEmptyCopy(bundleID: "com.apple.Safari", currentString: "kept")
        XCTAssertEqual(kept.repastes, 0)
    }

    func testPanelReleasesBeforePasteOnceItHasSettled() {
        XCTAssertFalse(RecordingPanel.releasesBeforePaste(isVisible: true, visibleFor: 0.2))
        XCTAssertTrue(RecordingPanel.releasesBeforePaste(isVisible: true, visibleFor: 0.40))
        XCTAssertTrue(RecordingPanel.releasesBeforePaste(isVisible: true, visibleFor: 3))
        XCTAssertFalse(RecordingPanel.releasesBeforePaste(isVisible: false, visibleFor: 3))
    }

    func testPasteChordUsesTheHardwareSource() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Insertion/TextInserter.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("postPasteChord()"))
        XCTAssertTrue(source.contains("CGEventSource(stateID: .hidSystemState)"))
        XCTAssertFalse(source.contains("postKey(0x09"),
                       "Cmd+V must use the paste chord, not the session-state key poster")
        let finishURL = sourceURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Dictation/DictationController.swift")
        let finish = try String(contentsOf: finishURL, encoding: .utf8)
        XCTAssertTrue(finish.contains("onReleasePanelForPaste?()"))
    }

    func testPasteWatchUsesTheSharedAction() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Insertion/TextInserter.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("isBrowser: isBrowserTarget"),
                      "paste() must pass the live bundle check into the watch")
        XCTAssertFalse(source.contains("isBrowser: true"),
                       "a hardcoded browser flag would repaste into TextEdit again")
        XCTAssertTrue(source.contains("let isBrowserTarget = InsertionContext.isBrowser("))
    }

    func testPostGateWithoutExpectedRejectsSelfFrontmost() {
        XCTAssertFalse(TextInserter.frontmostAllowsPost(frontmostPID: 7, expectedPID: nil, selfPID: 7))
        XCTAssertFalse(TextInserter.frontmostAllowsPost(frontmostPID: nil, expectedPID: nil, selfPID: 7))
        XCTAssertTrue(TextInserter.frontmostAllowsPost(frontmostPID: 42, expectedPID: nil, selfPID: 7))
    }

    func testAXProbeSkippedWhenSandboxed() {
        // The shipped build is sandboxed, where system-wide AX reads of other
        // apps are refused — slowly (lane: 12–97 s to kAXErrorCannotComplete).
        // The probe only ever served the non-sandboxed variant.
        XCTAssertFalse(InsertionContext.axProbeAllowed(isSandboxed: true))
        XCTAssertTrue(InsertionContext.axProbeAllowed(isSandboxed: false))
    }

    // MARK: B1 honest outcomes

    func testDeliveredOutcomeStringFollowsActualDelivery() {
        XCTAssertEqual(DictationController.deliveredOutcomeString(.inserted, method: .paste), "pasted")
        XCTAssertEqual(DictationController.deliveredOutcomeString(.inserted, method: .type), "typed")
        XCTAssertEqual(DictationController.deliveredOutcomeString(.copied, method: .paste), "copied to clipboard",
                       "a copied delivery must never record as pasted (the clipboard-only-method fallthrough)")
        XCTAssertEqual(DictationController.deliveredOutcomeString(.copied, method: .clipboardOnly), "copied to clipboard")
        XCTAssertEqual(DictationController.deliveredOutcomeString(.copiedNoPasteTarget, method: .paste), "copied to clipboard")
    }

    func testFinishOutcomeStringCauses() {
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .inserted, method: .paste,
                                                               axFallback: false, copiedForNoTarget: false), "pasted")
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .inserted, method: .type,
                                                               axFallback: false, copiedForNoTarget: false), "typed")
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .copied, method: .clipboardOnly,
                                                               axFallback: false, copiedForNoTarget: false), "copied to clipboard")
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .copiedNoPasteTarget, method: .paste,
                                                               axFallback: false, copiedForNoTarget: true),
                       "failed: no paste target, copied instead")
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .copied, method: .paste,
                                                               axFallback: true, copiedForNoTarget: false),
                       "failed: needs Accessibility, copied instead")
    }

    // MARK: M1 cancel honesty

    func testCancelLabelMatchesArchiveSetting() {
        XCTAssertEqual(DictationController.cancelActionLabel(recordCancelledDictations: true),
                       String(localized: "Cancel and save to History"))
        XCTAssertEqual(DictationController.cancelActionLabel(recordCancelledDictations: false),
                       String(localized: "Cancel and discard"))
    }

    func testShouldArchiveCancelledMirrorsCancelConditions() {
        XCTAssertTrue(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                 phase: .recording, hasEngine: true, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: false,
                                                                  phase: .recording, hasEngine: true, isScratchpad: false),
                       "setting off: cancel discards truly, like the Nothing-heard path")
        // QA5 B1 reversed the old rule: a cancel during transcription now
        // archives too, because the copy promises a saved cancelled entry
        // for every Esc cancel. The full matrix is in QA5CancelTests.
        XCTAssertTrue(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                 phase: .transcribing, hasEngine: true, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                  phase: .recording, hasEngine: false, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                  phase: .recording, hasEngine: true, isScratchpad: true),
                       "scratchpad tool input never enters History")
    }

    func testCancelledBadgeOnlyForCancelledOutcome() {
        XCTAssertTrue(DictationRow.showsCancelledBadge(outcome: "cancelled"))
        XCTAssertFalse(DictationRow.showsCancelledBadge(outcome: "pasted"))
        XCTAssertFalse(DictationRow.showsCancelledBadge(outcome: "copied to clipboard"))
        XCTAssertFalse(DictationRow.showsCancelledBadge(outcome: nil))
    }

    // MARK: M2 insert into terminated app

    func testInsertPlanAppNotRunningPrecedesPaste() {
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: true, method: .paste, recordAppRunning: false),
                       .copyAppNotRunning)
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: false, method: .paste, recordAppRunning: false),
                       .copyAppNotRunning,
                       "the terminated app is the actionable fact, ahead of the Accessibility note")
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: true, method: .paste, recordAppRunning: true),
                       .paste)
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: true, method: .paste, recordAppRunning: nil),
                       .paste,
                       "no bundle id on the record: unknown, insert into the app in front as before")
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: false, method: .paste, recordAppRunning: nil),
                       .copyNeedsAccessibility)
    }

    func testInsertNoticeTextNamesTheApp() {
        XCTAssertEqual(DictationRow.insertNoticeText(appName: "TextEdit"),
                       String(localized: "TextEdit isn't running — copied to clipboard instead"))
        XCTAssertEqual(DictationRow.insertNoticeText(appName: nil),
                       String(localized: "That app isn't running — copied to clipboard instead"))
        XCTAssertEqual(DictationRow.insertNoticeText(appName: ""),
                       String(localized: "That app isn't running — copied to clipboard instead"))
    }
}

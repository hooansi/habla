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

    func testLateEmptyCopyRepasteStaysInBrowsers() {
        // #100 armed this watch for every app. Electron editors (T3 Code,
        // com.t3tools.t3code) rewrite the pasteboard after a paste that
        // already landed. The second Cmd+V then removes that text, so the
        // transcript is in History and the field stays empty.
        XCTAssertFalse(InsertionContext.isBrowser("com.t3tools.t3code"))
        XCTAssertFalse(TextInserter.shouldRepasteWipedClipboard(
            isBrowser: false, changeCount: 2, borrowedToken: 1, currentString: ""))
        XCTAssertTrue(InsertionContext.isBrowser("com.apple.Safari"))
        XCTAssertTrue(TextInserter.shouldRepasteWipedClipboard(
            isBrowser: true, changeCount: 2, borrowedToken: 1, currentString: ""))
        XCTAssertFalse(TextInserter.shouldRepasteWipedClipboard(
            isBrowser: true, changeCount: 1, borrowedToken: 1, currentString: ""),
                       "the pasteboard still holds this paste's own write")
        XCTAssertFalse(TextInserter.shouldRepasteWipedClipboard(
            isBrowser: true, changeCount: 2, borrowedToken: 1, currentString: nil),
                       "a copied image or file has no string and must stay")
        XCTAssertFalse(TextInserter.shouldRepasteWipedClipboard(
            isBrowser: true, changeCount: 2, borrowedToken: 1, currentString: "kept"))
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
                                                                 isRecordingPhase: true, hasEngine: true, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: false,
                                                                  isRecordingPhase: true, hasEngine: true, isScratchpad: false),
                       "setting off: cancel discards truly, like the Nothing-heard path")
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                  isRecordingPhase: false, hasEngine: true, isScratchpad: false),
                       "cancel during transcription never archives")
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                  isRecordingPhase: true, hasEngine: false, isScratchpad: false))
        XCTAssertFalse(DictationController.shouldArchiveCancelled(recordCancelledDictations: true,
                                                                  isRecordingPhase: true, hasEngine: true, isScratchpad: true),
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

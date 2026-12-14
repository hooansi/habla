import XCTest
@testable import Habla

/// QA round 3 regressions (delivery honesty + hold-mode keys):
///
/// - B1: dictations recorded outcome "pasted" while nothing landed in the
///   target app. Two paths posted Cmd+V without verified frontmost focus at
///   paste time: the review commit (fire-and-forget activation + fixed sleep)
///   and finish() (focus verified before seconds of surround-read awaits,
///   never re-checked). `canPaste` is the pure pid decision both paths now
///   gate on: a known target must be frontmost; with no target, Habla itself
///   in front must never receive the paste.
///
/// - M2: Escape did not cancel while a push-to-talk trigger was held. The
///   Carbon hotkey matches modifiers exactly (bare Esc only); the new tap
///   owns the held-modifier case and must leave bare Esc to Carbon and
///   unrelated-modified Esc to the focused app.
///
/// - M1: digits with a held chord trigger (Ctrl+Option) must still switch:
///   the subtraction is over the full held set, not one flag.
final class QA3DeliveryTests: XCTestCase {

    // MARK: canPaste (B1 frontmost gate)

    func testCanPasteWithKnownTargetNeedsExactFrontmost() {
        XCTAssertTrue(DictationController.canPaste(frontmostPID: 42, targetPID: 42, selfPID: 7))
        XCTAssertFalse(DictationController.canPaste(frontmostPID: 7, targetPID: 42, selfPID: 7),
                       "Habla in front must never receive a paste meant for the target")
        XCTAssertFalse(DictationController.canPaste(frontmostPID: 99, targetPID: 42, selfPID: 7),
                       "a different app in front must not receive the paste")
        XCTAssertFalse(DictationController.canPaste(frontmostPID: nil, targetPID: 42, selfPID: 7))
    }

    func testCanPasteWithoutTargetRejectsSelfFrontmost() {
        XCTAssertFalse(DictationController.canPaste(frontmostPID: 7, targetPID: nil, selfPID: 7),
                       "no target + Habla frontmost: paste would land in our own window")
        XCTAssertFalse(DictationController.canPaste(frontmostPID: nil, targetPID: nil, selfPID: 7))
        XCTAssertTrue(DictationController.canPaste(frontmostPID: 42, targetPID: nil, selfPID: 7),
                      "no target + another app in front: paste there as before")
    }

    // MARK: mustActivateBeforePost (classic paste vanished with no gate refused)

    func testMustActivateBeforePostNudgesOnlyDriftedTarget() {
        // QA9 classic2 lane: an always-nudge doomed the classic paste. Yielding
        // to an already-frontmost target resigns its key window asynchronously
        // and keys posted in that transition land nowhere, while every pid
        // gate still passes. Only a drifted target gets the early nudge; an
        // already-frontmost target keeps its key window, and TextInserter
        // re-asserts activation at post time instead.
        XCTAssertFalse(DictationController.mustActivateBeforePost(frontmostPID: 42, targetPID: 42))
        XCTAssertTrue(DictationController.mustActivateBeforePost(frontmostPID: 7, targetPID: 42))
        XCTAssertTrue(DictationController.mustActivateBeforePost(frontmostPID: nil, targetPID: 42))
        XCTAssertFalse(DictationController.mustActivateBeforePost(frontmostPID: 42, targetPID: nil))
        XCTAssertFalse(DictationController.mustActivateBeforePost(frontmostPID: nil, targetPID: nil))
    }

    // MARK: Escape tap (M2 hold-mode)

    func testEscapeTapLeavesBareEscapeToCarbon() {
        XCTAssertFalse(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [], heldModifiers: [.maskCommand]))
        XCTAssertFalse(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [], heldModifiers: []))
    }

    func testEscapeTapTakesEscapeWithTriggerHeld() {
        XCTAssertTrue(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [.maskCommand], heldModifiers: [.maskCommand]))
        XCTAssertTrue(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [.maskControl, .maskAlternate],
                                                 heldModifiers: [.maskControl, .maskAlternate]))
        XCTAssertTrue(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [.maskCommand], heldModifiers: [.maskCommand, .maskShift]),
                      "a superset held set still owns the press")
    }

    func testEscapeTapIgnoresUnrelatedModifiersAndOtherKeys() {
        XCTAssertFalse(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [.maskCommand], heldModifiers: []),
                       "Command held but not part of the trigger: the app's shortcut, not cancel")
        XCTAssertFalse(EscapeKeyTap.handlesEscape(keyCode: 53, flags: [.maskCommand, .maskShift], heldModifiers: [.maskCommand]))
        XCTAssertFalse(EscapeKeyTap.handlesEscape(keyCode: 19, flags: [.maskCommand], heldModifiers: [.maskCommand]))
    }

    // MARK: Digit tap with a held chord (M1 hold-mode)

    func testDigitSwitchesWithChordModifiersHeld() {
        let chord: CGEventFlags = [.maskControl, .maskAlternate]
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 19, flags: chord, heldModifiers: chord), 2)
        XCTAssertNil(DigitKeyTap.digit(forKeyCode: 19, flags: [.maskCommand], heldModifiers: chord),
                     "an unrelated modifier blocks the switch, as before")
    }
}

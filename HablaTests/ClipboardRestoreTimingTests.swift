import XCTest
@testable import Habla

/// The clipboard give-back after a paste. Two clocks race: a 1.5 s timer (a busy app
/// can read the pasteboard late, so an earlier unconditional restore pasted the old
/// clipboard) and the user's own Cmd+V, which restores early so that very paste reads
/// what they copied before dictating - not the dictation again. These pin the decision
/// rules; the event tap and timers around them are verified live in the VM.
@MainActor
final class ClipboardRestoreTimingTests: XCTestCase {

    // MARK: Still borrowed?

    func testUntouchedPasteboardIsStillBorrowed() {
        XCTAssertTrue(TextInserter.clipboardStillBorrowed(
            changeCount: 42, borrowedToken: 42, currentString: "dictated", text: "dictated"))
    }

    func testAppRewriteHoldingOurTextIsStillBorrowed() {
        // Many apps rewrite the pasteboard while handling the paste (rich-text
        // normalization bumps changeCount). The text is still ours: restore is safe.
        XCTAssertTrue(TextInserter.clipboardStillBorrowed(
            changeCount: 43, borrowedToken: 42, currentString: "dictated", text: "dictated"))
    }

    func testUserCopyIsNotBorrowed() {
        XCTAssertFalse(TextInserter.clipboardStillBorrowed(
            changeCount: 43, borrowedToken: 42, currentString: "something new", text: "dictated"))
        // A copied image or file has no string at all - also the user's, hands off.
        XCTAssertFalse(TextInserter.clipboardStillBorrowed(
            changeCount: 43, borrowedToken: 42, currentString: nil, text: "dictated"))
    }

    // MARK: Early restore?

    func testEarlyRestoreNeedsTheFloor() {
        XCTAssertFalse(TextInserter.canRestoreEarly(elapsed: 0.1, stillBorrowed: true, hasPending: true))
        XCTAssertFalse(TextInserter.canRestoreEarly(
            elapsed: TextInserter.earlyRestoreFloor - 0.01, stillBorrowed: true, hasPending: true))
        XCTAssertTrue(TextInserter.canRestoreEarly(
            elapsed: TextInserter.earlyRestoreFloor, stillBorrowed: true, hasPending: true))
        XCTAssertTrue(TextInserter.canRestoreEarly(elapsed: 1.2, stillBorrowed: true, hasPending: true))
    }

    func testEarlyRestoreNeedsBorrowedClipboardAndPendingEntry() {
        XCTAssertFalse(TextInserter.canRestoreEarly(elapsed: 1.2, stillBorrowed: false, hasPending: true))
        XCTAssertFalse(TextInserter.canRestoreEarly(elapsed: 1.2, stillBorrowed: true, hasPending: false))
    }

    // MARK: Paste shortcut matching

    func testCommandVAndCommandShiftVMatch() {
        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x09, characters: "v"))
        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand, .maskShift], keyCode: 0x09, characters: "V"))
    }

    func testOtherCombosDoNotMatch() {
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [], keyCode: 0x09, characters: "v"))
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand, .maskControl], keyCode: 0x09, characters: "v"))
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand, .maskAlternate], keyCode: 0x09, characters: "v"))
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x08, characters: "c"))
    }

    func testCharacterDecidesOverKeycodeWhenKnown() {
        // Dvorak: the key at the ANSI V position types "." - Cmd+"." is Cancel, not
        // Paste, even though the keycode is 0x09. The labeled V key sits elsewhere.
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x09, characters: "."))
        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x2F, characters: "v"))
        // No character information: fall back to the ANSI keycode.
        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x09, characters: nil))
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x08, characters: nil))
    }
}

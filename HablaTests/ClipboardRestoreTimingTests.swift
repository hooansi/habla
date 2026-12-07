import XCTest
@testable import Habla

/// The clipboard give-back after a paste. Two clocks race: a 1.5 s timer (a busy app
/// can read the pasteboard late, so an earlier unconditional restore pasted the old
/// clipboard) and the user's own Cmd+V, which restores early so that very paste reads
/// what they copied before dictating - not the dictation again. These pin the decision
/// rules; the event tap and timers around them are verified live in the VM.
@MainActor
final class ClipboardRestoreTimingTests: XCTestCase {

    private typealias Loan = TextInserter.ClipboardLoan

    // MARK: Routing

    func testRouteResolution() {
        XCTAssertEqual(TextInserter.route(method: .clipboardOnly, secureInput: false), .copyOnly)
        XCTAssertEqual(TextInserter.route(method: .clipboardOnly, secureInput: true), .copyOnly)
        XCTAssertEqual(TextInserter.route(method: .type, secureInput: false), .typeIn)
        XCTAssertEqual(TextInserter.route(method: .type, secureInput: true), .typeIn)
        XCTAssertEqual(TextInserter.route(method: .paste, secureInput: false), .pasteIn)
        // Paste is unreliable while Secure Input is on: typing takes over.
        XCTAssertEqual(TextInserter.route(method: .paste, secureInput: true), .typeIn)
    }

    // MARK: Still borrowed?

    func testUntouchedPasteboardIsStillBorrowed() {
        XCTAssertTrue(Loan.stillBorrowed(changeCount: 42, token: 42, currentString: "dictated", text: "dictated"))
    }

    func testAppRewriteHoldingOurTextIsStillBorrowed() {
        // Many apps rewrite the pasteboard while handling the paste (rich-text
        // normalization bumps changeCount). The text is still ours: restore is safe.
        XCTAssertTrue(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: "dictated", text: "dictated"))
    }

    func testUserCopyIsNotBorrowed() {
        XCTAssertFalse(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: "something new", text: "dictated"))
        // A copied image or file has no string at all - also the user's, hands off.
        XCTAssertFalse(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: nil, text: "dictated"))
    }

    // MARK: Early restore?

    func testEarlyRestoreNeedsTheFloor() {
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: 0.1, stillBorrowed: true))
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: Loan.earlyFloor - 0.01, stillBorrowed: true))
        XCTAssertTrue(Loan.canRestoreEarly(elapsed: Loan.earlyFloor, stillBorrowed: true))
        XCTAssertTrue(Loan.canRestoreEarly(elapsed: 1.2, stillBorrowed: true))
    }

    func testEarlyRestoreNeedsBorrowedClipboard() {
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: 1.2, stillBorrowed: false))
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

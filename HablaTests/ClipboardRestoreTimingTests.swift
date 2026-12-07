import XCTest
@testable import Habla

@MainActor
final class ClipboardRestoreTimingTests: XCTestCase {

    private typealias Loan = TextInserter.ClipboardLoan

    func testRouteResolution() {
        XCTAssertEqual(TextInserter.route(method: .clipboardOnly, secureInput: false), .copyOnly)
        XCTAssertEqual(TextInserter.route(method: .clipboardOnly, secureInput: true), .copyOnly)
        XCTAssertEqual(TextInserter.route(method: .type, secureInput: false), .typeIn)
        XCTAssertEqual(TextInserter.route(method: .type, secureInput: true), .typeIn)
        XCTAssertEqual(TextInserter.route(method: .paste, secureInput: false), .pasteIn)

        XCTAssertEqual(TextInserter.route(method: .paste, secureInput: true), .typeIn)
    }

    func testUntouchedPasteboardIsStillBorrowed() {
        XCTAssertTrue(Loan.stillBorrowed(changeCount: 42, token: 42, currentString: "dictated", text: "dictated"))
    }

    func testAppRewriteHoldingOurTextIsStillBorrowed() {

        XCTAssertTrue(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: "dictated", text: "dictated"))
    }

    func testUserCopyIsNotBorrowed() {
        XCTAssertFalse(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: "something new", text: "dictated"))

        XCTAssertFalse(Loan.stillBorrowed(changeCount: 43, token: 42, currentString: nil, text: "dictated"))
    }

    func testEarlyRestoreNeedsTheFloor() {
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: 0.1, stillBorrowed: true))
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: Loan.earlyFloor - 0.01, stillBorrowed: true))
        XCTAssertTrue(Loan.canRestoreEarly(elapsed: Loan.earlyFloor, stillBorrowed: true))
        XCTAssertTrue(Loan.canRestoreEarly(elapsed: 1.2, stillBorrowed: true))
    }

    func testEarlyRestoreNeedsBorrowedClipboard() {
        XCTAssertFalse(Loan.canRestoreEarly(elapsed: 1.2, stillBorrowed: false))
    }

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

        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x09, characters: "."))
        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x2F, characters: "v"))

        XCTAssertTrue(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x09, characters: nil))
        XCTAssertFalse(PasteShortcutTap.isPasteShortcut(flags: [.maskCommand], keyCode: 0x08, characters: nil))
    }
}

import XCTest
@testable import Habla

/// The paste gate: dictating on the desktop or on a web page with no input focused used
/// to count as "Inserted" - Cmd+V went nowhere, then the clipboard restore handed the
/// user's old clipboard back and the dictation was gone. A destination is only
/// `notEditable` when Accessibility POSITIVELY shows a non-text surface in focus;
/// anything unclear stays `unknown` and pastes exactly as before.
final class PasteDestinationTests: XCTestCase {

    private func facts(_ role: String?, range: Bool = false, settable: Bool? = nil) -> InsertionContext.FocusFacts {
        InsertionContext.FocusFacts(role: role, hasSelectedTextRange: range, valueIsSettable: settable)
    }

    func testTextRolesAreEditable() {
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextField")), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextArea")), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXComboBox")), .editable)
        // A terminal's text area is not AX-settable, but Cmd+V works there.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextArea", settable: false)), .editable)
    }

    func testSettableValueWithSelectionRangeIsEditable() {
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXCell", range: true, settable: true)), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts(nil, range: true, settable: true)), .editable)
    }

    func testDesktopAndPageSurfacesAreNotEditable() {
        // Finder with no window key: the application itself holds focus.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXApplication")), .notEditable)
        // A browser page with no input clicked: the web area holds focus.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXWebArea")), .notEditable)
        // A Finder list, a sidebar, a button reached by Tab.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXOutline")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTable")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXButton")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXWindow")), .notEditable)
    }

    func testSelectableStaticTextIsNotEditable() {
        // Selectable labels expose a selection range but take no paste.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXStaticText", range: true, settable: false)), .notEditable)
    }

    func testWindowFallback() {
        // The shipped build is sandboxed, and the sandbox refuses system-wide AX
        // reads (kAXErrorCannotComplete, verified in the VM against the app's own
        // surround read). The window check is the part of the decision the sandbox
        // can see: no on-screen window in the frontmost app means no paste target.
        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: false), .notEditable)
        // A window proves nothing about what is focused inside it.
        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: true), .unknown)
        // Not checked (frontmost app is YapToText itself): do not guess.
        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: nil), .unknown)
    }

    func testUnclearFocusStaysUnknown() {
        // No focused element at all (some Electron surfaces): paste as before.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(nil), .unknown)
        // A role we do not know, with no other signal.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXCanvas")), .unknown)
        // A selection range whose settability could not be read: do not guess.
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXCanvas", range: true)), .unknown)
    }
}

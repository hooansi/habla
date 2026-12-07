import XCTest
@testable import Habla

final class PasteDestinationTests: XCTestCase {

    private func facts(_ role: String?, range: Bool = false, settable: Bool? = nil) -> InsertionContext.FocusFacts {
        InsertionContext.FocusFacts(role: role, hasSelectedTextRange: range, valueIsSettable: settable)
    }

    func testTextRolesAreEditable() {
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextField")), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextArea")), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXComboBox")), .editable)

        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTextArea", settable: false)), .editable)
    }

    func testSettableValueWithSelectionRangeIsEditable() {
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXCell", range: true, settable: true)), .editable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts(nil, range: true, settable: true)), .editable)
    }

    func testDesktopAndPageSurfacesAreNotEditable() {

        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXApplication")), .notEditable)

        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXWebArea")), .notEditable)

        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXOutline")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXTable")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXButton")), .notEditable)
        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXWindow")), .notEditable)
    }

    func testSelectableStaticTextIsNotEditable() {

        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXStaticText", range: true, settable: false)), .notEditable)
    }

    func testWindowFallback() {

        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: false), .notEditable)

        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: true), .unknown)

        XCTAssertEqual(InsertionContext.classifyWindowFallback(hasOnScreenWindow: nil), .unknown)
    }

    func testUnclearFocusStaysUnknown() {

        XCTAssertEqual(InsertionContext.classifyPasteDestination(nil), .unknown)

        XCTAssertEqual(InsertionContext.classifyPasteDestination(facts("AXCanvas")), .unknown)

        XCTAssertEqual(InsertionContext.classifyPasteDestination(
            facts("AXCanvas", range: true)), .unknown)
    }
}

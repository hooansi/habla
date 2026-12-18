import XCTest

/// Pin the removal: only Quick Edit keeps a "Show pop-up" button.
final class DictationPopupSettingsTests: XCTestCase {
    private enum Source: String {
        case dictation = "Habla/UI/DictationPage.swift"
        case quickEdit = "Habla/UI/QuickEditPage.swift"
        case delegate = "Habla/App/AppDelegate.swift"
    }

    private func text(_ source: Source) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(source.rawValue), encoding: .utf8)
    }

    func testShowPopupOnlyInQuickEdit() throws {
        XCTAssertFalse(try text(.dictation).contains("Show pop-up"))
        XCTAssertTrue(try text(.quickEdit).contains("Button(\"Show pop-up\") { QuickEditWindow.shared.preview() }"))
        XCTAssertTrue(try text(.delegate).contains("yap.debug.panelpreview"))
    }
}

import XCTest

/// Pin app-wide text selection: plain `Text` is not selectable on macOS by
/// default, so every window root must opt in or WPM tiles, dictation rows,
/// and captions cannot be drag-selected or double-clicked to copy.
/// SwiftUI exposes no API to read the setting back, so this pins the root
/// modifiers in source. Drag-select itself is checked by hand in the VM.
final class TextSelectionTests: XCTestCase {

    private var repoRoot: URL {
        // HablaTests/TextSelectionTests.swift -> repo root is two levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let url = repoRoot.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            XCTFail("Missing source file \(relativePath)", file: file, line: line)
            return ""
        }
        return text
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    func testBothWindowScenesEnableTextSelection() {
        let app = source("Habla/App/HablaApp.swift")
        // Main window and welcome window each carry one at the scene root.
        XCTAssertGreaterThanOrEqual(occurrences(of: "textSelection(.enabled)", in: app), 2)
    }

    func testMenuBarPopoverEnablesTextSelection() {
        let menu = source("Habla/UI/MenuBarView.swift")
        XCTAssertTrue(menu.contains("textSelection(.enabled)"))
    }

    /// `.accessibilityElement(children: .combine)` over a pure-text container
    /// kills mouse selection for every Text inside it (verified in the VM:
    /// the Home Pace tile would not highlight its value or caption while a
    /// plain caption beside it selected fine). Pin the counts so a combined
    /// informational container cannot creep back. The one allowed combine
    /// left is FeatureCardButton, a Button whose label must stay one element.
    func testInformationalContainersAreNotAccessibilityCombined() {
        let expected: [(String, Int)] = [
            ("Habla/UI/HomeView.swift", 0),          // Today tiles (WPM, words, pace)
            ("Habla/UI/ContentView.swift", 0),       // Sidebar footer
            ("Habla/Settings/AboutView.swift", 0),   // About hero
            ("Habla/Audio/InputLevelMonitor.swift", 0), // Mic health readout
            ("Habla/UI/DesignSystem.swift", 1),      // BadgeRow uncombined; only the button card stays
        ]
        for (path, count) in expected {
            XCTAssertEqual(occurrences(of: "accessibilityElement(children: .combine)", in: source(path)),
                           count, "\(path) combine count")
        }
    }

    func testDictationRowTextIsSelectableInBothContexts() {
        let row = source("Habla/UI/DictationRow.swift")
        guard let start = row.range(of: "private var recordText"),
              let end = row.range(of: "/// History spans days", range: start.upperBound..<row.endIndex)
        else {
            XCTFail("recordText not found in DictationRow.swift")
            return
        }
        let recordText = String(row[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(recordText.contains("textSelection(.enabled)"),
                      "Dictation text must be selectable on Home and in History")
        XCTAssertFalse(recordText.contains("else {"),
                       "Home rows must not fall back to a non-selectable branch")
    }
}

import XCTest
@testable import Habla

/// QA round 2: mode rows selected but never opened the editor, and the Modes
/// toolbar (New, Undo) never rendered. Root causes, found in a VM lane:
/// `NavigationLink(value:)` taps do not fire in this shell, and window
/// toolbar items do not render reliably here (nested-stack items never
/// arrive; root items vanish on windows recreated by the welcome swap).
/// So rows append to the stack path, and the pane carries its own action
/// bar. SwiftUI cannot be read back, so pin the source.
final class ModesNavigationTests: XCTestCase {
    private enum File: String {
        case modes = "Habla/UI/ModesView.swift"
        case detail = "Habla/UI/ModeDetailView.swift"
        case content = "Habla/UI/ContentView.swift"

        private static let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()

        func count(_ needle: String) -> Int {
            let url = Self.root.appendingPathComponent(rawValue)
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if text.isEmpty { XCTFail("Unreadable source: \(rawValue)") }
            return text.components(separatedBy: needle).count - 1
        }
    }

    func testModeRowsAppendToStackPath() {
        XCTAssertEqual(File.modes.count("path.append(mode.id)"), 1)
        XCTAssertEqual(File.modes.count("path.append(BuiltInModes.auto.id)"), 1)
        XCTAssertEqual(File.modes.count("NavigationLink(value:"), 0)
    }

    func testKeyboardSelectionOpensRows() {
        // Arrow keys need a selection binding; Return/Space then append to
        // the path (mouse clicks go through the row buttons instead).
        XCTAssertEqual(File.modes.count("List(selection: $selectedModeID)"), 1)
        XCTAssertEqual(File.modes.count("onKeyPress(keys: [.return, .space])"), 1)
    }

    func testModesActionsLiveInThePane() {
        XCTAssertEqual(File.modes.count("modesActionBar"), 2)
        XCTAssertEqual(File.modes.count("arrow.uturn.backward"), 1)
        XCTAssertEqual(File.modes.count(".toolbar {"), 0)
        XCTAssertEqual(File.content.count(".toolbar {"), 0)
    }

    func testHintMatchesRowActivation() {
        // QA4 Low: the hint must say a plain click opens the editor and the
        // Move/Duplicate menu lives on right-click, not claim the row's
        // first click does both.
        XCTAssertEqual(File.modes.count("Click a mode to edit it."), 1)
        XCTAssertEqual(File.modes.count("Right-click a mode for Move, Duplicate, and more."), 1)
        XCTAssertEqual(File.modes.count("Click any mode to edit its prompt"), 0)
    }

    func testActionBarIsNotAListInset() {
        XCTAssertEqual(File.modes.count(".safeAreaInset(edge: .top"), 0)
    }

    func testDetailHidesStackBackButton() {
        // The shell status bar carries the back button now. Hide the
        // system back button and its window toolbar. The toolbar
        // changed height on each push and moved the sidebar.
        XCTAssertEqual(File.detail.count("navigationBarBackButtonHidden(true)"), 1)
        XCTAssertEqual(File.detail.count(".toolbar(.hidden, for: .windowToolbar)"), 1)
        XCTAssertEqual(File.detail.count("var onBack"), 0)
    }

    func testModeBackTitleShowsOnlyForAPushedModeEditor() {
        XCTAssertEqual(ContentView.modeBackTitle(destination: .modes, modePathIsEmpty: false),
                       AppDestination.modes.label)
        XCTAssertNil(ContentView.modeBackTitle(destination: .modes, modePathIsEmpty: true))
        XCTAssertNil(ContentView.modeBackTitle(destination: .home, modePathIsEmpty: false))
        XCTAssertNil(ContentView.modeBackTitle(destination: .settings, modePathIsEmpty: false))
    }
}

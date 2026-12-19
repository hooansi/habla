import XCTest
@testable import Habla

/// Guard the History search shortcut. The rail search control
/// shows Cmd-K, so the app must own that exact shortcut. The
/// shortcut list test in PopoverNavTests proves no other menu
/// entry uses the same keys.
final class HistorySearchFocusTests: XCTestCase {

    func testSearchHistoryShortcutIsCommandK() {
        XCTAssertEqual(MenuShortcuts.searchHistory.key, "k")
        XCTAssertEqual(MenuShortcuts.searchHistory.modifiers, .command)
        XCTAssertTrue(MenuShortcuts.all.contains(MenuShortcuts.searchHistory))
    }
}

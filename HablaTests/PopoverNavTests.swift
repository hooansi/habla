import XCTest
import AppKit
@testable import Habla

/// Regression tests for the popover/navigation QA group: popover reopen,
/// Utility reachability, rail selection, menu shortcut conflicts, tab bar.
final class PopoverNavTests: XCTestCase {

    // MARK: Main-window classification (popover reopen + Dock tile)

    /// Only the tagged main window counts. Panels never count. The help and
    /// welcome windows never count, so "Open window" cannot front them by
    /// mistake while the real main window is closed.
    @MainActor
    func testMainWindowClassification() {
        XCTAssertTrue(AppDelegate.classifyMainWindow(identifier: HablaWindow.main, canBecomeMain: true, isPanel: false))
        XCTAssertFalse(AppDelegate.classifyMainWindow(identifier: "habla.help", canBecomeMain: true, isPanel: false))
        XCTAssertFalse(AppDelegate.classifyMainWindow(identifier: HablaWindow.welcome, canBecomeMain: true, isPanel: false))
        XCTAssertFalse(AppDelegate.classifyMainWindow(identifier: HablaWindow.main, canBecomeMain: true, isPanel: true))
        XCTAssertFalse(AppDelegate.classifyMainWindow(identifier: HablaWindow.main, canBecomeMain: false, isPanel: false))
        // Untagged windows keep the old behavior until ContentView tags its own.
        XCTAssertTrue(AppDelegate.classifyMainWindow(identifier: nil, canBecomeMain: true, isPanel: false))
    }

    // MARK: Rail destinations and selection

    /// Utility is a normal rail place now, reachable without a debug hook.
    func testUtilityIsOnTheRail() {
        XCTAssertTrue(ContentView.railDestinations.contains(.utility))
    }

    /// The highlighted rail item must match the visible page. The Settings
    /// pages render the Settings page itself, so Settings stays lit for them.
    /// Statistics, AI Actions, and Commands are their own pages with no rail
    /// item: lighting History or Modes for them claimed the wrong page was
    /// on screen (QA3 047/067/091), so they map to nil — no rail highlight.
    func testRailParentMatchesVisiblePage() {
        XCTAssertEqual(ContentView.railParent(for: .home), .home)
        XCTAssertEqual(ContentView.railParent(for: .history), .history)
        XCTAssertNil(ContentView.railParent(for: .stats))
        XCTAssertEqual(ContentView.railParent(for: .modes), .modes)
        XCTAssertNil(ContentView.railParent(for: .actions))
        XCTAssertNil(ContentView.railParent(for: .commands))
        XCTAssertEqual(ContentView.railParent(for: .dictionaries), .dictionaries)
        XCTAssertEqual(ContentView.railParent(for: .utility), .utility)
        XCTAssertEqual(ContentView.railParent(for: .settings), .settings)
        XCTAssertEqual(ContentView.railParent(for: .dictation), .settings)
        XCTAssertEqual(ContentView.railParent(for: .quickEdit), .settings)
        XCTAssertEqual(ContentView.railParent(for: .models), .settings)
        XCTAssertEqual(ContentView.railParent(for: .energy), .settings)
        // Every destination either highlights its own rail item or none at
        // all — never a different place that is not on screen.
        for dest in AppDestination.allCases {
            if let parent = ContentView.railParent(for: dest) {
                XCTAssertTrue(ContentView.railDestinations.contains(parent),
                              "\(dest) maps off the rail to \(parent)")
            }
        }
    }

    // MARK: Menu shortcuts

    /// No two menu entries share a key combination. The system New Window
    /// item owns Cmd+N, so New Mode must use a different one.
    func testMenuShortcutsAreUnique() {
        let combos = MenuShortcuts.all.map { "\($0.key)|\($0.modifiers.rawValue)" }
        XCTAssertEqual(combos.count, Set(combos).count, "duplicate shortcuts: \(combos)")
    }

    func testNewModeDoesNotStealNewWindowShortcut() {
        let sameKey = MenuShortcuts.newMode.key == MenuShortcuts.newWindowSystem.key
        let sameModifiers = MenuShortcuts.newMode.modifiers == MenuShortcuts.newWindowSystem.modifiers
        XCTAssertFalse(sameKey && sameModifiers)
    }

    /// Every rail place has a View-menu shortcut.
    func testViewMenuCoversRailPlaces() {
        let ids = Set(MenuShortcuts.view.map(\.id))
        for id in ["home", "history", "modes", "dictionaries", "utility", "stats"] {
            XCTAssertTrue(ids.contains(id), "View menu has no entry for \(id)")
        }
    }

    // MARK: Help

    /// The Utility help article links to the Utility page.
    func testUtilityHelpArticleLinksToUtilityPage() {
        let article = HelpContent.articles.first { $0.id == "utility" }
        XCTAssertNotNil(article)
        let hasLink = article?.blocks.contains { block in
            if case .openPage(.utility) = block { return true }
            return false
        } ?? false
        XCTAssertTrue(hasLink)
    }

    // MARK: Window tab bar

    /// Automatic window tabbing stays off: the app uses separate windows,
    /// so the View menu must not offer an empty tab bar.
    func testWindowTabbingDisabledInSource() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()          // HablaTests
            .deletingLastPathComponent()          // repo root
            .appendingPathComponent("Habla/App/AppDelegate.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("allowsAutomaticWindowTabbing = false"))
    }
}

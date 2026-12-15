import XCTest

/// QA21 L1: right-clicking a catalog model NAME on the AI Models
/// page reached the macOS text-selection menu (Look Up, Copy) and
/// selected the text, not a model menu. Two causes, both pinned
/// here. Catalog rows (modelRow) carried no context menu at all;
/// only the Installed pill was a Menu. And the main window root
/// opts in to text selection (HablaApp), so the row's name text
/// was selectable and captured the right-click before any row
/// menu could fire. The row now disables text selection and
/// carries one context menu built from the same modelActions
/// definition the pill menus use, so every state keeps its pill
/// action (download, remove, retry, cancel, select) on the row.
/// Removal still goes through pendingRemove and its confirmation
/// dialog (QA14 pins), unchanged.
final class QA21Polish21Tests: XCTestCase {
    private enum Source {
        static let models = read("Habla/Settings/ModelsSettingsView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The name (and every other row text) must not be selectable:
    /// selectable text captures the right-click and shows the
    /// system text menu instead of the row menu.
    func testModelRowTextSelectionDisabled() {
        XCTAssertGreaterThanOrEqual(
            Source.count("textSelection(.disabled)", in: Source.models), 1,
            "the model row must opt its text out of selection so a right-click on the name reaches the row menu")
    }

    /// Exactly one row context menu, and exactly one shared action
    /// definition behind both the row menu and the pill menus.
    func testModelRowContextMenuSharesPillActions() {
        XCTAssertEqual(Source.count(".contextMenu", in: Source.models), 1,
                       "one row context menu definition serves catalog, bundled, and user rows")
        XCTAssertEqual(Source.count("func modelActions", in: Source.models), 1,
                       "the menu actions must be defined once and shared")
        XCTAssertEqual(Source.count("modelActions(model)", in: Source.models), 3,
                       "row context menu, Included pill, and Installed pill all use the shared definition")
    }

    /// The shared definition carries the per-state actions the pill
    /// path offered, each exactly once: remove for installed,
    /// download for not installed, cancel while downloading,
    /// retry after failure, select when selectable, and reveal.
    func testSharedActionsCarryPerStateItems() {
        XCTAssertEqual(Source.count("Remove download…", in: Source.models), 1,
                       "an installed catalog row offers Remove download on the row and the pill")
        XCTAssertEqual(Source.count("Remove Model…", in: Source.models), 1,
                       "an installed user row offers Remove Model on the row and the pill")
        XCTAssertGreaterThanOrEqual(Source.count("Button(\"Download…\")", in: Source.models), 1,
                                    "a not-installed row offers Download from its context menu")
        XCTAssertGreaterThanOrEqual(Source.count("Button(\"Cancel Download\")", in: Source.models), 1,
                                    "a downloading row offers Cancel Download from its context menu")
        XCTAssertGreaterThanOrEqual(Source.count("Button(\"Retry\")", in: Source.models), 1,
                                    "a failed row offers Retry from its context menu")
        XCTAssertGreaterThanOrEqual(Source.count("Button(\"Select\")", in: Source.models), 1,
                                    "a selectable, unselected row offers Select from its context menu")
        XCTAssertGreaterThanOrEqual(Source.count("Button(\"Show in Finder\")", in: Source.models), 1,
                                    "installed and bundled rows offer Show in Finder")
    }
}

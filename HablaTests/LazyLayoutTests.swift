import XCTest

/// Guard: each deep scroll page builds only the cards in view.
/// A plain stack in a scroll view builds each card at once.
final class LazyLayoutTests: XCTestCase {
    func testDeepPagesUseLazyStacks() {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let pages: [(file: String, needle: String)] = [
            ("Habla/UI/DesignSystem.swift", "LazyVStack(alignment: .leading, spacing: Metrics.gap) { content() }"),
            ("Habla/UI/DictationPage.swift", "LazyVStack(alignment: .leading, spacing: Space.l)"),
            ("Habla/UI/QuickEditPage.swift", "LazyVStack(alignment: .leading, spacing: Space.l)"),
            ("Habla/UI/HomeView.swift", "LazyVStack(alignment: .leading, spacing: 18)"),
            ("Habla/UI/UtilityView.swift", "LazyVStack(alignment: .leading, spacing: 6)"),
            ("Habla/Settings/StatsView.swift", "LazyVStack(alignment: .leading, spacing: Metrics.gap)"),
            ("Habla/Settings/EnergySettingsView.swift", "LazyVStack(alignment: .leading, spacing: Metrics.gap)"),
            ("Habla/UI/CommandsView.swift", "LazyVStack(alignment: .leading, spacing: 8)"),
        ]
        for page in pages {
            let source = (try? String(contentsOf: root.appendingPathComponent(page.file), encoding: .utf8)) ?? ""
            XCTAssertTrue(source.contains(page.needle), "\(page.file) must use a lazy stack")
        }
    }
}

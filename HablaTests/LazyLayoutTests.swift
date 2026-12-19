import XCTest

/// Guard the lazy layout of each deep scroll page.
///
/// A plain `VStack` in a `ScrollView` builds each card at once, even
/// cards below the fold. The Settings General tab holds ten cards.
/// Build that page at once and the tab lags on open. Each page below
/// must use a lazy stack, so the app builds only the cards in view.
final class LazyLayoutTests: XCTestCase {
    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func text(_ relativePath: String) -> String {
        let url = root.appendingPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testSettingsPageBuildsCardsLazily() {
        let source = text("Habla/UI/DesignSystem.swift")
        XCTAssertFalse(source.isEmpty, "DesignSystem.swift must sit in Habla/UI")
        XCTAssertTrue(source.contains("LazyVStack(alignment: .leading, spacing: Metrics.gap) { content() }"),
                      "SettingsPage must put its cards in a LazyVStack, not a VStack")
    }

    func testSettingsCardGroupsBuildCardsLazily() {
        let dictation = text("Habla/UI/DictationPage.swift")
        XCTAssertTrue(dictation.contains("LazyVStack(alignment: .leading, spacing: Space.l)"),
                      "DictationSections must put its cards in a LazyVStack, not a VStack")
        let quickEdit = text("Habla/UI/QuickEditPage.swift")
        XCTAssertTrue(quickEdit.contains("LazyVStack(alignment: .leading, spacing: Space.l)"),
                      "QuickEditSections must put its cards in a LazyVStack, not a VStack")
    }

    func testDeepPagesBuildCardsLazily() {
        let home = text("Habla/UI/HomeView.swift")
        XCTAssertTrue(home.contains("LazyVStack(alignment: .leading, spacing: 18)"),
                      "HomeView must put its sections in a LazyVStack, not a VStack")
        let utility = text("Habla/UI/UtilityView.swift")
        XCTAssertTrue(utility.contains("LazyVStack(alignment: .leading, spacing: 6)"),
                      "UtilityView must put its cards in a LazyVStack, not a VStack")
        let stats = text("Habla/Settings/StatsView.swift")
        XCTAssertTrue(stats.contains("LazyVStack(alignment: .leading, spacing: Metrics.gap)"),
                      "StatsView must put its cards in a LazyVStack, not a VStack")
        let commands = text("Habla/UI/CommandsView.swift")
        XCTAssertTrue(commands.contains("LazyVStack(alignment: .leading, spacing: 8)"),
                      "CommandsView must put its rows in a LazyVStack, not a VStack")
    }

    func testEnergyPageUsesTheSharedSettingsPage() {
        let energy = text("Habla/Settings/EnergySettingsView.swift")
        XCTAssertFalse(energy.isEmpty, "EnergySettingsView.swift must sit in Habla/Settings")
        XCTAssertTrue(energy.contains("SettingsPage {"),
                      "EnergySettingsView must use SettingsPage and get its lazy stack")
        XCTAssertFalse(energy.contains("ScrollView {"),
                       "EnergySettingsView must not keep a second eager ScrollView")
    }
}

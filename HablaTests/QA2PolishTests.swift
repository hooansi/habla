import XCTest
@testable import Habla

/// Pins for the QA round 2 low findings. Pure helpers only; visual
/// items are verified by VM captures and say so in the PR.
final class QA2PolishTests: XCTestCase {

    // MARK: Finding 1 — one word reads singular

    func testWordCountPhraseIsSingularForOne() {
        XCTAssertEqual(ShellStatusBar.wordsText(1), "1 word")
    }

    func testWordCountPhraseIsPluralForZeroAndTwoOrMore() {
        XCTAssertEqual(ShellStatusBar.wordsText(0), "0 words")
        XCTAssertEqual(ShellStatusBar.wordsText(2), "2 words")
        XCTAssertEqual(ShellStatusBar.wordsText(137), "137 words")
    }

    // MARK: Finding 3 — the last Settings tab comes back

    func testRestoredTabRoundTripsEveryTab() {
        for tab in SettingsView.SettingsTab.allCases {
            XCTAssertEqual(SettingsView.SettingsTab.restored(fromRaw: tab.rawValue), tab)
        }
    }

    func testRestoredTabFallsBackToGeneral() {
        XCTAssertEqual(SettingsView.SettingsTab.restored(fromRaw: nil), .general)
        XCTAssertEqual(SettingsView.SettingsTab.restored(fromRaw: ""), .general)
        XCTAssertEqual(SettingsView.SettingsTab.restored(fromRaw: "bogus"), .general)
    }
}

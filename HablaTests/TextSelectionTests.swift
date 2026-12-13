import XCTest

/// Plain `Text` does not select by default, and an accessibility-combined
/// container blocks mouse selection for the text inside it. SwiftUI cannot
/// be read back, so pin the source: root opt-ins, combine counts, one row text.
final class TextSelectionTests: XCTestCase {
    private enum File: String {
        case app = "Habla/App/HablaApp.swift"
        case menu = "Habla/UI/MenuBarView.swift"
        case row = "Habla/UI/DictationRow.swift"
        case home = "Habla/UI/HomeView.swift"
        case sidebar = "Habla/UI/ContentView.swift"
        case about = "Habla/Settings/AboutView.swift"
        case micHealth = "Habla/Audio/InputLevelMonitor.swift"
        case design = "Habla/UI/DesignSystem.swift"

        private static let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()

        func count(_ needle: String) -> Int {
            let url = Self.root.appendingPathComponent(rawValue)
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if text.isEmpty { XCTFail("Unreadable source: \(rawValue)") }
            return text.components(separatedBy: needle).count - 1
        }
    }

    func testRootsOptInAndRowHasOneText() {
        XCTAssertGreaterThanOrEqual(File.app.count("textSelection(.enabled)"), 2)
        XCTAssertGreaterThanOrEqual(File.menu.count("textSelection(.enabled)"), 1)
        // QA5 B1: the one row text reads finalText with an empty-text
        // placeholder for silent cancelled entries. Still exactly one.
        XCTAssertEqual(File.row.count("Text(record.finalText"), 1)
        XCTAssertGreaterThanOrEqual(File.row.count("textSelection(.enabled)"), 2)
    }

    func testNoInformationalCombine() {
        // DesignSystem keeps one combine: FeatureCardButton is a Button.
        let allowed: [File: Int] = [.home: 0, .sidebar: 0, .about: 0, .micHealth: 0, .design: 1]
        for (file, limit) in allowed {
            XCTAssertEqual(file.count("accessibilityElement(children: .combine)"), limit, file.rawValue)
        }
    }
}

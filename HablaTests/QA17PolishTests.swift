import XCTest
@testable import Habla

/// QA17 polish pins.
/// L4: the popover header must show the full status text.
/// A long status drops to its own full-width line and wraps.
/// A short status stays inline, so the default layout stands.
/// L5/L3/L2 carry no code change in this round. Their paths
/// stay pinned by the QA9, QA12, QA13, and QA15 tests.
final class QA17PolishTests: XCTestCase {

    // MARK: L4 header context line derivation

    /// The no-model error is an error and it is long.
    /// It must drop below the status word, full width.
    func testHeaderContextDropsForNoModelError() {
        let text = "No speech model is installed. Download one on the AI Models page."
        XCTAssertTrue(MenuBarView.headerContextOnOwnLine(live: .error(text), contextText: text))
    }

    /// Any error drops below, even a short one.
    /// The word plus the message must never squeeze the message.
    func testHeaderContextDropsForAnyError() {
        XCTAssertTrue(MenuBarView.headerContextOnOwnLine(live: .error("Mic denied."), contextText: "Mic denied."))
    }

    /// A long non-error detail also drops below.
    /// Length alone decides for non-error states.
    func testHeaderContextDropsForLongDetail() {
        let text = "Cleaning up a long dictation, hold on please wait now ok"
        XCTAssertGreaterThan(text.count, 40)
        XCTAssertTrue(MenuBarView.headerContextOnOwnLine(live: .busy("Cleaning up"), contextText: text))
    }

    /// The idle line stays inline. The default header is unchanged.
    func testHeaderContextStaysInlineWhenIdle() {
        XCTAssertFalse(MenuBarView.headerContextOnOwnLine(live: .idle, contextText: "Auto · this Mac only"))
    }

    /// Short busy and listening lines stay inline.
    func testHeaderContextStaysInlineWhenShort() {
        XCTAssertFalse(MenuBarView.headerContextOnOwnLine(live: .busy("Transcribing"), contextText: "Loading the speech model…"))
        XCTAssertFalse(MenuBarView.headerContextOnOwnLine(live: .listening, contextText: "Auto · speak now"))
        XCTAssertFalse(MenuBarView.headerContextOnOwnLine(live: .paused, contextText: "Auto · paused"))
    }

    /// The length rule is strict: 40 chars stay, 41 drop.
    func testHeaderContextLengthBoundary() {
        let at40 = String(repeating: "a", count: 40)
        let at41 = String(repeating: "a", count: 41)
        XCTAssertFalse(MenuBarView.headerContextOnOwnLine(live: .idle, contextText: at40))
        XCTAssertTrue(MenuBarView.headerContextOnOwnLine(live: .idle, contextText: at41))
    }

    // MARK: Source pins

    private enum Source {
        static let menuBarView = read("Habla/UI/MenuBarView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The header routes through the derivation once.
    /// The dropped line wraps over up to three lines.
    func testHeaderUsesOwnLineDerivation() {
        XCTAssertEqual(Source.count("Self.headerContextOnOwnLine(live: live, contextText: context)",
                                    in: Source.menuBarView), 1,
                       "the header must derive its layout in one place")
        XCTAssertEqual(Source.count(".lineLimit(3)", in: Source.menuBarView), 1,
                       "the dropped status line must wrap, not truncate on one line")
    }
}

import XCTest
@testable import Habla

/// QA round 19 popover dismissal regressions (L1).
///
/// A Regenerate tap on an empty last record closed the popover
/// before the QA18 info flash fired. Menu-bar-only users saw
/// nothing. The flash lived only in the main-window strip, or in
/// the popover after a reopen inside the 3-second flash window.
///
/// Semantics: a guard-blocked Regenerate tap keeps the popover
/// open and flashes `Nothing to regenerate` in its header. A
/// Regenerate tap with text dismisses the popover and proceeds,
/// as before. Recent Copy never dismisses the popover on either
/// path. Insert last already flashed before its dismissal, so
/// its guard tap keeps the popover open too. Main-window
/// surfaces do not change.
final class QA19PopoverDismissalTests: XCTestCase {

    // MARK: Dismissal policy derivation

    func testGuardBlockedRegenerateKeepsPopoverOpen() {
        XCTAssertFalse(MenuBarView.regenerateDismissesPopover(
            hasLast: true, hasRegeneratableText: false, busy: false),
            "empty source text is guard-blocked: stay open and flash (QA19 L1)")
    }

    func testRegeneratableRegenerateDismissesPopover() {
        XCTAssertTrue(MenuBarView.regenerateDismissesPopover(
            hasLast: true, hasRegeneratableText: true, busy: false),
            "a Regenerate with text dismisses and proceeds, as before")
    }

    func testBusyOrMissingRegenerateDoesNotDismiss() {
        XCTAssertFalse(MenuBarView.regenerateDismissesPopover(
            hasLast: true, hasRegeneratableText: true, busy: true),
            "a busy Regenerate tap is a no-op and must not dismiss")
        XCTAssertFalse(MenuBarView.regenerateDismissesPopover(
            hasLast: false, hasRegeneratableText: false, busy: false),
            "no last record disables the button: no dismissal")
    }

    // MARK: Source pins

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func slice(_ text: String, from marker: String, to endMarker: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker)?.upperBound, "missing marker \(marker)")
        let tail = text[start...]
        let end = try XCTUnwrap(tail.range(of: endMarker)?.lowerBound, "missing end marker \(endMarker)")
        return String(tail[..<end])
    }

    func testPopoverRegenerateFlashesBeforeAnyDismissal() throws {
        let popover = try source("Habla/UI/MenuBarView.swift")
        let body = try slice(popover, from: "private var regenerateButton",
                             to: "private func squareButton")
        let policyIndex = try XCTUnwrap(
            body.range(of: "regenerateDismissesPopover(")?.lowerBound,
            "the tap must derive dismissal from the guard policy (QA19 L1)")
        let flashIndex = try XCTUnwrap(
            body.range(of: "flashInfoStatus(String(localized: \"Nothing to regenerate\"))")?.lowerBound,
            "the guard-blocked tap must flash the Ready-info message")
        let closeIndex = try XCTUnwrap(
            body.range(of: "closeMenuPopover()")?.lowerBound)
        let startIndex = try XCTUnwrap(
            body.range(of: "controller.regenerateLast()")?.lowerBound)
        XCTAssertLessThan(policyIndex, closeIndex,
                          "dismissal follows the policy, not the tap alone")
        XCTAssertLessThan(flashIndex, closeIndex,
                          "the flash decision precedes dismissal, so the guard keeps the popover open")
        XCTAssertLessThan(closeIndex, startIndex,
                          "a proceeding Regenerate still dismisses before it starts, as before")
    }

    func testInsertGuardPrecedesDismissal() throws {
        let delegate = try source("Habla/App/AppDelegate.swift")
        let body = try slice(delegate, from: "func insertIntoLastApp",
                             to: "/// CUSTOM (non-modifier) trigger keys")
        let guardIndex = try XCTUnwrap(
            body.range(of: "hasInsertableText(text)")?.lowerBound)
        let flashIndex = try XCTUnwrap(
            body.range(of: "flashInfoStatus(String(localized: \"Nothing to insert\"))")?.lowerBound)
        let closeIndex = try XCTUnwrap(
            body.range(of: "closeMenuPopover()")?.lowerBound)
        XCTAssertLessThan(guardIndex, closeIndex)
        XCTAssertLessThan(flashIndex, closeIndex,
                          "Insert last flashes and returns before dismissal, so its guard keeps the popover open")
    }

    func testRecentCopyNeverDismissesPopover() throws {
        let popover = try source("Habla/UI/MenuBarView.swift")
        let body = try slice(popover, from: "private func recentRow",
                             to: "// MARK: Footer")
        XCTAssertTrue(body.contains("hasCopyableText(record.finalText)"),
                      "Recent Copy guards empty text before copying")
        XCTAssertTrue(body.contains("flashInfoStatus(String(localized: \"Nothing to copy\"))"),
                      "the empty Copy tap flashes info in the popover header")
        XCTAssertFalse(body.contains("closeMenuPopover()"),
                       "Recent Copy dismisses the popover on neither path")
    }

    func testMainWindowRegenerateStaysOffThePopoverPath() throws {
        let row = try source("Habla/UI/DictationRow.swift")
        XCTAssertTrue(row.contains("state.controller.regenerate(record)"),
                      "the main-window Regenerate button calls the controller directly")
        XCTAssertFalse(row.contains("closeMenuPopover()"),
                       "main-window surfaces own no popover dismissal (QA19 L1 scope)")
    }
}

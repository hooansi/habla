import XCTest
@testable import Habla

/// QA round 7 delivery-honesty regression (M1):
///
/// Insert Last recorded outcome `pasted` while the paste never landed.
/// Repro: a seeded History record (outcome `copied`), TextEdit in front,
/// `yap.debug.insertlast` posted. Diag read `insert: paste
/// (AXTrusted=false)`; the document stayed unchanged; the record flipped
/// to `pasted`. A manual Cmd+V control landed fine.
///
/// Cause: `TextInserter.deliver` returned `.inserted` unconditionally
/// after posting keys. Without Accessibility trust macOS drops synthetic
/// keys, so nothing lands. The re-insert mapping then recorded `pasted`.
/// `finish()` was honest because it gated on trust before delivery.
///
/// Fix: delivery itself gates key posting on trust. An untrusted paste
/// or type puts the text on the clipboard and returns
/// `.copiedNeedsAccessibility`, which every outcome mapping states as
/// the Accessibility failure. A trusted delivery still records
/// `pasted` (#107: no underclaiming when the paste does land).
final class QA7InsertHonestyTests: XCTestCase {

    // MARK: Trust gate decision

    func testKeyPostingNeedsAccessibilityTrust() {
        XCTAssertFalse(TextInserter.canPostKeys(accessibilityTrusted: false, method: .paste),
                       "without trust the synthetic paste is dropped and lands nowhere")
        XCTAssertFalse(TextInserter.canPostKeys(accessibilityTrusted: false, method: .type),
                       "without trust synthetic typing is dropped too")
        XCTAssertTrue(TextInserter.canPostKeys(accessibilityTrusted: false, method: .clipboardOnly),
                      "clipboard-only delivery posts no keys and needs no trust")
        XCTAssertTrue(TextInserter.canPostKeys(accessibilityTrusted: true, method: .paste),
                      "a trusted paste still posts (no underclaiming, #107)")
        XCTAssertTrue(TextInserter.canPostKeys(accessibilityTrusted: true, method: .type))
    }

    // MARK: Honest outcome for the untrusted delivery

    func testUntrustedOutcomeStatesAccessibilityCause() {
        XCTAssertEqual(DictationController.reinsertOutcomeString(.copiedNeedsAccessibility, method: .paste),
                       "failed: needs Accessibility, copied instead",
                       "Insert Last without trust must not record pasted (QA7 M1)")
        XCTAssertEqual(DictationController.reinsertOutcomeString(.copiedNeedsAccessibility, method: .type),
                       "failed: needs Accessibility, copied instead")
        XCTAssertEqual(DictationController.deliveredOutcomeString(.copiedNeedsAccessibility, method: .paste),
                       "failed: needs Accessibility, copied instead",
                       "the review-commit mapping uses the same honest string")
        XCTAssertEqual(DictationController.finishOutcomeString(delivery: .copiedNeedsAccessibility, method: .paste,
                                                               axFallback: false, copiedForNoTarget: false),
                       "failed: needs Accessibility, copied instead",
                       "trust revoked between the finish pre-check and delivery states the cause too")
    }

    func testInsertGatesKeysOnTrustAtSource() throws {
        // Every re-insert path shares `deliver`, so the gate must live in
        // `insert` itself, not in one caller (QA4 source-pin style).
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Insertion/TextInserter.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("canPostKeys(accessibilityTrusted: AXIsProcessTrusted()"),
                      "insert must gate key posting on live Accessibility trust")
        XCTAssertTrue(source.contains("return .copiedNeedsAccessibility"),
                      "an untrusted delivery must return the honest copied outcome")
    }
}

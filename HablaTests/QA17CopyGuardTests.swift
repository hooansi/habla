import XCTest
import AppKit
@testable import Habla

/// QA round 17 clipboard-guard regressions.
///
/// - M1: History row Copy on an empty or cancelled record clobbered
///   the clipboard (a `SENTINEL-QA17` pasteboard became empty) and
///   still flashed Copied. DictationRow.copy() had no empty-text
///   guard, unlike the QA16 Insert fix. The selected-text
///   drag/double-click path is
///   the system Copy, not this action; a tap on the row fires the
///   same copy(). Semantics: empty or whitespace-only text copies
///   nothing and says so in the row (`Nothing to copy`). A cancelled
///   record with text still copies its text - cancelled is a session
///   fact about delivery, not about the words.
///
/// - L1: insertIntoLastApp failed silently on empty text (popover
///   Insert last, debug `yap.debug.insertlast`), where the row Insert
///   path says "Nothing to insert". No stamp and no clipboard change
///   happened (already correct); the feedback was missing. Empty
///   Insert Last must flash the same status sentence.
final class QA17CopyGuardTests: XCTestCase {

    private func record(finalText: String, rawText: String? = nil, outcome: String?) -> DictationRecord {
        var record = DictationRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            rawText: rawText ?? finalText, finalText: finalText,
            modeName: "Raw Transcription", durationSeconds: 18,
            localeIdentifier: "en", usedAI: false)
        record.outcome = outcome
        return record
    }

    // MARK: M1 shared copyable-text policy

    func testCopyableTextRejectsEmptyAndWhitespace() {
        XCTAssertFalse(DictationController.hasCopyableText(""))
        XCTAssertFalse(DictationController.hasCopyableText("   "))
        XCTAssertFalse(DictationController.hasCopyableText("\n\t "))
        XCTAssertTrue(DictationController.hasCopyableText("hello"))
        XCTAssertTrue(DictationController.hasCopyableText(" hello "))
    }

    // MARK: M1 empty copy leaves the clipboard untouched (sentinel seam)

    func testEmptyCopyLeavesClipboardUntouched() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("SENTINEL-QA17", forType: .string)
            let empty = record(finalText: "", outcome: "cancelled")
            XCTAssertFalse(DictationRow.copy(empty, setClipboard: { TextInserter.setClipboard($0) }),
                           "empty record text must copy nothing")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL-QA17",
                           "the sentinel survives an empty-row Copy (QA17 M1)")
        }
    }

    func testWhitespaceCopyLeavesClipboardUntouched() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("SENTINEL-QA17", forType: .string)
            let whitespace = record(finalText: "  \n\t ", outcome: "copied to clipboard")
            XCTAssertFalse(DictationRow.copy(whitespace, setClipboard: { TextInserter.setClipboard($0) }),
                           "whitespace-only text carries no words to copy")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL-QA17")
        }
    }

    // MARK: M1 cancelled-with-text and delivered copy still work

    func testCancelledWithTextCopyStillCopies() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            let recovered = record(finalText: "recovered words QA17.", outcome: "cancelled")
            XCTAssertTrue(DictationRow.copy(recovered, setClipboard: { TextInserter.setClipboard($0) }),
                          "a cancelled record with text still copies its words")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "recovered words QA17.")
        }
    }

    func testDeliveredTextCopyStillCopies() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            let delivered = record(finalText: "Delivered probe sentence QA17.", outcome: "pasted")
            XCTAssertTrue(DictationRow.copy(delivered, setClipboard: { TextInserter.setClipboard($0) }))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Delivered probe sentence QA17.")
        }
    }

    // MARK: Source pins (every Copy entry point routes through the guard)

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testRowCopyGuardsEmptyWithNotice() throws {
        let row = try source("Habla/UI/DictationRow.swift")
        XCTAssertTrue(row.contains("Nothing to copy"),
                      "row Copy must name the empty case in the row notice (QA17 M1)")
        XCTAssertTrue(row.contains("hasCopyableText(record.rawText)"),
                      "Copy Raw Transcript must guard an empty raw transcript too")
    }

    func testPopoverRecentCopyGuardsEmpty() throws {
        let popover = try source("Habla/UI/MenuBarView.swift")
        XCTAssertTrue(popover.contains("hasCopyableText"),
                      "popover Recent Copy must not write empty text (QA17 M1)")
        XCTAssertTrue(popover.contains("Nothing to copy"),
                      "popover Recent Copy must say so on the status flash")
    }

    func testUtilityCopyGuardsWhitespace() throws {
        let utility = try source("Habla/UI/UtilityView.swift")
        XCTAssertTrue(utility.contains("hasCopyableText"),
                      "Utility Copy buttons disable on empty but not whitespace; the action must guard (QA17 M1)")
        XCTAssertTrue(utility.contains("Nothing to copy"))
    }

    func testInsertIntoLastAppFlashesOnEmpty() throws {
        let delegate = try source("Habla/App/AppDelegate.swift")
        XCTAssertTrue(delegate.contains("flashInfoStatus(String(localized: \"Nothing to insert\"))"),
                      "insertIntoLastApp must flash as info, not fail silently (QA17 L1, QA18 L2)")
    }
}

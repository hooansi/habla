import XCTest
@testable import Habla

/// QA round 16 History integrity regressions.
///
/// - M1: Insert on a cancelled, empty History record stamped a delivery
///   outcome (`cancelled` became `copied to clipboard`, `deliveredAt`
///   was set). The badge flipped to a target arrow. Today Stats counted
///   the record (#122 population is delivered-only) and bulk Export
///   gained an empty section. No text was inserted. Cause: the row
///   `.paste` branch and the palette `paste` path stamped the outcome
///   unconditionally, and `deliver` returns `.copied` for empty text.
///   Semantics (option a): Insert on a cancelled record with text
///   still delivers the text, but the `cancelled` outcome is a session
///   fact and never rewrites. Empty-text Insert is a no-op at every
///   entry point. Delivered records still stamp honestly (#107).
///
/// - L1: one cancelled record showed 4:55 for about 2:56 of panel
///   time. The recording-phase cancel drain computed its duration at
///   save completion, after the drain decode, instead of freezing it
///   at cancel time.
final class QA16HistoryIntegrityTests: XCTestCase {

    private func record(finalText: String, outcome: String?) -> DictationRecord {
        var record = DictationRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            rawText: finalText, finalText: finalText,
            modeName: "Raw Transcription", durationSeconds: 18,
            localeIdentifier: "en", usedAI: false)
        record.outcome = outcome
        return record
    }

    // MARK: M1 empty text is not insertable

    func testInsertableTextRejectsEmptyAndWhitespace() {
        XCTAssertFalse(DictationController.hasInsertableText(""))
        XCTAssertFalse(DictationController.hasInsertableText("   "))
        XCTAssertFalse(DictationController.hasInsertableText("\n\t "))
        XCTAssertTrue(DictationController.hasInsertableText("hello"))
        XCTAssertTrue(DictationController.hasInsertableText(" hello "))
    }

    func testEmptyCancelledInsertNeverStamps() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let cancelled = record(finalText: "", outcome: "cancelled")
        for delivery in [TextInserter.DeliveryOutcome.inserted, .copied, .copiedNeedsAccessibility, .copiedNoPasteTarget] {
            XCTAssertNil(DictationController.reinsertStampedRecord(
                cancelled, delivery: delivery, method: .paste, now: now),
                "empty cancelled Insert must stamp nothing, for every delivery")
        }
        XCTAssertFalse(cancelled.isDelivered,
                       "an untouched cancelled record stays out of delivered populations")
        XCTAssertTrue(DictationRow.showsCancelledBadge(outcome: cancelled.outcome))
    }

    func testEmptyDeliveredInsertNeverStamps() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let empty = record(finalText: "", outcome: "copied to clipboard")
        XCTAssertNil(DictationController.reinsertStampedRecord(
            empty, delivery: .copied, method: .paste, now: now),
            "empty text delivered nothing; stamping it invents a delivery")
    }

    // MARK: M1 cancelled outcome is a session fact (option a)

    func testCancelledWithTextInsertDeliversWithoutStamping() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let cancelled = record(finalText: "recovered words", outcome: "cancelled")
        XCTAssertNil(DictationController.reinsertStampedRecord(
            cancelled, delivery: .inserted, method: .paste, now: now),
            "the text may deliver, but the cancelled session fact must not rewrite")
        XCTAssertNil(DictationController.reinsertStampedRecord(
            cancelled, delivery: .copiedNeedsAccessibility, method: .paste, now: now))
    }

    func testCancelledInsertKeepsStatsAndExportPopulation() {
        // Mirror the #122 delivered-only populations (Today Stats, bulk
        // Export): apply a stamp only when the policy returns one.
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let cancelled = record(finalText: "", outcome: "cancelled")
        let delivered = record(finalText: "probe sentence.", outcome: "pasted")
        var records = [cancelled, delivered]
        if let stamped = DictationController.reinsertStampedRecord(
            cancelled, delivery: .copied, method: .paste, now: now) {
            records[0] = stamped
        }
        XCTAssertEqual(records.filter(\.isDelivered).map(\.id), [delivered.id],
                       "one delivered dictation before and after the cancelled Insert")
        XCTAssertEqual(records[0].outcome, "cancelled")
        XCTAssertNil(records[0].deliveredAt)
    }

    // MARK: M1 delivered records still stamp honestly (#107 intact)

    func testDeliveredRecordInsertStillStamps() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let copied = record(finalText: "probe sentence.", outcome: "copied to clipboard")
        let landed = DictationController.reinsertStampedRecord(
            copied, delivery: .inserted, method: .paste, now: now)
        XCTAssertEqual(landed?.outcome, "pasted",
                       "a paste that lands stops underclaiming as copied (#107)")
        XCTAssertEqual(landed?.deliveredAt, now)
        let recopied = DictationController.reinsertStampedRecord(
            copied, delivery: .copied, method: .paste, now: now)
        XCTAssertEqual(recopied?.outcome, "copied to clipboard")
        XCTAssertEqual(recopied?.deliveredAt, now)
    }

    func testLegacyNilOutcomeRecordStamps() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let legacy = record(finalText: "old words", outcome: nil)
        let stamped = DictationController.reinsertStampedRecord(
            legacy, delivery: .inserted, method: .paste, now: now)
        XCTAssertEqual(stamped?.outcome, "pasted",
                       "nil outcome counts as delivered (pre-outcome rows) and re-stamps")
    }

    // MARK: L1 cancelled duration freezes at cancel time

    func testCancelledDurationFreezesAtCancelNotAtSave() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let cancelTime = start.addingTimeInterval(176)   // about 2:56 panel time
        let saveTime = start.addingTimeInterval(295)     // 4:55 after the stuck drain
        let frozen = DictationController.cancelledRecordDuration(
            start: start, paused: 0, endedAt: cancelTime)
        XCTAssertEqual(frozen, 176, accuracy: 0.001)
        XCTAssertLessThan(frozen, DictationController.cancelledRecordDuration(
            start: start, paused: 0, endedAt: saveTime),
            "the value must come from the cancel instant, not the save instant")
        XCTAssertEqual(DictationController.cancelledRecordDuration(
            start: start, paused: 30, endedAt: cancelTime), 146, accuracy: 0.001)
        XCTAssertEqual(DictationController.cancelledRecordDuration(
            start: start, paused: 999, endedAt: cancelTime), 0,
            "paused time beyond the session never goes negative")
    }

    // MARK: Source pins (every stamp site uses the one policy)

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testStampSitesRouteThroughReinsertPolicy() throws {
        XCTAssertTrue(try source("Habla/UI/DictationRow.swift").contains("reinsertStampedRecord"),
                      "row Insert must stamp only through the cancelled/empty policy")
        XCTAssertTrue(try source("Habla/App/AppDelegate.swift").contains("reinsertStampedRecord"),
                      "palette paste must stamp only through the same policy")
    }

    func testCancelDrainNoLongerComputesDurationAtSave() throws {
        let controller = try source("Habla/Dictation/DictationController.swift")
        XCTAssertFalse(controller.contains("durationSeconds: max(0, Date().timeIntervalSince(start) - paused)"),
                       "the drain record must not run its clock to save completion (QA16 L1)")
        XCTAssertTrue(controller.contains("cancelledRecordDuration(start:"),
                      "the drain duration freezes through the cancel-time helper")
    }
}

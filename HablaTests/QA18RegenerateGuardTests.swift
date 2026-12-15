import XCTest
import AppKit
@testable import Habla

/// QA round 18 Regenerate and benign-flash regressions.
///
/// - M1: Regenerate on an empty or whitespace record clobbered the
///   clipboard with empty text. `performRegenerate` ran cleanup on
///   the empty source, stored the empty result as `finalText`, and
///   wrote it to the clipboard. A sentinel on the clipboard became
///   empty. Semantics: an empty source regenerates nothing. No
///   cleanup runs. `finalText` stays. The clipboard stays. The
///   status flash says `Nothing to regenerate`. The Regenerate
///   buttons stay enabled, as with Insert last in QA17. The tap
///   gives the honest flash instead of a silent grey button.
///   A cancelled record with text still regenerates its words.
///   Regenerate never stamps a delivery outcome. The outcome and
///   the delivery stamp stay as they are. Cancelled stays
///   cancelled (QA16).
///
/// - L2: Benign guard flashes showed as errors. The idle path of
///   `flashStatus` called `setError`. The shell and the popover
///   showed orange `Needs attention` for `Nothing to copy` and
///   `Nothing to insert`. Semantics: benign guards flash as info.
///   The phase stays Ready. The message shows in the idle context
///   line and clears after a beat. Real errors keep `setError`.
final class QA18RegenerateGuardTests: XCTestCase {

    private func record(rawText: String, finalText: String, outcome: String?,
                        deliveredAt: Date? = nil) -> DictationRecord {
        var record = DictationRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            rawText: rawText, finalText: finalText,
            modeName: "Raw Transcription", durationSeconds: 18,
            localeIdentifier: "en", usedAI: false)
        record.outcome = outcome
        record.deliveredAt = deliveredAt
        return record
    }

    // MARK: M1 shared regeneratable-text policy

    func testRegeneratableTextRejectsEmptyAndWhitespace() {
        XCTAssertFalse(DictationController.hasRegeneratableText(""))
        XCTAssertFalse(DictationController.hasRegeneratableText("   "))
        XCTAssertFalse(DictationController.hasRegeneratableText("\n\t "))
        XCTAssertTrue(DictationController.hasRegeneratableText("hello"))
        XCTAssertTrue(DictationController.hasRegeneratableText(" hello "))
    }

    // MARK: M1 empty regenerate leaves the clipboard untouched (sentinel seam)

    func testEmptyRegenerateLeavesClipboardUntouched() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("SENTINEL-QA18", forType: .string)
            XCTAssertFalse(DictationController.writeRegeneratedToClipboard(
                sourceRawText: "", cleanedText: "",
                setClipboard: { TextInserter.setClipboard($0) }),
                "an empty source regenerates nothing and writes nothing")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL-QA18",
                           "the sentinel survives Regenerate on an empty record (QA18 M1)")
        }
    }

    func testWhitespaceRegenerateLeavesClipboardUntouched() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("SENTINEL-QA18", forType: .string)
            XCTAssertFalse(DictationController.writeRegeneratedToClipboard(
                sourceRawText: "  \n\t ", cleanedText: "  \n\t ",
                setClipboard: { TextInserter.setClipboard($0) }),
                "whitespace-only source text carries no words to regenerate")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL-QA18")
            XCTAssertFalse(DictationController.writeRegeneratedToClipboard(
                sourceRawText: "real words here", cleanedText: "   ",
                setClipboard: { TextInserter.setClipboard($0) }),
                "a cleanup result with no words must not clobber the clipboard either")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL-QA18")
        }
    }

    // MARK: M1 delivered and cancelled-with-text regenerate still write

    func testDeliveredRegenerateStillWritesClipboard() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            XCTAssertTrue(DictationController.writeRegeneratedToClipboard(
                sourceRawText: "Delivered probe sentence QA18.",
                cleanedText: "Delivered probe sentence QA18.",
                setClipboard: { TextInserter.setClipboard($0) }))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string),
                           "Delivered probe sentence QA18.")
        }
    }

    func testCancelledWithTextRegenerateStillWritesWords() {
        let saved = NSPasteboard.general.string(forType: .string)
        defer { MainActor.assumeIsolated { TextInserter.setClipboard(saved ?? "restored") } }
        MainActor.assumeIsolated {
            XCTAssertTrue(DictationController.writeRegeneratedToClipboard(
                sourceRawText: "recovered words QA18.",
                cleanedText: "recovered words QA18.",
                setClipboard: { TextInserter.setClipboard($0) }),
                "cancelled describes the session, not the words")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "recovered words QA18.")
        }
    }

    // MARK: M1 Regenerate never stamps a delivery outcome

    func testCancelledRegenerateNeverStamps() {
        let cancelled = record(rawText: "recovered words QA18.",
                               finalText: "recovered words QA18.", outcome: "cancelled")
        let regenerated = DictationController.regeneratedRecord(
            cancelled, finalText: "Recovered words QA18.", usedAI: true)
        XCTAssertEqual(regenerated.finalText, "Recovered words QA18.")
        XCTAssertEqual(regenerated.outcome, "cancelled",
                       "Regenerate must not reclassify a cancelled record (QA16, QA18 M1)")
        XCTAssertNil(regenerated.deliveredAt)
        XCTAssertFalse(regenerated.isDelivered)
    }

    func testDeliveredRegenerateKeepsOutcomeAndStamp() {
        let stamp = Date(timeIntervalSince1970: 1_700_000_600)
        let delivered = record(rawText: "Delivered probe sentence QA18.",
                               finalText: "Delivered probe sentence QA18.",
                               outcome: "pasted", deliveredAt: stamp)
        let regenerated = DictationController.regeneratedRecord(
            delivered, finalText: "Delivered probe sentence QA18.", usedAI: true)
        XCTAssertEqual(regenerated.outcome, "pasted",
                       "Regenerate stamps nothing for delivered records either")
        XCTAssertEqual(regenerated.deliveredAt, stamp)
    }

    // MARK: L2 info flash leaves the phase Ready (mapping seam)

    @MainActor
    func testIdlePhaseMapsToReadyNotNeedsAttention() {
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false), .idle)
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false).word, "Ready",
                       "a benign info flash keeps Ready; only .error reads Needs attention")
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

    func testPerformRegenerateGuardsBeforeCleanup() throws {
        let controller = try source("Habla/Dictation/DictationController.swift")
        let body = try slice(controller, from: "private func performRegenerate",
                             to: "func regenerateLast() {")
        let guardIndex = try XCTUnwrap(body.range(of: "hasRegeneratableText(record.rawText)")?.lowerBound,
                                       "performRegenerate must guard the empty source (QA18 M1)")
        let cleanupIndex = try XCTUnwrap(body.range(of: "runCleanup(punctuated")?.lowerBound)
        XCTAssertLessThan(guardIndex, cleanupIndex,
                          "the guard must run before cleanup, so no cleanup runs on empty text")
        XCTAssertTrue(body.contains("flashInfoStatus(String(localized: \"Nothing to regenerate\"))"),
                      "the empty case must say so with an info flash, not fail silently")
        XCTAssertTrue(body.contains("regeneratedRecord("),
                      "the updated record must come from the no-stamp helper")
        XCTAssertTrue(body.contains("writeRegeneratedToClipboard("),
                      "the clipboard write must go through the sentinel seam")
    }

    func testInfoFlashNeverRoutesThroughSetError() throws {
        let controller = try source("Habla/Dictation/DictationController.swift")
        let body = try slice(controller, from: "func flashInfoStatus",
                             to: "private var statusFlashTask")
        XCTAssertFalse(body.contains("setError"),
                       "an info flash must never enter the error phase (QA18 L2)")
        XCTAssertTrue(body.contains("statusDetail = message"),
                      "an info flash shows as the transient status detail")
        XCTAssertTrue(controller.contains("announce(String(localized: \"Couldn't regenerate."),
                      "real Regenerate failures keep their announce path")
    }

    func testBenignGuardsUseInfoFlash() throws {
        XCTAssertTrue(try source("Habla/UI/MenuBarView.swift")
            .contains("flashInfoStatus(String(localized: \"Nothing to copy\"))"),
            "popover Recent Copy on empty must flash info, not an error (QA18 L2)")
        XCTAssertTrue(try source("Habla/UI/UtilityView.swift")
            .contains("flashInfoStatus(String(localized: \"Nothing to copy\"))"),
            "Utility Copy on whitespace must flash info, not an error (QA18 L2)")
        XCTAssertTrue(try source("Habla/App/AppDelegate.swift")
            .contains("flashInfoStatus(String(localized: \"Nothing to insert\"))"),
            "Insert last on empty must flash info, not an error (QA18 L2)")
    }

    func testIdleHeadersShowInfoDetail() throws {
        let shell = try source("Habla/UI/ShellBars.swift")
        let shellContext = try slice(shell, from: "private var contextText",
                                     to: "private var micName")
        let detailIndex = try XCTUnwrap(shellContext.range(of: "statusDetail")?.lowerBound)
        let freshIndex = try XCTUnwrap(shellContext.range(of: "freshRecord")?.lowerBound)
        XCTAssertLessThan(detailIndex, freshIndex,
                          "the idle shell header must show the info detail before the mode line (QA18 L2)")

        let popover = try source("Habla/UI/MenuBarView.swift")
        let popoverContext = try slice(popover, from: "private var contextText",
                                       to: "// MARK: Mode + microphone selectors")
        let idleIndex = try XCTUnwrap(popoverContext.range(of: "case .idle")?.lowerBound)
        let tail = popoverContext[idleIndex...]
        XCTAssertTrue(tail.hasPrefix("case .idle:") && tail.prefix(320).contains("statusDetail"),
                      "the idle popover header must show the info detail (QA18 L2)")
    }

    func testPopoverRegenerateHelpNamesEmptyCase() throws {
        let popover = try source("Habla/UI/MenuBarView.swift")
        XCTAssertTrue(popover.contains("Nothing to regenerate"),
                      "the popover Regenerate help must name the empty case (QA18 M1)")
        XCTAssertTrue(popover.contains(".disabled(!hasLast || busy)"),
                      "Regenerate stays enabled with a last record, so the tap can flash (QA18 M1)")
    }
}

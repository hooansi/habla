import XCTest
@testable import Habla

/// Pin the status-bar ending line to the outcome strings the controller
/// writes, and to the delivery instant, not the session start.
final class ShellEndingTests: XCTestCase {

    private func record(outcome: String?, age: TimeInterval = 60,
                        duration: Double = 55, process: Double? = 4,
                        app: String? = "Slack") -> DictationRecord {
        DictationRecord(date: Date(timeIntervalSinceReferenceDate: 1_000_000),
                        rawText: "raw", finalText: "final", modeName: "Auto",
                        durationSeconds: duration, appName: app,
                        localeIdentifier: "en", usedAI: false,
                        outcome: outcome, processSeconds: process)
    }

    /// Delivery instant = start + duration + process = reference + 59 s.
    private var justAfter: Date { Date(timeIntervalSinceReferenceDate: 1_000_000 + 59 + 2) }
    private var longAfter: Date { Date(timeIntervalSinceReferenceDate: 1_000_000 + 59 + 30) }

    func testCopiedOutcomes() {
        for outcome in ["copied to clipboard",
                        "failed: no paste target, copied instead"] {
            XCTAssertEqual(ShellStatusBar.endingText(for: record(outcome: outcome), at: justAfter),
                           "Copied, paste anywhere", outcome)
        }
        // A missing Accessibility grant must be named as the cause.
        XCTAssertEqual(ShellStatusBar.endingText(for: record(outcome: "failed: needs Accessibility, copied instead"), at: justAfter),
                       "Copied, needs Accessibility to paste")
    }

    func testInsertedOutcomes() {
        for outcome in ["pasted", "typed", "live-typed"] {
            XCTAssertEqual(ShellStatusBar.endingText(for: record(outcome: outcome), at: justAfter),
                           "Pasted into Slack", outcome)
        }
        XCTAssertEqual(ShellStatusBar.endingText(for: record(outcome: "pasted", app: nil), at: justAfter),
                       "Pasted")
    }

    func testFreshnessWindow() {
        // Long session, delivered 2 s ago: shows. Delivered 30 s ago: gone.
        XCTAssertNotNil(ShellStatusBar.endingText(for: record(outcome: "pasted"), at: justAfter))
        XCTAssertNil(ShellStatusBar.endingText(for: record(outcome: "pasted"), at: longAfter))
        // Before delivery (clock skew): never shows.
        let before = Date(timeIntervalSinceReferenceDate: 1_000_000 + 10)
        XCTAssertNil(ShellStatusBar.endingText(for: record(outcome: "pasted"), at: before))
    }

    func testStampedDeliveryBeatsComputed() {
        // A long pause pushes the computed instant far into the past.
        // The stamped instant still shows the line.
        var stamped = record(outcome: "pasted")
        stamped.deliveredAt = Date(timeIntervalSinceReferenceDate: 1_000_000 + 59 + 25)
        let at = Date(timeIntervalSinceReferenceDate: 1_000_000 + 59 + 27)
        XCTAssertEqual(ShellStatusBar.endingText(for: stamped, at: at), "Pasted into Slack")
        XCTAssertNil(ShellStatusBar.endingText(for: record(outcome: "pasted"), at: at))
    }

    func testOtherOutcomesStaySilent() {
        for outcome in ["cancelled", "reviewed", "quick-edit", "failed", "recovered"] {
            XCTAssertNil(ShellStatusBar.endingText(for: record(outcome: outcome), at: justAfter), outcome)
        }
        XCTAssertNil(ShellStatusBar.endingText(for: record(outcome: nil), at: justAfter))
    }
}

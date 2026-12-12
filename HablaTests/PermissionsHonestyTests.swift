import XCTest
import AVFoundation
@testable import Habla

/// Permission honesty (QA bug group): a denied state must name the cause
/// and offer a working path. Copied endings must name why they were
/// copied. The final onboarding page must not claim success while a
/// required grant is missing.
@MainActor
final class PermissionsHonestyTests: XCTestCase {

    private func record(outcome: String?) -> DictationRecord {
        DictationRecord(date: Date(timeIntervalSinceReferenceDate: 1_000_000),
                        rawText: "raw", finalText: "final", modeName: "Auto",
                        durationSeconds: 55, appName: "TextEdit",
                        localeIdentifier: "en", usedAI: false,
                        outcome: outcome, processSeconds: 4)
    }

    /// Delivery instant = reference + 59 s; two seconds after it.
    private var justAfter: Date { Date(timeIntervalSinceReferenceDate: 1_000_000 + 59 + 2) }

    // Bug 3: the header banner must name the real cause of a copied ending.
    func testCopiedHeaderNamesAccessibilityCause() {
        XCTAssertEqual(
            ShellStatusBar.copiedHeaderText(for: record(outcome: "failed: needs Accessibility, copied instead")),
            "Needs Accessibility to paste")
    }

    func testCopiedHeaderNamesNoPasteTarget() {
        XCTAssertEqual(
            ShellStatusBar.copiedHeaderText(for: record(outcome: "failed: no paste target, copied instead")),
            "Insert wasn't available in that app")
    }

    func testCopiedHeaderDeliberateCopyIsNotAFailure() {
        XCTAssertEqual(
            ShellStatusBar.copiedHeaderText(for: record(outcome: "copied to clipboard")),
            "Copied to clipboard")
    }

    func testCopiedBodyNamesAccessibilityCause() {
        XCTAssertEqual(
            ShellStatusBar.copiedBodyText(for: record(outcome: "failed: needs Accessibility, copied instead")),
            "Habla needs Accessibility to paste into other apps, so the text is on your clipboard instead. Nothing was lost.")
    }

    func testCopiedBodyNamesNoPasteTarget() {
        XCTAssertEqual(
            ShellStatusBar.copiedBodyText(for: record(outcome: "failed: no paste target, copied instead")),
            "That app didn't accept a direct insert, so the text is on your clipboard instead. Nothing was lost.")
    }

    func testCopiedBodyDeliberateCopy() {
        XCTAssertEqual(
            ShellStatusBar.copiedBodyText(for: record(outcome: "copied to clipboard")),
            "The text is on your clipboard. Paste it anywhere.")
    }

    func testEndingTextNamesAccessibilityCause() {
        XCTAssertEqual(
            ShellStatusBar.endingText(for: record(outcome: "failed: needs Accessibility, copied instead"), at: justAfter),
            "Copied, needs Accessibility to paste")
    }

    // Bug 2: the final onboarding page claims success only when both grants hold.
    func testReadyHeadingClaimsSuccessOnlyWhenGranted() {
        XCTAssertEqual(WelcomeView.readyHeading(microphoneGranted: true, accessibilityGranted: true),
                       "You're all set")
        XCTAssertNotEqual(WelcomeView.readyHeading(microphoneGranted: false, accessibilityGranted: true),
                          "You're all set")
        XCTAssertNotEqual(WelcomeView.readyHeading(microphoneGranted: true, accessibilityGranted: false),
                          "You're all set")
        XCTAssertNotEqual(WelcomeView.readyHeading(microphoneGranted: false, accessibilityGranted: false),
                          "You're all set")
    }

    func testReadyMissingListsEachMissingPermission() {
        XCTAssertEqual(WelcomeView.readyMissing(microphoneGranted: false, accessibilityGranted: false),
                       ["microphone", "accessibility"])
        XCTAssertEqual(WelcomeView.readyMissing(microphoneGranted: true, accessibilityGranted: false),
                       ["accessibility"])
        XCTAssertEqual(WelcomeView.readyMissing(microphoneGranted: false, accessibilityGranted: true),
                       ["microphone"])
        XCTAssertEqual(WelcomeView.readyMissing(microphoneGranted: true, accessibilityGranted: true), [])
    }

    // Bug 1: only a hard denial blocks the prompt path. A not-yet-asked
    // status can still prompt; an authorized status needs nothing.
    func testMicrophoneBlockedStatuses() {
        XCTAssertTrue(PermissionsManager.microphoneBlocked(.denied))
        XCTAssertTrue(PermissionsManager.microphoneBlocked(.restricted))
        XCTAssertFalse(PermissionsManager.microphoneBlocked(.notDetermined))
        XCTAssertFalse(PermissionsManager.microphoneBlocked(.authorized))
    }

    // Bug 4: History Insert without Accessibility must copy, not paste
    // into the void. A clipboard-only method needs no Accessibility.
    func testHistoryInsertPlanWithoutAccessibilityCopies() {
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: false, method: .paste),
                       .copyNeedsAccessibility)
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: false, method: .type),
                       .copyNeedsAccessibility)
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: false, method: .clipboardOnly),
                       .paste)
        XCTAssertEqual(DictationRow.insertPlan(accessibilityTrusted: true, method: .paste),
                       .paste)
    }
}

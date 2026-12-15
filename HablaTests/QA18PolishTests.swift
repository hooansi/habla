import XCTest
@testable import Habla

/// QA18 polish pins.
/// L1: the main-window status strip must show the full status text.
/// A long status and every error drop below the status word.
/// Short lines stay inline. The default layout does not change.
/// L3: onboarding completion must survive a fast kill.
/// The settings blob write is async. A marker file is synchronous.
/// Load merges the blob and the marker with OR.
/// L4: marketing staging alone must not complete onboarding.
/// Only a finish during staging keeps completion.
@MainActor
final class QA18PolishTests: XCTestCase {

    // MARK: L1 shell strip derivation

    func testShellContextDropsForNoModelError() {
        let text = "No speech model is installed. Download one on the AI Models page."
        XCTAssertTrue(ShellStatusBar.contextOnOwnLine(live: .error(text), contextText: text))
    }

    func testShellContextDropsForAnyError() {
        XCTAssertTrue(ShellStatusBar.contextOnOwnLine(live: .error("Mic denied."), contextText: "Mic denied."))
    }

    func testShellContextDropsForLongDetail() {
        let text = "Cleaning up a long dictation, hold on please wait now ok"
        XCTAssertGreaterThan(text.count, 40)
        XCTAssertTrue(ShellStatusBar.contextOnOwnLine(live: .busy("Cleaning up"), contextText: text))
    }

    func testShellContextStaysInlineWhenIdle() {
        XCTAssertFalse(ShellStatusBar.contextOnOwnLine(live: .idle, contextText: "Auto mode · Apple Virtual Sound Device"))
    }

    func testShellContextStaysInlineWhenShort() {
        XCTAssertFalse(ShellStatusBar.contextOnOwnLine(live: .busy("Transcribing"), contextText: "Loading the speech model…"))
        XCTAssertFalse(ShellStatusBar.contextOnOwnLine(live: .listening, contextText: "Auto · speak now"))
        XCTAssertFalse(ShellStatusBar.contextOnOwnLine(live: .paused, contextText: "Auto · paused"))
    }

    func testShellContextLengthBoundary() {
        let at40 = String(repeating: "a", count: 40)
        let at41 = String(repeating: "a", count: 41)
        XCTAssertFalse(ShellStatusBar.contextOnOwnLine(live: .idle, contextText: at40))
        XCTAssertTrue(ShellStatusBar.contextOnOwnLine(live: .idle, contextText: at41))
    }

    // MARK: L1 source pins

    private enum Source {
        static let shellBars = read("Habla/UI/ShellBars.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    func testShellStripUsesOwnLineDerivation() {
        XCTAssertEqual(Source.count("Self.contextOnOwnLine(live: live, contextText: context)",
                                    in: Source.shellBars), 1,
                       "the shell strip must derive its layout in one place")
        XCTAssertEqual(Source.count(".lineLimit(3)", in: Source.shellBars), 1,
                       "the dropped status line must wrap, not truncate on one line")
        XCTAssertEqual(Source.count(".frame(height: 44)", in: Source.shellBars), 0,
                       "the shell bar must grow for the second line, not clip it")
    }

    // MARK: L3 marker merge

    func testMarkerMergePrecedence() {
        XCTAssertFalse(AppSettings.mergedOnboardingCompletion(blobCompleted: false, markerPresent: false))
        XCTAssertTrue(AppSettings.mergedOnboardingCompletion(blobCompleted: true, markerPresent: false))
        XCTAssertTrue(AppSettings.mergedOnboardingCompletion(blobCompleted: false, markerPresent: true))
        XCTAssertTrue(AppSettings.mergedOnboardingCompletion(blobCompleted: true, markerPresent: true))
    }

    private func makeSuite(_ name: String) -> UserDefaults {
        let suite = "com.whoansi.habla.qa18-\(name)-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func tempMarkerURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("habla-qa18-\(UUID().uuidString).marker")
    }

    func testMarkerWritesSynchronouslyOnCompletion() {
        let marker = tempMarkerURL()
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
        let defaults = makeSuite("markerwrite")
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        settings.hasCompletedOnboarding = true
        // The marker must exist at once, before any flush. A fast
        // kill after this point must not replay setup.
        XCTAssertTrue(AppSettings.onboardingMarkerPresent(at: marker))
    }

    func testMarkerAloneCompletesOnLoadWhenBlobIsLost() {
        let marker = tempMarkerURL()
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
        AppSettings.writeOnboardingMarker(at: marker)
        // A fresh suite stands in for a lost blob. The marker must
        // still complete onboarding on load.
        let defaults = makeSuite("markerload")
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
    }

    func testNoMarkerAndNoBlobStaysIncomplete() {
        let marker = tempMarkerURL()
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
        let defaults = makeSuite("markernone")
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.hasCompletedOnboarding)
    }

    func testClearingCompletionClearsMarker() {
        let marker = tempMarkerURL()
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
        let defaults = makeSuite("markerclear")
        let settings = AppSettings(defaults: defaults)
        settings.hasCompletedOnboarding = true
        XCTAssertTrue(AppSettings.onboardingMarkerPresent(at: marker))
        settings.hasCompletedOnboarding = false
        XCTAssertFalse(AppSettings.onboardingMarkerPresent(at: marker))
    }

    // MARK: L4 staging restore table

    func testMarketingRestoredCompletionTable() {
        XCTAssertFalse(AppSettings.marketingRestoredCompletion(preStageCompleted: false, finishedWhileStaged: false))
        XCTAssertTrue(AppSettings.marketingRestoredCompletion(preStageCompleted: false, finishedWhileStaged: true))
        XCTAssertTrue(AppSettings.marketingRestoredCompletion(preStageCompleted: true, finishedWhileStaged: false))
        XCTAssertTrue(AppSettings.marketingRestoredCompletion(preStageCompleted: true, finishedWhileStaged: true))
    }

#if DEBUG
    func testMarketingStagingAloneDoesNotCompleteOnboarding() {
        let defaults = makeSuite("stagealone")
        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        XCTAssertFalse(settings.hasCompletedOnboarding)
        settings.stageMarketingLook(true)
        // No finish runs here. Staging alone must not complete.
        settings.stageMarketingLook(false)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.hasCompletedOnboarding)
    }

    func testMarketingStagingAloneKeepsWhatsNewUnseen() {
        let defaults = makeSuite("stagealonewhatsnew")
        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        settings.stageMarketingLook(true)
        settings.stageMarketingLook(false)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertNil(reloaded.lastSeenWhatsNewVersion)
    }
#endif
}

import XCTest
@testable import Habla

/// QA19 B1: setup replays after finish plus a fast kill, even
/// though the marker file and the settings blob both say complete
/// at load. Root cause, proven in the lane with gate diag lines:
/// the system presents the welcome Window scene at launch on its
/// own, the main window never appears, and the ContentView launch
/// gate never runs. The loaded merge was always correct. Fix: the
/// welcome root gates its own appearance, and a finish during
/// marketing staging writes the marker at once, so a kill cannot
/// lose completion the suspended blob never persisted.
@MainActor
final class QA19OnboardingGateTests: XCTestCase {

    private func makeSuite(_ name: String) -> UserDefaults {
        let suite = "com.whoansi.habla.qa19-\(name)-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func tempMarkerURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("habla-qa19-\(UUID().uuidString).marker")
    }

    private func useMarker(_ marker: URL) {
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
    }

    // Kill state: the blob write is lost, the marker survives.
    // Load merges to complete, the launch gate keeps the main
    // window, and a launch-time welcome appearance auto-closes.
    func testKillStateMarkerOnlyGatesHome() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(at: marker)

        let reloaded = AppSettings(defaults: makeSuite("markeronly"))
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertFalse(ContentView.shouldPresentWelcomeOnLaunch(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding))
        XCTAssertTrue(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding,
            intentionallyOpened: false))
    }

    // Kill state: the marker is lost, the blob survives.
    func testKillStateBlobOnlyGatesHome() {
        let marker = tempMarkerURL()
        useMarker(marker)
        let defaults = makeSuite("blobonly")
        let settings = AppSettings(defaults: defaults)
        settings.hasCompletedOnboarding = true
        try? FileManager.default.removeItem(at: marker)
        XCTAssertFalse(AppSettings.onboardingMarkerPresent(at: marker))

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertFalse(ContentView.shouldPresentWelcomeOnLaunch(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding))
    }

    // Neither record completed setup. The gate opens setup and a
    // welcome appearance stays.
    func testKillStateNeitherGatesSetup() {
        useMarker(tempMarkerURL())
        let reloaded = AppSettings(defaults: makeSuite("neither"))
        XCTAssertFalse(reloaded.hasCompletedOnboarding)
        XCTAssertTrue(ContentView.shouldPresentWelcomeOnLaunch(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding))
        XCTAssertFalse(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding,
            intentionallyOpened: false))
    }

    // Marker-only load must land on Home every time, never on a
    // timing outcome.
    func testMarkerOnlyRepeatedLoadsAreDeterministicHome() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(at: marker)
        for iteration in 0..<5 {
            let reloaded = AppSettings(defaults: makeSuite("repeat\(iteration)"))
            XCTAssertTrue(reloaded.hasCompletedOnboarding, "iteration \(iteration)")
            XCTAssertFalse(ContentView.shouldPresentWelcomeOnLaunch(
                hasCompletedOnboarding: reloaded.hasCompletedOnboarding),
                "iteration \(iteration)")
        }
    }

    // The gate diag inputs are the load verdicts, recorded before
    // any launch-time write can run.
    func testLoadGateInputsAreRecorded() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(at: marker)
        let reloaded = AppSettings(defaults: makeSuite("inputs"))
        XCTAssertFalse(reloaded.onboardingLoadBlobCompleted)
        XCTAssertTrue(reloaded.onboardingLoadMarkerPresent)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
    }

    // Welcome-root decision table: completed setup closes a
    // launch-time appearance; a deliberate replay stays; an
    // incomplete install stays in setup.
    func testWelcomeRootAutoCloseTable() {
        XCTAssertTrue(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: true, intentionallyOpened: false))
        XCTAssertFalse(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: true, intentionallyOpened: true))
        XCTAssertFalse(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: false, intentionallyOpened: false))
        XCTAssertFalse(WelcomeWindowRoot.shouldAutoCloseOnAppear(
            hasCompletedOnboarding: false, intentionallyOpened: true))
    }

#if DEBUG
    // Staging plus finish plus kill: writes stay suspended, so
    // the blob never persists. The marker must land at finish
    // time, while still staged, and carry the next load to Home.
    func testStagingFinishWritesMarkerWhileSuspended() {
        let marker = tempMarkerURL()
        useMarker(marker)
        let defaults = makeSuite("stagefinish")
        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        settings.stageMarketingLook(true)
        XCTAssertTrue(AppSettings.writesSuspended)
        XCTAssertFalse(AppSettings.onboardingMarkerPresent(at: marker),
                       "staging alone writes no marker")

        settings.hasCompletedOnboarding = true
        XCTAssertTrue(AppSettings.writesSuspended)
        XCTAssertTrue(AppSettings.onboardingMarkerPresent(at: marker),
                      "a finish while staged writes the marker at once")

        // The kill state: blob never written, marker present.
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertFalse(ContentView.shouldPresentWelcomeOnLaunch(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding))
    }

    // Staging alone, then removed: no marker, no completion.
    func testStagingAloneWritesNoMarker() {
        let marker = tempMarkerURL()
        useMarker(marker)
        let defaults = makeSuite("stagealone")
        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        settings.stageMarketingLook(true)
        settings.stageMarketingLook(false)
        XCTAssertFalse(AppSettings.onboardingMarkerPresent(at: marker))

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.hasCompletedOnboarding)
        XCTAssertTrue(ContentView.shouldPresentWelcomeOnLaunch(
            hasCompletedOnboarding: reloaded.hasCompletedOnboarding))
    }
#endif
}

import XCTest
@testable import Habla

/// QA round 9: Setup appears on every bare launch after Skip.
/// Root cause: marketing staging suspends settings writes, so
/// finish() never persists completion. The staging restore then
/// writes the unstaged false value back. Completion is one-way:
/// a restore must never undo it. See restoreDefaults for the
/// same rule.
@MainActor
final class QA9OnboardingGateTests: XCTestCase {

    private func makeDefaults(suite: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // Gate decision: a genuine first run opens Welcome. Persisted
    // completion does not. The debug hook opens Welcome on demand
    // either way; only an explicit close object stops it.
    func testLaunchGateHonorsPersistedCompletion() {
        XCTAssertTrue(ContentView.shouldPresentWelcomeOnLaunch(hasCompletedOnboarding: false))
        XCTAssertFalse(ContentView.shouldPresentWelcomeOnLaunch(hasCompletedOnboarding: true))
    }

    func testWelcomeHookOpensWindowRegardlessOfCompletion() {
        XCTAssertTrue(ContentView.welcomeHookOpensWindow(object: "on"))
        XCTAssertTrue(ContentView.welcomeHookOpensWindow(object: nil))
        XCTAssertFalse(ContentView.welcomeHookOpensWindow(object: "close"))
    }

    func testPersistedCompletionSurvivesReload() {
        let suite = "com.whoansi.habla.qa9-gate-persist-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        settings.hasCompletedOnboarding = true

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
    }

#if DEBUG
    // The QA9 loop: stage the marketing look, finish setup while
    // staged (writes suspended), then remove the staging. The
    // restore must keep completion and the version stamp that
    // finish() writes. Before the fix this reloads as false.
    func testMarketingStagingDoesNotUndoCompletedOnboarding() {
        let suite = "com.whoansi.habla.qa9-gate-staging-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        XCTAssertFalse(settings.hasCompletedOnboarding)
        settings.stageMarketingLook(true)

        // What finish() does, while writes stay suspended.
        settings.hasCompletedOnboarding = true
        settings.lastSeenWhatsNewVersion = Changelog.whatsNewKey

        settings.stageMarketingLook(false)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }

    // An existing user keeps the old version stamp. Staging must
    // not mark the current What's New as seen for them.
    func testMarketingStagingKeepsWhatsNewForExistingUser() {
        let suite = "com.whoansi.habla.qa9-gate-existing-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        settings.hasCompletedOnboarding = true
        settings.lastSeenWhatsNewVersion = "0.0-old"
        settings.stageMarketingLook(true)
        settings.stageMarketingLook(false)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, "0.0-old")
    }
#endif
}

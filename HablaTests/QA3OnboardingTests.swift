import XCTest
@testable import Habla

/// QA round 3 onboarding findings: the permissions step must warn before
/// Continue advances with a grant missing. Setup progress must survive a
/// relaunch. A denied microphone must show honest recheck copy. A fresh
/// mic denial must not yank the user into System Settings.
@MainActor
final class QA3OnboardingTests: XCTestCase {

    // M3: the permissions-step primary button warns when a grant is missing.
    func testPermissionsButtonTitleWarnsWhenGrantMissing() {
        XCTAssertEqual(WelcomeView.permissionsButtonTitle(microphoneGranted: true, accessibilityGranted: true),
                       "Continue")
        XCTAssertEqual(WelcomeView.permissionsButtonTitle(microphoneGranted: false, accessibilityGranted: true),
                       "Continue anyway")
        XCTAssertEqual(WelcomeView.permissionsButtonTitle(microphoneGranted: true, accessibilityGranted: false),
                       "Continue anyway")
        XCTAssertEqual(WelcomeView.permissionsButtonTitle(microphoneGranted: false, accessibilityGranted: false),
                       "Continue anyway")
    }

    func testPermissionsWarningTextNamesEachMissingGrant() {
        XCTAssertNil(WelcomeView.permissionsWarningText(microphoneGranted: true, accessibilityGranted: true))
        XCTAssertEqual(WelcomeView.permissionsWarningText(microphoneGranted: false, accessibilityGranted: true),
                       "Microphone is off. Habla needs it to hear you.")
        XCTAssertEqual(WelcomeView.permissionsWarningText(microphoneGranted: true, accessibilityGranted: false),
                       "Accessibility is off. Habla needs it to paste text.")
        XCTAssertEqual(WelcomeView.permissionsWarningText(microphoneGranted: false, accessibilityGranted: false),
                       "Microphone and Accessibility are off. Habla needs both to work.")
    }

    func testMissingGrantsMatchesReadyMissing() {
        for mic in [false, true] {
            for ax in [false, true] {
                XCTAssertEqual(WelcomeView.missingGrants(microphoneGranted: mic, accessibilityGranted: ax),
                               WelcomeView.readyMissing(microphoneGranted: mic, accessibilityGranted: ax))
            }
        }
    }

    // Low (recheck honesty): macOS applies a mic grant made in System
    // Settings only on the next launch of this process. After a denial,
    // Recheck must say so instead of repeating NOT GRANTED in silence.
    func testMicrophoneRecheckNoteOnlyAfterDenial() {
        XCTAssertEqual(WelcomeView.microphoneRecheckNote(microphoneGranted: false, microphoneDenied: true),
                       "Turned Microphone on in System Settings? Quit Habla and reopen it, then press Recheck permissions.")
        XCTAssertNil(WelcomeView.microphoneRecheckNote(microphoneGranted: false, microphoneDenied: false))
        XCTAssertNil(WelcomeView.microphoneRecheckNote(microphoneGranted: true, microphoneDenied: true))
        XCTAssertNil(WelcomeView.microphoneRecheckNote(microphoneGranted: true, microphoneDenied: false))
    }

    // Low (denial yank): only a tap on the card whose prompt path is
    // already closed may open the pane. A fresh prompt denial must stay
    // in place and show the in-setup guidance strip instead.
    func testMicrophoneGrantOpensSettingsOnlyWhenAlreadyDenied() {
        XCTAssertTrue(WelcomeView.microphoneGrantOpensSettings(microphoneDenied: true))
        XCTAssertFalse(WelcomeView.microphoneGrantOpensSettings(microphoneDenied: false))
    }

    // Low (progress persistence): an unknown saved step restarts setup
    // from the welcome page instead of trapping the user in dead state.
    func testRestoredStepClampsUnknownRawValues() {
        XCTAssertEqual(WelcomeView.restoredStep(rawValue: 0), .welcome)
        XCTAssertEqual(WelcomeView.restoredStep(rawValue: 1), .permissions)
        XCTAssertEqual(WelcomeView.restoredStep(rawValue: 7), .ready)
        XCTAssertEqual(WelcomeView.restoredStep(rawValue: 99), .welcome)
        XCTAssertEqual(WelcomeView.restoredStep(rawValue: -1), .welcome)
    }

    private func makeDefaults(suite: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testOnboardingProgressPersistsAcrossRelaunch() {
        let suite = "com.whoansi.habla.qa3-onboarding-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.onboardingStepRawValue = 3
        settings.onboardingPushToTalk = true
        settings.onboardingUseCustomDictation = true
        settings.onboardingCustomDictation = KeyCombo(keyCode: 36, modifiers: KeyCombo.cmd | KeyCombo.option)
        settings.onboardingEscCancel = false

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.onboardingStepRawValue, 3)
        XCTAssertTrue(reloaded.onboardingPushToTalk)
        XCTAssertTrue(reloaded.onboardingUseCustomDictation)
        XCTAssertEqual(reloaded.onboardingCustomDictation,
                       KeyCombo(keyCode: 36, modifiers: KeyCombo.cmd | KeyCombo.option))
        XCTAssertFalse(reloaded.onboardingEscCancel)
    }

    func testOnboardingProgressDefaultsOnFreshInstall() {
        let suite = "com.whoansi.habla.qa3-onboarding-fresh-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.onboardingStepRawValue, 0)
        XCTAssertFalse(settings.onboardingPushToTalk)
        XCTAssertFalse(settings.onboardingUseCustomDictation)
        XCTAssertNil(settings.onboardingCustomDictation)
        XCTAssertTrue(settings.onboardingEscCancel)
    }

    func testLegacySnapshotWithoutOnboardingKeysLoadsWithDefaults() throws {
        let suite = "com.whoansi.habla.qa3-onboarding-legacy-tests"
        let defaults = makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Write a snapshot with no onboarding-progress keys, as an older
        // version saved it. Other settings must survive the load.
        let settings = AppSettings(defaults: defaults)
        settings.onboardingStepRawValue = 5
        let data = try JSONEncoder().encode(settings.snapshot())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["onboardingStepRawValue", "onboardingPushToTalk",
                    "onboardingUseCustomDictation", "onboardingCustomDictation",
                    "onboardingEscCancel"] {
            object.removeValue(forKey: key)
        }
        // Keys from removed features stay in old files. The load must
        // ignore them, not fail.
        object["userName"] = "Ada"
        object["autoContextMode"] = true
        let legacy = try JSONSerialization.data(withJSONObject: object)
        defaults.set(legacy, forKey: "com.whoansi.habla.settings")

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.onboardingStepRawValue, 0)
        XCTAssertFalse(reloaded.onboardingPushToTalk)
        XCTAssertFalse(reloaded.onboardingUseCustomDictation)
        XCTAssertNil(reloaded.onboardingCustomDictation)
        XCTAssertTrue(reloaded.onboardingEscCancel)
    }
}

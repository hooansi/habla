import XCTest
import AppKit
@testable import Habla

/// QA bug: launch-at-login failures were swallowed (NSLog only) and the toggle
/// stayed in the wrong position. `set` must return the error so the UI can show
/// it and revert to the real state.
final class LaunchAtLoginFeedbackTests: XCTestCase {
    private var savedRegister: (() throws -> Void)!
    private var savedUnregister: (() throws -> Void)!

    override func setUp() {
        savedRegister = LaunchAtLogin.registerAction
        savedUnregister = LaunchAtLogin.unregisterAction
    }

    override func tearDown() {
        LaunchAtLogin.registerAction = savedRegister
        LaunchAtLogin.unregisterAction = savedUnregister
    }

    func testFailureIsReturnedNotSwallowed() {
        LaunchAtLogin.registerAction = { throw NSError(domain: "test.launchAtLogin", code: 1) }
        XCTAssertNotNil(LaunchAtLogin.set(true), "a refused registration must surface as an error")
    }

    func testSuccessReturnsNil() {
        LaunchAtLogin.registerAction = {}
        XCTAssertNil(LaunchAtLogin.set(true))
    }
}

/// QA bug: cancelling the preset import panel showed a "Not a Habla preset"
/// alert, and a good import relaunched with no word of explanation. The panel
/// outcome must split cancel / invalid / proceed so each gets the right face.
final class PresetImportDecisionTests: XCTestCase {
    func testCancelIsSilentNotInvalid() {
        MainActor.assumeIsolated {
            XCTAssertEqual(PresetPorter.importDecision(panelOK: false, format: "habla-preset"), .cancelled)
            XCTAssertEqual(PresetPorter.importDecision(panelOK: false, format: nil), .cancelled)
        }
    }

    func testBadFileIsInvalid() {
        MainActor.assumeIsolated {
            XCTAssertEqual(PresetPorter.importDecision(panelOK: true, format: nil), .invalidFile)
            XCTAssertEqual(PresetPorter.importDecision(panelOK: true, format: "other"), .invalidFile)
        }
    }

    func testGoodPresetProceeds() {
        MainActor.assumeIsolated {
            XCTAssertEqual(PresetPorter.importDecision(panelOK: true, format: "habla-preset"), .proceed)
        }
    }
}

/// QA bug: Copy Diagnostics gave no confirmation the copy landed. The copy must
/// report success and the report text must reach the pasteboard.
final class DiagnosticsCopyTests: XCTestCase {
    func testCopyLandsOnPasteboard() {
        let text = "Habla test report\nsecond line"
        MainActor.assumeIsolated {
            XCTAssertTrue(Diagnostics.copyToClipboard(text))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), text)
        }
    }
}

/// QA bug: per-app menus listed only running apps, so an app that is not open
/// could not be pre-configured. Picking any installed .app must yield its
/// bundle ID; Habla itself and non-apps must yield nil.
final class AppCatalogBundleIDTests: XCTestCase {
    func testInstalledAppURLYieldsBundleID() {
        XCTAssertEqual(AppCatalog.bundleID(forAppURL: URL(fileURLWithPath: "/Applications/Safari.app")),
                       "com.apple.Safari")
    }

    func testSelfAndNonAppsYieldNil() {
        XCTAssertNil(AppCatalog.bundleID(forAppURL: Bundle.main.bundleURL))
        XCTAssertNil(AppCatalog.bundleID(forAppURL: URL(fileURLWithPath: "/tmp")))
        XCTAssertNil(AppCatalog.bundleID(forAppURL: URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")))
    }
}

/// While ANY recorder is armed (hub or field), queued Carbon hotkey deliveries
/// must stand down. The hub reports both kinds of armed state.
final class KeyRecorderArmedTests: XCTestCase {
    func testHubAndExternalArmingBothCount() {
        MainActor.assumeIsolated {
            let hub = KeyRecorderHub.shared
            hub.stop()
            XCTAssertFalse(hub.isAnyRecorderArmed)

            hub.toggle(.primaryDictation)
            XCTAssertTrue(hub.isAnyRecorderArmed)
            hub.stop()
            XCTAssertFalse(hub.isAnyRecorderArmed)

            hub.noteExternalRecorder(armed: true)
            XCTAssertTrue(hub.isAnyRecorderArmed)
            hub.noteExternalRecorder(armed: false)
            XCTAssertFalse(hub.isAnyRecorderArmed)
        }
    }
}

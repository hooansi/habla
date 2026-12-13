import XCTest
@testable import Habla

/// QA round 4 mode findings:
/// - M3: a per-app mode binding lost to Auto routing.
/// - M4: Email mode signed an invented name ("John") with no name configured.
/// - Low: the Modes hint described the row click target wrongly.
final class QA4ModesTests: XCTestCase {

    // MARK: M3 - explicit per-app binding beats Auto

    func testExplicitAppBindingBeatsAutoRouting() {
        let store = ModeStore()
        let overrides = ["com.apple.TextEdit": BuiltInModes.clean.id]

        // Bound app + Auto on: Auto routing must NOT override the binding.
        XCTAssertFalse(store.autoRoutingApplies(autoContextMode: true,
                                                appBundleID: "com.apple.TextEdit",
                                                overrides: overrides))
        // Unbound app + Auto on: Auto still routes.
        XCTAssertTrue(store.autoRoutingApplies(autoContextMode: true,
                                               appBundleID: "com.apple.mail",
                                               overrides: overrides))
        // Auto off: never routes, bound or not.
        XCTAssertFalse(store.autoRoutingApplies(autoContextMode: false,
                                                appBundleID: "com.apple.TextEdit",
                                                overrides: overrides))
        // No frontmost app: Auto routes as before.
        XCTAssertTrue(store.autoRoutingApplies(autoContextMode: true,
                                               appBundleID: nil,
                                               overrides: overrides))
        // A dangling binding (mode deleted) does not block Auto.
        XCTAssertTrue(store.autoRoutingApplies(autoContextMode: true,
                                               appBundleID: "com.apple.TextEdit",
                                               overrides: ["com.apple.TextEdit": UUID()]))
    }

    // MARK: M4 - no configured name, no signature

    func testSigningNameIsNilWhenNoNameConfigured() {
        XCTAssertNil(DictationController.signingName(for: BuiltInModes.email, configuredName: ""))
        XCTAssertNil(DictationController.signingName(for: BuiltInModes.email, configuredName: "   "))
        XCTAssertEqual(DictationController.signingName(for: BuiltInModes.email, configuredName: "riley"), "Riley")
        // A non-signing mode never carries the name, configured or not.
        XCTAssertNil(DictationController.signingName(for: BuiltInModes.clean, configuredName: "Riley"))
    }

    func testEmailCleanOutputHasNoInventedSignatureWhenNoNameConfigured() {
        let raw = "hi team the report is ready for friday"
        let signed = "Hi team,\n\nThe report is ready for Friday.\n\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw, configuredName: ""),
            "Hi team,\n\nThe report is ready for Friday.")
    }

    func testInventedClosingPlusNameStripsBothLines() {
        let raw = "hi team the report is ready for friday"
        let signed = "Hi team,\n\nThe report is ready for Friday.\n\nBest,\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw, configuredName: ""),
            "Hi team,\n\nThe report is ready for Friday.")
    }

    func testSpokenSignOffIsKeptWhenNoNameConfigured() {
        let raw = "thanks so much, John"
        let out = "Thanks so much,\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(out, raw: raw, configuredName: ""),
            out)
    }

    func testConfiguredNameSignOffStillStripsWhenUnauthorized() {
        let raw = "hi team the report is ready"
        let signed = "Hi team,\n\nThe report is ready.\n\nRiley"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw, configuredName: "Riley"),
            "Hi team,\n\nThe report is ready.")
    }

    func testOrdinaryLastLineIsNotStripped() {
        let raw = "send it to the team in slack"
        let out = "Send it to the team in Slack."
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(out, raw: raw, configuredName: ""),
            out)
    }
}

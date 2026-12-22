import XCTest
@testable import Habla

/// QA round 4 mode findings, as they stand after Auto and Email removal:
/// - A per-app mode binding wins over the stored active mode.
/// - No name is configured anywhere, so no signature is ever authorized.
final class QA4ModesTests: XCTestCase {

    // MARK: Per-app binding

    func testExplicitAppBindingWinsOverStoredMode() {
        let store = ModeStore()
        let overrides = ["com.apple.TextEdit": BuiltInModes.clean.id]
        let resolved = store.resolvedMode(activeID: BuiltInModes.note.id,
                                          appBundleID: "com.apple.TextEdit",
                                          overrides: overrides)
        XCTAssertEqual(resolved.id, BuiltInModes.clean.id)
    }

    func testUnboundAppUsesStoredMode() {
        let store = ModeStore()
        let resolved = store.resolvedMode(activeID: BuiltInModes.note.id,
                                          appBundleID: "com.apple.mail",
                                          overrides: ["com.apple.TextEdit": BuiltInModes.clean.id])
        XCTAssertEqual(resolved.id, BuiltInModes.note.id)
    }

    // MARK: Removed modes

    func testRemovedModesAreNotInCatalog() {
        XCTAssertFalse(BuiltInModes.all.contains { BuiltInModes.removedIDs.contains($0.id) })
        XCTAssertEqual(BuiltInModes.all.map(\.name).contains("Email"), false)
        XCTAssertEqual(BuiltInModes.all.map(\.name).contains("Auto"), false)
    }

    // MARK: No signature without a spoken name

    func testCleanOutputHasNoInventedSignature() {
        let raw = "hi team the report is ready for friday"
        let signed = "Hi team,\n\nThe report is ready for Friday.\n\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw),
            "Hi team,\n\nThe report is ready for Friday.")
    }

    func testInventedClosingPlusNameStripsBothLines() {
        let raw = "hi team the report is ready for friday"
        let signed = "Hi team,\n\nThe report is ready for Friday.\n\nBest,\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw),
            "Hi team,\n\nThe report is ready for Friday.")
    }

    func testSpokenSignOffIsKept() {
        let raw = "thanks so much, John"
        let out = "Thanks so much,\nJohn"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(out, raw: raw),
            out)
    }

    func testUnspokenNameSignOffStrips() {
        let raw = "hi team the report is ready"
        let signed = "Hi team,\n\nThe report is ready.\n\nRiley"
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(signed, raw: raw),
            "Hi team,\n\nThe report is ready.")
    }

    func testOrdinaryLastLineIsNotStripped() {
        let raw = "send it to the team in slack"
        let out = "Send it to the team in Slack."
        XCTAssertEqual(
            DictationController.stripUnauthorizedSignoff(out, raw: raw),
            out)
    }
}

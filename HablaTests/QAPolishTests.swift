import XCTest
import UniformTypeIdentifiers
@testable import Habla

/// Pins for the QA polish fixes. Pure helpers only; visual items are
/// verified by VM captures and say so in the PR.
final class QAPolishTests: XCTestCase {

    // MARK: Item 3 — the Current badge follows the effective mode

    func testEffectiveModeIsAutoWhileAutoRoutingIsOn() {
        XCTAssertEqual(
            BuiltInModes.effectiveModeID(activeID: BuiltInModes.rawTranscriptionID, autoContextMode: true),
            BuiltInModes.auto.id)
    }

    func testEffectiveModeIsStoredSelectionWhileAutoRoutingIsOff() {
        XCTAssertEqual(
            BuiltInModes.effectiveModeID(activeID: BuiltInModes.rawTranscriptionID, autoContextMode: false),
            BuiltInModes.rawTranscriptionID)
    }

    // MARK: Item 4 — an empty rename reverts with feedback

    func testCommittedNameKeepsNonEmptyName() {
        let result = ModeDetailView.committedName("Clean Up", fallback: "Raw Transcription")
        XCTAssertEqual(result.name, "Clean Up")
        XCTAssertFalse(result.reverted)
    }

    func testCommittedNameRevertsEmptyNameToFallback() {
        let result = ModeDetailView.committedName("", fallback: "Raw Transcription")
        XCTAssertEqual(result.name, "Raw Transcription")
        XCTAssertTrue(result.reverted)
    }

    func testCommittedNameRevertsWhitespaceOnlyName() {
        let result = ModeDetailView.committedName("  ", fallback: "Raw Transcription")
        XCTAssertEqual(result.name, "Raw Transcription")
        XCTAssertTrue(result.reverted)
    }

    func testCommittedNameFallsBackToUntitledWhenFallbackIsEmpty() {
        let result = ModeDetailView.committedName("", fallback: "")
        XCTAssertEqual(result.name, String(localized: "Untitled Mode"))
        XCTAssertTrue(result.reverted)
    }

    // MARK: Item 7 — the export filename matches the panel promise

    func testExportFileNameEndsWithHablacommands() {
        XCTAssertEqual(URL(fileURLWithPath: CommandsView.exportFileName).pathExtension, "hablacommands")
    }

    func testHablaCommandsTypeIsJSONWithHablacommandsExtension() {
        XCTAssertEqual(UTType.hablaCommands.preferredFilenameExtension, "hablacommands")
        XCTAssertTrue(UTType.hablaCommands.conforms(to: .json))
    }

    // MARK: Item 9 — the error word routes to the fixing pane

    func testModelErrorRoutesToModels() {
        XCTAssertEqual(ShellStatusBar.destination(forErrorMessage: "No language model is downloaded."), .models)
        XCTAssertEqual(ShellStatusBar.destination(forErrorMessage: "Whisper model missing"), .models)
    }

    func testOtherErrorsRouteToHome() {
        XCTAssertEqual(ShellStatusBar.destination(forErrorMessage: "Microphone access is needed."), .home)
        XCTAssertEqual(ShellStatusBar.destination(forErrorMessage: "Didn't catch that. Nothing was transcribed."), .home)
    }
}

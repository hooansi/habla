import XCTest
import AppKit
@testable import Habla

/// QA12 polish pins. L3: the Words new-substitution draft must commit
/// values set through accessibility, so Add enables from the committed
/// draft text. L4: a staged preview panel must restart its elapsed
/// clock on every stage show.
@MainActor
final class QA12PolishTests: XCTestCase {

    override func setUp() {
        super.setUp()
        Persistence.overrideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        if let dir = Persistence.overrideDirectory { try? FileManager.default.removeItem(at: dir) }
        Persistence.overrideDirectory = nil
        super.tearDown()
    }

    private func makeController() -> DictationController {
        let defaults = UserDefaults(suiteName: "qa12polish-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        return DictationController(
            settings: settings, modeStore: ModeStore(), vocabulary: VocabularyStore(),
            commands: CommandStore(), history: HistoryStore(),
            permissions: PermissionsManager(), models: ModelLibrary())
    }

    // MARK: L3 draft commit derivation

    /// Add stays disabled until the committed Heard text holds a
    /// non-space word. Whitespace alone never enables it.
    func testDraftCanAddRequiresCommittedHeardWord() {
        XCTAssertFalse(AddReplacementRow.canAdd(heard: ""))
        XCTAssertFalse(AddReplacementRow.canAdd(heard: "   "))
        XCTAssertFalse(AddReplacementRow.canAdd(heard: " \t\n"))
        XCTAssertTrue(AddReplacementRow.canAdd(heard: "swift ui"))
        XCTAssertTrue(AddReplacementRow.canAdd(heard: "  swift ui  "))
        XCTAssertTrue(AddReplacementRow.canAdd(heard: "0"))
    }

    /// Return and Add need both draft fields. A filled Heard field
    /// with a blank Replace with field is the missing-replacement case.
    func testDraftSubmitRequiresHeardAndReplacement() {
        XCTAssertEqual(AddReplacementRow.draftSubmit(heard: "", replacement: ""), .missingHeard)
        XCTAssertEqual(AddReplacementRow.draftSubmit(heard: "   ", replacement: "Hair"), .missingHeard)
        XCTAssertEqual(AddReplacementRow.draftSubmit(heard: "hair", replacement: ""), .missingReplacement)
        XCTAssertEqual(AddReplacementRow.draftSubmit(heard: "hair", replacement: "   "), .missingReplacement)
        XCTAssertEqual(AddReplacementRow.draftSubmit(heard: "  hair  ", replacement: "  Hair  "), .add)
    }

    /// An accessibility value write on the draft field must commit
    /// the same value a keystroke commits. The bridge writes through
    /// the accessibility value setter, so the field hook receives it.
    func testDraftFieldCommitsAccessibilityValue() {
        let field = CommittingTextField()
        var committed: [String] = []
        field.onCommit = { committed.append($0) }

        field.commitAccessibilityValue("swift ui")

        XCTAssertEqual(committed, ["swift ui"])
    }

    /// A non-text accessibility value must not commit draft text.
    func testDraftFieldIgnoresNonTextAccessibilityValue() {
        let field = CommittingTextField()
        var committed: [String] = []
        field.onCommit = { committed.append($0) }

        field.commitAccessibilityValue(42)

        XCTAssertTrue(committed.isEmpty)
    }

    // MARK: L4 elapsed reset on re-stage

    /// A preview controller starts its clock at configuration time.
    /// A reset returns the elapsed time to zero and keeps the staged
    /// phase and text.
    func testPreviewElapsedResetsOnReset() {
        let controller = makeController()
        controller.configureForPreview(liveText: "hello")

        XCTAssertLessThan(controller.recordingElapsed, 1)
        controller.resetPreviewElapsed()

        XCTAssertLessThan(controller.recordingElapsed, 1)
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertEqual(controller.liveText, "hello")
    }

    /// The reset must stay preview-only. A real controller keeps its
    /// idle phase and its zero clock.
    func testPreviewElapsedResetLeavesRealControllerAlone() {
        let controller = makeController()

        controller.resetPreviewElapsed()

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.recordingElapsed, 0)
    }

    // MARK: View wiring pins

    private enum Source {
        static let vocabularySettings = read("Habla/Settings/VocabularySettingsView.swift")
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let appDelegate = read("Habla/App/AppDelegate.swift")
        static let popupPreviews = read("Habla/UI/PopupPreviews.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The draft row must use the committing bridge field for both
    /// draft texts. Keystrokes commit through the text-change delegate.
    func testDraftRowUsesCommittingBridgeField() {
        XCTAssertEqual(Source.count("CommittingField(text: $from", in: Source.vocabularySettings), 1,
                       "Heard must commit through the bridge field binding")
        XCTAssertEqual(Source.count("CommittingField(text: $to", in: Source.vocabularySettings), 1,
                       "Replace must commit through the bridge field binding")
        XCTAssertEqual(Source.count("onSubmit: submit", in: Source.vocabularySettings), 2,
                       "Return in either draft field must run the add action")
        XCTAssertEqual(Source.count("NSSound.beep()", in: Source.vocabularySettings), 1,
                       "a missing draft field must play the macOS alert sound")
        XCTAssertEqual(Source.count("heardFocusToken += 1", in: Source.vocabularySettings), 2,
                       "a missing Heard field and a successful add both return focus to Heard")
        XCTAssertEqual(Source.count("controlTextDidChange", in: Source.vocabularySettings), 1,
                       "keystrokes must commit through the text-change delegate")
        XCTAssertEqual(Source.count("@objc(setAccessibilityValue:)", in: Source.vocabularySettings), 1,
                       "accessibility sets must commit through the field hook")
    }

    /// Every stage show path must reset the preview clock: preview
    /// configuration, the stagepanel hook, and the pop-up preview reuse.
    func testEveryStageShowResetsPreviewClock() {
        XCTAssertEqual(Source.count("func resetPreviewElapsed", in: Source.controller), 1)
        XCTAssertEqual(Source.count("resetPreviewElapsed()", in: Source.controller), 2,
                       "the definition plus the configureForPreview call must reset the clock")
        XCTAssertEqual(Source.count("resetPreviewElapsed()", in: Source.appDelegate), 1,
                       "the stagepanel hook must reset the clock on every show")
        XCTAssertEqual(Source.count("resetPreviewElapsed()", in: Source.popupPreviews), 1,
                       "the pop-up preview reuse path must reset the clock")
    }
}

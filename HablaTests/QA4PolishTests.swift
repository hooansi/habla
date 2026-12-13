import XCTest
@testable import Habla

/// QA4 round-4 low findings: the resting header mode must be the one true
/// current mode on every surface, and Statistics labels must carry units.
final class QA4PolishTests: XCTestCase {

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

    @MainActor
    private func makeController(autoContextMode: Bool, activeModeID: UUID) -> DictationController {
        let defaults = UserDefaults(suiteName: "qa4polish-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.activeModeID = activeModeID
        settings.autoContextMode = autoContextMode
        return DictationController(
            settings: settings, modeStore: ModeStore(), vocabulary: VocabularyStore(),
            commands: CommandStore(), history: HistoryStore(),
            permissions: PermissionsManager(), models: ModelLibrary())
    }

    // MARK: Resting mode (finding 2)

    /// At rest the header names Auto when Auto routing is on. The stored
    /// mode stays the fallback for when Auto turns off.
    @MainActor
    func testRestingModeIsAutoWhenAutoRoutingOn() {
        let controller = makeController(autoContextMode: true, activeModeID: BuiltInModes.note.id)
        XCTAssertEqual(controller.activeMode.id, BuiltInModes.auto.id)
    }

    /// With Auto off, the resting mode is the stored active mode.
    @MainActor
    func testRestingModeIsStoredModeWhenAutoRoutingOff() {
        let controller = makeController(autoContextMode: false, activeModeID: BuiltInModes.note.id)
        XCTAssertEqual(controller.activeMode.id, BuiltInModes.note.id)
    }

    /// A session names its resolved mode (per-app override, one-off switch)
    /// in `activeMode` while it runs. Returning to idle must restore the
    /// resting mode, or the header keeps naming the last session's mode
    /// until relaunch (QA4 130 Clean Up vs 134 Note after relaunch).
    @MainActor
    func testIdleRestoresRestingModeInSource() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Dictation/DictationController.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("func restoreRestingMode"),
                      "idle must restore the resting mode")
        guard let setPhase = source.range(of: "private func setPhase") else {
            XCTFail("setPhase not found")
            return
        }
        let setPhaseHead = String(source[setPhase.lowerBound...].prefix(900))
        XCTAssertTrue(setPhaseHead.contains("restoreRestingMode()"),
                      "setPhase(.idle) must restore the resting mode")
    }

    // MARK: Statistics labels (finding 3)

    /// The pace tile shows its unit. A bare number reads as a count.
    func testSpeakingPaceValueCarriesUnit() {
        XCTAssertEqual(StatsView.paceValueText(wpm: 147), "147 wpm")
        XCTAssertEqual(StatsView.paceValueText(wpm: 0), "-")
    }

    /// One chart bar spoken aloud: the day plus the word count with unit.
    /// Day order follows the locale, as in the chart tooltip.
    func testDayWordsLabelIncludesCountAndUnit() {
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        let dayText = day.formatted(.dateTime.month(.abbreviated).day())
        XCTAssertEqual(StatsView.dayWordsLabel(day: day, words: 160), "\(dayText), 160 words")
        XCTAssertEqual(StatsView.dayWordsLabel(day: day, words: 1), "\(dayText), 1 word")
        XCTAssertEqual(StatsView.dayWordsLabel(day: day, words: 0), "\(dayText), 0 words")
    }

    /// The chart applies the labelled form to each bar, not the default
    /// date-range label alone.
    func testChartBarsCarryWordCountLabelsInSource() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Habla/Settings/StatsView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("accessibilityLabel(Self.dayWordsLabel"),
                      "each chart bar must carry its word count")
    }
}

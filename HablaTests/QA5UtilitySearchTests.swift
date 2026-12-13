import XCTest
@testable import Habla

/// QA round 5 pins. M1: a rejected Utility file load (wrong type) must show
/// a named inline error and must preserve the previous transcription and
/// all downstream outputs. Only an accepted load may invalidate downstream
/// state (#94). M2: the Commands page search must filter rows live by
/// trigger or output; the predicate is exercised directly here.
@MainActor
final class QA5UtilitySearchTests: XCTestCase {
    private func filledStore() -> UtilityStore {
        let store = UtilityStore()
        store.dictateText = "dictated text"
        store.transformInput = "rough notes"
        store.transformOutput = "clean email"
        store.fileOutput = "transcribed words"
        store.fileName = "memo.m4a"
        store.actionInput = "clean email"
        store.actionOutput = "short summary"
        return store
    }

    // MARK: M1 load validation preserves prior output on rejection

    func testRejectedLoadPreservesPreviousResultAndDownstream() {
        let store = filledStore()
        let message = UtilityView.mediaRejectionMessage(for: URL(fileURLWithPath: "/tmp/qa5-notes.txt"))
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("qa5-notes.txt") == true, "the error must name the rejected file")

        let accepted = store.prepareLoad(rejectionMessage: message)

        XCTAssertFalse(accepted, "a rejected load must not start a new pipeline run")
        XCTAssertEqual(store.fileError, message, "the rejection must surface as the inline card error")
        XCTAssertEqual(store.fileOutput, "transcribed words", "the previous transcript must survive a rejected load")
        XCTAssertEqual(store.fileName, "memo.m4a", "the previously loaded file name must survive a rejected load")
        XCTAssertEqual(store.transformInput, "rough notes")
        XCTAssertEqual(store.transformOutput, "clean email")
        XCTAssertEqual(store.actionInput, "clean email")
        XCTAssertEqual(store.actionOutput, "short summary")
        XCTAssertEqual(store.dictateText, "dictated text")
        XCTAssertFalse(store.fileBusy)
    }

    func testAcceptedLoadStillInvalidatesDownstream() {
        let store = filledStore()
        store.fileError = "stale error"

        let accepted = store.prepareLoad(rejectionMessage: nil)

        XCTAssertTrue(accepted)
        XCTAssertNil(store.fileError, "an accepted load clears the previous error")
        XCTAssertEqual(store.fileOutput, "", "an accepted load clears the previous transcript")
        XCTAssertEqual(store.transformInput, "", "#94: an accepted load clears downstream outputs")
        XCTAssertEqual(store.transformOutput, "")
        XCTAssertEqual(store.actionInput, "")
        XCTAssertEqual(store.actionOutput, "")
        XCTAssertEqual(store.dictateText, "dictated text", "the card above Transcribe keeps its text")
    }

    // MARK: M2 commands filter predicate

    private func snippetCommands() -> [SpokenCommand] {
        [
            SpokenCommand(triggers: ["today's date", "todays date"], output: "{date}", category: .snippet),
            SpokenCommand(triggers: ["current time", "the time right now"], output: "{time}", category: .snippet),
            SpokenCommand(triggers: ["paste my clipboard", "insert my clipboard"], output: "{clipboard}", category: .snippet),
            SpokenCommand(trigger: "shrug face", output: "shruggie", category: .snippet),
            SpokenCommand(trigger: "my email signature", output: "Best,\\n", category: .snippet)
        ]
    }

    func testCommandsFilterMatchesTriggerAndOutput() {
        let all = snippetCommands()
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "date").map(\.output), ["{date}"],
                       "typing date must leave only the date snippet row")
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "DATE").count, 1,
                       "matching is case-insensitive")
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "clipboard").count, 1,
                       "a query matching the output token still filters to that row")
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "email").map(\.output), ["Best,\\n"])
        XCTAssertTrue(CommandsView.filteredCommands(all, query: "zzz-no-match").isEmpty,
                      "a query with no matches hides every row")
    }

    func testCommandsFilterEmptyQueryKeepsAllRows() {
        let all = snippetCommands()
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "").count, all.count)
        XCTAssertEqual(CommandsView.filteredCommands(all, query: "   ").count, all.count,
                       "a whitespace-only query behaves as no search")
    }

    func testCommandsMatchPredicateDirectly() {
        let date = snippetCommands()[0]
        XCTAssertTrue(CommandsView.commandMatches(date, query: "date"))
        XCTAssertTrue(CommandsView.commandMatches(date, query: "todays"))
        XCTAssertFalse(CommandsView.commandMatches(date, query: "time"))
    }

    // MARK: View wiring pins

    private enum Source {
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let utilityStore = read("Habla/UI/UtilityStore.swift")
        static let commandsView = read("Habla/UI/CommandsView.swift")
        static let designSystem = read("Habla/UI/DesignSystem.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    func testTranscribeValidatesBeforeAnyInvalidation() {
        // The rejection check must gate invalidation: prepareLoad is called
        // with the rejection message, and the store clears downstream only
        // on the accepted path.
        XCTAssertEqual(Source.count("utility.prepareLoad(rejectionMessage:", in: Source.utilityView), 1,
                       "transcribe() must route the load through prepareLoad")
        XCTAssertEqual(Source.count("func prepareLoad(rejectionMessage:", in: Source.utilityStore), 1)
        XCTAssertEqual(Source.count("invalidateDownstreamOutputs()", in: Source.utilityView), 0,
                       "the view must not invalidate before validation")
    }

    func testUtilityPickerHardenedBeyondAllowedContentTypes() {
        XCTAssertEqual(Source.count("panel.allowedContentTypes = [.audio, .movie]", in: Source.utilityView), 1)
        XCTAssertEqual(Source.count("panel.delegate = ", in: Source.utilityView), 1,
                       "the picker delegate must disable non-media files even on path-entry bypass")
        XCTAssertEqual(Source.count("shouldEnableFile", in: Source.utilityView), 1)
    }

    func testCommandsSearchWiringAndClearButton() {
        XCTAssertEqual(Source.count("SearchField(text: $searchText,", in: Source.commandsView), 1,
                       "the search field must bind the state the list filters on")
        XCTAssertEqual(Source.count("Self.filteredCommands(all, query:", in: Source.commandsView), 1,
                       "the list must render through the tested filter predicate")
        XCTAssertEqual(Source.count("Button { text = \"\" }", in: Source.designSystem), 1,
                       "#85: the search clear button must stay")
    }
}

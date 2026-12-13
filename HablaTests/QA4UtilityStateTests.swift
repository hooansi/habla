import XCTest
@testable import Habla

/// QA round 4 pin: Utility outputs must survive a page switch. The pipeline
/// state used to live in view-local state. A switch destroyed the view and
/// lost the loaded file and all outputs. The state now lives in
/// `UtilityStore`, which `AppState` owns above the page. A new view over
/// the same store sees the same state. A new load still clears downstream
/// outputs; navigation must not. Session scope only: a new store starts
/// empty, so a relaunch starts with an empty pipeline by design.
@MainActor
final class QA4UtilityStateTests: XCTestCase {
    private func filledStore() -> UtilityStore {
        let store = UtilityStore()
        store.dictateText = "dictated text"
        store.transformInput = "rough notes"
        store.transformOutput = "clean email"
        store.transformModeID = UUID()
        store.fileOutput = "transcribed words"
        store.fileName = "memo.m4a"
        store.fileError = nil
        store.fileModeID = UUID()
        store.actionInput = "clean email"
        store.actionOutput = "short summary"
        store.actionID = UUID()
        return store
    }

    func testPipelineStateSurvivesViewRecreation() {
        let store = filledStore()
        let modeID = store.transformModeID
        let fileModeID = store.fileModeID
        let actionID = store.actionID

        // A page switch destroys the view. A new view over the store must
        // see the loaded file and every input and output again.
        _ = UtilityView(utility: store)
        let revisit = UtilityView(utility: store)

        XCTAssertTrue(revisit.utility === store, "the revisit view must share the store instance")
        XCTAssertEqual(revisit.utility.dictateText, "dictated text")
        XCTAssertEqual(revisit.utility.transformInput, "rough notes")
        XCTAssertEqual(revisit.utility.transformOutput, "clean email")
        XCTAssertEqual(revisit.utility.transformModeID, modeID)
        XCTAssertEqual(revisit.utility.fileOutput, "transcribed words")
        XCTAssertEqual(revisit.utility.fileName, "memo.m4a")
        XCTAssertEqual(revisit.utility.fileModeID, fileModeID)
        XCTAssertEqual(revisit.utility.actionInput, "clean email")
        XCTAssertEqual(revisit.utility.actionOutput, "short summary")
        XCTAssertEqual(revisit.utility.actionID, actionID)
    }

    func testProgressFlagsSurviveViewRecreation() {
        let store = filledStore()
        store.transformBusy = true
        store.fileBusy = true
        store.actionBusy = true

        let revisit = UtilityView(utility: store)

        XCTAssertTrue(revisit.utility.transformBusy, "transform progress must survive the switch")
        XCTAssertTrue(revisit.utility.fileBusy, "transcribe progress must survive the switch")
        XCTAssertTrue(revisit.utility.actionBusy, "action progress must survive the switch")
    }

    func testNewLoadClearsDownstreamOutputsOnly() {
        let store = filledStore()
        let modeID = store.transformModeID

        store.invalidateDownstreamOutputs()

        XCTAssertEqual(store.transformInput, "", "a new load clears the downstream transform input")
        XCTAssertEqual(store.transformOutput, "", "a new load clears the downstream transform output")
        XCTAssertEqual(store.actionInput, "", "a new load clears the downstream action input")
        XCTAssertEqual(store.actionOutput, "", "a new load clears the downstream action output")
        XCTAssertEqual(store.dictateText, "dictated text", "the card above Transcribe keeps its text")
        XCTAssertEqual(store.fileOutput, "transcribed words", "the load itself clears the file output, not this helper")
        XCTAssertEqual(store.fileName, "memo.m4a")
        XCTAssertEqual(store.transformModeID, modeID, "a new load keeps the mode selection")
    }

    func testFreshStoreStartsEmpty() {
        let store = UtilityStore()

        XCTAssertEqual(store.dictateText, "")
        XCTAssertEqual(store.transformInput, "")
        XCTAssertEqual(store.transformOutput, "")
        XCTAssertNil(store.transformModeID)
        XCTAssertFalse(store.transformBusy)
        XCTAssertEqual(store.fileOutput, "")
        XCTAssertNil(store.fileName)
        XCTAssertFalse(store.fileBusy)
        XCTAssertNil(store.fileError)
        XCTAssertNil(store.fileModeID)
        XCTAssertEqual(store.actionInput, "")
        XCTAssertEqual(store.actionOutput, "")
        XCTAssertNil(store.actionID)
        XCTAssertFalse(store.actionBusy)
    }

    // MARK: View wiring pins

    private enum Source {
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let contentView = read("Habla/UI/ContentView.swift")
        static let appState = read("Habla/App/AppState.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    func testPipelineStateDoesNotLiveInTheView() {
        for field in ["dictateText", "transformInput", "transformOutput", "transformModeID",
                      "transformBusy", "fileOutput", "fileName", "fileBusy", "fileError",
                      "fileModeID", "actionInput", "actionOutput", "actionID", "actionBusy"] {
            XCTAssertEqual(Source.count("@State private var \(field)", in: Source.utilityView), 0,
                           "\(field) must live in UtilityStore, not in view state")
        }
        XCTAssertGreaterThanOrEqual(Source.count("$utility.dictateText", in: Source.utilityView), 1,
                                    "the dictate editor must bind to the store")
        XCTAssertGreaterThanOrEqual(Source.count("$utility.transformInput", in: Source.utilityView), 1,
                                    "the transform editor must bind to the store")
        XCTAssertGreaterThanOrEqual(Source.count("$utility.actionInput", in: Source.utilityView), 1,
                                    "the action editor must bind to the store")
    }

    func testStoreIsOwnedAboveThePage() {
        XCTAssertEqual(Source.count("let utility: UtilityStore", in: Source.appState), 1,
                       "AppState must own the store so the state outlives the page view")
        XCTAssertEqual(Source.count("UtilityView(utility: state.utility)", in: Source.contentView), 1,
                       "ContentView must pass the AppState-owned store to the page")
    }
}

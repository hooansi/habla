import XCTest
@testable import Habla

/// QA round 7 M3 pins. Utility file polish must run inside the 30s cleanup
/// budget (#104 semantics): a timeout falls back to the raw transcript and
/// the card says so. The busy label must name the stage. A rejected load
/// still preserves the previous result (#103). An accepted load still
/// invalidates downstream state (#94, #97).
@MainActor
final class QA7UtilityBudgetTests: XCTestCase {
    private func filledStore() -> UtilityStore {
        let store = UtilityStore()
        store.fileOutput = "raw words"
        store.fileName = "qa7-speech.aiff"
        store.fileFallback = "timed out after 30s; generation stopped"
        return store
    }

    // MARK: Fallback caption (#104 copy pattern)

    func testFallbackCaptionNamesTimeoutReason() {
        let store = filledStore()
        XCTAssertEqual(store.fileFallbackCaption,
                       "Raw transcript — cleanup unavailable: timed out after 30s; generation stopped")
    }

    func testNoFallbackMeansNoCaption() {
        let store = UtilityStore()
        store.fileFallback = nil
        XCTAssertNil(store.fileFallbackCaption, "a cleaned result carries no raw-fallback caption")
    }

    // MARK: Stage labels

    func testStageLabelsNameTranscribingThenPolishing() {
        let store = filledStore()
        store.fileStage = .transcribing
        XCTAssertEqual(store.fileBusyLabel, "Transcribing qa7-speech.aiff\u{2026}")
        store.fileStage = .polishing
        XCTAssertEqual(store.fileBusyLabel, "Polishing qa7-speech.aiff\u{2026}",
                       "the polish stage must not read as Transcribing")
    }

    func testControllerStagesMapOntoStoreStages() {
        let store = filledStore()
        store.noteFileStage(.transcribing)
        XCTAssertEqual(store.fileStage, .transcribing)
        store.noteFileStage(.polishing)
        XCTAssertEqual(store.fileStage, .polishing)
    }

    // MARK: Load gates (#103 preserve, #94 invalidate)

    func testRejectedLoadPreservesFallbackAndTranscript() {
        let store = filledStore()
        let accepted = store.prepareLoad(rejectionMessage: "qa7-speech.aiff isn't an audio or video file.")
        XCTAssertFalse(accepted)
        XCTAssertEqual(store.fileOutput, "raw words", "the previous transcript must survive a rejected load")
        XCTAssertEqual(store.fileName, "qa7-speech.aiff")
        XCTAssertEqual(store.fileFallback, "timed out after 30s; generation stopped",
                       "the previous fallback reason must survive a rejected load")
        XCTAssertEqual(store.fileStage, .idle, "a rejected load never starts a stage")
    }

    func testAcceptedLoadClearsFallbackAndStage() {
        let store = filledStore()
        store.fileStage = .polishing
        let accepted = store.prepareLoad(rejectionMessage: nil)
        XCTAssertTrue(accepted)
        XCTAssertNil(store.fileFallback, "an accepted load starts a clean run")
        XCTAssertEqual(store.fileStage, .idle)
        XCTAssertEqual(store.fileOutput, "")
    }

    // MARK: Wiring pins

    private enum Source {
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let llamaEngine = read("Habla/Transformation/LlamaEngine.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The Utility card must consume the budgeted outcome: text plus the
    /// fallback reason. A bare String return drops the reason (#104 bypass).
    func testUtilityTranscribeConsumesBudgetedOutcome() {
        XCTAssertEqual(Source.count("utility.fileFallback = outcome.rawFallbackReason", in: Source.utilityView), 1,
                       "transcribe() must store the outcome fallback reason for the card caption")
        XCTAssertEqual(Source.count("func transcribe(fileURL url: URL, mode: Mode, onStage:", in: Source.controller), 1,
                       "transcribe(fileURL:) must report stages and return the budgeted outcome")
        XCTAssertEqual(Source.count("onStage?(.polishing)", in: Source.controller), 1,
                       "the polish stage must be reported before cleanup starts")
        XCTAssertEqual(Source.count("await runCleanup(text, mode: mode, context: context)", in: Source.controller), 1,
                       "file polish must run through the budgeted runCleanup path")
    }

    /// Stop latency is bounded by one prefill slice. A 32-token slice can
    /// run for minutes on a slow machine and starve every other generation.
    func testPrefillSlicesStaySmall() {
        XCTAssertEqual(Source.count("min(nBatch, 8,", in: Source.llamaEngine), 1,
                       "prefill slices must stay at 8 tokens so a cancel lands fast")
        XCTAssertEqual(Source.count("min(nBatch, 32,", in: Source.llamaEngine), 0)
    }
}

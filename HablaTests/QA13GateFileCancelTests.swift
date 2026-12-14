import XCTest
@testable import Habla

/// QA round 13 pins.
/// - M1: a lone noise spike crossed the loud clause of the raw silence
///   gate and whisper invented a fluent sentence from noise. The gate
///   pins live in DictationSafetyTests (including the deliberate
///   testOneLoudMomentIsRawVoice change).
/// - L1: a cancelled Utility file job kept starting new whisper passes
///   for seconds after the cancel. The stage race resolved honestly,
///   but no check inside the decode loop saw the dead job. The engine
///   must consult the job between passes, windows, and rescues. One
///   in-flight pass may still finish into quarantine (QA8 semantics).
@MainActor
final class QA13GateFileCancelTests: XCTestCase {

    // MARK: Between-pass stop decision (seam double)

    func testDecodeRunsWhileJobLivesAndFlagStands() {
        let gate = UtilityFileJobGate()
        let job = gate.begin()
        XCTAssertFalse(WhisperEngine.decodeStopped(abort: WhisperAbortFlag(), isLive: { gate.isLive(job) }),
                       "a live job with a standing flag decodes")
        XCTAssertFalse(WhisperEngine.decodeStopped(abort: nil, isLive: nil),
                       "no flag and no live check never stops a decode")
    }

    func testTrippedFlagStopsDecode() {
        let flag = WhisperAbortFlag()
        flag.abort()
        XCTAssertTrue(WhisperEngine.decodeStopped(abort: flag, isLive: { true }),
                      "the abort flag alone stops new passes")
    }

    /// The QA13 shape: passes run one by one. The job dies after the
    /// first pass. The loop must not start another pass. The finished
    /// pass keeps its result only into quarantine; the caller drops it.
    func testDeadJobStopsNewPassesBetweenPasses() {
        let gate = UtilityFileJobGate()
        let job = gate.begin()
        let flag = WhisperAbortFlag()
        var passesRun = 0
        for _ in 0..<3 {
            if WhisperEngine.decodeStopped(abort: flag, isLive: { gate.isLive(job) }) { break }
            passesRun += 1
            gate.abandonActive()
        }
        XCTAssertEqual(passesRun, 1, "no new pass may start after the job dies")
    }

    func testAbortBetweenPassesStopsNewPasses() {
        let flag = WhisperAbortFlag()
        var passesRun = 0
        for _ in 0..<3 {
            if WhisperEngine.decodeStopped(abort: flag, isLive: { true }) { break }
            passesRun += 1
            flag.abort()
        }
        XCTAssertEqual(passesRun, 1, "no new pass may start after the flag trips")
    }

    // MARK: Wiring pins

    private enum Source {
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let engine = read("Habla/Transcription/WhisperEngine.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: String.Encoding.utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// Root-cause pin. The file job must hand its gate liveness to its
    /// engine. The engine must consult the stop decision before the
    /// main pass, both rescue passes, each static window, and each
    /// segmented piece, with a diag line per skip.
    func testFileJobLiveCheckReachesEveryPassBoundary() {
        XCTAssertEqual(Source.count("setDecodeLiveCheck", in: Source.controller), 3,
                       "both file paths (Utility job and transcribeFile) plus the debug batch harness must wire liveness into their engine")
        XCTAssertEqual(Source.count("skipped, decode cancelled", in: Source.engine), 5,
                       "main, both rescues, the window loop, and segments must each log a skipped pass")
        XCTAssertGreaterThanOrEqual(Source.count("decodeStopped(", in: Source.engine), 5,
                                    "the stop decision must gate every pass boundary in the engine")
        XCTAssertGreaterThanOrEqual(Source.count("shouldStop", in: Source.engine), 3,
                                    "the static window loop must receive the stop check")
    }
}

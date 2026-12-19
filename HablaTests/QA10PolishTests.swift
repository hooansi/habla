import XCTest
@testable import Habla

/// QA10 polish pins.
///
/// L1: the shell status bar takes phase and pause as values read by
/// its parent, so it re-renders on every phase change. The phase to
/// word mapping stays pure and pinned here.
/// L3: the abandon watchdog is progress-aware. Token flow holds the
/// wedge off however long a generation runs; a stall past the limit
/// still wedges honestly. Arms without a progress source keep the
/// old total-time bound.
final class QA10PolishTests: XCTestCase {

    override func setUp() {
        super.setUp()
        LlamaEngine.clearWedgedStateForTesting()
    }

    override func tearDown() {
        LlamaEngine.clearWedgedStateForTesting()
        super.tearDown()
    }

    private func waitsFor(_ description: String, _ condition: @escaping () -> Bool) -> Bool {
        let done = expectation(description: description)
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if condition() { done.fulfill(); return }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return XCTWaiter.wait(for: [done], timeout: 25) == .completed
    }

    // MARK: L3 token progress folding

    func testTokenProgressFoldsRestartsToTheLargestReport() {
        let progress = LlamaEngine.TokenProgress()
        progress.record(120)
        progress.record(40)   // a fresh chunk restarts near zero
        XCTAssertEqual(progress.value, 120,
                       "a restart must not read as lost progress")
        progress.record(200)
        XCTAssertEqual(progress.value, 200)
    }

    // MARK: L3 watchdog progress awareness

    func testWatchdogStaysQuietWhileGenerationProgresses() {
        let generation = LlamaEngine.nextGenerationID()
        let progress = LlamaEngine.TokenProgress()
        let finished = LlamaEngine.CompletionFlag()
        LlamaEngine.armAbandonWatchdog(token: nil, grace: 0.2, hardLimit: 0.6,
                                       progress: { progress.value },
                                       isFinished: { finished.isDone },
                                       generation: generation)
        // Advance tokens for well past the hard limit of total time.
        for i in 1...10 {
            progress.record(i * 10)
            Thread.sleep(forTimeInterval: 0.15)
        }
        XCTAssertFalse(LlamaEngine.isWedged,
                       "a progressing generation must not wedge on total time alone")
        finished.markDone()
        LlamaEngine.clearWedged(generation: generation)
    }

    func testWatchdogWedgesWhenProgressStalls() {
        let generation = LlamaEngine.nextGenerationID()
        let progress = LlamaEngine.TokenProgress()
        let finished = LlamaEngine.CompletionFlag()
        LlamaEngine.armAbandonWatchdog(token: nil, grace: 0.2, hardLimit: 0.6,
                                       progress: { progress.value },
                                       isFinished: { finished.isDone },
                                       generation: generation)
        progress.record(10)
        XCTAssertTrue(waitsFor("engine wedged after stall") { LlamaEngine.isWedged },
                      "no progress past the limit must wedge honestly")
        finished.markDone()
        LlamaEngine.clearWedged(generation: generation)
        XCTAssertFalse(LlamaEngine.isWedged)
    }

    func testWatchdogWithoutProgressSourceUsesTotalTime() {
        let generation = LlamaEngine.nextGenerationID()
        let finished = LlamaEngine.CompletionFlag()
        LlamaEngine.armAbandonWatchdog(token: nil, grace: 0.2, hardLimit: 0.6,
                                       isFinished: { finished.isDone },
                                       generation: generation)
        XCTAssertTrue(waitsFor("engine wedged on total time") { LlamaEngine.isWedged },
                      "arms with no progress source keep the total-time bound")
        finished.markDone()
        LlamaEngine.clearWedged(generation: generation)
        XCTAssertFalse(LlamaEngine.isWedged)
    }

    // MARK: L1 shell bar phase mapping

    @MainActor
    func testLiveStateMapsEveryPhaseToItsWord() {
        XCTAssertEqual(LiveState(phase: .idle, isPaused: false).word, "Ready")
        XCTAssertEqual(LiveState(phase: .recording, isPaused: false).word, "Listening")
        XCTAssertEqual(LiveState(phase: .transcribing, isPaused: false).word, "Transcribing")
        XCTAssertEqual(LiveState(phase: .transforming, isPaused: false).word, "Cleaning up")
        XCTAssertEqual(LiveState(phase: .inserting, isPaused: false).word, "Inserting")
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: false),
                       .error("boom"))
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: false).word, "Needs attention")
    }

    @MainActor
    func testPausedWinsOverPhaseWord() {
        XCTAssertEqual(LiveState(phase: .recording, isPaused: true), .paused)
        XCTAssertEqual(LiveState(phase: .error("boom"), isPaused: true), .paused,
                       "a paused mic still reads Paused over a late error")
    }

    // MARK: L1 wiring pins

    private enum Source {
        static let contentView = read("Habla/UI/ContentView.swift")
        static let shellBars = read("Habla/UI/ShellBars.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// The parent shell must read phase itself and pass it down. A
    /// child-only read once left the bar on "Transcribing" after the
    /// controller returned to idle (QA10 L1).
    func testShellReadsPhaseInParentBody() {
        XCTAssertEqual(Source.count("let phase = state.controller.phase",
                                    in: Source.contentView), 1,
                       "ContentView body must read the phase it passes down")
        // QA22 L2 adds the Utility busy word input, read and passed
        // the same way. The pin gains it deliberately.
        XCTAssertEqual(Source.count("ShellStatusBar(state: state, modeName: modeName, phase: phase, isPaused: paused, isStarting: starting, utilityBusyWord: utilityBusyWord, modeBackTitle: modeBackTitle, onModeBack: { modePath.removeLast() })",
                                    in: Source.contentView), 1,
                       "the bar must take phase as a value input")
        XCTAssertEqual(Source.count("var phase: DictationController.Phase\n    var isPaused: Bool\n    var isStarting: Bool",
                                    in: Source.shellBars), 1,
                       "the bar must store the passed phase, pause, and starting flag")
        XCTAssertEqual(Source.count("var utilityBusyWord: String?",
                                    in: Source.shellBars), 1,
                       "the bar must store the passed Utility busy word (QA22 L2)")
    }
}

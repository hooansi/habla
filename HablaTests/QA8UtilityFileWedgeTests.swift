import AVFoundation
import XCTest
@testable import Habla

/// QA round 8 blocking pins. A Utility file load could wedge forever in
/// decode. The decode thread parks inside AVAssetReader. No cancel path
/// reached the job. No watchdog freed the card.
///
/// Required behavior:
/// - Cancel during decode discards the job. The card resolves at once.
/// - A decode past the budget resolves as an honest timed-out failure.
/// - A late completion after abandon writes nothing.
/// - `cancel()` reaches a Utility job. The debug hook uses `cancel()`.
/// - Stage transitions log to diag. A wedge shows the last stage start.
@MainActor
final class QA8UtilityFileWedgeTests: XCTestCase {

    // MARK: File-load race (decode-stage double)

    func testFastWorkReturnsItsValue() async {
        let outcome = await DictationController.fileLoadOutcome(deadlineSeconds: 5, isLive: { true }) { "transcript" }
        guard case .value(let value) = outcome else {
            return XCTFail("expected .value, got \(outcome)")
        }
        XCTAssertEqual(value, "transcript")
    }

    func testThrowingWorkReturnsFailed() async {
        struct Boom: Error {}
        let outcome = await DictationController.fileLoadOutcome(deadlineSeconds: 5, isLive: { true }) { () throws -> String in
            throw Boom()
        }
        guard case .failed = outcome else {
            return XCTFail("expected .failed, got \(outcome)")
        }
    }

    /// Forced-slow decode double. The work ignores task cancellation. It
    /// sleeps on the thread, like a parked AVAssetReader call. The watchdog
    /// must still resolve at the deadline. The late value must not win.
    func testSlowUncooperativeWorkTimesOutAndLateValueIsDropped() async {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var written = false
            var isWritten: Bool { lock.lock(); defer { lock.unlock() }; return written }
            func markWritten() { lock.lock(); written = true; lock.unlock() }
        }
        let box = Box()
        let started = Date()
        let outcome = await DictationController.fileLoadOutcome<String>(deadlineSeconds: 0.1, isLive: { true }) {
            Thread.sleep(forTimeInterval: 0.6)
            box.markWritten()
            return "late transcript"
        }
        guard case .timedOut = outcome else {
            return XCTFail("expected .timedOut, got \(outcome); a late decode result must never win")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5,
                          "the watchdog must resolve at the deadline, not when the parked work returns")
        // Let the abandoned work run to its late completion. The outcome
        // above already resolved. Nothing may consume the late value.
        let deadline = Date().addingTimeInterval(3)
        while !box.isWritten, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(box.isWritten, "test setup: the abandoned work must finish late")
    }

    /// Cancel during a slow stage. The gate flips dead mid-work. The race
    /// must resolve as cancelled at once, not at the work deadline.
    func testAbandonedJobResolvesCancelledPromptly() async {
        let gate = UtilityFileJobGate()
        let job = gate.begin()
        let started = Date()
        let abandon = Task.detached {
            try? await Task.sleep(nanoseconds: 100_000_000)
            gate.abandonActive()
        }
        let outcome = await DictationController.fileLoadOutcome<String>(deadlineSeconds: nil, isLive: { gate.isLive(job) }) {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return "late transcript"
        }
        _ = abandon
        guard case .cancelled = outcome else {
            return XCTFail("expected .cancelled, got \(outcome)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5,
                          "cancel must free the caller at once, not when the stage ends")
    }

    // MARK: Job gate

    func testGateLiveOnlyForCurrentJob() {
        let gate = UtilityFileJobGate()
        XCTAssertFalse(gate.isActive)
        XCTAssertFalse(gate.abandonActive(), "abandon with no job changes nothing")

        let first = gate.begin()
        XCTAssertTrue(gate.isActive)
        XCTAssertTrue(gate.isLive(first))

        XCTAssertTrue(gate.abandonActive(), "the active job must be abandonable")
        XCTAssertFalse(gate.isLive(first), "an abandoned job is dead")
        XCTAssertFalse(gate.isActive)
        XCTAssertFalse(gate.abandonActive(), "a second abandon finds no job")

        let second = gate.begin()
        XCTAssertNotEqual(second, first)
        XCTAssertFalse(gate.isLive(first), "a stale job stays dead after a new job starts")
        XCTAssertTrue(gate.isLive(second))

        gate.finish(second)
        XCTAssertFalse(gate.isLive(second), "a finished job is not live")
        XCTAssertFalse(gate.isActive)
    }

    // MARK: Honest copies

    func testCancelledCopySaysNothingSaved() {
        let description = DictationController.UtilityFileJobError.cancelled.errorDescription ?? ""
        XCTAssertTrue(description.contains("cancelled"), "the copy must name the cancel: \(description)")
        XCTAssertTrue(description.contains("nothing saved"), "the copy must promise no save: \(description)")
    }

    func testDecodeTimeoutCopyNamesFileBudgetAndNoSave() {
        let description = DictationController.UtilityFileJobError.decodeTimedOut("qa8-speech.aiff").errorDescription ?? ""
        XCTAssertTrue(description.contains("qa8-speech.aiff"), "the copy must name the file: \(description)")
        XCTAssertTrue(description.contains("timed out"), "the copy must name the timeout: \(description)")
        XCTAssertTrue(description.contains("\(Int(DictationController.utilityDecodeBudgetSeconds))"),
                      "the copy must name the budget in seconds: \(description)")
        XCTAssertTrue(description.contains("nothing was saved"), "the copy must promise no save: \(description)")
        XCTAssertGreaterThanOrEqual(DictationController.utilityDecodeBudgetSeconds, 60,
                                     "the decode budget must be generous")
    }

    // MARK: Card cancel state reset

    func testCancelDuringLoadResetsCardAndStaleCompletionCannotWrite() {
        let store = UtilityStore()
        XCTAssertTrue(store.prepareLoad(rejectionMessage: nil))
        let abandonedID = store.fileLoadID
        store.fileName = "qa8-speech.aiff"
        store.fileBusy = true
        store.fileStage = .transcribing

        store.cancelFileLoad()

        XCTAssertFalse(store.fileBusy, "cancel must free the card at once")
        XCTAssertEqual(store.fileStage, .idle)
        XCTAssertEqual(store.fileError, "Transcription cancelled — nothing saved.")
        XCTAssertEqual(store.fileOutput, "", "cancel must not surface a transcript")
        XCTAssertFalse(store.fileLoadStillCurrent(abandonedID),
                       "the abandoned load must lose currency at once")

        // A new load starts. The stale completion must not clear it.
        XCTAssertTrue(store.prepareLoad(rejectionMessage: nil))
        let currentID = store.fileLoadID
        XCTAssertNotEqual(currentID, abandonedID)
        store.fileName = "next.aiff"
        store.fileBusy = true
        store.fileStage = .transcribing

        XCTAssertFalse(store.fileLoadStillCurrent(abandonedID),
                       "a late completion from the abandoned load must be dropped")
        XCTAssertTrue(store.fileLoadStillCurrent(currentID))
        XCTAssertTrue(store.fileBusy, "the stale tail must not clear the new load")
    }

    // MARK: Wiring pins

    private enum Source {
        static let utilityView = read("Habla/UI/UtilityView.swift")
        static let utilityStore = read("Habla/UI/UtilityStore.swift")
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let appDelegate = read("Habla/App/AppDelegate.swift")
        static let decoder = read("Habla/Audio/MediaAudioDecoder.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: String.Encoding.utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// Root-cause pin. The Utility path must register a job with the gate.
    /// `cancel()` must abandon that job before its dictation busy guard.
    /// That guard returned early for Utility jobs (phase stayed idle).
    func testCancelEntryReachesUtilityJobs() {
        XCTAssertEqual(Source.count("utilityFileJobGate.begin()", in: Source.controller), 1,
                       "transcribe(fileURL:) must register its job with the gate")
        XCTAssertEqual(Source.count("func cancelUtilityFileJob()", in: Source.controller), 1)
        // Helper definition plus two callers: cancel() and cancelUtilityFileJob().
        XCTAssertEqual(Source.count("abandonUtilityFileJobIfActive()", in: Source.controller), 3)
        XCTAssertEqual(Source.count("self?.state.controller.cancel()", in: Source.appDelegate), 1,
                       "yap.debug.cancel must keep routing through controller.cancel()")

        guard let cancelStart = Source.controller.range(of: "func cancel() {") else {
            return XCTFail("cancel() not found")
        }
        let cancelBody = String(Source.controller[cancelStart.lowerBound...])
        let abandonAt = cancelBody.range(of: "abandonUtilityFileJobIfActive()")?.lowerBound
        let guardAt = cancelBody.range(of: "guard isBusy || startInFlight")?.lowerBound
        XCTAssertNotNil(abandonAt, "cancel() must abandon a Utility job")
        XCTAssertNotNil(guardAt)
        if let abandonAt, let guardAt {
            XCTAssertTrue(abandonAt < guardAt,
                          "the Utility abandon must run before the busy guard that used to return early")
        }
    }

    func testCardCancelAffordanceAndStaleGuards() {
        // QA9 L2: the Transform and AI action cards join the Transcribe
        // card. Every busy card shows the same Cancel affordance.
        XCTAssertEqual(Source.count("Label(\"Cancel\", systemImage: \"xmark\")", in: Source.utilityView), 3,
                       "each busy card (Transcribe, Transform, AI action) must show a Cancel affordance")
        XCTAssertEqual(Source.count("controller.cancelUtilityFileJob()", in: Source.utilityView), 1,
                       "the card Cancel must abandon the controller job")
        XCTAssertEqual(Source.count("utility.cancelFileLoad()", in: Source.utilityView), 1,
                       "the card Cancel must resolve the card state at once")
        XCTAssertEqual(Source.count("fileLoadStillCurrent(loadID)", in: Source.utilityView), 3,
                       "the stage callback, success tail, and failure tail must all drop a stale load")
        XCTAssertEqual(Source.count("func cancelFileLoad()", in: Source.utilityStore), 1)
        XCTAssertEqual(Source.count("func fileLoadStillCurrent", in: Source.utilityStore), 1)
    }

    func testStageDiagAndDecodeWatchdogWiring() {
        XCTAssertEqual(Source.count("yapdiag(\"utilityFile: decode start", in: Source.controller), 1)
        XCTAssertEqual(Source.count("\"utilityFile: decode done", in: Source.controller), 1)
        XCTAssertEqual(Source.count("yapdiag(\"utilityFile: whisper start", in: Source.controller), 1)
        XCTAssertEqual(Source.count("\"utilityFile: whisper done", in: Source.controller), 1)
        XCTAssertGreaterThanOrEqual(Source.count("utilityDecodeBudgetSeconds", in: Source.controller), 2,
                                    "the decode stage must race against the budget constant")
        XCTAssertEqual(Source.count("deadlineSeconds: Self.utilityDecodeBudgetSeconds", in: Source.controller), 1)
    }

    /// Starvation pin (lane proof). Two decodes parked inside AVAssetReader
    /// on cooperative threads filled a 2-core pool. The watchdog task then
    /// never ran, so the second job wedged with no timeout line. The
    /// Utility decode must run the synchronous decoder off the pool.
    /// The synchronous decoder twin must decode a real WAV end to end.
    /// It carries the Utility decode stage, so a silent no-op fails here.
    func testDecodeBlockingEmitsAudio() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa8-decode-blocking-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                   channels: 1, interleaved: false)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // Scope the writer so the file closes (flushes) before decoding.
        // An open AVAudioFile reads back as header-only, zero frames.
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(4_000)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.1 }
            try file.write(from: buffer)
        }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var buffers = 0
            private(set) var samples = 0
            func add(_ count: Int) { lock.lock(); buffers += 1; samples += count; lock.unlock() }
        }
        let counter = Counter()
        try MediaAudioDecoder.decodeBlocking(url: url) { counter.add(Int($0.frameLength)) }
        XCTAssertGreaterThan(counter.buffers, 0, "decodeBlocking must emit decoded buffers")
        XCTAssertGreaterThan(counter.samples, 0, "decodeBlocking must emit samples")
    }

    func testDecodeRunsOffCooperativePool() {
        XCTAssertEqual(Source.count("static func decodeBlocking", in: Source.decoder), 1,
                       "the decoder needs a synchronous entry for off-pool runs")
        XCTAssertEqual(Source.count("MediaAudioDecoder.decodeBlocking(url: url)", in: Source.controller), 1,
                       "the Utility decode stage must use the blocking entry")
        XCTAssertEqual(Source.count("DispatchQueue.global(qos: .userInitiated).async", in: Source.controller), 1,
                       "the blocking decode must hop to a GCD thread, not a cooperative thread")
    }
}

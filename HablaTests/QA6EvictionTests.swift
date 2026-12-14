import XCTest
@testable import Habla

/// QA6 B1: model eviction must never block the main thread. While any
/// generation is in flight (dictation cleanup, transcription, or a warm-up
/// completion), eviction skips. It must not wait on the inference lock.
final class QA6EvictionTests: XCTestCase {

    /// Polls until the generation count clears. A bogus model path fails
    /// fast, so this pins only the pairing: each warm entry must end its
    /// count when it finishes. A leaked count would disable eviction for
    /// the life of the process.
    private func waitsForClear(_ isInFlight: @escaping () -> Bool) -> Bool {
        let cleared = expectation(description: "generation count cleared")
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if !isInFlight() { cleared.fulfill(); return }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return XCTWaiter.wait(for: [cleared], timeout: 25) == .completed
    }

    // MARK: Cleanup model (LlamaEngine)

    func testLlamaEvictionSkipsWhileGenerationInFlight() {
        // Same launch-warm wait as the Whisper tests below (QA10 L3).
        XCTAssertTrue(waitsForClear { LlamaEngine.isGenerationInFlight },
                      "no warm generation may still hold the counter")
        XCTAssertFalse(LlamaEngine.isGenerationInFlight)
        LlamaEngine.beginGeneration()
        XCTAssertTrue(LlamaEngine.isGenerationInFlight)
        XCTAssertFalse(LlamaEngine.evictCachedModel(),
                       "eviction must skip, not block, while a generation runs")
        LlamaEngine.endGeneration()
        XCTAssertFalse(LlamaEngine.isGenerationInFlight)
    }

    func testLlamaEvictionRunsAfterLastGenerationEnds() {
        XCTAssertTrue(waitsForClear { LlamaEngine.isGenerationInFlight },
                      "no warm generation may still hold the counter")
        LlamaEngine.beginGeneration()
        LlamaEngine.beginGeneration()
        LlamaEngine.endGeneration()
        XCTAssertTrue(LlamaEngine.isGenerationInFlight,
                      "one generation still runs, so eviction must still skip")
        XCTAssertFalse(LlamaEngine.evictCachedModel())
        LlamaEngine.endGeneration()
        XCTAssertFalse(LlamaEngine.isGenerationInFlight)
        XCTAssertTrue(LlamaEngine.evictCachedModel(),
                      "no generation in flight: eviction proceeds")
    }

    func testLlamaWarmGenerationEndsItsCount() {
        LlamaEngine.fullWarm(modelPath: "/nonexistent/qa6-warm.bin")
        XCTAssertTrue(waitsForClear { LlamaEngine.isGenerationInFlight })
        XCTAssertFalse(LlamaEngine.isGenerationInFlight)
    }

    func testLlamaPrewarmEndsItsCount() {
        LlamaEngine.prewarm(modelPath: "/nonexistent/qa6-prewarm.bin")
        XCTAssertTrue(waitsForClear { LlamaEngine.isGenerationInFlight })
        XCTAssertFalse(LlamaEngine.isGenerationInFlight)
    }

    // MARK: Speech model (WhisperEngine)

    func testWhisperEvictionSkipsWhileGenerationInFlight() {
        // The test host app warms the speech model at launch; that warm
        // legitimately holds the counter for seconds. Wait it out first,
        // as the warm tests below do (QA10 suite order exposed this).
        XCTAssertTrue(waitsForClear { WhisperEngine.isGenerationInFlight },
                      "no warm generation may still hold the counter")
        XCTAssertFalse(WhisperEngine.isGenerationInFlight)
        WhisperEngine.beginGeneration()
        XCTAssertTrue(WhisperEngine.isGenerationInFlight)
        XCTAssertFalse(WhisperEngine.evictCachedContext(),
                       "eviction must skip, not block, while a generation runs")
        WhisperEngine.endGeneration()
        XCTAssertFalse(WhisperEngine.isGenerationInFlight)
    }

    func testWhisperEvictionRunsAfterLastGenerationEnds() {
        XCTAssertTrue(waitsForClear { WhisperEngine.isGenerationInFlight },
                      "no warm generation may still hold the counter")
        WhisperEngine.beginGeneration()
        WhisperEngine.beginGeneration()
        WhisperEngine.endGeneration()
        XCTAssertTrue(WhisperEngine.isGenerationInFlight,
                      "one generation still runs, so eviction must still skip")
        XCTAssertFalse(WhisperEngine.evictCachedContext())
        WhisperEngine.endGeneration()
        XCTAssertFalse(WhisperEngine.isGenerationInFlight)
        XCTAssertTrue(WhisperEngine.evictCachedContext(),
                      "no generation in flight: eviction proceeds")
    }

    func testWhisperWarmGenerationEndsItsCount() {
        WhisperEngine.warmContext(at: "/nonexistent/qa6-warm.bin")
        XCTAssertTrue(waitsForClear { WhisperEngine.isGenerationInFlight })
        XCTAssertFalse(WhisperEngine.isGenerationInFlight)
    }
}

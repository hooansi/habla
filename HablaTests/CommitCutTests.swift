import XCTest
@testable import Habla

/// Mid-recording commit cuts: a piece may only be cut at a genuine pause, never
/// through speech, and never right at the live edge. Synthetic level fixtures -
/// the cut logic reads 100 ms RMS windows only, so constant-level segments are
/// faithful inputs.
final class CommitCutTests: XCTestCase {
    private let rate = 16_000.0

    /// Build audio from (seconds, RMS level) segments. Alternating signs keep the
    /// window RMS exactly at the requested level with no DC offset.
    private func audio(_ segments: [(Double, Float)]) -> [Float] {
        var out: [Float] = []
        for (seconds, level) in segments {
            let n = Int(seconds * rate)
            for i in 0..<n { out.append(i % 2 == 0 ? level : -level) }
        }
        return out
    }

    private let speech: Float = 0.1
    private let silence: Float = 0.0005

    func testCutLandsInsideRealPause() {
        // 10s speech, 1s pause, 8s speech; target 12s searches 9-15s.
        let a = audio([(10, speech), (1, silence), (8, speech)])
        let cut = WhisperEngine.commitCutIndex(in: a, sampleRate: rate, targetSeconds: 12)
        let lo = Int(10 * rate), hi = Int(11 * rate)
        XCTAssertNotNil(cut)
        if let cut { XCTAssertTrue((lo...hi).contains(cut), "cut at \(Double(cut) / rate)s, pause is 10-11s") }
    }

    func testContinuousSpeechDefers() {
        let a = audio([(20, speech)])
        XCTAssertNil(WhisperEngine.commitCutIndex(in: a, sampleRate: rate, targetSeconds: 12))
    }

    func testBriefDipIsNotAPause() {
        // A single 100 ms dip between syllables must not become a cut.
        let a = audio([(10, speech), (0.1, silence), (8, speech)])
        XCTAssertNil(WhisperEngine.commitCutIndex(in: a, sampleRate: rate, targetSeconds: 10))
    }

    func testPauseAtLiveEdgeDefers() {
        // Cut candidate would leave < 1s after it: too close to the live edge.
        let a = audio([(10, speech), (0.5, silence), (0.6, speech)])
        XCTAssertNil(WhisperEngine.commitCutIndex(in: a, sampleRate: rate, targetSeconds: 10.2))
    }

    func testContextTailCapsAndSnapsToWord() {
        let words = (0..<60).map { "word\($0)" }.joined(separator: " ")
        let tail = WhisperEngine.commitContextTail(words)
        XCTAssertLessThanOrEqual(tail.count, 160)
        XCTAssertTrue(words.hasSuffix(tail))
        XCTAssertFalse(tail.hasPrefix(" "))
        // Starts on a whole word, not mid-word.
        XCTAssertTrue(tail.hasPrefix("word"), "tail starts mid-word: \(tail.prefix(12))")
    }

    func testContextTailShortTextUnchanged() {
        XCTAssertEqual(WhisperEngine.commitContextTail("Hello world."), "Hello world.")
        XCTAssertEqual(WhisperEngine.commitContextTail(""), "")
    }
}

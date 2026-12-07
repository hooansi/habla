#if DEBUG
import XCTest
@testable import Habla

@MainActor
final class FakeMicFeedTests: XCTestCase {
    /// One pass over about 8 s: silent lead-in, clear speech, quiet gaps,
    /// and a jagged dot shape at the loudest moment (never a solid block).
    func testFeedSpeechShape() {
        let feed = FakeMicFeed(seed: 7)
        var levels: [Float] = []
        var bestLevel: Float = 0
        var bestRaw: [Float] = []
        for _ in 0..<180 {
            feed.nextChunk()
            levels.append(feed.level)
            if feed.level > bestLevel {
                bestLevel = feed.level
                bestRaw = feed.spectrum.raw
            }
        }
        XCTAssertTrue(levels.prefix(6).allSatisfy { $0 < 0.05 }, "lead-in must be silent")
        XCTAssertGreaterThan(bestLevel, 0.3)
        XCTAssertTrue(levels.dropFirst(20).contains { $0 < 0.1 }, "phrase gaps must go quiet")
        XCTAssertEqual(bestRaw.count, 26)
        XCTAssertGreaterThan(bestRaw.max() ?? 0, 0.3)
        XCTAssertTrue(bestRaw.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })

        let heights = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: bestRaw, level: bestLevel, recording: true))
        XCTAssertGreaterThanOrEqual(heights.max() ?? 0, 2)
        XCTAssertLessThanOrEqual(heights.min() ?? 99, 1)
    }

    /// Stop zeroes the outputs, so visuals fall flat at once.
    func testStopZeroesOutputs() {
        let feed = FakeMicFeed(seed: 3)
        for _ in 0..<60 { feed.nextChunk() }
        feed.stop()
        XCTAssertEqual(feed.level, 0)
        XCTAssertTrue(feed.spectrum.whitened.allSatisfy { $0 == 0 })
        XCTAssertTrue(feed.spectrum.raw.allSatisfy { $0 == 0 })
        XCTAssertFalse(feed.isRunning)
    }

    /// Low energy speaks more softly than full energy on the same seed.
    func testEnergyScalesLoudness() {
        func peak(_ energy: Double) -> Float {
            let feed = FakeMicFeed(seed: 5)
            feed.energy = energy
            return (0..<140).reduce(Float(0)) { best, _ in feed.nextChunk(); return max(best, feed.level) }
        }
        XCTAssertLessThan(peak(0.2), peak(1.0))
    }
}
#endif

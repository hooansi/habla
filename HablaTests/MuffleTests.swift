import AVFoundation
import XCTest
@testable import Habla

final class MuffleTests: XCTestCase {

    @MainActor
    func testMuffleDefaultsOnAndPersists() {
        let suite = "com.whoansi.habla.muffle-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.mufflePlayback, "Muffle ships on by default")
        settings.mufflePlayback = false
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.mufflePlayback, "Turning muffle off persists")
    }

    @MainActor
    func testSettingsSavedBeforeMuffleLoadWithMuffleOn() throws {
        let suite = "com.whoansi.habla.muffle-legacy-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Write a snapshot with no muffle key, as an older version saved it.
        let settings = AppSettings(defaults: defaults)
        let data = try JSONEncoder().encode(settings.snapshot())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "mufflePlayback")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        defaults.set(legacy, forKey: "com.whoansi.habla.settings")

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.mufflePlayback, "A file with no muffle key loads with muffle on")
    }

    func testRecoveryDecision() {
        // Parked at the voice rate with nothing playing and no voice mic: lift.
        XCTAssertTrue(SystemMuffle.isRecovered(rate: 16000, channels: 1, outputRunning: false, micVoiceActive: false))
        // Music still playing at the voice rate: keep holding.
        XCTAssertFalse(SystemMuffle.isRecovered(rate: 16000, channels: 1, outputRunning: true, micVoiceActive: false))
        // A voice mic still running always holds, even when the output looks idle.
        XCTAssertFalse(SystemMuffle.isRecovered(rate: 44100, channels: 2, outputRunning: false, micVoiceActive: true))
        // Music link back: lift.
        XCTAssertTrue(SystemMuffle.isRecovered(rate: 44100, channels: 2, outputRunning: true, micVoiceActive: false))
    }

    func testProcessorDullsHighFrequencyAtFullDepth() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        func runRMS(depth: Float) throws -> Float {
            let processor = MuffleProcessor()
            processor.configure(rate: 48000, channels: 2)
            processor.depth = depth
            let frames: AVAudioFrameCount = 8192
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let lists = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            for channel in 0..<2 {
                let samples = try XCTUnwrap(lists[channel].mData).assumingMemoryBound(to: Float.self)
                for frame in 0..<Int(frames) {
                    samples[frame] = sin(2 * Float.pi * 8000 * Float(frame) / 48000) * 0.5
                }
            }
            // In place is safe: each sample is read before it is written.
            processor.process(input: buffer.audioBufferList, output: buffer.mutableAudioBufferList)
            // Judge the settled tail, past the filter's first frames.
            var sum: Float = 0
            var count = 0
            let tail = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)[0]
            let samples = try XCTUnwrap(tail.mData).assumingMemoryBound(to: Float.self)
            for frame in 6000..<Int(frames) {
                sum += samples[frame] * samples[frame]
                count += 1
            }
            return sqrt(sum / Float(count))
        }
        let open = try runRMS(depth: 0)
        let muffled = try runRMS(depth: 1)
        XCTAssertGreaterThan(open, 0.3)
        XCTAssertLessThan(muffled, open * 0.35, "Full muffle cuts an 8 kHz tone to under a third")
    }
}

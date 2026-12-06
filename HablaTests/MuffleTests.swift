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

    func testProcessorKeepsBodyAtVoiceRate() throws {
        // On the Bluetooth voice link the callback runs at 16 kHz. A 440 Hz tone is
        // the body of the music: fully muffled it must stay clearly present, or the
        // user hears the music vanish. Guards the filter-rate fix (the processor
        // once computed its cutoffs for 48 kHz while running at 16 kHz, which
        // pulled the 1000 Hz ceiling down to ~333 Hz) and the duck level.
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let processor = MuffleProcessor()
        processor.configure(rate: 16000, channels: 1)
        processor.depth = 1
        let frames: AVAudioFrameCount = 8192
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let samples = try XCTUnwrap(list[0].mData).assumingMemoryBound(to: Float.self)
        for frame in 0..<Int(frames) {
            samples[frame] = sin(2 * Float.pi * 440 * Float(frame) / 16000) * 0.5
        }
        processor.process(input: buffer.audioBufferList, output: buffer.mutableAudioBufferList)
        var sum: Float = 0
        var count = 0
        for frame in 6000..<Int(frames) {
            sum += samples[frame] * samples[frame]
            count += 1
        }
        let muffledRMS = sqrt(sum / Float(count))
        // Open 440 Hz at 0.5 amplitude has RMS ~0.354. Demand at least ~40% of it.
        XCTAssertGreaterThan(muffledRMS, 0.14, "Muffled body tone stays present at voice rate (got \(muffledRMS))")
        XCTAssertLessThan(muffledRMS, 0.36, "Muffle still ducks the tone (got \(muffledRMS))")
    }

    func testDepthSlewsSmoothlyTowardTarget() throws {
        // The ease must move inside the IO callback, not in 30 Hz timer steps:
        // set the target and confirm the live depth approaches it gradually.
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let processor = MuffleProcessor()
        processor.configure(rate: 48000, channels: 1)
        let frames: AVAudioFrameCount = 512
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        func block() {
            processor.process(input: buffer.audioBufferList, output: buffer.mutableAudioBufferList)
        }
        processor.depthTarget = 1
        block()
        XCTAssertGreaterThan(processor.depth, 0.01, "Depth starts moving at once")
        XCTAssertLessThan(processor.depth, 0.3, "Depth must not jump: one block is a small step, not the whole ramp")
        for _ in 0..<200 { block() }   // ~2.1 s of audio
        XCTAssertGreaterThan(processor.depth, 0.98, "Depth settles at the target")
        processor.depthTarget = 0
        for _ in 0..<200 { block() }
        XCTAssertLessThan(processor.depth, 0.02, "Depth settles back at zero")
    }

    func testMusicLinkDetection() {
        XCTAssertTrue(SystemMuffle.isMusicLink(rate: 44100, channels: 2))
        XCTAssertTrue(SystemMuffle.isMusicLink(rate: 48000, channels: 2))
        XCTAssertFalse(SystemMuffle.isMusicLink(rate: 16000, channels: 1), "Voice link is not the music link")
        XCTAssertFalse(SystemMuffle.isMusicLink(rate: 44100, channels: 1), "Mono at a music rate is not stereo music link")
        XCTAssertFalse(SystemMuffle.isMusicLink(rate: 24000, channels: 2))
    }

    func testRouteSignatureTracksProfileFlip() {
        func output(rate: Double, channels: Int) -> SystemMuffle.OutputInfo {
            SystemMuffle.OutputInfo(uid: "buds", name: "Buds", isBluetooth: true,
                                    nominalRate: rate, physicalRate: rate, channels: channels, isRunning: true)
        }
        XCTAssertEqual(SystemMuffle.signature(output(rate: 44100, channels: 2)),
                       SystemMuffle.signature(output(rate: 44100, channels: 2)))
        XCTAssertNotEqual(SystemMuffle.signature(output(rate: 44100, channels: 2)),
                          SystemMuffle.signature(output(rate: 16000, channels: 1)),
                          "The music-to-voice flip must change the signature so the replay rebuilds")
    }
}

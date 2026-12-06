import XCTest
import AVFoundation
@testable import Habla

/// True end-to-end inference test: feeds synthesized speech ("Hello world. This is a test of
/// the whisper engine.") through WhisperEngine with the tiny English model. Skips cleanly when
/// the fixtures aren't present, so CI without the 75MB model still passes.
final class WhisperEngineTests: XCTestCase {
    private var modelsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Habla/Models")
    }

    /// Exercises the 48kHz -> 16kHz converter branch of append(), i.e. the path REAL
    /// microphone input takes (the 16k test below bypasses conversion entirely).
    func testTranscribes48kHzInputThroughConverter() async throws {
        try await runEngine(audio: "whisper-test-48k.caf")
    }

    func testTranscribesSynthesizedSpeech() async throws {
        try await runEngine(audio: "whisper-test.caf")
    }

    private func runEngine(audio fixture: String) async throws {
        let modelURL = modelsDir.appendingPathComponent("ggml-tiny.en.bin")
        let audioURL = modelsDir.appendingPathComponent(fixture)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: modelURL.path)
                          && FileManager.default.fileExists(atPath: audioURL.path),
                          "whisper fixtures not installed")

        let engine = WhisperEngine(modelURL: modelURL, modelName: "Tiny (test)")
        let available = await engine.isAvailable()
        XCTAssertTrue(available)

        try await engine.beginSession(localeIdentifier: "en_US") { _ in }

        let file = try AVAudioFile(forReading: audioURL)
        let chunk = AVAudioFrameCount(4096)
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            engine.append(buffer)
        }

        let text = try await engine.endSession()
        let lower = text.lowercased()
        // Tiny model on synthesized speech: exact wording can drift, but the anchors must land.
        XCTAssertTrue(lower.contains("hello"), "transcript was: \(text)")
        XCTAssertTrue(lower.contains("test"), "transcript was: \(text)")
    }
}

/// Mid-recording commit, end to end: a ~50 s dictation must commit finished pieces
/// WHILE audio is still arriving (snapshot non-empty before endSession), and the
/// joined result must cover the first and last sentences. Fixture-gated like the
/// tests above: needs the bundled Turbo model plus `whisper-commit-50s.wav`
/// (~50 s of 16 kHz mono speech whose first sentence names a quick brown fox and
/// whose last says the computation is roughly the same) in the Models folder.
final class WhisperCommitEndToEndTests: XCTestCase {
    func testLongDictationCommitsDuringRecording() async throws {
        let modelsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Habla/Models")
        let modelURL = modelsDir.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin")
        let audioURL = modelsDir.appendingPathComponent("whisper-commit-50s.wav")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: modelURL.path)
                          && FileManager.default.fileExists(atPath: audioURL.path),
                          "whisper commit fixtures not installed")

        let engine = WhisperEngine(modelURL: modelURL, modelName: "Turbo (test)")
        try await engine.beginSession(localeIdentifier: "en_US") { _ in }

        let file = try AVAudioFile(forReading: audioURL)
        let chunk = AVAudioFrameCount(4096)
        func feed(seconds: Double) throws {
            let target = AVAudioFramePosition(seconds * file.fileFormat.sampleRate)
            while file.framePosition < min(target, file.length) {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
                try file.read(into: buffer, frameCount: chunk)
                if buffer.frameLength == 0 { break }
                engine.append(buffer)
            }
        }

        // First 20 s in: a commit (trigger 15 s, cut near 12 s) must land while the
        // session is still recording. Poll generously - a cold Core ML encoder pays
        // a one-time specialization on its first encode.
        try feed(seconds: 20)
        var committed = ""
        for _ in 0..<150 where committed.isEmpty {
            try await Task.sleep(nanoseconds: 200_000_000)
            committed = engine.committedTextSnapshot
        }
        XCTAssertTrue(committed.lowercased().contains("quick brown fox"),
                      "no mid-recording commit after 30 s; snapshot: \(committed)")

        try feed(seconds: 60)
        let text = try await engine.endSession()
        let lower = text.lowercased()
        XCTAssertTrue(lower.contains("quick brown fox"), "head missing: \(text.prefix(120))")
        XCTAssertTrue(lower.contains("roughly the same"), "tail missing: \(text.suffix(120))")
        // The committed prefix is a verbatim head of the final transcript (the
        // controller's early-classify overlap depends on this identity).
        XCTAssertTrue(text.hasPrefix(committed), "final does not start with committed prefix")
    }
}

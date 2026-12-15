import XCTest
@testable import Habla

/// QA regression group: dictation safety.
/// 1. Near-silent noise must not hallucinate delivered text.
/// 2. A recording must stop itself: no-voice stop, hard maximum.
/// 3. Review: Esc discards; discarded text never reaches History.
/// 4. Panel digit keys switch modes; the compact pill shows Paused.
@MainActor
final class DictationSafetyTests: XCTestCase {

    // MARK: Synthetic buffers (deterministic)

    /// Small deterministic PRNG so the level shapes never flake.
    private func noiseSamples(count: Int, amplitude: Float, seed: UInt64) -> [Float] {
        var state = seed == 0 ? 1 : seed
        return (0..<count).map { _ in
            state &*= 6364136223846793005
            state &+= 1442695040888963407
            let unit = Float((state >> 40) & 0xFFFF) / Float(0xFFFF)   // 0...1
            return (unit * 2 - 1) * amplitude
        }
    }

    private func analysis(of audio: [Float]) -> SpeechEnhancer.Analysis {
        SpeechEnhancer.analyze(audio, sampleRate: 16_000)
    }

    /// Constant room noise at RMS ~0.029 for 10 s: loud enough to pass the old
    /// absolute peak gate, but with no speech shape (flat envelope, at its floor).
    private func constantNoise() -> [Float] {
        noiseSamples(count: 160_000, amplitude: 0.05, seed: 42)
    }

    /// 10 s with a quiet floor and two 1 s tone bursts at speech level.
    private func speechBursts(amplitude: Float = 0.15) -> [Float] {
        var audio = noiseSamples(count: 160_000, amplitude: 0.002, seed: 7)
        for burstStart in [32_000, 96_000] {
            for i in burstStart..<(burstStart + 16_000) {
                audio[i] += amplitude * sin(2 * .pi * 220 * Float(i) / 16_000)
            }
        }
        return audio
    }

    // MARK: 1. Silence gate

    func testConstantNoiseHasNoSpeechEvidence() {
        let audio = constantNoise()
        let a = analysis(of: audio)
        XCTAssertGreaterThanOrEqual(WhisperEngine.peakWindowRMS(audio), WhisperEngine.silenceRMS,
                                     "precondition: the noise passes the old absolute gate")
        XCTAssertFalse(WhisperEngine.confidentSpeechEvidence(
            peak: WhisperEngine.peakWindowRMS(audio), analysis: a))
    }

    func testSpeechBurstsHaveConfidentEvidence() {
        let audio = speechBursts()
        XCTAssertTrue(WhisperEngine.confidentSpeechEvidence(
            peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    func testQuietButRealSpeechHasConfidentEvidence() {
        // Whisper-quiet tone (RMS ~0.007) clearly above its own floor for 3 s.
        let audio = speechBursts(amplitude: 0.01)
        let a = analysis(of: audio)
        XCTAssertTrue(WhisperEngine.quietButReal(a), "precondition: the quiet tone reads as real")
        XCTAssertTrue(WhisperEngine.confidentSpeechEvidence(
            peak: WhisperEngine.peakWindowRMS(audio), analysis: a),
                      "quiet real speech must pass the gate")
    }

    func testStockPhraseLoopFromNoiseIsDropped() {
        let audio = constantNoise()
        let loop = "Thank you. Thank you. Thank you. Thank you. Thank you."
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: loop, peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    func testStockPhraseLoopIsDroppedEvenWithSpeechEvidence() {
        // The identical-repetition loop discards unconditionally (existing policy);
        // it must be judged before collapseRepetitions hides it.
        let audio = speechBursts()
        let loop = "Thank you. Thank you. Thank you. Thank you. Thank you."
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: loop, peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    func testSingleStockPhraseFromNoiseIsDropped() {
        let audio = constantNoise()
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "Thank you.", peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    func testSpokenStockPhraseWithSpeechEvidenceSurvives() {
        let audio = speechBursts()
        XCTAssertFalse(WhisperEngine.silenceGuardDrops(
            text: "Thank you.", peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)),
                       "a real spoken thank-you is dictation, not a hallucination")
    }

    func testRealSentenceFromConstantNoiseIsDropped() {
        // QA15 deliberate pin change: the guard used to judge only stock
        // phrases, so a fluent invented sentence from noise was delivered.
        // Any decoded text with no confident speech evidence now drops.
        let audio = constantNoise()
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "The meeting moved to Tuesday afternoon.",
            peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    // MARK: QA15 gate evidence (measured lane shapes)

    /// An evidence shape with no audio behind it. Only the measured
    /// percentiles matter to the gate.
    private func qa15Analysis(floor: Float, speech: Float, active: Double) -> SpeechEnhancer.Analysis {
        SpeechEnhancer.Analysis(windowRMS: [], noiseFloor: floor, speechLevel: speech,
                                activeSeconds: active)
    }

    func testNoise90ShapeDropsAnyText() {
        // QA15 noise90.wav: 90 s constant noise. Peak 0.0637, floor 0.0588,
        // speech 0.0615, active 0.0 s. The engine returned a repeated-word
        // chant. Any text shape must drop on this evidence.
        let a = qa15Analysis(floor: 0.0588, speech: 0.0615, active: 0)
        XCTAssertFalse(WhisperEngine.confidentSpeechEvidence(peak: 0.0637, analysis: a))
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "So, So, So. So,", peak: 0.0637, analysis: a))
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "The meeting moved to Tuesday afternoon.", peak: 0.0637, analysis: a),
            "a fluent invention drops too, not only stock phrases")
    }

    func testQA14ShapeChantIsDropped() {
        // QA15 qa14shape107.wav: peak 0.1067, floor 0.0393, active 2.7 s in
        // 107 s. The speech percentile sits under 3x the floor, so the loud
        // clause fails on its third term. The engine returned a chant.
        let a = qa15Analysis(floor: 0.0393, speech: 0.07, active: 2.7)
        XCTAssertFalse(WhisperEngine.confidentSpeechEvidence(peak: 0.1067, analysis: a))
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "So, So. So. So. So", peak: 0.1067, analysis: a))
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "The meeting moved to Tuesday afternoon.", peak: 0.1067, analysis: a))
    }

    func testLoudSpeechKeepsAnyText() {
        // QA15 loud speech leg: peak 0.109, active 6.0 s above a low floor.
        let a = qa15Analysis(floor: 0.004, speech: 0.05, active: 6.0)
        XCTAssertTrue(WhisperEngine.confidentSpeechEvidence(peak: 0.109, analysis: a))
        XCTAssertFalse(WhisperEngine.silenceGuardDrops(
            text: "The meeting moved to Tuesday afternoon.", peak: 0.109, analysis: a),
            "loud real speech is kept verbatim")
    }

    func testQuietButRealKeepsAnyText() {
        // QA15 quiet leg: peak under the absolute gate, kept by the
        // quietButReal clause. Preserve that clause exactly.
        let audio = speechBursts(amplitude: 0.01)
        let a = analysis(of: audio)
        XCTAssertTrue(WhisperEngine.quietButReal(a), "precondition: quiet speech reads as real")
        XCTAssertFalse(WhisperEngine.silenceGuardDrops(
            text: "The meeting moved to Tuesday afternoon.",
            peak: WhisperEngine.peakWindowRMS(audio), analysis: a),
            "quiet real speech must pass the general gate")
    }

    func testSparseSpeechKeepsSegmentEvidence() {
        // 270 s at a quiet floor with one 20 s loud burst (130-150 s).
        // Whole-session percentiles dilute the burst (under 8 percent of
        // windows), but one segment carries it on its own measure. The
        // joined-result judge must not undo that piece.
        var audio = noiseSamples(count: 270 * 16_000, amplitude: 0.002, seed: 11)
        for i in (130 * 16_000)..<(150 * 16_000) {
            audio[i] += 0.15 * sin(2 * .pi * 220 * Float(i) / 16_000)
        }
        XCTAssertFalse(WhisperEngine.confidentSpeechEvidence(
            peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)),
            "precondition: whole-session evidence dilutes away")
        XCTAssertTrue(WhisperEngine.anySegmentEvidence(audio),
                      "one segment carries the burst on its own measure")
    }

    func testJoinedResultGateSegmentRescueAndLoop() {
        let sentence = "The meeting moved to Tuesday afternoon."
        XCTAssertFalse(WhisperEngine.joinedResultDrops(
            sentence, wholeEvidence: false, segmentEvidence: true),
            "segment evidence rescues sparse real speech at the joined judge")
        XCTAssertTrue(WhisperEngine.joinedResultDrops(
            sentence, wholeEvidence: false, segmentEvidence: false))
        XCTAssertTrue(WhisperEngine.joinedResultDrops(
            "Thank you. Thank you. Thank you. Thank you. Thank you.",
            wholeEvidence: true, segmentEvidence: true),
            "the loop half stays unconditional at the joined judge")
    }

    func testIdenticalWordChantDropsEvenWithEvidence() {
        // Defense in depth: the QA15 chant word repeated alone is a loop,
        // even on a clip that carries speech evidence. The first segment
        // ("So, So") used to defeat the identical-segment loop check.
        let audio = speechBursts()
        XCTAssertTrue(WhisperEngine.silenceGuardDrops(
            text: "So, so, so, so, so.",
            peak: WhisperEngine.peakWindowRMS(audio), analysis: analysis(of: audio)))
    }

    // MARK: 2. Auto-stop

    func testNoVoiceStopsLongBeforeHardMaximum() {
        // QA shape: 63 s of noise, default settings (both user limits off).
        let reason = DictationController.autoStopReason(
            elapsed: 63, isPaused: false, rawVoice: false,
            userMaxDuration: 0, userSilence: 0, secondsSinceVoice: 63)
        XCTAssertEqual(reason, .noVoice)
    }

    func testNoVoiceStopWaitsItsWindow() {
        let reason = DictationController.autoStopReason(
            elapsed: 5, isPaused: false, rawVoice: false,
            userMaxDuration: 0, userSilence: 0, secondsSinceVoice: 5)
        XCTAssertNil(reason, "a user may gather their thoughts before speaking")
    }

    func testVoicePresenceKeepsRecording() {
        let reason = DictationController.autoStopReason(
            elapsed: 120, isPaused: false, rawVoice: true,
            userMaxDuration: 0, userSilence: 0, secondsSinceVoice: 120)
        XCTAssertNil(reason)
    }

    func testHardMaximumAppliesWhenUserLimitIsOff() {
        let cap = DictationController.hardMaximumRecordingSeconds
        XCTAssertEqual(cap, 300)
        let reason = DictationController.autoStopReason(
            elapsed: cap, isPaused: false, rawVoice: true,
            userMaxDuration: 0, userSilence: 0, secondsSinceVoice: 0)
        XCTAssertEqual(reason, .maximum)
    }

    func testUserMaximumStillWins() {
        let reason = DictationController.autoStopReason(
            elapsed: 60, isPaused: false, rawVoice: true,
            userMaxDuration: 60, userSilence: 0, secondsSinceVoice: 0)
        XCTAssertEqual(reason, .maximum)
    }

    func testUserSilenceStopUnchanged() {
        let reason = DictationController.autoStopReason(
            elapsed: 30, isPaused: false, rawVoice: true,
            userMaxDuration: 0, userSilence: 5, secondsSinceVoice: 5)
        XCTAssertEqual(reason, .silence)
    }

    // MARK: Raw voice evidence (pre-gain envelope)

    func testConstantDeviceNoiseHasNoRawVoice() {
        // VM lane shape: raw peak 0.0060, flat envelope at its own floor.
        let stats = RawLevelStats(peak: 0.0060, floor: 0.0040, peak92: 0.0052, activeSeconds: 0,
                                  durationSeconds: 24, densestWindowActiveSeconds: 0)
        XCTAssertFalse(DictationController.rawVoicePresent(stats))
    }

    func testQuietSpeechHasRawVoiceByEnvelope() {
        // Whisper-quiet speech: peaks under the loud clause, but levels
        // rise clearly above the room floor for seconds at a time.
        let stats = RawLevelStats(peak: 0.012, floor: 0.0015, peak92: 0.006, activeSeconds: 2.0,
                                  durationSeconds: 6, densestWindowActiveSeconds: 2.0)
        XCTAssertTrue(DictationController.rawVoicePresent(stats))
    }

    func testOneLoudMomentIsRawVoice() {
        // A loud stretch in a long hold: percentiles stay at the floor, so
        // the loud clause carries it. QA13 deliberate pin change: the loud
        // clause now also needs sustained active time. A loud moment with
        // only a spike of active time is noise evidence, not speech: see
        // testSpikeOnlyNoiseHasNoRawVoice. Real loud speech sustains.
        // QA14 deliberate pin change: the loud stretch must also be
        // sustained in time. Density alone fails here (1.2 s in 30 s).
        // The burst term carries it: 1.2 s of active time sits inside
        // one 5 s window. Scattered active time at the same total
        // fails. See testLongNoiseDitherHasNoRawVoice.
        let stats = RawLevelStats(peak: 0.05, floor: 0.001, peak92: 0.002, activeSeconds: 1.2,
                                  durationSeconds: 30, densestWindowActiveSeconds: 1.2)
        XCTAssertTrue(DictationController.rawVoicePresent(stats),
                      "a concentrated loud burst is voice, percentiles at the floor or not")
    }

    func testSpikeOnlyNoiseHasNoRawVoice() {
        // QA13 shape: one noise spike (raw peak 0.0339 in the diag) over a
        // flat floor. The peak crosses the loud line, but no sustained
        // evidence stands behind it: the envelope sits at the floor and
        // active time is one spike. The gate must hold; whisper invents
        // fluent text from exactly this shape.
        let stats = RawLevelStats(peak: 0.0339, floor: 0.0040, peak92: 0.0050, activeSeconds: 0.05,
                                  durationSeconds: 20, densestWindowActiveSeconds: 0.05)
        XCTAssertFalse(DictationController.rawVoicePresent(stats),
                       "a single spike with no sustained activity is not voice evidence")
    }

    func testLoudFlatNoiseHasNoRawVoice() {
        // Constant loud noise: the peak is high all session, the envelope
        // never rises above its own floor, and no buffer clears the active
        // gate (2.5x the floor). Loud alone is not voice.
        let stats = RawLevelStats(peak: 0.06, floor: 0.045, peak92: 0.05, activeSeconds: 0,
                                  durationSeconds: 10, densestWindowActiveSeconds: 0)
        XCTAssertFalse(DictationController.rawVoicePresent(stats),
                       "loud flat noise carries no envelope and no active time")
    }

    func testLongNoiseDitherHasNoRawVoice() {
        // QA14 shape: a 107 s noise-only dictation. Raw peak 0.1027
        // crosses the loud line. Active time totals 2.7 s over the
        // whole session (2.5 percent). The active seconds scatter
        // through the hold. No 5 s window holds 1 s of them. The
        // envelope sits at the floor. Whole-session accumulation
        // passed this shape. Whisper invented 648 characters from it.
        // The loud path now needs sustained density or a burst.
        let stats = RawLevelStats(peak: 0.1027, floor: 0.0030, peak92: 0.0040, activeSeconds: 2.7,
                                  durationSeconds: 107, densestWindowActiveSeconds: 0.15)
        XCTAssertFalse(DictationController.rawVoicePresent(stats),
                       "scattered dither over a long hold is not voice evidence")
    }

    func testLongLoudSustainedSpeechHasRawVoice() {
        // Long loud dictation with real density: 25 s active in 60 s.
        // The envelope stays low because pauses fill the session.
        // The loud path passes on density alone.
        let stats = RawLevelStats(peak: 0.08, floor: 0.002, peak92: 0.004, activeSeconds: 25,
                                  durationSeconds: 60, densestWindowActiveSeconds: 4.0)
        XCTAssertTrue(DictationController.rawVoicePresent(stats),
                      "sustained loud speech over a long session is voice")
    }

    func testShortQuietYesHasRawVoice() {
        // One short quiet word in a short session. The envelope
        // clause carries it, as before. Density is high because
        // the session itself is short.
        let stats = RawLevelStats(peak: 0.012, floor: 0.0015, peak92: 0.006, activeSeconds: 0.8,
                                  durationSeconds: 1.5, densestWindowActiveSeconds: 0.8)
        XCTAssertTrue(DictationController.rawVoicePresent(stats),
                      "a short quiet utterance must still pass the gate")
    }

    func testDensestWindowFindsBurstNotScatter() {
        // The recorder measure behind the QA14 burst term. One active
        // 0.5 s buffer every 10 s scatters: no 5 s window holds 1 s.
        let gate: Float = 0.01
        var scattered: [(rms: Float, seconds: Double)] = []
        for i in 0..<200 {
            scattered.append((rms: i % 20 == 0 ? 0.05 : 0.001, seconds: 0.5))
        }
        XCTAssertLessThan(AudioRecorder.densestWindowActive(scattered, gate: gate), 1.0,
                          "scattered active seconds stay under the burst bar")
        // Twelve active 0.1 s buffers in a row concentrate: 1.2 s of
        // active time inside one window.
        var burst: [(rms: Float, seconds: Double)] = []
        burst.append(contentsOf: (0..<50).map { _ in (rms: Float(0.001), seconds: 0.1) })
        burst.append(contentsOf: (0..<12).map { _ in (rms: Float(0.05), seconds: 0.1) })
        burst.append(contentsOf: (0..<50).map { _ in (rms: Float(0.001), seconds: 0.1) })
        XCTAssertGreaterThanOrEqual(AudioRecorder.densestWindowActive(burst, gate: gate), 1.0,
                                    "a concentrated burst clears the burst bar")
        XCTAssertEqual(AudioRecorder.densestWindowActive([], gate: gate), 0)
    }

    func testSamePeakDecidesByEnvelopeNotPeakAlone() {
        // QA10 shape: two runs at the same raw peak (~0.0071-0.0072) with
        // opposite outcomes. Both peaks sit under the loud clause; the
        // envelope clause decides. Speech-shaped evidence passes.
        let voiced = RawLevelStats(peak: 0.0072, floor: 0.0012, peak92: 0.0050, activeSeconds: 1.2,
                                   durationSeconds: 4, densestWindowActiveSeconds: 1.2)
        XCTAssertTrue(DictationController.rawVoicePresent(voiced),
                      "peak92 clears 3x the floor for a real stretch: voice")
        // Flat evidence at the same peak fails the same gate.
        let flat = RawLevelStats(peak: 0.0071, floor: 0.0030, peak92: 0.0042, activeSeconds: 1.5,
                                 durationSeconds: 4, densestWindowActiveSeconds: 1.5)
        XCTAssertFalse(DictationController.rawVoicePresent(flat),
                       "peak92 under 3x the floor: no voice, whatever the peak")
        // Envelope without duration also fails: under 0.4s active is a blip.
        let blip = RawLevelStats(peak: 0.0072, floor: 0.0012, peak92: 0.0050, activeSeconds: 0.2,
                                 durationSeconds: 4, densestWindowActiveSeconds: 0.2)
        XCTAssertFalse(DictationController.rawVoicePresent(blip),
                       "a sub-0.4s rise is not voice evidence")
    }

    func testAutoStopNeverFiresWhilePaused() {
        let reason = DictationController.autoStopReason(
            elapsed: 9999, isPaused: true, rawVoice: false,
            userMaxDuration: 0, userSilence: 1, secondsSinceVoice: 9999)
        XCTAssertNil(reason)
    }

    // MARK: 3. Review history timing

    func testReviewTextIsSavedOnlyOnCommit() {
        XCTAssertEqual(DictationController.historySaveTiming(
            saveHistory: true, isToolSession: false, textIsEmpty: false, reviewHandled: true),
            .onReviewCommit)
        XCTAssertEqual(DictationController.historySaveTiming(
            saveHistory: true, isToolSession: false, textIsEmpty: false, reviewHandled: false),
            .immediate)
    }

    func testReviewTimingNeverSaves() {
        XCTAssertEqual(DictationController.historySaveTiming(
            saveHistory: false, isToolSession: false, textIsEmpty: false, reviewHandled: true),
            .never)
        XCTAssertEqual(DictationController.historySaveTiming(
            saveHistory: true, isToolSession: true, textIsEmpty: false, reviewHandled: false),
            .never, "scratchpad tool sessions never enter History")
        XCTAssertEqual(DictationController.historySaveTiming(
            saveHistory: true, isToolSession: false, textIsEmpty: true, reviewHandled: false),
            .never)
    }

    // MARK: 4. Digit keys and the compact pill

    func testDigitRowKeysSelectModes() {
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 18, flags: [], heldModifiers: []), 1)
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 19, flags: [], heldModifiers: []), 2)
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 25, flags: [], heldModifiers: []), 9)
    }

    func testKeypadDigitsSelectModes() {
        // Keypad 1...9 keycodes (84 = keypad 2 in the QA report shape).
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 83, flags: [], heldModifiers: []), 1)
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 84, flags: [], heldModifiers: []), 2)
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 92, flags: [], heldModifiers: []), 9)
        XCTAssertNil(DigitKeyTap.digit(forKeyCode: 82, flags: [], heldModifiers: []),
                     "keypad 0 selects no mode and still types")
    }

    func testModifiedDigitsStillType() {
        XCTAssertNil(DigitKeyTap.digit(forKeyCode: 19, flags: [.maskCommand], heldModifiers: []))
        XCTAssertNil(DigitKeyTap.digit(forKeyCode: 19, flags: [.maskShift], heldModifiers: []))
        XCTAssertEqual(DigitKeyTap.digit(forKeyCode: 19, flags: [.maskCommand], heldModifiers: [.maskCommand]), 2,
                       "the held push-to-talk modifier does not block the switch")
    }

    func testCompactPillShowsPaused() {
        XCTAssertEqual(RecordingPanelView.compactStatusLabel(isPaused: true, elapsed: 26), "Paused")
        XCTAssertEqual(RecordingPanelView.compactStatusLabel(isPaused: false, elapsed: 65), "1:05")
    }

    /// The digit tap and Escape key arm when the phase BECOMES .recording (the
    /// panel and its mode chips are already up), not when the speech session
    /// finishes arming seconds later - a digit in that window typed into the
    /// target app instead of switching modes (QA2 shots 020-023).
    func testRecordingHooksArmOnRecordingPhase() {
        XCTAssertTrue(DictationController.armsRecordingHooks(phase: .recording, isPreviewInstance: false))
        XCTAssertFalse(DictationController.armsRecordingHooks(phase: .transcribing, isPreviewInstance: false))
        XCTAssertFalse(DictationController.armsRecordingHooks(phase: .inserting, isPreviewInstance: false))
        XCTAssertFalse(DictationController.armsRecordingHooks(phase: .idle, isPreviewInstance: false))
        XCTAssertFalse(DictationController.armsRecordingHooks(phase: .recording, isPreviewInstance: true),
                       "preview panels are inert and must not arm global key taps")
    }
}

// MARK: Review window keys

@MainActor
final class ReviewWindowSafetyTests: XCTestCase {
    private var window = ReviewWindow.shared

    override func tearDown() {
        window.dismiss(fire: false)
        super.tearDown()
    }

    func testEscapeDiscardsReview() {
        var committed: String?
        var discarded = 0
        window.present(text: "Draft text", appName: "TextEdit",
                       commit: { committed = $0 }, discard: { discarded += 1 })
        window.handleEscape()
        XCTAssertEqual(discarded, 1)
        XCTAssertNil(committed)
        window.handleEscape()
        XCTAssertEqual(discarded, 1, "a second Esc after dismissal does nothing")
    }

    func testCommitDeliversEditedTextOnce() {
        var committed: String?
        var discarded = 0
        window.present(text: "Draft text", appName: "TextEdit",
                       commit: { committed = $0 }, discard: { discarded += 1 })
        window.handleCommit("Edited text")
        XCTAssertEqual(committed, "Edited text")
        XCTAssertEqual(discarded, 0)
        window.handleEscape()
        XCTAssertEqual(discarded, 0, "Esc after commit does nothing")
    }

    func testNewReviewDiscardsSupersededOne() {
        var firstDiscarded = 0
        window.present(text: "First", appName: nil,
                       commit: { _ in }, discard: { firstDiscarded += 1 })
        window.present(text: "Second", appName: nil,
                       commit: { _ in }, discard: {})
        XCTAssertEqual(firstDiscarded, 1, "a superseded review resolves as discarded, not saved")
    }
}

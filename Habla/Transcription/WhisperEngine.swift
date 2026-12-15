import Foundation
import AVFoundation
import whisper

/// Abort handle for whisper_full, read from the C abort callback (ggml polls it
/// during graph compute). Without it a superseded decode runs to completion
/// behind the inference lock. Must outlive the decode; the engine holds it.
final class WhisperAbortFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _aborted = false
    var aborted: Bool { lock.lock(); defer { lock.unlock() }; return _aborted }
    func abort() { lock.lock(); _aborted = true; lock.unlock() }
}

/// The speech engine: whisper.cpp via its Swift package. Audio is converted to
/// 16 kHz mono float as it arrives and buffered. From ~15 s on, finished pieces
/// are cut at real pauses and transcribed during the recording (see
/// INCREMENTAL COMMIT), so endSession only pays for the tail. With no model on
/// disk every session throws `unavailableError` - that is the no-model path.
final class WhisperEngine: @unchecked Sendable {
    /// How a decode searches. Preview and rescue passes stay greedy; the main
    /// pass adapts (beam-5 only when the clip measures noisy).
    enum BeamPolicy { case greedyOnly, adaptive }
    private let modelName: String
    private let modelURL: URL?

    private let lock = NSLock()
    private var samples: [Float] = []
    // INCREMENTAL COMMIT: past ~15s uncommitted, cut a ~12s piece at a genuine
    // pause (commitCutIndex refuses any other cut) and transcribe it now, primed
    // with the committed text tail; endSession pays only for the tail. Needed
    // because the encoder costs the same for 2s as for 30s (padded 30s window:
    // 550ms Metal, 200ms Core ML, measured). Seam discipline from the earlier
    // 14%-divergence measurement on SMALL pieces: 9-15s pieces, silence-only
    // cuts, primed pieces, single pass under the trigger. Guarded by `lock`;
    // inference serialized by `inferenceLock` (one shared context).
    private var committedPieces: [String] = []
    private var committedCount: Int = 0
    private var commitTask: Task<Void, Never>?
    /// Backoff after a deferred/failed commit: samples count below which
    /// maybeStartCommit stays quiet. append() fires ~23x/s, so without this a
    /// pause-free stretch would re-copy and re-scan the whole region per buffer.
    private var commitRetryAtCount = 0
    private static let commitTriggerSeconds: Double = 15
    private static let commitCutTarget: Double = 12
    /// The one abort flag for every in-flight decode (preview, commit, final).
    /// Stop trips it, awaits the decoders, then swaps in a fresh flag for the
    /// tail decode. Recreated per session: a tripped flag never leaks forward.
    private var decodeAbort = WhisperAbortFlag()
    /// Outside stop signal for one file job. The controller hands gate
    /// liveness here. Pass loops consult it between passes (QA13). Nil
    /// on dictation engines. Engines serve one job each. The controller
    /// sets it once before the whisper stage. Guarded by `lock`.
    private var decodeLiveCheck: (@Sendable () -> Bool)?

    func setDecodeLiveCheck(_ check: @escaping @Sendable () -> Bool) {
        lock.lock(); decodeLiveCheck = check; lock.unlock()
    }

    /// One stop decision for every pass boundary: the abort flag stands
    /// or the outside job died. The flag covers dictation stops. The
    /// live check covers file cancels, which never trip this flag.
    static func decodeStopped(abort: WhisperAbortFlag?, isLive: (@Sendable () -> Bool)?) -> Bool {
        if abort?.aborted == true { return true }
        return isLive.map { !$0() } ?? false
    }

    private func decodeStopped(_ abort: WhisperAbortFlag) -> Bool {
        lock.lock(); let check = decodeLiveCheck; lock.unlock()
        return Self.decodeStopped(abort: abort, isLive: check)
    }

    /// The text committed so far this session, joined exactly as endSession will
    /// join it - a verbatim prefix of the final raw transcript. The controller
    /// reads it at stop to start Auto classification on the prefix while the tail
    /// still decodes.
    var committedTextSnapshot: String {
        lock.lock(); defer { lock.unlock() }
        return committedPieces.joined(separator: " ")
    }
    /// The format converter and the input format it was built for, as one optional:
    /// the pair is only ever set and cleared together.
    private var conversion: (converter: AVAudioConverter, from: AVAudioFormat)?
    private var language = "auto"
    private var cancelled = false

    /// Live transcription preview: whisper.cpp has no native streaming, so when enabled we
    /// periodically run inference over the (recent) accumulated audio and publish the partial
    /// text. Costs extra compute while recording; toggleable in Settings. Fixed at init.
    let livePreview: Bool
    /// A Whisper initial-prompt biasing the decoder toward the user's own vocabulary (names,
    /// jargon, brand casings), built by the controller from the active dictionaries. Fixed at
    /// init; passed into every decode pass so the model hears these words in the FIRST place.
    let promptBias: String?
    private var previewTask: Task<Void, Never>?
    /// Retained from beginSession so a long, segmented transcription can publish each
    /// finished segment as it lands instead of going silent for minutes.
    private var sessionUpdate: (@Sendable (TranscriptionUpdate) -> Void)?
    /// Serializes ALL whisper_full calls (preview vs final) - the shared context is not
    /// re-entrant, and endSession must never run while a preview pass is mid-inference.
    private static let inferenceLock = NSLock()

    /// Decodes and warm loads in flight. Guarded by contextLock. Eviction
    /// reads it and skips while it is non-zero. The count rises before
    /// inferenceLock is taken, so a queued decode counts too. Warm entries
    /// nest (the entry counts, then decodeWindow counts again): only zero
    /// against non-zero carries meaning.
    nonisolated(unsafe) private static var inFlightGenerations = 0

    static var isGenerationInFlight: Bool {
        contextLock.lock(); defer { contextLock.unlock() }
        return inFlightGenerations > 0
    }

    static func beginGeneration() {
        contextLock.lock(); defer { contextLock.unlock() }
        inFlightGenerations += 1
    }

    static func endGeneration() {
        contextLock.lock(); defer { contextLock.unlock() }
        if inFlightGenerations > 0 { inFlightGenerations -= 1 }
    }

    /// Peak of the clip most recently handed to the decoder, paired with its SNR by InputHealth.
    nonisolated(unsafe) static var lastMeasuredPeak: Double = 0
    private static let sampleRate: Double = 16_000
    private static let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                    sampleRate: sampleRate,
                                                    channels: 1, interleaved: false)!

    init(modelURL: URL?, modelName: String, livePreview: Bool = false, promptBias: String? = nil) {
        self.modelURL = modelURL
        self.modelName = modelName
        self.livePreview = livePreview
        self.promptBias = promptBias
    }

    /// Shown while the whisper context for this model isn't resident yet - loading the .bin into RAM
    /// takes a few seconds on the first transcribe (or the first after a cooldown eviction), during
    /// which the app looked stuck on "Transcribing…". nil once the model is warm.
    var modelLoadingDetail: String? {
        guard let path = modelURL?.path, Self.cachedPath != path else { return nil }
        return String(localized: "Loading the speech model…")
    }

    private var modelIsOnDisk: Bool {
        guard let modelURL else { return false }
        return FileManager.default.fileExists(atPath: modelURL.path)
    }

    private func unavailableError() -> TranscriptionError {
        .unavailable(modelURL == nil
            ? String(localized: "No speech model is installed. Download one on the AI Models page.")
            : String(localized: "'\(modelName)' isn't downloaded yet. Download it on the AI Models page."))
    }

    func beginSession(localeIdentifier: String,
                      onUpdate: @escaping @Sendable (TranscriptionUpdate) -> Void) async throws {
        guard modelIsOnDisk else { throw unavailableError() }
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        committedPieces.removeAll()
        committedCount = 0
        commitRetryAtCount = 0
        cancelled = false
        decodeAbort = WhisperAbortFlag()
        sessionUpdate = onUpdate
        // whisper wants an ISO 639-1 code; anything unparseable falls back to auto-detect.
        let code = Locale(identifier: localeIdentifier).language.languageCode?.identifier ?? "auto"
        language = code.count == 2 ? code : "auto"
        lock.unlock()

        // Load the model context NOW, in the background, while the user is still speaking -
        // the ~1.5GB cold load then overlaps the dictation instead of stalling the stop button
        // ("running very slow when I hit transcribe"). No-op when already cached.
        if let warmPath = modelURL?.path {
            Task.detached(priority: .userInitiated) {
                WhisperEngine.beginGeneration(); defer { WhisperEngine.endGeneration() }
                // inferenceLock, not just contextLock: sharedContext frees a stale cached
                // context, and without the inference lock that free can land while another
                // whisper_full is decoding on it.
                WhisperEngine.inferenceLock.lock(); defer { WhisperEngine.inferenceLock.unlock() }
                _ = try? WhisperEngine.sharedContext(for: warmPath)
            }
        }

        guard livePreview, let path = modelURL?.path else { return }
        // Preview loop: every ~1.5s transcribe the last <=12s of UNCOMMITTED audio and
        // publish it as volatile text behind the committed (finalized) prefix. Audio a
        // commit already transcribed is never encoded again here.
        previewTask = Task.detached(priority: .utility) { [weak self] in
            var lastCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, !Task.isCancelled else { return }
                self.lock.lock()
                let stop = self.cancelled
                let count = self.samples.count
                let committedBase = self.committedCount
                let committedText = self.committedPieces.joined(separator: " ")
                let windowStart = max(committedBase, count - Int(WhisperEngine.sampleRate * 12))
                let window = stop ? [] : Array(self.samples[windowStart...])
                let lang = self.language
                let bias = self.promptBias
                let abort = self.decodeAbort
                self.lock.unlock()
                guard !stop else { return }
                // Only re-run once at least ~0.6s of new audio arrived and there's enough to say.
                guard count > Int(WhisperEngine.sampleRate), count - lastCount > Int(WhisperEngine.sampleRate * 0.6) else { continue }
                lastCount = count
                // Skip silent windows entirely: no hallucinated pleasantries in the preview,
                // and no wasted inference while the user is just holding the key.
                let previewAnalysis = SpeechEnhancer.analyze(window, sampleRate: WhisperEngine.sampleRate)
                guard WhisperEngine.peakWindowRMS(window) >= WhisperEngine.silenceRMS
                        || WhisperEngine.quietButReal(previewAnalysis) else { continue }
                let conditionedWindow = SpeechEnhancer.enhance(window, analysis: previewAnalysis).audio
                let prompt = WhisperEngine.decodePrompt(
                    glossary: bias,
                    context: committedText.isEmpty ? nil : WhisperEngine.commitContextTail(committedText))
                guard let partial = try? WhisperEngine.transcribe(modelPath: path, audio: conditionedWindow,
                                                                  language: lang, beam: .greedyOnly, initialPrompt: prompt,
                                                                  abortFlag: abort),
                      !partial.isEmpty, !Task.isCancelled, !WhisperEngine.isSilenceHallucination(partial),
                      !WhisperEngine.isNonSpeechAnnotation(partial),
                      !WhisperEngine.silenceGuardDrops(text: partial, peak: WhisperEngine.peakWindowRMS(window),
                                                       analysis: previewAnalysis) else { continue }
                let prefix = windowStart > committedBase ? "\u{2026}" : ""
                onUpdate(TranscriptionUpdate(volatile: prefix + partial, finalized: committedText))
            }
        }
    }

    func append(_ rawBuffer: AVAudioPCMBuffer) {
        // Multi-channel mics (the M4 mic array presents as 3ch non-interleaved) BREAK
        // AVAudioConverter's channel mapping: it "succeeds" while writing pure zeros, which
        // silently starved the transcriber (caught live: real audio in, convertedPeak=0.00000).
        // Never hand it multi-channel input: take channel 0 into a mono buffer ourselves first.
        let buffer = WhisperEngine.monoChannel0(rawBuffer) ?? rawBuffer
        lock.lock()
        if conversion?.from != buffer.format {
            conversion = AVAudioConverter(from: buffer.format, to: WhisperEngine.targetFormat)
                .map { (converter: $0, from: buffer.format) }
        }
        guard let converter = conversion?.converter else { lock.unlock(); return }
        lock.unlock()

        let ratio = WhisperEngine.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1024
        guard let converted = AVAudioPCMBuffer(pcmFormat: WhisperEngine.targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
            if consumed { outStatus.pointee = .noDataNow; return nil }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil,
              let channel = converted.floatChannelData else {
            // A silently-failing converter starves endSession (0 samples -> instant empty
            // transcript), so the failure must be visible in the trace.
            yapdiag("whisper append: conversion FAILED status=\(status.rawValue) err=\(conversionError?.localizedDescription ?? "nil") from=\(buffer.format)")
            return
        }

        let frames = Int(converted.frameLength)
        lock.lock()
        let logThis = samples.count < 8000   // first ~0.5s of the session only
        samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: frames))
        maybeStartCommit()
        lock.unlock()
        if logThis {
            var peak: Float = 0
            for i in 0..<frames { peak = max(peak, abs(channel[0][i])) }
            yapdiag(String(format: "whisper append: in=%d out=%d convertedPeak=%.5f", Int(buffer.frameLength), frames, peak))
        }
    }

    /// Reduce a multi-channel float buffer to mono by copying channel 0 (the array's primary
    /// mic). Returns nil when the buffer is already mono (or not float PCM) - caller keeps it.
    static func monoChannel0(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.channelCount > 1,
              let src = buffer.floatChannelData,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: buffer.format.sampleRate,
                                             channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = mono.floatChannelData else { return nil }
        mono.frameLength = buffer.frameLength
        memcpy(dst[0], src[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
        return mono
    }

    /// Called (with `lock` HELD) whenever samples grow: starts one background commit
    /// when enough uncommitted audio has piled up. The commit itself copies its slice
    /// under the lock and releases it before inference.
    private func maybeStartCommit() {
        guard commitTask == nil, samples.count >= commitRetryAtCount,
              modelIsOnDisk, let modelURL else { return }
        let uncommitted = samples.count - committedCount
        guard Double(uncommitted) > WhisperEngine.sampleRate * Self.commitTriggerSeconds else { return }
        let lang = language
        commitTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.commitOnePiece(modelURL: modelURL, lang: lang)
        }
    }

    private func commitOnePiece(modelURL: URL, lang: String) async {
        lock.lock()
        let base = committedCount
        let region = Array(samples[base...])
        let prior = committedPieces.joined(separator: " ")
        let abort = decodeAbort
        let stop = cancelled
        lock.unlock()
        defer { lock.lock(); commitTask = nil; lock.unlock() }
        guard !stop else { return }
        // Cut ONLY at a genuine pause near the target. One unbroken stretch of
        // speech has no usable cut: skip - the next append re-arms the trigger,
        // and endSession's segmented path remains the backstop for audio that
        // never pauses.
        guard let cut = Self.commitCutIndex(in: region, sampleRate: WhisperEngine.sampleRate,
                                            targetSeconds: Self.commitCutTarget) else {
            noteCommitDeferred()
            yapdiag("commit: no silence cut in region; deferring")
            return
        }
        let piece = Array(region[..<cut])
        do {
            let text = try await transcribeOneShot(
                piece, modelURL: modelURL, lang: lang,
                contextPrompt: prior.isEmpty ? nil : Self.commitContextTail(prior))
            lock.lock()
            // A piece aborted by the stop press does not count as committed:
            // its audio stays uncommitted and the tail pass covers it.
            let live = !cancelled && !abort.aborted
            if live {
                if !text.isEmpty { committedPieces.append(text) }
                committedCount = base + cut
            }
            let joined = committedPieces.joined(separator: " ")
            lock.unlock()
            yapdiag(String(format: "commit: %.1fs piece -> %d chars (%.1fs committed total)",
                           Double(piece.count) / WhisperEngine.sampleRate, text.count,
                           Double(base + cut) / WhisperEngine.sampleRate))
            // With the preview off nothing else publishes during recording, so a
            // landed commit is the live-typing stream's only chance to type the
            // stable prefix before stop. With the preview on, its next pass (<=1.5s)
            // carries the same text - publishing here too would blank the volatile
            // tail from the panel until that pass.
            if live, !livePreview, !joined.isEmpty, let publish = sessionUpdate {
                publish(TranscriptionUpdate(volatile: "", finalized: joined))
            }
        } catch {
            noteCommitDeferred(seconds: 5)
            yapdiag("commit: piece failed (\(error)); tail pass will cover it")
        }
    }

    private func noteCommitDeferred(seconds: Double = 2) {
        lock.lock()
        commitRetryAtCount = samples.count + Int(WhisperEngine.sampleRate * seconds)
        lock.unlock()
    }

    /// Trip the abort flag, then wait out the preview task. Shared by stop and
    /// cancel: every in-flight decode (preview, commit) unwinds in milliseconds
    /// instead of running to completion on the inference lock.
    private func stopPreview() async {
        lock.lock(); let flag = decodeAbort; lock.unlock()
        flag.abort()
        previewTask?.cancel()
        _ = await previewTask?.value
        previewTask = nil
    }

    /// Reset per-session buffers. Call with `lock` held.
    private func clearBuffersLocked() {
        samples.removeAll()
        committedPieces.removeAll()
        committedCount = 0
        conversion = nil
    }

    func endSession() async throws -> String {
        // An aborted commit piece stays uncommitted; the tail below covers its audio.
        await stopPreview()
        lock.lock(); let pending = commitTask; lock.unlock()
        _ = await pending?.value
        lock.lock()
        decodeAbort = WhisperAbortFlag()   // fresh flag for the tail decode
        var audio = Array(samples[committedCount...])
        let committed = committedPieces
        let lang = language
        // Whole-session evidence, measured before the buffers clear: the joined
        // result below is judged as one text, so committed pieces that each
        // passed alone cannot add up to a delivered hallucination loop.
        // Segment evidence rescues sparse speech that whole-session
        // percentiles dilute (see anySegmentEvidence); the loop half of
        // the gate stays unconditional either way.
        let wholePeak = Self.peakWindowRMS(samples)
        let wholeAnalysis = SpeechEnhancer.analyze(samples, sampleRate: WhisperEngine.sampleRate)
        let wholeEvidence = Self.confidentSpeechEvidence(peak: wholePeak, analysis: wholeAnalysis)
        let segmentEvidence = wholeEvidence || Self.anySegmentEvidence(samples)
        clearBuffersLocked()
        lock.unlock()

        guard let modelURL, modelIsOnDisk else { throw unavailableError() }
        let peakDiag = Self.peakWindowRMS(audio)
        Self.lastMeasuredPeak = Double(peakDiag)   // paired with the SNR below, for InputHealth
        yapdiag(String(format: "whisper endSession: samples=%d (%.2fs) peak=%.4f gates: min=%.4f",
                       audio.count, Double(audio.count) / Double(WhisperEngine.sampleRate), peakDiag, Self.silenceRMS))
        guard audio.count > Int(WhisperEngine.sampleRate / 2) else {
            // < 0.5s tail: whatever was committed IS the dictation. The
            // joined gate still applies, so committed copies cannot add
            // up to a loop past the tail decode.
            let joined = committed.joined(separator: " ")
            if Self.joinedResultDrops(joined, wholeEvidence: wholeEvidence,
                                      segmentEvidence: segmentEvidence) {
                yapdiag(String(format: "silence guard: joined result discarded with no confident speech evidence (peak %.4f speech %.4f floor %.4f active %.1fs segmentEvidence=%@): %@",
                               wholePeak, wholeAnalysis.speechLevel, wholeAnalysis.noiseFloor,
                               wholeAnalysis.activeSeconds, segmentEvidence ? "true" : "false",
                               String(joined.prefix(40))))
                return ""
            }
            return joined
        }

        // LONG SESSIONS ARE SEGMENTED. Every conditioning stage below allocates a full
        // copy of the clip, and whisper's cost climbs with length, so a runaway session
        // (a stop that never fired) used to end in half a gigabyte of live float arrays
        // and a beam search over half an hour of audio - the app froze, then died with
        // the recording orphaned. Past the threshold the clip is cut at SILENCE and each
        // piece runs through the identical pipeline, one at a time, so peak memory is
        // bounded by the segment length no matter how long the recording ran.
        // Below the threshold nothing changes: same single pass, same tuning.
        let committedJoined = committed.joined(separator: " ")
        let tail: String
        if audio.count > Int(WhisperEngine.sampleRate * Self.segmentThreshold) {
            tail = try await transcribeSegmented(audio, modelURL: modelURL, lang: lang,
                                                 priorText: committedJoined)
        } else {
            tail = try await transcribeOneShot(audio, modelURL: modelURL, lang: lang,
                                               contextPrompt: committedJoined.isEmpty ? nil : Self.commitContextTail(committedJoined))
        }
        let joined = (committed + (tail.isEmpty ? [] : [tail])).joined(separator: " ")
        if Self.joinedResultDrops(joined, wholeEvidence: wholeEvidence,
                                  segmentEvidence: segmentEvidence) {
            yapdiag(String(format: "silence guard: joined result discarded with no confident speech evidence (peak %.4f speech %.4f floor %.4f active %.1fs segmentEvidence=%@): %@",
                           wholePeak, wholeAnalysis.speechLevel, wholeAnalysis.noiseFloor,
                           wholeAnalysis.activeSeconds, segmentEvidence ? "true" : "false",
                           String(joined.prefix(40))))
            return ""
        }
        return joined
    }

    /// Longer than this (seconds) and the clip is cut into pieces. Chosen so a normal
    /// dictation, however generous, never segments.
    private static let segmentThreshold: Double = 240
    /// Target length of each piece. The real cut lands at the nearest silence.
    private static let segmentTarget: Double = 120

    /// The full single-pass pipeline: conditioning, inference, the rescue passes, and the
    /// hallucination guards. Unchanged from when it was inline in endSession.
    /// `contextPrompt` is the tail of the text already committed before this piece
    /// (mid-recording commits, segmented pieces): it rides the initial_prompt BEHIND
    /// the glossary so the decoder keeps cross-piece continuity (names, style). The
    /// hallucination guards below keep judging against the glossary alone - prior
    /// real speech in the prompt must never count as prime to echo back.
    private func transcribeOneShot(_ input: [Float], modelURL: URL, lang: String,
                                   contextPrompt: String? = nil) async throws -> String {
        var audio = input
        let peakDiag = Self.peakWindowRMS(audio)
        Self.lastMeasuredPeak = Double(peakDiag)   // paired with the SNR below, for InputHealth
        let originalCount = audio.count
        // Speech conditioning: measure where the SPEECH sits vs the room's own floor.
        var analysis = SpeechEnhancer.analyze(audio, sampleRate: WhisperEngine.sampleRate)
        // Energy gate: if the whole clip never reached speech-level energy, nothing was said -
        // don't even run the model (whisper WILL invent "Thank you." from silence of any length).
        // WHISPER-AWARE: genuinely quiet speech (whispering) can sit below the absolute gate
        // while still rising clearly above the mic's measured floor - that passes too.
        let peak = peakDiag
        let quietButReal = Self.quietButReal(analysis)
        guard peak >= Self.silenceRMS || quietButReal else { return "" }
        // STATIONARY-NOISE REMOVAL, gated on measured SNR: below 15dB (a machine running
        // near the mic) the hum's spectral fingerprint is subtracted before anything
        // else. Clean audio never enters this path, so the healthy case is untouched.
        let snrIn = Self.quickSNR(audio)
        // 14dB, not 15: at the boundary the subtraction costs whisper its punctuation
        // cues for no accuracy gain (borderline clips already transcribe correctly).
        if snrIn < 14 {
            // Quiet talker in a noisy room (under 9 dB) gets a firmer subtraction. Tuned
            // on the user's own quiet clips against the 60-clip regression set.
            let strength: Float = snrIn < 9 ? Self.lowSNRDenoiseStrength : 1
            audio = SpeechEnhancer.denoiseStationary(audio, strength: strength)
            analysis = SpeechEnhancer.analyze(audio, sampleRate: WhisperEngine.sampleRate)
            yapdiag(String(format: "denoise: stationary subtraction %.1fdB -> %.1fdB", snrIn, Self.quickSNR(audio)))
        }
        // Lift quiet speech to the level the model expects (no-op on healthy audio).
        var (conditioned, gain) = SpeechEnhancer.enhance(audio, analysis: analysis)
        // ENDPOINTING: collapse dead-air stretches longer than 3s down to a natural pause.
        // Long silences are where whisper drifts (hallucinated pleasantries, lost sentence
        // boundaries); short pauses are kept intact - they carry the punctuation cues.
        let beforeSilenceTrim = conditioned.count
        conditioned = SpeechEnhancer.compressSilences(conditioned, analysis: analysis,
                                                      sampleRate: WhisperEngine.sampleRate)
        if conditioned.count != beforeSilenceTrim {
            yapdiag(String(format: "endpointing: compressed %.1fs of dead air (%.1fs -> %.1fs)",
                           Double(beforeSilenceTrim - conditioned.count) / WhisperEngine.sampleRate,
                           Double(beforeSilenceTrim) / WhisperEngine.sampleRate,
                           Double(conditioned.count) / WhisperEngine.sampleRate))
        }
        audio = conditioned
        if gain > 1 {
            yapdiag(String(format: "speech enhance: gain=%.2fx speech=%.4f floor=%.4f active=%.1fs",
                           gain, analysis.speechLevel, analysis.noiseFloor, analysis.activeSeconds))
        }
        // whisper.cpp is least stable on very short clips; pad quiet tails so inference always
        // sees a comfortable minimum of audio.
        let minSamples = Int(WhisperEngine.sampleRate * 1.2)
        if audio.count < minSamples {
            audio.append(contentsOf: [Float](repeating: 0, count: minSamples - audio.count))
        }

        let path = modelURL.path
        let bias = promptBias   // vocabulary priming, captured for the detached decode closures
        let prompt = Self.decodePrompt(glossary: bias, context: contextPrompt)
        lock.lock(); let abort = decodeAbort; lock.unlock()

        // One detached decode site for the main pass and both rescues. Inference is
        // CPU/GPU-heavy; keep it off the cooperative pool's main lanes.
        // NOTE: dual-pass arbitration by mean token probability was MEASURED on 13 real
        // noisy clips: confident-wrong raw decodes beat correct denoised ones, a net
        // quality LOSS at double cost. Confidence is not truth in noise. Removed.
        func decode(_ samples: [Float], _ beam: BeamPolicy) async throws -> String {
            try await Task.detached(priority: .userInitiated) {
                try WhisperEngine.transcribe(modelPath: path, audio: samples, language: lang,
                                             beam: beam, initialPrompt: prompt, abortFlag: abort,
                                             shouldStop: { self.decodeStopped(abort) })
            }.value
        }
        // No new main pass after a stop. The stage race quarantines the
        // result either way (QA8). The check saves the wasted decode.
        if decodeStopped(abort) {
            yapdiag("whisper pass: main skipped, decode cancelled")
            return ""
        }
        // Pass boundaries in diag (QA12): a long decode must name the
        // pass it sits in, so the last line before a stall says where
        // the time goes.
        let mainClock = Date()
        yapdiag(String(format: "whisper pass: main start (%.1fs audio)", Double(audio.count) / WhisperEngine.sampleRate))
        var text = try await decode(audio, .adaptive)
        yapdiag(String(format: "whisper pass: main done in %.2fs (%d chars)",
                       Date().timeIntervalSince(mainClock), text.count))
        // NOT-FULLY-HEARD detection: the mic recorded clearly active speech for N seconds but
        // the transcript's word count doesn't plausibly cover it (or came back empty). One
        // rescue pass with a stronger lift - whichever result covers more speech wins.
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        let speechRescueWanted = SpeechEnhancer.coverageLooksShort(words: words, activeSeconds: analysis.activeSeconds)
            || (text.isEmpty && analysis.activeSeconds >= 0.6)
        if speechRescueWanted, decodeStopped(abort) {
            yapdiag("whisper pass: speech rescue skipped, decode cancelled")
        }
        if speechRescueWanted, !decodeStopped(abort) {
            let (rescued, rescueGain) = SpeechEnhancer.enhance(conditioned, analysis:
                SpeechEnhancer.analyze(conditioned, sampleRate: WhisperEngine.sampleRate), boost: 1.6)
            if rescueGain > 1.05 {
                yapdiag(String(format: "speech rescue: words=%d active=%.1fs extraGain=%.2fx",
                               words, analysis.activeSeconds, rescueGain))
                // GREEDY on purpose: this is a speculative second opinion that is only
                // ADOPTED if it recovers more words. Beam-5 here would double its cost for
                // a pass that usually loses - the accuracy comes from the main pass; this
                // one's value is the extra gain lift, not the decoder.
                let rescueClock = Date()
                yapdiag("whisper pass: speech rescue start")
                let second = (try? await decode(rescued, .greedyOnly)) ?? ""
                yapdiag(String(format: "whisper pass: speech rescue done in %.2fs (%d chars)",
                               Date().timeIntervalSince(rescueClock), second.count))
                let secondWords = second.split { $0.isWhitespace || $0.isNewline }.count
                if secondWords > words, !Self.isSilenceHallucination(second) {
                    yapdiag("speech rescue: adopted second pass (\(secondWords) vs \(words) words)")
                    text = second
                }
            }
        }
        // Second layer: on short presses OR low-confidence audio (breath, rustle - above the
        // silence gate but below solid speech), discard whisper's stock silence pleasantries.
        // Quiet-but-real speech is judged by its measured level, not the absolute gate.
        // RATE RESCUE: machine-gun dictation makes whisper fuse or drop words. When the
        // envelope reads fast (approximate 40ms-peak metric), try the SAME audio gently
        // time-stretched toward natural pacing - and adopt that pass only when it
        // actually recovers more words, so a wrong fast-guess costs nothing but time.
        let envRate = SpeechEnhancer.fastRate(conditioned, sampleRate: WhisperEngine.sampleRate)
        let wordsNow = text.split { $0.isWhitespace || $0.isNewline }.count
        // Threshold 6.3: measured TTS baselines sit at 6.5-6.7 regardless of speed (the
        // 40ms envelope saturates), while relaxed human speech reads well below.
        // SPEED: a fast talker trips envRate > 6.3 on EVERY dictation, so this pass used to
        // fire every time and cost a whole extra transcription (~0.3s) that almost never won.
        // Gate it on the main pass ALSO looking short on coverage - i.e. only when there is
        // actual evidence the fast speech fused or dropped words. When the main pass already
        // produced a plausible word count (the common case), skip the pass entirely. The
        // adoption gate still means a wrong nomination only costs time, never a worse result.
        let fastAndShort = envRate > 6.3 && analysis.activeSeconds >= 1.5
            && SpeechEnhancer.coverageLooksShort(words: wordsNow, activeSeconds: analysis.activeSeconds)
        if fastAndShort, decodeStopped(abort) {
            yapdiag("whisper pass: rate rescue skipped, decode cancelled")
        }
        if fastAndShort, !decodeStopped(abort) {
            let slowed = SpeechEnhancer.stretch(conditioned, factor: 1.22)
            yapdiag(String(format: "rate: fast envelope (%.1f peaks/s) - trying a 1.22x-stretched pass", envRate))
            // GREEDY: a speculative candidate (adopted only if it recovers more words). The
            // time-stretch is what helps fast speech, not the beam - keep it cheap.
            let rateClock = Date()
            yapdiag("whisper pass: rate rescue start")
            let second = (try? await decode(slowed, .greedyOnly)) ?? ""
            yapdiag(String(format: "whisper pass: rate rescue done in %.2fs (%d chars)",
                           Date().timeIntervalSince(rateClock), second.count))
            let secondWords = second.split { $0.isWhitespace || $0.isNewline }.count
            if secondWords > wordsNow, !Self.isSilenceHallucination(second), !Self.isNonSpeechAnnotation(second) {
                yapdiag("rate: adopted stretched pass (\(secondWords) vs \(wordsNow) words)")
                text = second
            }
        }
        // Whisper narrating non-speech ("(background noise)", "[BLANK_AUDIO]", a lone
        // period) is never dictation - discarded unconditionally, however loud or long
        // the clip. A session with no words in it must insert NOTHING.
        if Self.isNonSpeechAnnotation(text) { return "" }
        // Inline audio captions INSIDE otherwise-real speech ("take notes *sad music* on
        // this") survive the whole-output check above, so they are excised span by span.
        text = Self.stripInlineAudioCaptions(text)
        // Whisper was trained on captioned media, so on noisy or thin audio it narrates the
        // SPEAKER as well as the sound ("Male speaker: ...", "[Speaker 1]"). Nobody dictates
        // their own gender tag; a label at a line start is never the user's words.
        text = Self.stripLeadingStageDirection(text)
        text = Self.stripSpeakerLabels(text)
        text = Self.stripNameLabels(text, knownNames: Self.primeNames(bias))
        // WRAPPING QUOTES: when an utterance sounds like reported speech the decoder can
        // print a matching pair of quotation marks around the whole thing ("I saw your new
        // video and I wanted to reach out."). Nobody dictates an entire message inside
        // quotes without saying "open quote", so a pair that encloses the full transcript
        // is an artifact and is removed. Quotes inside a longer sentence are kept.
        text = Self.stripWrappingQuotes(text)
        // SILENCE GUARD, judged on the raw decode: any text with no
        // confident speech evidence behind it (a stock pleasantry, a loop,
        // a fluent invention, a chant) never reaches the collapse below,
        // which would leave one innocent copy standing.
        if Self.silenceGuardDrops(text: text, peak: peak, analysis: analysis) {
            yapdiag(String(format: "silence guard: result discarded with no confident speech evidence (peak %.4f speech %.4f floor %.4f active %.1fs): %@",
                           peak, analysis.speechLevel, analysis.noiseFloor,
                           analysis.activeSeconds, String(text.prefix(40))))
            return ""
        }
        // REPETITION LOOP: on a long clip that ends in silence the decoder can lock onto
        // one sentence and print it until the window runs out ("I don't know what we
        // could do to fix it" seventeen times, from an 85-second dictation). Nobody says
        // the same sentence three times in a row; the run collapses to its first copy.
        text = Self.collapseRepetitions(text)
        if text.isEmpty { return "" }
        // A LOUD room with no clear speech activity is as hallucination-prone as
        // silence: the pleasantry filter applies there too, not just to quiet clips.
        // A stock pleasantry from a SHORT, WEAK clip is the decoder filling silence, not
        // speech: a 1.4 s press with a breath in it (peak 0.027, half a second above the
        // floor) came back as "Thank you." and was pasted. Spoken on purpose, even quietly,
        // a real "thank you" peaks several times higher and lasts longer; a longer clip is
        // never touched by this rule.
        let weakClip = peak < 0.05 || analysis.activeSeconds < 1.0
        if weakClip, Double(originalCount) / WhisperEngine.sampleRate < 2.5, Self.isSilenceHallucination(text) {
            yapdiag(String(format: "silence guard: stock phrase on a weak %.1fs clip (peak %.3f, active %.1fs) discarded: %@",
                           Double(originalCount) / WhisperEngine.sampleRate, peak, analysis.activeSeconds, text))
            return ""
        }
        let lowConfidence = (peak < Self.confidentSpeechRMS || analysis.activeSeconds < 0.4)
            && !(quietButReal && analysis.activeSeconds >= 1.0)
        // GLOSSARY ECHO: the vocabulary prime is an initial_prompt, and on audio with no
        // real speech the decoder simply reads the prompt back. Output that consists of
        // nothing but glossary terms, on a low-confidence clip, is the prime echoing.
        if lowConfidence, let bias, Self.isGlossaryEcho(text, prompt: bias) {
            yapdiag("silence guard: glossary echo discarded (\(text.prefix(40)))")
            return ""
        }
        if originalCount < Int(WhisperEngine.sampleRate * 1.2) || lowConfidence,
           Self.isSilenceHallucination(text) {
            return ""
        }
        // The decoder chanting at noise: the SAME short sentence three or more times and
        // nothing else. Real emphasis is dictated inside one sentence ("no no no"), not
        // as punctuated clones - so the identical-loop case discards unconditionally.
        let segments = text
            .split(whereSeparator: { ".!?\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        if segments.count >= 3, Set(segments).count == 1,
           segments[0].split(separator: " ").count <= 5 {
            yapdiag("silence guard: identical repetition loop discarded (\(text.prefix(40)))")
            return ""
        }
        // Two alternating short phrases still counts when the mic measured no real speech.
        if analysis.activeSeconds < 0.4, Self.isRepetitionLoop(text) {
            yapdiag("silence guard: repetition loop from inactive audio discarded (\(text.prefix(40)))")
            return ""
        }
        return text
    }

    /// Cut a long recording into pieces at natural silences and run each through the SAME
    /// one-shot pipeline, joining the results. Memory stays bounded by one segment, each
    /// piece gets conditioning measured against ITS OWN room (which is more correct over
    /// half an hour than one global measurement), and the user sees text arrive as it goes
    /// instead of staring at a spinner.
    private func transcribeSegmented(_ audio: [Float], modelURL: URL, lang: String,
                                     priorText: String = "") async throws -> String {
        let bounds = Self.segmentBounds(audio, sampleRate: WhisperEngine.sampleRate,
                                        target: Self.segmentTarget)
        yapdiag(String(format: "segmented: %.1fs split into %d pieces at silence",
                       Double(audio.count) / WhisperEngine.sampleRate, bounds.count))
        var pieces: [String] = []
        for (index, range) in bounds.enumerated() {
            lock.lock(); let stop = cancelled; let abortNow = decodeAbort; lock.unlock()
            if stop || decodeStopped(abortNow) {
                yapdiag(String(format: "segmented: piece %d/%d skipped, decode cancelled",
                               index + 1, bounds.count))
                break
            }
            // One segment alive at a time: the slice is copied here and released at the end
            // of the iteration, so peak memory never scales with the recording's length.
            let soFar = ([priorText] + pieces).filter { !$0.isEmpty }.joined(separator: " ")
            let piece = Array(audio[range])
            let text = try await transcribeOneShot(piece, modelURL: modelURL, lang: lang,
                                                   contextPrompt: soFar.isEmpty ? nil : Self.commitContextTail(soFar))
            if !text.isEmpty { pieces.append(text) }
            yapdiag(String(format: "segmented: piece %d/%d -> %d chars",
                           index + 1, bounds.count, text.count))
            // Publish progress: the finished text so far, so a long transcription
            // visibly advances rather than looking hung.
            if !pieces.isEmpty, let publish = sessionUpdate {
                let done = ([priorText] + pieces).filter { !$0.isEmpty }.joined(separator: " ")
                publish(TranscriptionUpdate(volatile: "", finalized: done))
            }
        }
        return pieces.joined(separator: " ")
    }

    /// Index of the quietest window in `lo...hi` (first on a tie).
    static func quietestWindow(_ rms: [Float], _ lo: Int, _ hi: Int) -> Int {
        var best = lo
        for i in lo...hi where rms[i] < rms[best] { best = i }
        return best
    }

    /// Choose segment boundaries that land in silence. Walks 100 ms RMS windows, and for
    /// each target boundary picks the quietest window within a generous search radius, so
    /// a cut never lands mid-word. Falls back to the exact target when a stretch of speech
    /// genuinely runs that long.
    static func segmentBounds(_ audio: [Float], sampleRate: Double,
                              target: Double) -> [Range<Int>] {
        let window = max(1, Int(sampleRate / 10))            // 100 ms
        let rms = SpeechEnhancer.windowRMS(audio, sampleRate: sampleRate)
        guard !rms.isEmpty else { return [0..<audio.count] }

        let targetWindows = max(1, Int(target * 10))          // target in 100 ms units
        let searchRadius = max(1, targetWindows / 4)          // +/- 25% to find a quiet spot
        var bounds: [Range<Int>] = []
        var cursor = 0                                        // in samples
        while cursor < audio.count {
            let targetSample = cursor + targetWindows * window
            if targetSample >= audio.count - window {         // last piece: take the rest
                bounds.append(cursor..<audio.count)
                break
            }
            let targetIndex = targetSample / window
            let lo = max(cursor / window + 1, targetIndex - searchRadius)
            let hi = min(rms.count - 1, targetIndex + searchRadius)
            var cutIndex = targetIndex
            if lo < hi { cutIndex = quietestWindow(rms, lo, hi) }
            let cut = min(audio.count, max(cursor + window, cutIndex * window))
            bounds.append(cursor..<cut)
            cursor = cut
        }
        return bounds.filter { !$0.isEmpty }
    }

    /// Where to cut a mid-recording commit piece out of `region`, as a sample
    /// index - or nil when no honest cut exists yet. Unlike segmentBounds,
    /// which always cuts somewhere, this REFUSES unless the quietest window
    /// near `targetSeconds` sits at the speech-activity gate (capped relative
    /// to the speech level so a pause-free region cannot pass), a neighbour
    /// is quiet too (>=200 ms of pause), and >=1.5 s remains after the cut.
    static func commitCutIndex(in region: [Float], sampleRate: Double,
                               targetSeconds: Double) -> Int? {
        let window = max(1, Int(sampleRate / 10))            // 100 ms
        guard region.count > window * 4 else { return nil }
        let analysis = SpeechEnhancer.analyze(region, sampleRate: sampleRate)
        let rms = analysis.windowRMS
        let gate = max(0.0012, min(max(analysis.noiseFloor * 2.5, 0.0025), analysis.speechLevel * 0.35))
        let targetWindow = Int(targetSeconds * 10)
        let radius = max(1, targetWindow / 4)
        let lo = max(1, targetWindow - radius)
        let hi = min(rms.count - 1, targetWindow + radius)
        guard lo <= hi else { return nil }
        let best = quietestWindow(rms, lo, hi)
        guard rms[best] <= gate else { return nil }
        let neighbourQuiet = (best > 0 && rms[best - 1] <= gate * 1.5)
            || (best + 1 < rms.count && rms[best + 1] <= gate * 1.5)
        guard neighbourQuiet else { return nil }
        let cut = min(region.count, max(window, best * window + window / 2))
        guard cut >= Int(sampleRate * 3),
              region.count - cut >= Int(sampleRate * 1.5) else { return nil }
        return cut
    }

    /// The prompt context a follow-on piece is primed with: the last ~160
    /// characters of the text before it, snapped forward to a whole word.
    /// Whisper reads the initial_prompt as the transcript so far; 160 chars is
    /// one or two sentences - enough for name/style continuity, far inside the
    /// prompt-token budget beside the 200-char glossary.
    static func commitContextTail(_ text: String) -> String {
        let maxChars = 160
        guard text.count > maxChars else { return text }
        var tail = String(text.suffix(maxChars))
        if let space = tail.firstIndex(of: " ") {
            tail = String(tail[tail.index(after: space)...])
        }
        return tail
    }

    /// The decoder prompt: glossary first, prior-text context behind it.
    static func decodePrompt(glossary: String?, context: String?) -> String? {
        let parts = [glossary, context].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Genuinely quiet speech: under the absolute silence gate yet clearly above the
    /// mic's own floor long enough to be words, not a breath. One definition, used by
    /// the preview gate and the final energy gate.
    static func quietButReal(_ analysis: SpeechEnhancer.Analysis) -> Bool {
        analysis.speechLevel >= max(0.003, analysis.noiseFloor * 3) && analysis.activeSeconds >= 0.4
    }

    /// Confident speech evidence in measured levels: either genuinely quiet
    /// speech above its own floor, or a loud clip whose speech level clears
    /// the room floor for a real stretch. Constant noise fails both halves:
    /// its level sits at its floor, however loud the absolute peak is. That
    /// absolute peak alone let amplified room noise through the energy gate.
    static func confidentSpeechEvidence(peak: Float, analysis: SpeechEnhancer.Analysis) -> Bool {
        if quietButReal(analysis) { return true }
        return peak >= confidentSpeechRMS && analysis.activeSeconds >= 0.4
            && analysis.speechLevel >= max(0.003, analysis.noiseFloor * 3)
    }

    /// True when the text loops on itself: the same short sentence three or
    /// more times, or one word repeated at least four times and nothing
    /// else. This half is unconditional (existing policy) and must run
    /// BEFORE collapseRepetitions, which hides the loop. The repeated-word
    /// half covers the QA15 chant ("So, So. So. So. So"): its first segment
    /// holds two words, so the identical-segment check cannot see it, and
    /// the text stays under the collapse length floor.
    static func isIdenticalRepetitionLoop(_ text: String) -> Bool {
        let segments = text
            .split(whereSeparator: { ".!?\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return false }
        if segments.count >= 3, Set(segments).count == 1,
           segments[0].split(separator: " ").count <= 5 {
            return true
        }
        let words = wordList(text)
        return words.count >= 4 && Set(words).count == 1
    }

    /// The general evidence gate (QA15): any decoded text with no confident
    /// speech evidence drops, whatever shape the decoder gave it. Stock
    /// phrases are one shape; a fluent invention and a repeated-word chant
    /// are others, and all three now drop on the same empty evidence.
    /// Judged per piece in the one-shot pipeline and again on the joined
    /// result in endSession, where committed pieces can each contribute
    /// one copy. Quiet real speech passes through the quietButReal clause
    /// inside confidentSpeechEvidence, unchanged.
    static func silenceGuardDrops(text: String, peak: Float, analysis: SpeechEnhancer.Analysis) -> Bool {
        if isIdenticalRepetitionLoop(text) { return true }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !confidentSpeechEvidence(peak: peak, analysis: analysis)
    }

    /// The joined-result judge in endSession. A loop drops always. Any
    /// other text drops only when neither the whole clip nor any one
    /// segment carries confident speech evidence.
    static func joinedResultDrops(_ text: String, wholeEvidence: Bool, segmentEvidence: Bool) -> Bool {
        if isIdenticalRepetitionLoop(text) { return true }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !wholeEvidence && !segmentEvidence
    }

    /// True when one segment of the clip carries confident speech evidence
    /// on its own measure. Whole-session percentiles dilute sparse speech
    /// in a long clip (speech under 8 percent of windows never reaches the
    /// 92nd percentile), so the joined-result judge in endSession accepts
    /// segment evidence as a rescue. The decode pieces already passed the
    /// per-piece gate; this only stops the whole-session judge from
    /// undoing a piece that passed.
    static func anySegmentEvidence(_ samples: [Float]) -> Bool {
        for range in segmentBounds(samples, sampleRate: sampleRate, target: segmentTarget)
        where !range.isEmpty {
            let piece = range.count == samples.count ? samples : Array(samples[range])
            if confidentSpeechEvidence(peak: peakWindowRMS(piece),
                                       analysis: SpeechEnhancer.analyze(piece, sampleRate: sampleRate)) {
                return true
            }
        }
        return false
    }

    /// Below this the clip is treated as silence outright; below `confidentSpeechRMS` it can
    /// still transcribe, but hallucination phrases are filtered regardless of duration.
    static let silenceRMS: Float = 0.006
    static let confidentSpeechRMS: Float = 0.02

    /// The loudest 100 ms window in the clip - a cheap "did anyone actually speak?" measure
    /// that ignores how LONG the silence lasted (a 3-second silent hold has a quiet peak too).
    static func peakWindowRMS(_ audio: [Float]) -> Float {
        SpeechEnhancer.windowRMS(audio, sampleRate: sampleRate).max() ?? 0
    }

    /// Stock phrases whisper invents from silence/noise (well documented upstream).
    /// Remove caption-style speaker labels: "Male speaker:", "Female Speaker -", "[Speaker 1]",
    /// "SPEAKER 2:" at the start of the text or of any line. Only label SHAPES are touched, so a
    /// dictated sentence that merely contains the word speaker is left alone.
    static func stripSpeakerLabels(_ text: String) -> String {
        // Dash class covers hyphen, en dash, em dash.
        let pattern = #"(?im)(?:^|(?<=[.!?][ \t]))[ \t]*\[?[ \t]*(?:male|female|unknown|first|second)?[ \t]*speaker(?:[ \t]*(?:\d+|one|two|three|[a-d]))?[ \t]*\]?[ \t]*[:\-\x{2013}\x{2014}][ \t]*"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { assertionFailure("speaker-label regex failed to compile"); return text }
        var out = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        // A bare bracketed tag anywhere ("[male speaker]") is a caption too.
        if let re2 = try? NSRegularExpression(pattern: #"(?i)\[[ \t]*(?:male|female|unknown)?[ \t]*speaker(?:[ \t]*\d+)?[ \t]*\]"#) {
            out = re2.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "")
        }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Remove a caption-style NAME label the decoder invents at the very start of a transcript
    /// ("Mike Hall: We should...", "JOHN SMITH: ..."): two or three capitalised or all-caps
    /// words, a colon, then at least three more words. Common dictated headings ("Meeting
    /// Notes:", "Action Item:", "Dear Sarah:") are kept, and nothing past the first line is
    /// touched, so a name someone actually dictates mid-text survives.
    /// Remove a hallucinated speaker label: a short capitalised name, optionally with a digit
    /// ("Guy 2"), a mid-word capital ("DeGrasse") or an apostrophe ("O'Brien"), followed by a
    /// colon and at least two more words. Whisper learned "Name: speech" from captioned media,
    /// and it reaches for the pattern hardest when the vocabulary prime hands it a name. The
    /// label is looked for at the start of the text AND after any sentence end, because the
    /// decoder relabels mid-transcript too ("I am not greedy. Speaker 1: Accessibility…").
    /// Heading-shaped dictation ("Note: buy milk", "Step 2: …") is left alone, unless the label
    /// is one of `knownNames` (the user's own name, the priming vocabulary), which can only
    /// ever be the prime echoing.
    static func stripNameLabels(_ text: String, knownNames: Set<String> = []) -> String {
        let token = #"(?:[A-Z][A-Za-z'\x{2019}\-]*|[A-Z]{2,}|\d{1,2})"#
        let pattern = #"(?:^|(?<=[.!?][ \t]))[ \t]*(?:>>|[\-\x{2013}\x{2014}])?[ \t]*("# + token + #"(?:[ \t]+"# + token + #"){0,2})[ \t]*:[ \t]+(?=(?:\S+[ \t]+)\S)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { assertionFailure("name-label regex failed to compile"); return text }
        var out = text
        var searchFrom = 0
        while let m = re.firstMatch(in: out, range: NSRange(location: searchFrom, length: (out as NSString).length - searchFrom)),
              let labelRange = Range(m.range(at: 1), in: out), let whole = Range(m.range, in: out) {
            let label = String(out[labelRange])
            let words = label.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            let known = knownNames.contains(label.lowercased()) || words.contains(where: { knownNames.contains($0) })
            // A label made only of digits or a lone initial is not a name; a heading word is
            // dictation. Either way it stays, and the search moves past it.
            let looksLikeName = words.contains(where: { $0.first?.isLetter == true && $0.count > 1 })
            if !known, (!looksLikeName || words.contains(where: { Self.headingWords.contains($0) })) {
                searchFrom = m.range.location + m.range.length
                continue
            }
            yapdiag("whisper: dropped name label \(label.debugDescription)")
            let at = m.range.location
            out.removeSubrange(whole.lowerBound..<whole.upperBound)
            searchFrom = at   // the text after the removal may open with another label
        }
        return out
    }

    /// Whisper opening a transcript with a stage direction: "*computer voice* You must…",
    /// "*Glielp* I made…", "[inaudible] the next…". Nobody starts dictation with a bracketed
    /// aside, so a short bracketed or starred span at the very start is removed whatever
    /// words it holds, provided real words follow it. A span with digits in it is kept: a
    /// dictated "(555) 123 4567" is not a caption.
    static func stripLeadingStageDirection(_ text: String) -> String {
        let pattern = #"^[ \t]*(\*[^*\n]{1,60}\*|\[[^\]\n]{1,60}\]|\([^)\n]{1,60}\))[ \t]*(?=(?:\S+[ \t]+)\S)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              let span = Range(m.range(at: 1), in: text), let whole = Range(m.range, in: text) else { return text }
        let inner = String(text[span]).dropFirst().dropLast()
        let words = wordList(String(inner))
        guard !words.isEmpty, words.count <= 6, !inner.contains(where: { $0.isNumber }) else { return text }
        yapdiag("whisper: dropped leading stage direction \(String(text[span]).debugDescription)")
        return String(text[whole.upperBound...])
    }

    /// Words that make a "Xxx Yyy:" opener a dictated heading rather than an invented name.
    private static let headingWords: Set<String> = [
        "note", "notes", "subject", "reminder", "reminders", "question", "questions", "answer", "warning",
        "meeting", "title", "summary", "update", "todo", "step", "part", "chapter", "section", "example",
        "tip", "tips", "idea", "ideas", "task", "tasks", "list", "agenda", "action", "item", "items",
        "dear", "hi", "hello", "hey", "re", "ps", "fyi", "important", "urgent", "draft", "message",
        "email", "memo", "plan", "goal", "goals", "issue", "bug", "fix", "error", "result", "results",
        "conclusion", "intro", "introduction", "background", "context", "status", "day", "week", "month",
        "year", "morning", "afternoon", "evening", "today", "tomorrow", "yesterday", "monday", "tuesday",
        "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april",
        "may", "june", "july", "august", "september", "october", "november", "december", "new", "first",
        "second", "third", "next", "last", "final", "quick", "daily", "weekly", "project", "product",
        "release", "version", "feature", "features", "pro", "con", "pros", "cons", "step", "rule", "rules",
        "key", "point", "points", "topic", "recipe", "ingredients", "directions", "instructions",
        "dictionary", "definition", "translation", "quote", "question", "speaker", "team", "chapter",
    ]

    /// Remove one pair of quotation marks that encloses the ENTIRE transcript. Straight,
    /// curly and guillemet pairs are recognised. The pair is only removed when no other mark
    /// of the same family appears in between, so a quoted phrase inside a longer sentence
    /// ("He said \"no\" and left.") and a transcript made of several quoted spans
    /// ("\"Hello\" she said \"goodbye\"") are returned exactly as given.
    static func stripWrappingQuotes(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, let first = trimmed.first, let last = trimmed.last else { return text }
        // Opener -> accepted closers, and every mark that belongs to the same family.
        let families: [Character: (closers: Set<Character>, family: Set<Character>)] = [
            "\"": (["\"", "\u{201D}"], ["\"", "\u{201C}", "\u{201D}"]),
            "\u{201C}": (["\u{201D}", "\""], ["\"", "\u{201C}", "\u{201D}"]),
            "\u{2018}": (["\u{2019}", "'"], ["'", "\u{2018}", "\u{2019}"]),
            "'": (["'", "\u{2019}"], ["'", "\u{2018}", "\u{2019}"]),
            "\u{00AB}": (["\u{00BB}"], ["\u{00AB}", "\u{00BB}"]),
        ]
        guard let marks = families[first], marks.closers.contains(last) else { return text }
        let inner = trimmed.dropFirst().dropLast()
        if inner.contains(where: { marks.family.contains($0) }) { return text }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lowercased words, apostrophes kept ("don't" stays one word). The one splitter
    /// the text guards share.
    static func wordList(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
    }

    /// True when a short output is made ENTIRELY of words from the priming glossary: the
    /// decoder reading its initial_prompt back at noise rather than hearing speech.
    static func isGlossaryEcho(_ text: String, prompt: String) -> Bool {
        let body = prompt.hasPrefix("Glossary:") ? String(prompt.dropFirst("Glossary:".count)) : prompt
        let glossary = Set(wordList(body))
        let spoken = wordList(text)
        guard !spoken.isEmpty, spoken.count <= 8, !glossary.isEmpty else { return false }
        return spoken.allSatisfy { glossary.contains($0) }
    }

    /// The priming vocabulary as lowercased words, so an echoed name can be recognised.
    static func primeNames(_ prompt: String?) -> Set<String> {
        guard let prompt else { return [] }
        return Set(wordList(prompt).filter { $0.count > 1 })
    }

    static func isSilenceHallucination(_ text: String) -> Bool {
        let normalized = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        return ["thank you", "thanks", "thank you very much", "thanks for watching",
                "thank you for watching", "you", "bye", ""].contains(normalized)
    }

    /// Whisper's other noise signature: a short phrase LOOPED ("The Christ. The Christ.
    /// The Christ.") - the decoder latching onto nothing and repeating itself. Only ever
    /// applied to clips with no measured speech activity, so a real "no, no, no" can't
    /// be caught by it.
    static func isRepetitionLoop(_ text: String) -> Bool {
        let segments = text
            .split(whereSeparator: { ".!?\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard segments.count >= 3 else { return false }
        let unique = Set(segments)
        // Nearly everything is the same short phrase over and over.
        return unique.count <= 2
            && segments.allSatisfy { $0.split(separator: " ").count <= 5 }
            && Double(unique.count) / Double(segments.count) <= 0.5
    }

    /// Output that can NEVER be dictation, regardless of how loud or long the clip was:
    /// whisper narrating non-speech instead of transcribing it. "(background noise)",
    /// "[BLANK_AUDIO]", "♪ ♪", a lone period - nothing a user said produces these, so
    /// they are always discarded rather than pasted into someone's document.
    /// Words whisper uses when it captions AUDIO instead of transcribing SPEECH. A span
    /// wrapped in (…) […] *…* or ♪…♪ whose words include one of these is a caption, never
    /// dictation ("*sad music*", "(applause)", "[soft piano]") - nobody dictates in brackets.
    static let audioCaptionWords: Set<String> = [
        "music", "applause", "laughter", "laughs", "noise", "silence", "inaudible",
        "static", "typing", "wind", "breathing", "coughing", "coughs", "sighs", "sigh",
        "chuckles", "clapping", "cheering", "singing", "humming", "piano", "beeping",
        "ringing", "barking", "blank_audio", "blankaudio", "speaking", "mumbling",
    ]

    /// Remove bracketed audio captions embedded inside real speech. Only short spans
    /// (<= 4 words) containing a caption word are removed - "(see the attached file)"
    /// style genuine asides survive untouched.
    /// Collapse a run of three or more consecutive near-identical sentences to the first
    /// one. Sentences compare on their words alone (case and punctuation ignored), and two
    /// sentences of five or more words that differ in a single word count as the same -
    /// a decoder loop drifts ("fix that" / "fix it") without ever leaving the sentence.
    /// A run of two is left alone: "No. No." is real speech.
    static func collapseRepetitions(_ text: String) -> String {
        guard text.count >= 40 else { return text }
        let sentences = RepetitionGuard.sentences(text)
        guard sentences.count >= 3 else { return text }
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        func same(_ a: [String], _ b: [String]) -> Bool {
            if a == b { return !a.isEmpty }
            guard a.count == b.count, a.count >= 5 else { return false }
            var diff = 0
            for (x, y) in zip(a, b) where x != y { diff += 1; if diff > 1 { return false } }
            return true
        }
        var out: [String] = []
        var removed = 0
        var i = 0
        while i < sentences.count {
            let w = words(sentences[i])
            var j = i + 1
            while j < sentences.count, same(w, words(sentences[j])) { j += 1 }
            if j - i >= 3 {
                out.append(sentences[i]); removed += j - i - 1
            } else {
                out.append(contentsOf: sentences[i..<j])
            }
            i = j
        }
        if removed > 0 {
            yapdiag("whisper: collapsed a repetition loop (\(removed) repeated sentences removed)")
            return RepetitionGuard.collapseBlocks(out.joined().trimmingCharacters(in: .whitespaces)).text
        }
        // Blocks of two or three sentences looping (the single-sentence pass above cannot see them).
        let blocks = RepetitionGuard.collapseBlocks(text)
        if blocks.removed > 0 {
            yapdiag("whisper: collapsed a repeated block (\(blocks.removed) sentences removed)")
            return blocks.text.trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    static func stripInlineAudioCaptions(_ text: String) -> String {
        var out = text
        for (open, close) in [("(", ")"), ("[", "]"), ("*", "*"), ("\u{266A}", "\u{266A}")] {
            var search = out.startIndex
            while let a = out.range(of: open, range: search..<out.endIndex),
                  let b = out.range(of: close, range: a.upperBound..<out.endIndex) {
                let inner = String(out[a.upperBound..<b.lowerBound]).lowercased()
                let words = inner.split { !$0.isLetter && $0 != "_" }.map(String.init)
                if !words.isEmpty, words.count <= 4,
                   words.contains(where: { audioCaptionWords.contains($0) }) {
                    out.removeSubrange(a.lowerBound..<b.upperBound)
                    search = a.lowerBound
                } else {
                    search = b.upperBound
                }
            }
        }
        // Collapse the seams the removals leave behind.
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        out = out.replacingOccurrences(of: " ,", with: ",").replacingOccurrences(of: " .", with: ".")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isNonSpeechAnnotation(_ text: String) -> Bool {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        // Strip every (...) [...] *...* ♪...♪ group; if nothing but punctuation/space
        // remains, the whole output was annotations.
        for (open, close) in [("(", ")"), ("[", "]"), ("*", "*")] {
            while let a = t.range(of: open), let b = t.range(of: close, range: a.upperBound..<t.endIndex) {
                t.removeSubrange(a.lowerBound..<b.upperBound)
            }
        }
        t = t.replacingOccurrences(of: "\u{266A}", with: "")   // ♪
        let residue = t.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0)
            && !CharacterSet.whitespacesAndNewlines.contains($0)
            && !CharacterSet.symbols.contains($0) }
        if residue.isEmpty { return true }
        // Bare annotation phrases some models emit without brackets.
        let bare = String(String.UnicodeScalarView(residue)).lowercased()
        return ["blankaudio", "backgroundnoise", "silence", "inaudible", "music",
                "applause", "laughter", "noise", "static", "keyboardclacking", "typing",
                "wind", "breathing", "coughing"].contains(bare)
    }

    func cancel() async {
        await stopPreview()
        lock.lock()
        cancelled = true
        clearBuffersLocked()
        lock.unlock()
    }

    // MARK: whisper.cpp

    /// The loaded model is cached across dictations - reloading a 1.6GB model from disk on
    /// every stop() made short dictations feel like nothing was happening. Guarded by a lock;
    /// swapped out (and the old one freed) when the user picks a different model.
    private static let contextLock = NSLock()
    nonisolated(unsafe) private static var cachedContext: OpaquePointer?
    nonisolated(unsafe) private static var cachedPath: String?

    /// Load the model into RAM ahead of need (launch, user activity after a cooldown
    /// eviction) so no dictation ever pays the multi-second cold-load at stop time. Also runs
    /// ONE throwaway inference on a short silent buffer: the first whisper_full JIT-compiles
    /// the Metal kernels AND pays the Core ML encoder's one-time Neural Engine
    /// specialization (measured 7.6 s cold on the bundled Turbo), so warming only the context
    /// still left the first REAL dictation paying both. This makes the first dictation
    /// fully warm - model loaded AND kernels built.
    /// Whether the cached context already paid its one-time kernel/ANE warm decode.
    /// One context is cached at a time, so one flag is the whole state. Guarded by
    /// contextLock; reset whenever the context is freed (path change, eviction).
    /// Without this memo the activity monitor's warmSpeechModel() ran a full silent
    /// decode every few seconds of typing, burning GPU for nothing.
    nonisolated(unsafe) private static var kernelsWarmed = false

    static func warmContext(at path: String) {
        beginGeneration()
        Task.detached(priority: .utility) {
            defer { endGeneration() }
            let loaded: Bool = {
                WhisperEngine.inferenceLock.lock(); defer { WhisperEngine.inferenceLock.unlock() }
                return (try? WhisperEngine.sharedContext(for: path)) != nil
            }()
            guard loaded else { return }
            let alreadyWarm: Bool = {
                contextLock.lock(); defer { contextLock.unlock() }
                return kernelsWarmed
            }()
            if alreadyWarm { return }
            let silence = [Float](repeating: 0, count: Int(sampleRate * 1.2))
            _ = try? WhisperEngine.transcribe(modelPath: path, audio: silence, language: "en",
                                              beam: .greedyOnly)
            contextLock.lock(); kernelsWarmed = true; contextLock.unlock()
        }
    }

    /// Drop the cached model context (memory pressure or idle cooldown).
    /// Never blocks: it skips while any decode is in flight and otherwise
    /// takes inferenceLock with try() only, so it can never free the context
    /// out from under a running whisper_full. Returns true when the cache
    /// is clear (evicted, or already empty).
    @discardableResult
    static func evictCachedContext() -> Bool {
        if isGenerationInFlight { return false }
        guard inferenceLock.try() else { return false }
        defer { inferenceLock.unlock() }
        contextLock.lock(); defer { contextLock.unlock() }
        if let context = cachedContext { whisper_free(context) }
        cachedContext = nil
        cachedPath = nil
        kernelsWarmed = false   // a fresh context recompiles its kernels
        return true
    }

    private static func sharedContext(for modelPath: String) throws -> OpaquePointer {
        contextLock.lock()
        defer { contextLock.unlock() }
        if let context = cachedContext, cachedPath == modelPath { return context }
        if let old = cachedContext { whisper_free(old) }
        cachedContext = nil
        cachedPath = nil
        kernelsWarmed = false
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        // Flash attention: same math, fused kernels - a large Metal speedup for free.
        contextParams.flash_attn = true
        guard let context = whisper_init_from_file_with_params(modelPath, contextParams) else {
            throw TranscriptionError.unavailable(String(localized: "The model file couldn't be loaded. Try re-downloading it on the AI Models page."))
        }
        cachedContext = context
        cachedPath = modelPath
        return context
    }

    /// Over-subtraction multiplier used below 9 dB (1.0 = the everyday 1.2 alpha).
    /// Measured on four 7-8 dB quiet-talker clips: 1.0, 1.25 and 1.5 produced the same
    /// transcripts word for word. Subtraction is not the lever at that ratio, so it
    /// stays at 1.0; the knob remains for the harness.
    nonisolated(unsafe) static var lowSNRDenoiseStrength: Float = 1.0

    /// Clip-level SNR in dB from the enhancer percentiles (speech p92 / floor p15).
    private static func quickSNR(_ audio: [Float]) -> Double {
        guard audio.count >= 6400 else { return 100 }   // 4x 100ms windows at 16kHz
        let analysis = SpeechEnhancer.analyze(audio, sampleRate: sampleRate)
        return 20 * log10(Double(max(analysis.speechLevel, 1e-6) / max(analysis.noiseFloor, 1e-6)))
    }

    /// whisper.cpp decodes in fixed 30 s windows. Without timestamp tokens (never wanted in
    /// the text) it cannot shift a window to where the words ended, so it cuts hard at 30 s,
    /// mid-word, and after the last full window it drops whatever is left when under a
    /// second remains ("if only 1 second left, then stop"). A dictation over 30 s lost words
    /// at every 30 s mark and sometimes its last second (reported Oct 21 2026: "the last
    /// section will be left out", "the whole passage might get garbled"). Audio longer than
    /// one window is cut at pauses into pieces of at most 30 s and each piece is decoded as
    /// a single window. no_context is on, so independent pieces are what whisper did anyway,
    /// minus the mid-word cuts.
    static let windowSeconds: Double = 30
    static func windowPieces(_ audio: [Float]) -> [Range<Int>] {
        let limit = Int(sampleRate * windowSeconds)
        guard audio.count > limit else { return [0..<audio.count] }
        // Target 24 s: segmentBounds may cut up to 25% later, which is 30 s, never past it.
        var pieces = segmentBounds(audio, sampleRate: sampleRate, target: windowSeconds * 0.8)
        // A final sliver under a second joins the piece before it when that still fits.
        if pieces.count >= 2, let last = pieces.last, last.count < Int(sampleRate),
           let prev = pieces.dropLast().last, prev.count + last.count <= limit {
            pieces.removeLast(2)
            pieces.append(prev.lowerBound..<last.upperBound)
        }
        return pieces
    }

    private static func transcribe(modelPath: String, audio: [Float], language: String,
                                   beam: BeamPolicy = .adaptive, initialPrompt: String? = nil,
                                   abortFlag: WhisperAbortFlag? = nil,
                                   shouldStop: (@Sendable () -> Bool)? = nil) throws -> String {
        let pieces = windowPieces(audio)
        guard pieces.count > 1 else {
            return try decodeWindow(modelPath: modelPath, audio: audio, language: language,
                                    beam: beam, initialPrompt: initialPrompt, abortFlag: abortFlag)
        }
        yapdiag(String(format: "whisper: %.1fs cut at pauses into %d windows", Double(audio.count) / sampleRate, pieces.count))
        let minSamples = Int(sampleRate * 1.2)
        var parts: [String] = []
        for (index, range) in pieces.enumerated() {
            if abortFlag?.aborted == true || shouldStop?() == true {
                yapdiag(String(format: "whisper window %d/%d skipped, decode cancelled",
                               index + 1, pieces.count))
                break
            }
            var piece = Array(audio[range])
            if piece.count < minSamples { piece.append(contentsOf: repeatElement(0, count: minSamples - piece.count)) }
            // Per-window boundaries (QA12): inside a multi-window
            // decode the last line names the window in flight.
            let windowClock = Date()
            yapdiag(String(format: "whisper window %d/%d start (%.1fs)", index + 1, pieces.count,
                           Double(piece.count) / sampleRate))
            let text = try decodeWindow(modelPath: modelPath, audio: piece, language: language,
                                        beam: beam, initialPrompt: initialPrompt, abortFlag: abortFlag)
            yapdiag(String(format: "whisper window %d/%d done in %.2fs (%d chars)", index + 1, pieces.count,
                           Date().timeIntervalSince(windowClock), text.count))
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    /// One whisper_full over a single <=30 s window.
    private static func decodeWindow(modelPath: String, audio: [Float], language: String,
                                     beam: BeamPolicy = .adaptive, initialPrompt: String? = nil,
                                     abortFlag: WhisperAbortFlag? = nil) throws -> String {
        beginGeneration(); defer { endGeneration() }
        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        let context = try sharedContext(for: modelPath)

        // ADAPTIVE DECODING: greedy is fine on clean speech, but in heavy background
        // noise it commits to one token path and silently drops words - a real dictation
        // lost the "isn't" in "the app isn't able to understand me" (6dB SNR room noise;
        // beam search recovered it). Beam-5 costs a few times more compute, so it only
        // engages when the clip actually measures noisy - turbo transcribes 17s in ~0.4s,
        // leaving plenty of headroom. Live PREVIEW passes never beam (.greedyOnly):
        // provisional text repainted every 1.5s doesn't justify 5x compute while the CPU
        // is already recording, and in a noisy room every preview pass was beaming.
        let adaptive = beam == .adaptive
        let snrDB = adaptive ? Self.quickSNR(audio) : 100
        // Clipping counts as degradation too - and it RAISES the measured SNR, so a
        // clipped shout in a loud room sails past the SNR gate looking pristine while
        // whisper reads square waves ("Detailed." from a full sentence).
        var clipped = 0
        if adaptive { for s in audio where abs(s) > 0.985 { clipped += 1 } }
        let clippedFrac = Double(clipped) / Double(max(1, audio.count))
        // Gate at 18 dB, not 12. Real-world microphone dictation (built-in mics, ordinary
        // rooms, fans) measures 12-16 dB SNR here - captured logs from a live user showed
        // EVERY normal dictation landing in that band and running greedy, dropping words,
        // while only the rare sub-12 clip got the beam rescue. Clean studio speech is
        // 25-40 dB, so an 18 dB gate still leaves genuinely-clean audio on fast greedy and
        // moves the common noisy case onto beam-5. Beam is a superset search of greedy, so
        // this only ever helps accuracy; the cost is compute, and turbo has headroom to spare.
        let noisy = adaptive && (snrDB < 18 || clippedFrac > 0.001)
        // NOTE: beam-3-always for quantized models was tried here and measured on 60 real
        // dictations: no accuracy gain over adaptive greedy/beam-5 (7.0% vs 6.5% divergence
        // from the fp16 reference), so it was removed. Adaptive decoding stands.
        var params = whisper_full_default_params(noisy ? WHISPER_SAMPLING_BEAM_SEARCH
                                                       : WHISPER_SAMPLING_GREEDY)
        if noisy { params.beam_search.beam_size = 5 }
        // NOTE: audio_ctx reduction (encoding less than the full 30s window) was tried
        // here and REVERTED: it roughly doubled short-clip speed on synthetic benchmarks
        // but produced fragmented word salad on real microphone speech within minutes of
        // shipping ("you're a key's, you're a big, you're a bag"). The encoder wants its
        // full window; the model was trained that way. Do not re-add without an accuracy
        // harness over real recorded speech.
        yapdiag("whisper: snr=\(String(format: "%.1f", snrDB))dB clip=\(String(format: "%.2f", clippedFrac * 100))% decode=\(noisy ? "beam5" : "greedy")")
        // Track how good the input actually is over time, so a slow slide into an unusable
        // signal gets named instead of silently degrading every transcript.
        InputHealth.record(snrDB: Double(snrDB), peak: Self.lastMeasuredPeak)
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.suppress_blank = true
        // The tokens whisper uses to caption sound rather than transcribe speech: "*", "[",
        // "(", "\u{266A}" and friends. With them suppressed, "*computer voice*" cannot be
        // generated in the first place. Spoken punctuation is words at this stage ("open
        // paren"), so nothing a user dictates is lost.
        params.suppress_nst = true
        params.no_timestamps = true
        // TOKEN CAP (QA12): with no timestamps the seek never advances
        // until a segment ends, and the default max_tokens of 0 lets
        // the token loop run to the full text context on noise that
        // never emits an end token - one beam decode could pin the
        // CPU for minutes inside a single 30 s window. 2000 tokens is
        // an order of magnitude past the fastest plausible speech in
        // one window, so real dictation never truncates; the loop now
        // has a hard ceiling instead.
        params.max_tokens = 2000
        params.n_threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))

        let langCString = strdup(language)
        defer { free(langCString) }
        params.language = UnsafePointer(langCString)

        // VOCABULARY PRIMING: bias the decoder toward the user's own words (see promptBias).
        // strdup because params.initial_prompt is a borrowed C pointer that must outlive the
        // whisper_full call; freed after. Empty/nil prompt leaves the decoder unbiased.
        let promptCString: UnsafeMutablePointer<CChar>? = (initialPrompt?.isEmpty == false) ? strdup(initialPrompt!) : nil
        defer { if let promptCString { free(promptCString) } }
        if let promptCString { params.initial_prompt = UnsafePointer(promptCString) }

        // ggml polls this during graph compute; returning true unwinds the decode
        // within milliseconds. The closure must not capture (C function pointer):
        // the flag rides in as user data, unretained - every caller holds its flag
        // for the whole session, far past this call.
        if let abortFlag {
            params.abort_callback = { data in
                guard let data else { return false }
                return Unmanaged<WhisperAbortFlag>.fromOpaque(data).takeUnretainedValue().aborted
            }
            params.abort_callback_user_data = Unmanaged.passUnretained(abortFlag).toOpaque()
        }

        let status = audio.withUnsafeBufferPointer { pointer in
            whisper_full(context, params, pointer.baseAddress, Int32(pointer.count))
        }
        guard status == 0 else {
            // An aborted decode is not a failure - the caller asked for this stop
            // (preview superseded at the stop press, session cancelled). Empty
            // text is the answer; an error would surface as a bogus failure.
            if abortFlag?.aborted == true { return "" }
            throw TranscriptionError.unavailable(String(localized: "Transcription failed (whisper error \(status)). Try again or switch models."))
        }
        if abortFlag?.aborted == true { return "" }

        var text = ""
        for i in 0..<whisper_full_n_segments(context) {
            if let segment = whisper_full_get_segment_text(context, i) {
                text += String(cString: segment)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

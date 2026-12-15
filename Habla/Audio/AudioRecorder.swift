import Foundation
import AVFoundation
import AudioToolbox

/// Raw (pre-gain) level statistics for one recording session. See
/// `AudioRecorder.rawLevelStats()`.
struct RawLevelStats {
    var peak: Float
    var floor: Float
    var peak92: Float
    var activeSeconds: Double
    /// Total captured session time (sum of buffer durations). Zero only
    /// for empty stats. The gate judges active time against it: seconds
    /// scattered over a long hold are not sustained speech.
    var durationSeconds: Double = 0
    /// Most active seconds inside any one 5 s window of the session.
    /// Speech bursts concentrate. Dither scatters.
    var densestWindowActiveSeconds: Double = 0
}

/// Captures microphone audio with AVAudioEngine. Audio buffers are deep-copied and
/// handed to a serial queue so any format conversion happens OFF the real-time render
/// thread (converting on the render thread is a documented crash).
final class AudioRecorder: @unchecked Sendable {
    /// Recreated per session (see start()): reusing ONE AVAudioEngine for the app's lifetime lets
    /// a wedged CoreAudio output-node/HAL state persist between sessions - after a force-kill of an
    /// audio-active instance, engine.start() then fails -10875 on kAUInitialize(outputNode) or hangs.
    /// A brand-new engine always has a clean graph.
    private var engine = AVAudioEngine()

    /// ROUTE KEEP-ALIVE. The always-hot guarantee dies silently whenever the system stops
    /// the engine behind our back: sleep/wake, display sleep, screen lock, a Bluetooth
    /// headset joining or leaving, or a default-device change all halt AVAudioEngine (or
    /// change its configuration) without any call of ours - the route then sits COLD until
    /// the next dictation, whose first 1-3s of audio the waking hardware never delivers.
    /// Cure: watch for configuration changes AND run a heartbeat that revives the engine
    /// whenever it is found stopped while we believe it should be hot.
    private var keepAlive: Timer?
    /// True while start()/arm() is mutating the engine on its detached task. The main
    /// thread's keep-alive/idle machinery must keep its hands off during that window -
    /// concurrent AVAudioEngine mutation is the -10849/segfault class of race.
    private let armLock = NSLock()
    private var _armInFlight = false
    private var armInFlight: Bool {
        get { armLock.lock(); defer { armLock.unlock() }; return _armInFlight }
        set { armLock.lock(); _armInFlight = newValue; armLock.unlock() }
    }
    func installKeepAlive() {
        guard keepAlive == nil else { return }
        // queue: nil, then hop to main OURSELVES. With queue: .main, NotificationCenter posts
        // from AVFAudio's engine queue and WAITS for main to run the block; main meanwhile
        // calls engine.stop() or releases an engine, both of which dispatch_sync onto that
        // same engine queue. That is the hang of 2026-09-11 14:39 (1.5.2 dev): both sides
        // waiting on each other forever, 0% CPU.
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] note in
            let sender = note.object as? AVAudioEngine
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Retired engines keep posting after a device change, and the fresh engine
                // posts once when arm() routes it. Reacting to either rebuilt again, which made
                // another engine, which posted again: six rebuilds in 250 ms, and a route
                // declared dead before the hardware had delivered a single buffer.
                guard sender == nil || sender === self.engine else { return }
                guard Date().timeIntervalSince(self.lastRouteBuild) > 1.5 else { return }
                self.scheduleConfigChangeReaction()
            }
        }
        let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.reviveIfCold("heartbeat")
        }
        timer.tolerance = 2.0   // coalesce wakeups; exact timing is irrelevant here
        RunLoop.main.add(timer, forMode: .common)
        keepAlive = timer
    }
    /// When we last built a route ourselves; a configuration change inside 1.5 s of that is
    /// our own doing, not the user's device changing.
    private var _lastRouteBuild = Date.distantPast
    private var lastRouteBuild: Date {   // written from start()'s task, read on main
        get { armLock.lock(); defer { armLock.unlock() }; return _lastRouteBuild }
        set { armLock.lock(); _lastRouteBuild = newValue; armLock.unlock() }
    }
    private var configReaction: DispatchWorkItem?
    private func scheduleConfigChangeReaction() {
        // Config changes land mid-transition; give the route a beat to settle first, and
        // coalesce a burst into one reaction.
        configReaction?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.configReaction = nil
            if self.isRunning {
                    // MID-SESSION device change (headset died, default input switched):
                    // the engine halts silently and the rest of the dictation would be
                    // lost while the UI still says "Listening". Rebuild the route in
                    // place and keep capturing - the session's callbacks are still
                    // plugged in, so audio resumes into the SAME transcription.
                    self.rebuildRouteMidSession()
                } else {
                    self.reviveIfCold("config change")
                }
        }
        configReaction = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: item)
    }
    /// A device change killed the route while a session is LIVE: bring capture back on
    /// the new device without ending the session. The resident tap is reinstalled at the
    /// new device's format; the whisper/apple engines convert per-buffer, so the session
    /// continues seamlessly. A gap of ~1s of audio (the transition) is the only loss.
    private func rebuildRouteMidSession() {
        controlQueue.async { [weak self] in self?.rebuildRouteMidSessionNow() }
    }
    @discardableResult
    private func rebuildRouteMidSessionNow() -> Bool {
        guard isRunning, !armInFlight, !usingDirectInput else { return false }   // direct capture owns the route
        // ALWAYS a fresh engine. Reusing the old engine's input node after a route change
        // crashed in the field (1.2 (7), SIGABRT in installTap): the node reports a STALE
        // cached format that passes the >0 guards while the hardware underneath already
        // runs at the new device's rate, and the mismatched tap install raises an
        // NSException Swift cannot catch. A fresh engine re-queries the hardware, so its
        // reported format is consistent with reality by construction.
        // The old one is retired, not released: `engine = AVAudioEngine()` on its own ran
        // -[AVAudioEngine dealloc] right here on main, mid device change (see EngineGraveyard).
        retireEngine()
        lastRouteBuild = Date()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            yapdiag("recorder: mid-session device change - NO input available")
            return false
        }
        ensureResidentTap(format, on: input)
        engine.prepare()
        do {
            try engine.start()
            yapdiag("recorder: mid-session route rebuilt fresh (\(Int(format.sampleRate))Hz) - capture continues")
            return true
        } catch {
            yapdiag("recorder: mid-session rebuild failed (\(error))")
            return false
        }
    }

    // MARK: Stall watchdog

    /// When the capture last delivered a buffer to the running session (paused or not), or
    /// distantPast before the first one. A route can stop delivering in the middle of a
    /// dictation with no configuration change, no error and the hardware still running
    /// (2026-10-13 23:26, built-in mic, engine path: five minutes of "Listening..." and
    /// nothing captured). The controller polls this and rebuilds the capture in place.
    private let bufferClockLock = NSLock()
    private var _lastBufferAt = Date.distantPast
    private var lastBufferAt: Date {
        get { bufferClockLock.lock(); defer { bufferClockLock.unlock() }; return _lastBufferAt }
        set { bufferClockLock.lock(); _lastBufferAt = newValue; bufferClockLock.unlock() }
    }

    /// Seconds since the running session last received audio. Nil when no session is
    /// running or before its first buffer (the dead-route watchdog owns that window).
    var secondsSinceLastBuffer: TimeInterval? {
        guard isRunning else { return nil }
        let last = lastBufferAt
        guard last != .distantPast else { return nil }
        return Date().timeIntervalSince(last)
    }

    /// What the capture looked like when it went quiet, for the log.
    var stallReport: String {
        let quiet = secondsSinceLastBuffer.map { String(format: "%.1fs", $0) } ?? "n/a"
        let path = usingDirectInput ? "direct" : "engine"
        let defaultUID = AudioInputDevices.defaultInputUID() ?? "none"
        return "quiet=\(quiet) path=\(path) engineRunning=\(engine.isRunning) directRunning=\(direct?.isRunning ?? false) buffers=\(bufferCount) routed=\(routedDeviceUID ?? "default") chosen=\(preferredDeviceUID ?? "default") systemDefault=\(defaultUID) paused=\(isPaused)"
    }

    #if DEBUG
    /// Test hook: silence the capture the way the field stall did, leaving the session
    /// running and the route believing it is live, so the watchdog has to notice.
    func debugSimulateStall() {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            if self.usingDirectInput { self.direct?.stop() } else { self.engine.pause() }
            yapdiag("recorder: DEBUG stall simulated (\(self.usingDirectInput ? "direct unit stopped" : "engine paused"))")
        }
    }
    #endif

    /// Bring a stalled capture back without ending the session: the same callbacks, the
    /// same recording file, the same transcription. The engine path gets a fresh engine
    /// (the device-change rebuild); the direct path restarts its CoreAudio unit.
    func recoverStalledCapture(_ completion: @escaping (Bool) -> Void) {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning, !self.armInFlight else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let ok: Bool
            if self.usingDirectInput {
                if let unit = self.direct, let uid = self.routedDeviceUID,
                   let device = AudioInputDevices.device(forUID: uid) {
                    do {
                        try unit.start(deviceUID: uid, deviceID: device.id) { [weak self] buffer in self?.residentTap(buffer) }
                        yapdiag("recorder: stalled direct capture restarted on \(device.name)")
                        ok = true
                    } catch {
                        yapdiag("recorder: stalled direct capture could not restart (\(error))")
                        ok = false
                    }
                } else {
                    yapdiag("recorder: stalled direct capture has no device to restart on")
                    ok = false
                }
            } else {
                ok = self.rebuildRouteMidSessionNow()
            }
            self.lastBufferAt = Date()   // a fresh fuse for the rebuilt route
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private func reviveIfCold(_ why: String) {
        controlQueue.async { [weak self] in self?.reviveIfColdNow(why) }
    }
    private func reviveIfColdNow(_ why: String) {
        guard !isRunning, !prewarmActive, !armInFlight, !engine.isRunning, engineMayOpenInput else { return }
        // Keep-warm off (or its standby window expired) and nobody at the keyboard: a cold
        // route is the DESIRED state (mic released, indicator off). Reviving here silently
        // defeated the setting.
        guard (keepWarm && !warmStandbyExpired) || activityHoldActive else { return }
        engine.prepare()
        do {
            try engine.start()
            yapdiag("recorder: revived cold route (\(why)) - instant capture restored")
        } catch {
            // A wedged graph never recovers by restarting - rebuild fresh, exactly like start()'s
            // fallback, and in retireEngine's order: the tap comes off BEFORE the old engine is
            // dropped (releasing an engine with a live tap is a documented SIGABRT).
            retireEngine()
            lastRouteBuild = Date()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            if format.sampleRate > 0, format.channelCount > 0 { ensureResidentTap(format, on: input) }
            engine.prepare()
            try? engine.start()
            yapdiag("recorder: revive rebuilt a fresh engine (\(why)) - start ok: \(engine.isRunning)")
        }
    }

    private let processingQueue = DispatchQueue(label: "com.whoansi.habla.audio-processing")
    /// Every engine stop/start/reset that is not part of a session's own arm() runs here, never
    /// on the main thread. AudioOutputUnitStop waits for CoreAudio's IO thread, and with a
    /// Bluetooth device mid-connection that wait ran 34 seconds (2026-09-16 16:22, a Phonak
    /// hearing aid pairing while the idle power-down fired): the whole app froze with it.
    private let controlQueue = DispatchQueue(label: "com.whoansi.habla.audio-control", qos: .userInitiated)
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var onLevel: ((Float) -> Void)?

    /// Loudest RAW (pre-gain) buffer RMS this session. The AGC carries a
    /// converged gain across sessions and can amplify room dither to
    /// speech level, so post-gain levels cannot tell voice from noise;
    /// this raw peak can. Written on the tap thread, read on the main
    /// actor: a plain Float, the same discipline as the other tap state.
    private(set) var sessionPeakRawRMS: Float = 0

    /// Per-buffer RAW RMS history this session, the evidence the silence
    /// gate and the no-voice auto-stop judge: percentiles and active
    /// seconds over the signal BEFORE any gain. Constant device noise
    /// measures 0.0060 raw peak in the VM lane, too close to quiet-speech
    /// peaks for a level threshold, but its envelope is flat where speech
    /// rises and falls. Appended on the tap thread under `rawStatsLock`;
    /// capped well past the hard recording maximum.
    private var rawStatsLock = NSLock()
    private var rawHistory: [(rms: Float, seconds: Double)] = []
    private static let rawHistoryCap = 20_000
    /// Window for the densest-active measure in `rawLevelStats()`.
    static let densestWindowSeconds = 5.0

    /// Snapshot statistics over the session's raw buffer levels.
    func rawLevelStats() -> RawLevelStats {
        rawStatsLock.lock()
        let history = rawHistory
        let peak = sessionPeakRawRMS
        rawStatsLock.unlock()
        guard !history.isEmpty else {
            return RawLevelStats(peak: peak, floor: 0, peak92: 0, activeSeconds: 0)
        }
        let sorted = history.map(\.rms).sorted()
        func percentile(_ p: Double) -> Float {
            sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
        }
        let floor = percentile(0.15)
        let peak92 = percentile(0.92)
        // Same active gate shape as SpeechEnhancer.analyze, on raw levels.
        let gate = max(floor * 2.5, 0.0025)
        var active = 0.0
        var duration = 0.0
        for entry in history {
            duration += entry.seconds
            if entry.rms > gate { active += entry.seconds }
        }
        let densest = Self.densestWindowActive(history, gate: gate)
        return RawLevelStats(peak: peak, floor: floor, peak92: peak92, activeSeconds: active,
                             durationSeconds: duration, densestWindowActiveSeconds: densest)
    }

    /// The most active seconds inside any one densest-window span of
    /// session time. Two pointers over the arrival order. Speech
    /// concentrates its active seconds. Dither spreads them.
    static func densestWindowActive(_ history: [(rms: Float, seconds: Double)], gate: Float) -> Double {
        var densest = 0.0
        var windowActive = 0.0
        var windowSpan = 0.0
        var left = history.startIndex
        for right in history.indices {
            windowSpan += history[right].seconds
            if history[right].rms > gate { windowActive += history[right].seconds }
            while windowSpan > densestWindowSeconds {
                windowSpan -= history[left].seconds
                if history[left].rms > gate { windowActive -= history[left].seconds }
                left += 1
            }
            densest = max(densest, windowActive)
        }
        return densest
    }

    /// THE RESIDENT TAP. An idle AVAudioEngine with no tap does NOT pull from the mic -
    /// CoreAudio suspends the input stream, and the next tap install pays a ~0.4s hardware
    /// wake during which the route delivers near-silence (proven by the head-profile
    /// forensics: first 4 windows 0.01-0.03 RMS, then 0.50 - the missing first words).
    /// So ONE tap is installed permanently; sessions just plug their callbacks in and out.
    /// The tap pulls continuously, so the stream never suspends and the first pressed
    /// millisecond is real audio.
    private let sessionLock = NSLock()
    private var sessionLevelCB: ((Float) -> Void)?
    private var sessionBufferCB: ((AVAudioPCMBuffer) -> Void)?
    private var probeCB: ((Float) -> Void)?
    /// Arm generation that plugged the current session callbacks. Failed-arm cleanup
    /// clears the callbacks only when its own generation still owns them. A stale arm
    /// must never clear a newer session's callbacks.
    private var sessionArmGeneration = -1
    private var residentFormat: AVAudioFormat?      // what the tap actually delivers; nil until the first buffer
    private var residentAsked: AVAudioFormat?       // what the node claimed at install time, for the diag line
    private var residentInstalled = false
    private var residentEngineID: ObjectIdentifier?
    /// A session's recording file is created from the FIRST live buffer's format, not from a
    /// queried one, so it can never be written in a format the tap is not delivering.
    private var pendingFileURL: URL?
    /// Pre-roll held back until the first live buffer proves it is in the same format.
    private var pendingRoll: [AVAudioPCMBuffer] = []
    /// PRE-ROLL: the freshest ~0.5s of idle audio, continuously refreshed by the resident
    /// tap. A dictation prepends it, so speech that began a breath BEFORE the press is
    /// still in the recording - the press reaches back in time.
    private var preRoll: [AVAudioPCMBuffer] = []
    private var preRollLastAppend = Date.distantPast

    /// Toggling voice processing REBUILDS the input route - the installed tap dies with
    /// the old route while our tracking still says "installed", so every later session
    /// captured nothing (the "second and third dictation record nothing" bug). Every VP
    /// toggle must invalidate the tracking so the next ensure genuinely reinstalls.
    private func invalidateResidentTap() {
        residentFormat = nil
        residentAsked = nil
        residentInstalled = false
        residentEngineID = nil
        // The ring holds buffers in the OLD route's format (and possibly from before a
        // stall) - never let them leak into the next session's prepend.
        sessionLock.lock(); preRoll.removeAll(); preRollLastAppend = .distantPast; sessionLock.unlock()
    }

    private func ensureResidentTap(_ format: AVAudioFormat, on input: AVAudioInputNode) {
        if residentInstalled, residentEngineID == ObjectIdentifier(engine) { return }
        input.removeTap(onBus: 0)
        // format: nil. After the input unit is pointed at another device, the node keeps
        // reporting the PREVIOUS device's format for a while (measured: 8 kHz reported through
        // prepare() and start() while the unit had moved to a 48 kHz mic). Installing with that
        // snapshot raises "Failed to create tap due to format mismatch", an NSException Swift
        // cannot catch, and the app aborts (GitHub issue #6, 1.5.1 (16), 24 kHz snapshot). With
        // nil, AVFAudio binds to whatever the node actually carries at install time, so there is
        // no snapshot left to go stale. The bound format is learned from the first buffer.
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            self?.residentTap(buffer)
        }
        residentInstalled = true
        residentFormat = nil
        residentAsked = format
        residentEngineID = ObjectIdentifier(engine)
        yapdiag("recorder: resident tap installed (asked \(Int(format.sampleRate))Hz, bound on first buffer) - input pulls continuously")
    }

    /// The first live buffer of a session is the only trustworthy statement of the tap's
    /// format. Create the recording file from it, and hand over the pre-roll only if the ring
    /// was captured in the same format; both go onto the processing queue BEFORE this buffer,
    /// so the order the transcriber sees is still pre-roll, then session.
    private func bindSession(to bound: AVAudioFormat, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        sessionLock.lock()
        let asked = residentAsked
        residentFormat = bound
        let url = pendingFileURL
        pendingFileURL = nil
        let roll = pendingRoll
        pendingRoll = []
        var file: AVAudioFile?
        if let url {
            file = try? AVAudioFile(forWriting: url, settings: bound.settings)
            audioFile = file
        }
        sessionLock.unlock()
        if let asked, asked != bound {
            yapdiag("recorder: tap bound \(Int(bound.sampleRate))Hz ch\(bound.channelCount), node had claimed \(Int(asked.sampleRate))Hz ch\(asked.channelCount) - snapshot was stale")
        }
        guard !roll.isEmpty else { return }
        guard roll.allSatisfy({ $0.format == bound }) else {
            yapdiag("recorder: dropped \(roll.count) pre-roll buffers - ring format differs from the live tap")
            return
        }
        let rollGain = max(1, inputGain)
        let ms = Int(Double(roll.count) * Double(roll[0].frameLength) / bound.sampleRate * 1000)
        processingQueue.async {
            for b in roll {
                AudioRecorder.applyGain(b, rollGain)
                onBuffer(b)
                if let file { try? file.write(from: b) }   // crash recovery covers it too
            }
        }
        yapdiag("recorder: prepended \(roll.count) pre-roll buffers (~\(ms)ms of pre-press audio)")
    }

    private func residentTap(_ buffer: AVAudioPCMBuffer) {
        sessionLock.lock()
        let levelCB = sessionLevelCB
        let bufferCB = sessionBufferCB
        let probe = probeCB
        var file = audioFile
        sessionLock.unlock()
        if let probe { probe(AudioRecorder.rawRMS(buffer)) }
        guard let levelCB, let bufferCB else {
            // Idle: the pull itself keeps the stream alive; the ring keeps the last ~0.5s
            // so the next press can reach back to speech that started before it.
            if let copy = buffer.deepCopy() {
                sessionLock.lock()
                preRoll.append(copy)
                preRollLastAppend = Date()
                // 1.0s, up from 0.5s: rapid-fire dictation starts speech BEFORE the press
                // more than half a second early (measured: 1.6s recordings of 2.2s phrases,
                // first words lost, whisper hallucinating the openings). A second of ring
                // at 16k mono is trivial memory; the reach-back must cover a fast talker.
                let cap = Int(1.0 * buffer.format.sampleRate / Double(max(1, buffer.frameLength))) + 1
                while preRoll.count > cap { preRoll.removeFirst() }
                sessionLock.unlock()
            }
            return
        }
        lastBufferAt = Date()   // the stall watchdog's clock: any session buffer, paused or not
        if isPaused {
            DispatchQueue.main.async { levelCB(0) }
            return   // drop the buffer: no transcription, no file write while paused
        }
        if bufferCount == 0 {
            let latency = Date().timeIntervalSince(startedAt)
            yapdiag(String(format: "recorder: FIRST buffer after %.0f ms", latency * 1000))
            bindSession(to: buffer.format, onBuffer: bufferCB)
            sessionLock.lock(); file = audioFile; sessionLock.unlock()   // created just now, from THIS format
        }
        bufferCount += 1
        let raw = AudioRecorder.rawRMS(buffer)
        if raw > sessionPeakRawRMS { sessionPeakRawRMS = raw }
        rawStatsLock.lock()
        if rawHistory.count < Self.rawHistoryCap {
            rawHistory.append((raw, Double(buffer.frameLength) / buffer.format.sampleRate))
        }
        rawStatsLock.unlock()
        if raw > 0.0005, !sawLiveAudio { sawLiveAudio = true }
        let peak = AudioRecorder.rawPeak(buffer)
        let gain = effectiveGain(rawRMS: raw, rawPeak: peak)   // manual * AGC, peak-guarded
        // The visualizer hears what the TRANSCRIBER hears - full gain, AGC included. The
        // old "voice's real dynamics" purity (manual boost only) left quiet mics with a
        // near-dead wave: raw RMS of 0.005 amplified 10x for the pipeline still drew as
        // 0.005 on screen, so the app was visibly ignoring speech it recorded perfectly.
        let level = AudioRecorder.normalize(raw * gain)
        DispatchQueue.main.async { levelCB(level) }
        guard let copy = buffer.deepCopy() else { return }
        if bufferCount <= 3 {
            yapdiag(String(format: "tap[%d]: raw=%.5f gain=%.2f fmt=%@",
                           bufferCount, raw, gain,
                           "\(buffer.format.sampleRate)Hz ch\(buffer.format.channelCount)"))
        }
        let spectrumCB = onSpectrum
        let analyzer = self.analyzer
        processingQueue.async {
            AudioRecorder.applyGain(copy, gain)   // amplify what the transcriber receives
            // Spectrum AFTER the gain: the wave's bands must dance to the amplified
            // signal the pipeline actually uses, not the whisper-quiet raw capture.
            if let spectrumCB, let ch = copy.floatChannelData {
                let bands = analyzer.analyze(ch[0], count: Int(copy.frameLength))
                DispatchQueue.main.async { spectrumCB(bands) }
            }
            bufferCB(copy)
            if let file { try? file.write(from: copy) }
        }
    }
    /// Optional destination for saving the raw recording. Touched only on processingQueue.
    private var audioFile: AVAudioFile?
    private(set) var isRunning = false

    /// When paused, the tap keeps running (so resume is instant) but buffers are dropped:
    /// nothing is fed to the transcriber or written to the audio file, and the meter reads
    /// zero. Read/written from both the audio thread and the main actor, so guarded by a lock.
    private let pauseLock = NSLock()
    private var _paused = false
    var isPaused: Bool {
        get { pauseLock.lock(); defer { pauseLock.unlock() }; return _paused }
        set { pauseLock.lock(); _paused = newValue; pauseLock.unlock() }
    }

    /// Manual input boost (1.0 = off) and automatic gain control for quiet speech. Set before
    /// start(); safe to nudge live from the UI. `agcGain` is touched only on the audio thread.
    var inputGain: Float = 1.0
    var autoAmplify: Bool = false
    /// Apple's voice-processing IO on the input: on-device noise suppression + echo cancellation
    /// (the FaceTime pipeline). Set before start(). Changes the input route's format, which is
    /// fine - the tap reads the format AFTER this is applied.
    var reduceNoise: Bool = false
    /// Apple's AUVoiceIO is PERMANENTLY off. Every engage/release of it rebuilds the
    /// system output route around the voice unit, which audibly wrecks other apps'
    /// playback for seconds (choppy bap-bap output at dictation start, stutter/echo
    /// while parked at idle) - and measured against the real pipeline it bought nothing:
    /// whisper's accuracy in loud rooms is carried by the app's own conditioning
    /// (peak-guarded capture, speech enhancement, beam decoding), and media is paused
    /// during dictation anyway so there is no speaker echo to cancel. `reduceNoise`
    /// (the user's "Reduce background noise" setting) now rides the software pipeline
    /// alone; nothing may ever call setVoiceProcessingEnabled(true).
    private static let voiceProcessingPermitted = false
    private var agcGain: Float = 1.0
    private let maxAutoGain: Float = 12.0
    private let maxTotalGain: Float = 40.0
    /// Running peak of the RAW input (fast attack, slow decay). The AGC's RMS target is
    /// blind to crest factor: in loud background noise the noise dominates the RMS, the
    /// AGC settles on a big gain, and the USER'S louder speech peaks then slam into the
    /// ±1 clamp - hard digital clipping that turned whole sentences into one-word
    /// transcripts. The gain is capped so the recent peak lands at ~0.85, never the rail.
    private var rawPeakTracker: Float = 0
    /// Running estimate of the RAW room floor: drops to a quiet buffer at once, climbs
    /// back slowly. The auto-amplify gate is measured against THIS, not a fixed number,
    /// so a quiet talker in a quiet room is still lifted (see effectiveGain).
    private var rawFloorTracker: Float = 0.004
    private var bufferCount = 0   // diagnostic: how many mic buffers the tap actually received
    private var startedAt = Date()   // diagnostic: measures time-to-first-buffer (cold-route dead window)
    /// True once the tap has seen a buffer with REAL signal (not the all-zero buffers a cold or
    /// dead input route delivers). The controller polls this to catch a session whose route came
    /// up dead - buffers flowing, every sample zero - and rebuild the engine before the user
    /// loses a whole dictation to silence. Written on the audio thread, read from the main actor.
    private let liveLock = NSLock()
    private var _sawLiveAudio = false
    private(set) var sawLiveAudio: Bool {
        get { liveLock.lock(); defer { liveLock.unlock() }; return _sawLiveAudio }
        set { liveLock.lock(); _sawLiveAudio = newValue; liveLock.unlock() }
    }

    /// Set by the dead-route watchdog: the LAST session's route came up dead, so the next
    /// session should skip straight to a fresh engine instead of burning 2s rediscovering it.
    var startFreshNextSession = false

    /// Wait until the route proves it's alive (a non-zero buffer) or the timeout passes.
    func waitUntilLive(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if sawLiveAudio { return true }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        return sawLiveAudio
    }

    /// FFT frequency bands of the live audio, for the visualizers. Set before start().
    var onSpectrum: ((SpectrumBands) -> Void)?
    /// UID of the input device to capture from (the user's Input source pick). nil = system
    /// default. Set before start(); applied to the engine's input unit each session.
    var preferredDeviceUID: String?
    /// True when another app captures input at start (a call). Set before
    /// start(). start() then binds the capture device with the bare HAL
    /// unit first. The engine input node opens the system default first
    /// and caches its format. A call voice unit sets that route format,
    /// so the cached format can fail the arm or deliver silence. The
    /// bare unit binds the device itself and reads the real format.
    /// See `CallActivity`.
    var preferDirectCapture = false
    /// False only on the last-resort arm that takes the system default input instead.
    private var routeToPreferred = true
    /// Set when the running session is on the system default because the chosen device could
    /// not be routed; the Dictation page reads it to say so. Cleared on the next clean arm.
    private(set) var fellBackToDefaultInput = false
    /// The system default input's UID the last time routing to the chosen device failed.
    /// While the default is still that device, later starts skip straight to the fallback
    /// instead of paying for two doomed attempts first.
    private var fallbackDefaultUID: String?
    /// True when the engine may open its input node at all. The engine's input node always
    /// opens the SYSTEM DEFAULT input first, whatever device it is later pointed at, and on a
    /// Mac whose default is a Bluetooth hearing aid or headset that single open engages the
    /// device's microphone profile: the aids drop from music quality to 8 kHz phone quality the
    /// instant it happens (2026-09-16 16:56:44, two failed engine attempts before the direct
    /// capture took over). So while a chosen microphone is not the default, the engine is not
    /// touched: not for a session, not for a prewarm, not for a keep-warm revive.
    var engineMayOpenInput: Bool {
        guard let preferred = preferredDeviceUID else { return true }
        let def = AudioInputDevices.defaultInputUID()
        return def == nil || def == preferred
    }
    /// Capture straight from CoreAudio on the chosen device, used when the engine cannot be
    /// routed to it. Nil whenever the engine is doing the capturing.
    private var direct: DirectInput?
    private(set) var usingDirectInput = false
    /// Read by the Dictation page: the device the last session actually ran on when the chosen
    /// one could not be routed. Nil whenever the chosen microphone was used.
    static private(set) var lastFallback: (defaultUID: String, defaultName: String)?
    /// The device the CURRENT engine was last routed to. When the user's pick differs, the
    /// next session must start on a FRESH engine: re-routing a warm engine's input unit
    /// leaves the node reporting a stale cached format, and installing the tap with that
    /// format raises an NSException Swift cannot catch (four SIGABRTs in one day, all in
    /// installTapOnBus, all right after the Input source was changed in Settings).
    private var routedDeviceUID: String?
    private let analyzer = SpectrumAnalyzer()

    /// Gain to apply to this buffer: the manual boost, times an AGC factor that eases quiet
    /// speech up toward a comfortable level (fast to rise, slow to fall, held during near-silence
    /// so background hiss isn't amplified). Runs on the audio thread only.
    private func effectiveGain(rawRMS: Float, rawPeak: Float) -> Float {
        // Track the recent true peak: jump up instantly, bleed off slowly (~2% per buffer,
        // a few seconds at typical buffer rates) so one shout guards the next one.
        rawPeakTracker = max(rawPeak, rawPeakTracker * 0.98)
        // Room floor: follow a quieter buffer immediately, drift up 1% per buffer otherwise,
        // and never below the mic's own self-noise.
        rawFloorTracker = max(0.0004, min(rawRMS, rawFloorTracker * 1.01))
        var gain = inputGain
        if autoAmplify {
            let target: Float = 0.09        // ~ -21 dB, a comfortable speech RMS
            // RELATIVE gate: chase only when this buffer clearly rises above the room's own
            // floor. The old fixed 0.004 gate stalled the AGC for a quiet talker whose voice
            // arrived at 0.004-0.008 raw (input volume 27%): the words were treated as hiss
            // and never lifted. Silence and steady hiss sit AT the floor and still hold.
            let noiseFloor: Float = max(rawFloorTracker * 2.0, 0.0012)
            if rawRMS > noiseFloor {
                // Chase the target from the POST-manual-gain level, not the raw one. The AGC
                // multiplying blindly on top of a high manual boost drove speech into the ±1
                // hard clip (verified: manual gain 9x -> distorted audio -> garbage transcripts),
                // so with a big manual boost the AGC must ease OFF (below 1) rather than pile on.
                let amplified = rawRMS * max(inputGain, 0.01)
                let desired = min(maxAutoGain, max(0.05, target / amplified))
                let rate: Float = desired > agcGain ? 0.2 : 0.03   // quick attack, gentle release
                agcGain += (desired - agcGain) * rate
            }
            gain *= agcGain
        }
        gain = min(gain, maxTotalGain)
        // PEAK GUARD: whatever the RMS chase wants, the loudest recent sample must land
        // at ~0.85 after gain, not the rail. (Headroom, not a limiter - the soft knee in
        // applyGain catches the stragglers this running estimate hasn't seen yet.)
        if rawPeakTracker > 0.001 {
            gain = min(gain, 0.85 / rawPeakTracker)
        }
        return max(gain, 0.05)
    }

    /// Voice processing (the FaceTime pipeline) DUCKS all other system audio by default -
    /// with the warm-held engine, that muted the user's music/videos even while NOT
    /// dictating ("audio refuses to play or is very muted"). Tell it to never duck.
    private static func disableOtherAudioDucking(_ input: AVAudioInputNode) {
        guard input.isVoiceProcessingEnabled else { return }
        if #available(macOS 14.0, *) {
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false,
                                                                     duckingLevel: .min)
        }
    }

    /// First AVAudioEngine session after launch can capture pure silence while CoreAudio warms
    /// the input route (observed: a full first dictation of all-zero levels -> empty transcript).
    /// Spin the engine briefly at launch so the route is hot before the first real recording.
    private var prewarmActive = false

    /// Fully release the audio route once the user has been idle for a while: stop the
    /// engine AND tear down the voice-processing unit. An initialized AUVoiceIO - even on
    /// a paused engine - keeps macOS in system-wide "voice chat" mode: output is processed
    /// and Bluetooth falls back to the low-quality voice codec, which quietly degraded ALL
    /// system audio the entire time the app was open. Cold restarts stay instant (plain
    /// start, 1-6ms; VP rejoins via the post-session prewarm), so idle costs nothing.
    private var idlePowerDown: DispatchWorkItem?
    private func scheduleIdlePowerDown(after seconds: TimeInterval = 20) {
        idlePowerDown?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isRunning else { return }   // a live session owns the route; stop() reschedules
            // Busy in a transient state (prewarm confirming, engine mutation mid-flight):
            // DO NOT bail silently - a bailed power-down left VP parked on the system
            // output indefinitely (stuttering, echoing playback at idle). Try again soon.
            guard !self.prewarmActive, !self.armInFlight else {
                self.scheduleIdlePowerDown(after: 3)
                return
            }
            // If warmth is still wanted (activity hold / keep-warm standby), the engine
            // comes right back up - but VP-FREE: a warm plain route gives the same instant
            // start without holding the whole system in degraded voice mode. With keep-warm
            // OFF and no activity hold, the route is fully released: tap out, engine
            // stopped, and the mic indicator turns off. That is what the setting promises.
            let wantWarm = ((self.keepWarm && !self.warmStandbyExpired) || self.activityHoldActive) && self.engineMayOpenInput
            if self.engine.isRunning { self.engine.stop() }
            // Same rule as releaseVoiceProcessingNow: never create the input node on an
            // engine that never opened its input, or the default device (a Bluetooth
            // hearing aid) gets opened by a power-DOWN.
            guard self.residentInstalled || wantWarm else { return }
            let input = self.engine.inputNode
            if input.isVoiceProcessingEnabled {
                try? input.setVoiceProcessingEnabled(false)
                self.invalidateResidentTap()   // the toggle rebuilt the route; the tap died with it
                yapdiag("recorder: idle power-down - voice processing released, system audio back to full quality")
            }
            if wantWarm {
                let format = input.outputFormat(forBus: 0)
                if format.sampleRate > 0, format.channelCount > 0 { self.ensureResidentTap(format, on: input) }
                self.engine.prepare()
                try? self.engine.start()
                yapdiag("recorder: route re-warmed VP-free")
            } else {
                input.removeTap(onBus: 0)
                self.invalidateResidentTap()
                yapdiag("recorder: route fully released - microphone indicator off")
            }
        }
        idlePowerDown = item
        controlQueue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func prewarmRoute(withVoiceProcessing: Bool = false) {
        // Test hosts never open the microphone (see PermissionsManager.isRunningTests).
        guard !PermissionsManager.isRunningTests else { return }
        guard engineMayOpenInput else { yapdiag("recorder: prewarm skipped - chosen input is not the system default"); return }
        guard !isRunning, !prewarmActive else { return }
        idlePowerDown?.cancel()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return }
        // AUVoiceIO is permanently off (voiceProcessingPermitted): every warmth path is
        // PLAIN. The parameter survives for call-site compatibility but can never engage.
        let wantVP = withVoiceProcessing && reduceNoise && Self.voiceProcessingPermitted
        if input.isVoiceProcessingEnabled != wantVP {
            if engine.isRunning { engine.stop() }
            try? input.setVoiceProcessingEnabled(wantVP)
            invalidateResidentTap()   // route rebuilt - the tap must be reinstalled
        }
        if wantVP { Self.disableOtherAudioDucking(input) }
        prewarmActive = true
        let started = Date()
        // Spin until the hardware PROVES it's awake (first non-silent buffer), not for a fixed
        // interval: a cold route can deliver zeroed buffers for over a second, and a timed 0.7s
        // spin of zeros warmed nothing - the first real dictation then recorded pure silence.
        var confirmedWarm = false
        ensureResidentTap(format, on: input)
        sessionLock.lock()
        probeCB = { [weak self] rms in
            guard !confirmedWarm, rms > 0.0005 else { return }
            confirmedWarm = true
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            yapdiag("mic prewarm: route confirmed live after \(ms)ms")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.endPrewarm() }
        }
        sessionLock.unlock()
        engine.prepare()
        try? engine.start()
        // Cap: if no live audio in 4s (muted hardware mic, no ambient signal), stop anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self, self.prewarmActive else { return }
            if !confirmedWarm { yapdiag("mic prewarm: no live signal within 4s, stopping") }
            self.endPrewarm()
        }
    }

    private func endPrewarm() {
        guard prewarmActive else { return }
        prewarmActive = false
        sessionLock.lock(); probeCB = nil; sessionLock.unlock()   // the RESIDENT tap stays
        // VP's idle grace is SHORT. While AUVoiceIO is resident the whole system runs in
        // voice mode, and on macOS 26.x that audibly degrades other apps' playback
        // (stutter, doubled/echoing output) - not just a slight muffle. 6s still covers
        // the rapid back-to-back redictation the prewarm exists for; after that the
        // route stays warm but PLAIN, which starts just as instantly.
        var grace: TimeInterval = engine.inputNode.isVoiceProcessingEnabled ? 6 : 20
        if !keepWarm, !activityHoldActive { grace = 2 }   // default: prewarm ends, mic lets go
        if keepWarm {
            // Leave the engine RUNNING: the whole point of prewarm is a hot route, and
            // stopping here made the FIRST dictation after launch cold again ("recordings
            // must start instantaneously" - so the route is warm from launch onward).
            scheduleWarmShutdown()
            scheduleIdlePowerDown(after: grace)   // VP released after the grace; route re-warms VP-free
        } else if activityHoldActive {
            scheduleIdlePowerDown(after: grace)   // same: activity warmth continues, but VP-free
            // Activity-driven warmth: the user is at the keyboard, so keep the route hot;
            // the activity timer (holdWarmForActivity) powers it down once they go idle.
        } else {
            // Engine stays RUNNING: a cold route loses the first words of the next
            // dictation (zeroed buffers while the hardware wakes). Only VP is released.
            scheduleIdlePowerDown(after: grace)
        }
    }

    // MARK: Activity-driven warmth (keep-warm OFF, instant starts anyway)

    /// While the user is actively typing/clicking, keep the input route hot for a short
    /// window so the next dictation starts instantly - and power it down once they go
    /// idle, so the mic indicator never stays on while they're away. This is the middle
    /// ground between "always warm" (indicator always on) and "always cold" (first words
    /// delayed by the hardware wake-up).
    private var activityStop: DispatchWorkItem?
    private var activityHoldActive = false
    func holdWarmForActivity(seconds: TimeInterval = 25) {
        guard !isRunning else { return }
        activityHoldActive = true
        activityStop?.cancel()
        if !engine.isRunning { prewarmRoute() }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isRunning, !self.prewarmActive else { return }
            self.activityHoldActive = false
            self.scheduleIdlePowerDown()   // keep-warm on: stays hot; off: fully releases the mic
        }
        activityStop = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: Arm budgets and failed-arm cleanup (QA8)

    /// Per-attempt budgets. QA8 measured a cold prepare at 4598 ms in the VM.
    /// The prepare budget must cover that cold wake. A step past its budget
    /// fails only its own attempt. A fresh retry then runs fast and is
    /// accepted on its own numbers. The old single 5 s budget spanned every
    /// attempt and threw a successful retry away for total elapsed time.
    static let armPrepareBudgetSeconds: TimeInterval = 5
    static let armStartBudgetSeconds: TimeInterval = 5
    /// Bounded total across all attempts. No new attempt starts past this
    /// mark. The controller uses the same value as its outer timeout. That
    /// timeout only releases the UI on a truly wedged arm. It must never
    /// discard a retry that succeeds inside its own budgets.
    static let armTotalBudgetSeconds: TimeInterval = 12

    static func armPrepareAccepted(_ seconds: TimeInterval) -> Bool {
        seconds <= armPrepareBudgetSeconds
    }

    static func armStartAccepted(_ seconds: TimeInterval) -> Bool {
        seconds <= armStartBudgetSeconds
    }

    static func armAttemptAccepted(prepareSeconds: TimeInterval, startSeconds: TimeInterval) -> Bool {
        armPrepareAccepted(prepareSeconds) && armStartAccepted(startSeconds)
    }

    /// Direct capture has one synchronous start call. It carries the sum of
    /// the prepare budget and the start budget.
    static func armDirectAccepted(totalSeconds: TimeInterval) -> Bool {
        totalSeconds <= armPrepareBudgetSeconds + armStartBudgetSeconds
    }

    static func armTotalAllowsAnotherAttempt(totalElapsed: TimeInterval) -> Bool {
        totalElapsed < armTotalBudgetSeconds
    }

    /// Full acceptance rule for a finished attempt. The generation must
    /// still be current. A superseded arm cleans up instead of going live.
    static func armSuccessAccepted(prepareSeconds: TimeInterval, startSeconds: TimeInterval,
                                   generationCurrent: Bool) -> Bool {
        generationCurrent && armAttemptAccepted(prepareSeconds: prepareSeconds, startSeconds: startSeconds)
    }

    private static var armBudgetError: TranscriptionError {
        TranscriptionError.unavailable(String(localized: "The microphone or speech engine didn't start. Check the Microphone permission in System Settings > Privacy, then try again."))
    }

    /// Step durations of one engine attempt, for the acceptance gate.
    private struct ArmDurations {
        var prepareSeconds: TimeInterval
        var startSeconds: TimeInterval
    }

    // GENERATIONS. The controller races recorder.start against its outer
    // timeout on a detached task. A synchronous CoreAudio call cannot be
    // cancelled. On timeout the detached arm may still be inside prepare
    // or start. Each start() takes a fresh generation. Cleanup bumps the
    // generation. The stale arm then refuses its own late success, stops
    // and releases its captured engine, and throws. It never sets the
    // session live and never touches a newer session's engine or callbacks.
    private let armGenerationLock = NSLock()
    private var _armGeneration = 0
    private var armGeneration: Int {
        get { armGenerationLock.lock(); defer { armGenerationLock.unlock() }; return _armGeneration }
    }
    private func nextArmGeneration() -> Int {
        armGenerationLock.lock(); defer { armGenerationLock.unlock() }
        _armGeneration += 1
        return _armGeneration
    }

    /// Wait (off the main thread only) for a prior arm to leave the engine.
    /// A wedged prior arm unblocks by itself in every observed case. The
    /// generation bump at entry already superseded it. The wait only keeps
    /// two threads from mutating one engine at the same moment.
    private func waitForArmToDrain(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while armInFlight, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if armInFlight {
            yapdiag("recorder: previous arm still in flight after \(Int(timeout))s - proceeding as a fresh generation")
        }
    }

    /// Release a failed or timed-out arm. Called by the controller when
    /// recorder.start throws, and safe when no session ever went live.
    /// stop() alone returned at once in that state (QA8): it left session
    /// callbacks plugged, the tap installed, and a half-started engine
    /// running. This cleanup clears the session state, stops the direct
    /// unit, and retires the engine. It forces a fresh engine next time.
    /// An arm still in flight on its detached task keeps its hands off the
    /// engine here. Its generation is stale, so it cleans up its captured
    /// engine itself when its call returns. A deferred pass covers the
    /// race where that thread already passed its acceptance gate.
    func cleanupFailedArm() {
        let generation = nextArmGeneration()
        let inFlight = armInFlight
        yapdiag("recorder: failed-arm cleanup - releasing the route so the next start begins clean")
        sessionLock.lock()
        sessionLevelCB = nil
        sessionBufferCB = nil
        probeCB = nil
        pendingFileURL = nil
        pendingRoll = []
        audioFile = nil
        // Keep the generation marker while an arm is in flight. The stale
        // arm matches it on return and stops its own direct unit.
        if !inFlight { sessionArmGeneration = -1 }
        sessionLock.unlock()
        isRunning = false
        usingDirectInput = false
        startFreshNextSession = true
        // Engine and unit release runs on the control queue, never on the
        // caller's thread. AudioOutputUnitStop can wait on a Bluetooth
        // device for a long time. The main thread must not wait with it.
        scheduleDeferredFailedArmCleanup(retries: 60, generation: generation)
    }

    private func scheduleDeferredFailedArmCleanup(retries: Int, generation: Int) {
        controlQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            // A newer arm owns the route now. Its start() forces a fresh
            // engine and retires the failed one itself.
            guard self.armGeneration == generation else { return }
            if self.armInFlight {
                if retries > 0 { self.scheduleDeferredFailedArmCleanup(retries: retries - 1, generation: generation) }
                return
            }
            self.direct?.stop()
            if self.residentInstalled || self.engine.isRunning { self.retireEngine() }
            self.startFreshNextSession = true
        }
    }

    /// Same-thread cleanup at a throw point inside start(). Runs on the
    /// arm's own task. Clears session state only when this generation is
    /// current or still owns the plugged callbacks. Retires the captured
    /// engine only when that engine holds this session's tap or is running.
    private func cleanupFailedArmNow(generation: Int, capturedEngine: AVAudioEngine?) {
        let current = generation == armGeneration
        sessionLock.lock()
        let ownsCallbacks = sessionArmGeneration == generation
        if current || ownsCallbacks {
            sessionLevelCB = nil
            sessionBufferCB = nil
            probeCB = nil
            pendingFileURL = nil
            pendingRoll = []
            audioFile = nil
            sessionArmGeneration = -1
        }
        sessionLock.unlock()
        if current || ownsCallbacks {
            if direct?.isRunning == true { direct?.stop() }
            usingDirectInput = false
            isRunning = false
            startFreshNextSession = true
        }
        guard let capturedEngine else { return }
        if capturedEngine === engine {
            if residentInstalled || capturedEngine.isRunning { retireCapturedEngine(capturedEngine) }
        } else if capturedEngine.isRunning {
            retireCapturedEngine(capturedEngine)
        }
    }

    /// Retire one captured engine. Replaces the current engine only when
    /// the captured one still is the current one. A newer session's engine
    /// and tap tracking stay untouched.
    private func retireCapturedEngine(_ old: AVAudioEngine) {
        old.inputNode.removeTap(onBus: 0)
        old.stop()
        old.reset()
        if engine === old {
            engine = AVAudioEngine()
            invalidateResidentTap()
            routedDeviceUID = nil
        }
        EngineGraveyard.shared.bury(old)
    }

    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
               onLevel: @escaping (Float) -> Void,
               writeTo url: URL? = nil,
               forceFreshEngine: Bool = false) throws {
        let generation = nextArmGeneration()
        if !Thread.isMainThread { waitForArmToDrain(timeout: Self.armTotalBudgetSeconds) }
        armInFlight = true
        defer { armInFlight = false }
        idlePowerDown?.cancel()
        endPrewarm()   // a real session takes over the engine; drop the warm-up tap first
        self.onBuffer = onBuffer
        self.onLevel = onLevel
        // CARRY the converged AGC across sessions instead of resetting to 1.0: the room,
        // mic, and voice don't change between dictations, but a fresh ramp meant the first
        // ~2s of every session were under-amplified while the gain climbed - the waveform
        // moved, yet whisper got those first words several dB quieter and dropped them.
        // ACROSS LAUNCHES TOO: the very first dictation of every app run started at 1.0
        // and spent seconds climbing to ~10x on this mic - the muted first-ever waveform.
        // The last converged gain is remembered and restored, clamped conservatively.
        if agcGain <= 1.01 {
            let saved = UserDefaults.standard.double(forKey: "agc.lastGain")
            if saved > 1 { agcGain = Float(min(saved, Double(maxAutoGain) * 0.75)) }
        }
        agcGain = min(max(agcGain, 1.0), maxAutoGain * 0.75)
        analyzer.resetNoiseFloor()   // re-learn the room's background per session
        sawLiveAudio = false
        sessionPeakRawRMS = 0
        rawStatsLock.lock(); rawHistory.removeAll(keepingCapacity: true); rawStatsLock.unlock()

        // Attempt 1 REUSES the existing engine - crucial, because prewarm warmed THIS engine's mic
        // route, and a fresh engine would start cold and record silence. Only if arming fails
        // (e.g. the -10875 output-node wedge seen after a force-kill of an audio-active instance),
        // or the caller detected a DEAD route (buffers of pure zeros) and asked for a rebuild,
        // do we recreate: a brand-new engine sidesteps a stale CoreAudio graph.
        warmShutdown?.cancel()   // a new session claims the standby engine
        var lastError: Error?
        let deviceChanged = preferredDeviceUID != routedDeviceUID
        if deviceChanged { yapdiag("recorder: input device changed (\(routedDeviceUID ?? "default") -> \(preferredDeviceUID ?? "default")) - fresh engine") }
        let fresh = forceFreshEngine || startFreshNextSession || deviceChanged
        startFreshNextSession = false
        routeToPreferred = true
        let defaultNow = AudioInputDevices.defaultInputUID()
        // Once the engine has failed to route around the current default device, later starts
        // skip its two doomed attempts and go straight to the direct unit.
        var firstAttempt = 1
        if let preferred = preferredDeviceUID, defaultNow != nil, defaultNow != preferred {
            // The chosen microphone is not the system default: the engine is not even tried,
            // because opening its input node would open the default device's microphone.
            firstAttempt = 3
            yapdiag("recorder: chosen input (\(preferred)) is not the system default (\(defaultNow ?? "")) - capturing directly, engine untouched")
        } else if let known = fallbackDefaultUID, known == defaultNow, preferredDeviceUID != nil {
            firstAttempt = 3
            yapdiag("recorder: default input is still the device the engine could not route around - capturing directly")
        } else {
            fallbackDefaultUID = nil
        }
        // Attempts 1 and 2 are the engine pointed at the chosen device (2 on a fresh engine).
        // When the chosen device and the system default run at different rates (a Bluetooth
        // hearing aid at 8 kHz as the default, the built-in mic at 48 kHz chosen) the engine
        // cannot be routed at all: its cached input format belongs to one device and the unit
        // is pointed at the other, and start() fails with -10868 every time, or starts and
        // delivers nothing. Attempt 3 therefore captures from the chosen device with a bare
        // CoreAudio unit (DirectInput), which has no such cache. Attempt 4, the last resort,
        // is the engine on the system default: a dictation on the wrong microphone beats one
        // that collapses the moment it starts.
        let armClockStart = Date()
        var executedAttempts = 0
        var lastCapturedEngine: AVAudioEngine?
        // SHARED MIC (a call holds the input route): bind the device with
        // the bare HAL unit before the engine path. The unit reads the
        // real voice-route format. The engine path keeps its fail-open
        // role: a direct failure falls through to the attempts below.
        // Skip this when the flow already starts at the direct attempt.
        if preferDirectCapture, firstAttempt == 1,
           let uid = preferredDeviceUID ?? defaultNow,
           let device = AudioInputDevices.device(forUID: uid) {
            lastCapturedEngine = engine
            executedAttempts += 1
            do {
                try armDirect(uid: uid, deviceID: device.id, url: url, onBuffer: onBuffer, onLevel: onLevel, generation: generation)
                guard generation == armGeneration else {
                    yapdiag("arm timing: shared-mic direct success superseded - stopping the direct unit")
                    cleanupFailedArmNow(generation: generation, capturedEngine: lastCapturedEngine)
                    throw Self.armBudgetError
                }
                lastRouteBuild = Date()
                isRunning = true
                fellBackToDefaultInput = false
                AudioRecorder.lastFallback = nil
                yapdiag("recorder: another app holds the microphone - capturing directly from \(device.name) at \(Int(direct?.format?.sampleRate ?? 0))Hz")
                return
            } catch {
                lastError = error
                yapdiag("recorder: shared-mic direct capture failed (\(error)) - trying the engine")
            }
        }
        for attempt in firstAttempt...4 {
            // A superseded arm (caller timeout or cleanup bumped the generation)
            // stops here. It cleans up its own captured engine and throws.
            if generation != armGeneration {
                yapdiag("arm timing: attempt \(attempt) superseded before start - cleaning up the aborted arm")
                cleanupFailedArmNow(generation: generation, capturedEngine: lastCapturedEngine)
                throw Self.armBudgetError
            }
            // Total budget: no NEW attempt starts past the mark. An attempt
            // already running keeps its own per-step budgets (QA8).
            if executedAttempts > 0,
               !Self.armTotalAllowsAnotherAttempt(totalElapsed: Date().timeIntervalSince(armClockStart)) {
                yapdiag("arm timing: total budget exceeded before attempt \(attempt) - no more retries")
                break
            }
            yapdiag(String(format: "arm timing: attempt %d begin (total +%.0f ms)", attempt, Date().timeIntervalSince(armClockStart) * 1000))
            if attempt == 2 || (attempt == 1 && fresh) {
                retireEngine()
                if attempt == 1 { yapdiag("recorder: fresh engine requested (dead route rebuild)") }
                else { yapdiag("recorder: arm failed once, retrying on a fresh engine") }
            }
            if attempt == 3 {
                guard let uid = preferredDeviceUID, let device = AudioInputDevices.device(forUID: uid) else { continue }
                lastCapturedEngine = engine
                executedAttempts += 1
                do {
                    try armDirect(uid: uid, deviceID: device.id, url: url, onBuffer: onBuffer, onLevel: onLevel, generation: generation)
                    guard generation == armGeneration else {
                        yapdiag("arm timing: attempt 3 direct success superseded - stopping the direct unit")
                        cleanupFailedArmNow(generation: generation, capturedEngine: lastCapturedEngine)
                        throw Self.armBudgetError
                    }
                    lastRouteBuild = Date()
                    isRunning = true
                    fallbackDefaultUID = defaultNow
                    fellBackToDefaultInput = false
                    AudioRecorder.lastFallback = nil
                    yapdiag("recorder: capturing directly from \(device.name) at \(Int(direct?.format?.sampleRate ?? 0))Hz - the engine could not route to it")
                    return
                } catch {
                    lastError = error
                    yapdiag("recorder: direct capture failed (\(error)) - falling back to the system default input")
                    continue
                }
            }
            if attempt == 4 {
                guard preferredDeviceUID != nil else { break }
                retireEngine()
                routeToPreferred = false
                yapdiag("recorder: chosen input device cannot be used at all - taking the system default input")
            }
            lastCapturedEngine = engine
            executedAttempts += 1
            do {
                let durations = try arm(url: url, onBuffer: onBuffer, onLevel: onLevel, attempt: attempt, generation: generation)
                // Acceptance is per attempt (QA8). Total elapsed time never
                // discards this success. A superseded arm is refused here.
                guard Self.armSuccessAccepted(prepareSeconds: durations.prepareSeconds,
                                              startSeconds: durations.startSeconds,
                                              generationCurrent: generation == armGeneration) else {
                    yapdiag("arm timing: attempt \(attempt) success refused (superseded or over budget) - cleaning up this attempt")
                    cleanupFailedArmNow(generation: generation, capturedEngine: lastCapturedEngine)
                    throw Self.armBudgetError
                }
                lastRouteBuild = Date()
                isRunning = true
                if !routeToPreferred {
                    fellBackToDefaultInput = true; fallbackDefaultUID = defaultNow
                    let name = defaultNow.flatMap { AudioInputDevices.device(forUID: $0)?.name } ?? String(localized: "the system default input")
                    AudioRecorder.lastFallback = (defaultNow ?? "", name)
                } else {
                    AudioRecorder.lastFallback = nil
                }
                return
            } catch {
                lastError = error
                yapdiag("recorder: engine.start attempt \(attempt) failed (\(error))")
            }
        }
        // Every failed arm cleans up on this thread before the throw (QA8).
        // The session callbacks, the tap, the direct unit, and a running or
        // half-started engine never survive into the next attempt.
        cleanupFailedArmNow(generation: generation, capturedEngine: lastCapturedEngine)
        throw lastError ?? TranscriptionError.unavailable(String(localized: "The microphone couldn't start."))
    }

    /// Replace the engine with a brand-new one, tearing the old one down in the safe order.
    /// The tap MUST come off before stop/reset/dealloc: deallocating an AVAudioEngine with a
    /// live input tap crashed the app mid-retry (caught live after a -10875 arm failure).
    private func retireEngine() {
        let old = engine
        old.inputNode.removeTap(onBus: 0)
        old.stop()
        old.reset()
        engine = AVAudioEngine()
        invalidateResidentTap()
        routedDeviceUID = nil   // a brand-new engine sits on the system default until arm() routes it
        // Never release the old engine here, and never on a short delay either: the rebuild
        // was most likely triggered by a device change, and its notifications keep arriving at
        // the old IO unit for seconds. Releasing it inside that burst crashed 1.5.1.
        EngineGraveyard.shared.bury(old)
    }

    /// The session setup of arm() with the CoreAudio unit doing the capturing instead of the
    /// engine. No pre-roll ring exists on this path; the file and the callbacks bind on the
    /// first buffer exactly as they do for the engine.
    private func armDirect(uid: String, deviceID: AudioDeviceID, url: URL?,
                           onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
                           onLevel: @escaping (Float) -> Void,
                           generation: Int) throws {
        // The engine must not feed the tap path while the unit does. An engine that was ever
        // armed is retired (which also drops its hold on whatever device it opened); an
        // untouched engine is left untouched, because `engine.inputNode` itself opens the
        // system default device.
        if residentInstalled || engine.isRunning { retireEngine() }
        invalidateResidentTap()
        let unit = direct ?? DirectInput()
        direct = unit
        sessionLock.lock()
        pendingFileURL = url
        audioFile = nil
        pendingRoll = []
        preRoll = []
        sessionLevelCB = onLevel
        sessionBufferCB = onBuffer
        probeCB = nil
        sessionArmGeneration = generation
        sessionLock.unlock()
        bufferCount = 0
        startedAt = Date()
        lastBufferAt = .distantPast
        routedDeviceUID = uid
        usingDirectInput = true
        residentAsked = nil
        let directStart = Date()
        do {
            try unit.start(deviceUID: uid, deviceID: deviceID) { [weak self] buffer in self?.residentTap(buffer) }
        } catch {
            unit.stop()
            usingDirectInput = false
            throw error
        }
        let directSeconds = Date().timeIntervalSince(directStart)
        guard Self.armDirectAccepted(totalSeconds: directSeconds) else {
            unit.stop()
            usingDirectInput = false
            yapdiag(String(format: "arm timing: attempt 3 direct start EXCEEDED budget %.0f ms - stopping the unit", directSeconds * 1000))
            throw Self.armBudgetError
        }
    }

    /// Configure the current `engine`'s input, install the tap, and start it. Throws on any
    /// audio failure so start() can retry on a fresh engine.
    private func arm(url: URL?,
                     onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
                     onLevel: @escaping (Float) -> Void,
                     attempt: Int,
                     generation: Int) throws -> ArmDurations {
        let armStart = Date()
        func armMark(_ what: String) {
            yapdiag(String(format: "arm timing: attempt %d %@ +%.0f ms", attempt, what, Date().timeIntervalSince(armStart) * 1000))
        }
        let input = engine.inputNode
        // Noise reduction: toggle Apple's voice-processing IO BEFORE device routing and format
        // reads (it rebuilds the input route). Failing to enable it (some aggregate/virtual
        // devices refuse) degrades silently to the plain mic - never blocks recording.
        Self.disableOtherAudioDucking(input)
        // AUVoiceIO is permanently off (see voiceProcessingPermitted). The only VP work
        // left on the session path is CLEANUP: if some earlier state left it engaged,
        // shed it - turning VP off is quick, but never on a running engine (-10849).
        if input.isVoiceProcessingEnabled {
            if engine.isRunning { engine.stop() }
            do { try input.setVoiceProcessingEnabled(false) }
            catch { yapdiag("recorder: voice processing disable failed (\(error)) - continuing") }
            invalidateResidentTap()   // route rebuilt - the tap must be reinstalled
            armMark("voiceProcessing -> off")
        }
        // Route to the user's chosen input device BEFORE reading the format, so the tap and the
        // saved file use the selected mic's native format. Falls back silently to the system
        // default if the device went away (unplugged headset).
        if preferredDeviceUID != routedDeviceUID {
            // Belt and braces: start() already hands us a fresh engine on a device change,
            // but a route must never be changed underneath a running input unit.
            if engine.isRunning { engine.stop() }
            invalidateResidentTap()
        }
        if routeToPreferred, let uid = preferredDeviceUID, let device = AudioInputDevices.device(forUID: uid),
           let unit = input.audioUnit {
            var deviceID = device.id
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                 kAudioUnitScope_Global, 0,
                                 &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        routedDeviceUID = routeToPreferred ? preferredDeviceUID : nil
        if routeToPreferred { fellBackToDefaultInput = false }
        armMark("device routing")
        let format = input.outputFormat(forBus: 0)
        armMark("format read")
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw TranscriptionError.unavailable(String(localized: "No microphone input is available."))
        }

        // Plug this session's callbacks into the RESIDENT tap - no tap churn. Removing and
        // re-installing the tap per session suspended the input stream between sessions,
        // costing the first ~0.4s of the next dictation to hardware wake.
        sessionLock.lock()
        // The recording file and the pre-roll handoff both wait for the FIRST live buffer.
        // The queried `format` can be the previous device's; a file created from it is
        // written in a format the tap never delivers (every write fails, the recording is
        // empty), and a pre-roll checked against it is checked against the wrong thing.
        pendingFileURL = url
        audioFile = nil
        // Stale ring = the engine sat stopped (failed revive, sleep) - prepending it
        // would transcribe OLD room audio. Only fresh audio is even considered.
        let ringFresh = Date().timeIntervalSince(preRollLastAppend) < 1.0
        pendingRoll = ringFresh ? preRoll : []
        preRoll = []
        sessionLevelCB = onLevel
        sessionBufferCB = onBuffer
        probeCB = nil
        sessionArmGeneration = generation
        sessionLock.unlock()
        ensureResidentTap(format, on: input)
        armMark("installTap")
        bufferCount = 0
        startedAt = Date()
        lastBufferAt = .distantPast
        // Per-step budgets (QA8). A step past its budget fails only this
        // attempt. The loop retries on a fresh engine. Total elapsed time
        // never decides acceptance here.
        let prepareStart = Date()
        engine.prepare()
        armMark("engine.prepare")
        let prepareSeconds = Date().timeIntervalSince(prepareStart)
        guard Self.armPrepareAccepted(prepareSeconds) else {
            yapdiag(String(format: "arm timing: attempt %d engine.prepare EXCEEDED budget %.0f ms (budget %.0f ms) - failing this attempt", attempt, prepareSeconds * 1000, Self.armPrepareBudgetSeconds * 1000))
            throw Self.armBudgetError
        }
        let startStart = Date()
        try engine.start()
        armMark("engine.start DONE")
        let startSeconds = Date().timeIntervalSince(startStart)
        guard Self.armStartAccepted(startSeconds) else {
            engine.stop()
            yapdiag(String(format: "arm timing: attempt %d engine.start EXCEEDED budget %.0f ms (budget %.0f ms) - stopping this attempt", attempt, startSeconds * 1000, Self.armStartBudgetSeconds * 1000))
            throw Self.armBudgetError
        }
        return ArmDurations(prepareSeconds: prepareSeconds, startSeconds: startSeconds)
    }

    /// Hot-mic standby: after a session ends, keep the engine (and the hardware input route)
    /// RUNNING instead of stopping it. A cold route delivers zeroed buffers for the first
    /// 1-2s of the next session - exactly the "it skips my first words" complaint - and the
    /// only real cure is to never let it go cold. The route is released after 5 idle minutes
    /// so the mic indicator doesn't stay on forever.
    var keepWarm = false   // opt-in (matches settings.keepMicWarm's default); synced from settings at launch and start
    /// User-tunable standby duration (Settings > Microphone slider).
    var warmSeconds: Double = 300
    private var warmShutdown: DispatchWorkItem?

    /// Set when the keep-warm standby window has run out: the NEXT idle power-down fully
    /// releases the mic instead of re-warming, honoring the "stay warm for N minutes"
    /// slider. Cleared whenever warmth is legitimately re-established.
    private var warmStandbyExpired = false
    private func scheduleWarmShutdown() {
        warmStandbyExpired = false
        warmShutdown?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isRunning, !self.prewarmActive else { return }
            yapdiag("recorder: warm standby expired - releasing the route")
            self.warmStandbyExpired = true
            self.scheduleIdlePowerDown(after: 1)
        }
        warmShutdown = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(30, warmSeconds), execute: item)
    }

    /// Set when a session had to start WITHOUT voice processing (instant start beats a
    /// 1-2s VP init). stop() then re-warms the route with VP enabled, off the hot path.
    private var needsVoiceProcessingPrewarm = false
    /// Set when media playback resumed after a session: audio quality outranks having VP
    /// pre-armed, so the pending VP prewarm for THIS session stands down.
    private var vpPrewarmSuppressed = false

    /// Release voice processing RIGHT NOW (idle only) and suppress this session's pending
    /// VP prewarm. Called just before resuming the user's media: playback must come back
    /// at full quality, not into system voice mode. Warmth is preserved VP-free.
    func releaseVoiceProcessingNow() {
        guard !isRunning else { return }
        vpPrewarmSuppressed = true
        // Only an engine that actually opened its input can have anything to release.
        // Reading `engine.inputNode` on an untouched engine CREATES the node, which opens
        // the system default input: with a Bluetooth hearing aid as the default, that put
        // the aid into its phone-call mode a few milliseconds before Music was resumed, so
        // every dictation ended with playback at 8 kHz (measured 2026-09-17: aids at
        // 44.1 kHz through the whole capture, 8 kHz at the instant of this call).
        guard residentInstalled || engine.isRunning else { return }
        let input = engine.inputNode
        // The early return must leave the pending idle power-down INTACT: cancelling it
        // first and then returning (voice processing is permanently off in this build, so
        // this guard fails every time) left the route open indefinitely after a dictation.
        guard input.isVoiceProcessingEnabled || prewarmActive else { return }
        idlePowerDown?.cancel()
        prewarmActive = false
        input.removeTap(onBus: 0)
        let wantWarm = (keepWarm && !warmStandbyExpired) || activityHoldActive   // keep-warm off/expired = the mic actually lets go
        if engine.isRunning { engine.stop() }
        if input.isVoiceProcessingEnabled {
            try? input.setVoiceProcessingEnabled(false)
            invalidateResidentTap()   // route rebuilt - the tap must be reinstalled
            yapdiag("recorder: VP released before media resume - playback comes back clean")
        }
        if wantWarm {
            let format = input.outputFormat(forBus: 0)
            if format.sampleRate > 0, format.channelCount > 0 { ensureResidentTap(format, on: input) }
            engine.prepare(); try? engine.start()
        }
    }

    func stop() {
        guard isRunning else { return }
        yapdiag("recorder.stop: captured \(bufferCount) buffers")
        sessionLock.lock()
        sessionLevelCB = nil
        sessionBufferCB = nil
        sessionLock.unlock()   // the RESIDENT tap stays installed - the stream keeps pulling
        // Remember the converged gain for the NEXT LAUNCH's first dictation.
        if agcGain > 1.01 { UserDefaults.standard.set(Double(agcGain), forKey: "agc.lastGain") }
        if usingDirectInput {
            // Direct capture has no warm route to keep: the unit is stopped off the main thread
            // (AudioOutputUnitStop can wait on a Bluetooth device) and the session ends here.
            usingDirectInput = false
            let unit = direct
            controlQueue.async { unit?.stop() }
        } else if keepWarm {
            scheduleWarmShutdown()   // engine stays running: next session has zero cold-route skip
            scheduleIdlePowerDown()  // ...but VP is still released after the grace (restarts VP-free)
        } else {
            // Keep-warm OFF (the default): the mic lets go right after the dictation ends.
            // One second of grace covers instant re-dictation taps without holding the
            // route (or the orange indicator) a moment longer than promised.
            scheduleIdlePowerDown(after: 1)
        }
        if needsVoiceProcessingPrewarm, reduceNoise, Self.voiceProcessingPermitted {
            needsVoiceProcessingPrewarm = false
            vpPrewarmSuppressed = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.isRunning, !self.vpPrewarmSuppressed else { return }
                yapdiag("recorder: post-session prewarm to bring voice processing back")
                self.prewarmRoute(withVoiceProcessing: true)   // applies VP before spinning the engine
            }
        }
        isRunning = false
        isPaused = false
        // Deliberately NOT clearing onBuffer/onLevel here: the tap runs on a real-time audio
        // thread and reads those closures, so mutating them from the main thread while a buffer
        // is in flight is a data race that corrupts the heap. They're simply replaced on the
        // next start(), which only happens after the tap is fully removed.
        // Close THIS session's file after its queued writes drain - by VALUE, so a
        // back-to-back dictation that already installed a NEW file can never have it
        // nulled by the old session's deferred close (that silently produced empty
        // crash-recovery/saved-audio files on rapid re-triggers).
        sessionLock.lock()
        let closing = audioFile
        audioFile = nil
        pendingFileURL = nil   // a session that never got a buffer must not leave a file to bind
        pendingRoll = []
        sessionLock.unlock()
        processingQueue.async {
            _ = closing   // retained until every queued write lands, then released
        }
    }

    /// Raw linear RMS of the first channel (0…~1), before any gain.
    static func rawRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sumSquares: Float = 0
        if let data = buffer.floatChannelData {
            let channel = data[0]
            for i in 0..<frames { let s = channel[i]; sumSquares += s * s }
        } else if let data = buffer.int16ChannelData {
            let channel = data[0]
            for i in 0..<frames { let s = Float(channel[i]) / Float(Int16.max); sumSquares += s * s }
        } else {
            return 0
        }
        let ms = sumSquares / Float(frames)
        // One NaN/Inf sample would make sumSquares non-finite; don't let it escape as the level.
        return ms.isFinite ? sqrt(max(0, ms)) : 0
    }

    /// Map a linear RMS into a 0…1 meter range (roughly -50 dB…0 dB).
    static func normalize(_ rms: Float) -> Float {
        // Swift's min/max do NOT clamp NaN - a NaN rms would pass straight through the clamp and
        // downstream into a CGFloat the renderer misreads as a pointer. Reject non-finite explicitly.
        guard rms.isFinite, rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        let v = (db + 50) / 50
        return v.isFinite ? min(max(v, 0), 1) : 0
    }

    /// RMS level mapped to a 0…1 meter range. Retained for callers that want it in one step.
    static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float { normalize(rawRMS(buffer)) }

    /// Highest absolute sample of the first channel, before any gain (peak-guard input).
    static func rawPeak(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        if let data = buffer.floatChannelData {
            let p = data[0]
            var peak: Float = 0
            for i in 0..<frames { peak = max(peak, abs(p[i])) }
            return peak
        } else if let data = buffer.int16ChannelData {
            let p = data[0]
            var peak: Float = 0
            for i in 0..<frames { peak = max(peak, abs(Float(p[i]))) }
            return peak / Float(Int16.max)
        } else if let data = buffer.int32ChannelData {
            let p = data[0]
            var peak: Float = 0
            for i in 0..<frames { peak = max(peak, abs(Float(p[i]))) }
            return peak / Float(Int32.max)
        }
        return 0
    }

    /// Multiply every sample by `gain`, through a SOFT KNEE instead of a hard clamp: linear
    /// below 0.85, smooth tanh compression above, asymptotically bounded under 1.0. A hard
    /// min/max clamp turned loud-voice-over-loud-noise sessions into square-wave distortion
    /// whisper couldn't read ("Detailed." from a full sentence). Same knee constants as
    /// SpeechEnhancer's limiter. Runs off the render thread (on the processing queue).
    static func applyGain(_ buffer: AVAudioPCMBuffer, _ gain: Float) {
        guard gain != 1.0 else { return }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let knee: Float = 0.85
        let span: Float = 0.14
        @inline(__always) func soft(_ y: Float) -> Float {
            let a = abs(y)
            return a <= knee ? y : (y < 0 ? -1 : 1) * (knee + tanh((a - knee) / 0.3) * span)
        }
        if let data = buffer.floatChannelData {
            for ch in 0..<channels {
                let p = data[ch]
                for i in 0..<frames { p[i] = soft(p[i] * gain) }
            }
        } else if let data = buffer.int16ChannelData {
            for ch in 0..<channels {
                let p = data[ch]
                for i in 0..<frames {
                    let v = soft(Float(p[i]) / Float(Int16.max) * gain)
                    p[i] = Int16(v * Float(Int16.max))
                }
            }
        } else if let data = buffer.int32ChannelData {
            for ch in 0..<channels {
                let p = data[ch]
                for i in 0..<frames {
                    let v = soft(Float(p[i]) / Float(Int32.max) * gain)
                    p[i] = Int32(v * Float(Int32.max))
                }
            }
        }
    }
}

extension AVAudioPCMBuffer {
    /// A standalone copy safe to use after the tap callback returns.
    func deepCopy() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else { return nil }
        copy.frameLength = frameLength
        let channels = Int(format.channelCount)
        let frames = Int(frameLength)
        if let src = floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<channels { memcpy(dst[ch], src[ch], frames * MemoryLayout<Float>.size) }
        } else if let src = int16ChannelData, let dst = copy.int16ChannelData {
            for ch in 0..<channels { memcpy(dst[ch], src[ch], frames * MemoryLayout<Int16>.size) }
        } else if let src = int32ChannelData, let dst = copy.int32ChannelData {
            for ch in 0..<channels { memcpy(dst[ch], src[ch], frames * MemoryLayout<Int32>.size) }
        } else {
            return nil
        }
        return copy
    }
}

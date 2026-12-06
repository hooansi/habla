import CoreAudio
import Foundation
import os

private let muffleLogger = Logger(subsystem: "com.whoansi.habla", category: "muffle")

/// Monotonic host clock in seconds, for the level probe's time series.
func muffleHostSeconds() -> Double {
    struct Timebase { static let info: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }() }
    return Double(mach_absolute_time()) * Double(Timebase.info.numer) / Double(Timebase.info.denom) / 1_000_000_000
}

/// Fault-line log for the muffle. The dictation tracer is Debug-only; these lines carry
/// no speech content, so they stay on in Release for field diagnosis.
func muffleNote(_ message: String) {
    muffleLogger.info("\(message, privacy: .public)")
    yapdiag("muffle: \(message)")
}

/// Muffles other apps' audio while a Bluetooth headset microphone is open.
///
/// Opening a headset mic drops the headset from its music link to its voice link. Music
/// then sounds thin and harsh. This filter covers the drop: it taps the system mix, mutes
/// the direct path, and plays a low, roomy copy to the headset. The copy enters the voice
/// link already dull, so the link has little left to damage.
///
/// The tap needs macOS 14.2 and the system audio recording permission. Every failure
/// leaves dictation and playback alone: no muffle, no silence, no retry inside a session.
@MainActor
final class SystemMuffle {
    static let shared = SystemMuffle()

    /// The sound the playground settled on: a 1000 Hz ceiling with a short room echo.
    static let cutoffHz: Float = 1000
    static let room: Float = 35
    static let easeInSeconds: Float = 0.6
    static let easeOutSeconds: Float = 0.6
    /// How long the muffle leads the microphone, so the link drops onto dull sound.
    static let leadSeconds: TimeInterval = 0.30

    private(set) var isEngaged = false
    private var isReleasing = false
    private var releaseTimer: Timer?
    private var releaseDeadline: Date?
    private var releaseGeneration = 0
    private var idleSince: Date?
    private var tapID: AudioObjectID = 0
    private var aggregateID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private let processor = MuffleProcessor()
    private var rampTimer: Timer?
    private var statsTimer: Timer?
    private var routeWatchTimer: Timer?
    private var builtSignature = ""
    private var lastCallbackTotal = 0
    private var lastCallbackAt = Date()
    private var rebuildCount = 0
    private var lastSwapAt: Date = .distantPast
    private var callbacksAtSwap = 0
    private var routeListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceListeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var listenedDeviceID: AudioDeviceID = 0
    /// True while a tap chain exists, engaged or warm. A fresh chain delivers
    /// about 0.3 s of silence while the HAL primes it, so chains are kept warm
    /// (depth 0) between dictations instead of rebuilt at every keypress.
    private var chainRunning = false
    private var warmTimer: Timer?

    /// Keep a chain warm whenever a Bluetooth output is present. Set from the
    /// muffle setting: turning it on installs a standing default-output observer
    /// (headphones connect mid-session too, not just at launch) and prewarms now.
    var warmWanted = false {
        didSet {
            guard warmWanted else { return }
            installOutputObserver()
            prewarmIfNeeded()
        }
    }
    private var outputObserverBlock: AudioObjectPropertyListenerBlock?

    private func installOutputObserver() {
        guard outputObserverBlock == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.prewarmIfNeeded() }
        }
        outputObserverBlock = block
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    private init() {}

    /// Start the muffle if the output is a Bluetooth device. Return true when it runs,
    /// so the caller can hold the microphone for the lead time before it opens.
    func engageIfNeeded() -> Bool {
        if isEngaged, isReleasing {
            // A new dictation starts while the previous release is still waiting
            // for the flip: keep the chain, cancel the release, muffle again.
            releaseGeneration += 1
            releaseTimer?.invalidate()
            releaseTimer = nil
            isReleasing = false
            rebuildCount = 0
            rampDepth(to: 1, seconds: Self.easeInSeconds)
            muffleNote("re-engaged during release; keeping the chain")
            return true
        }
        guard !isEngaged else { return isEngaged }
        guard #available(macOS 14.2, *) else {
            muffleNote("needs macOS 14.2; leaving playback alone")
            return false
        }
        guard let output = Self.defaultOutput() else {
            muffleNote("no default output; leaving playback alone")
            return false
        }
        guard output.isBluetooth else {
            muffleNote("output \(output.name) is not Bluetooth; leaving playback alone")
            return false
        }
        if chainRunning, builtSignature.hasPrefix(output.uid + "|") {
            // Warm chain on this output: it primed long ago, so the muffle
            // starts with no silent gap at the keypress.
            warmTimer?.invalidate()
            warmTimer = nil
            processor.clearLevelBins()
            rebuildCount = 0
            isEngaged = true
            rampDepth(to: 1, seconds: Self.easeInSeconds)
            muffleNote("engaged on \(output.name) (warm chain)")
            return true
        }
        if chainRunning { teardown() }
        processor.clearLevelBins()
        rebuildCount = 0
        guard startTap(outputUID: output.uid) else { return false }
        isEngaged = true
        rampDepth(to: 1, seconds: Self.easeInSeconds)
        muffleNote("engaged on \(output.name)")
        return true
    }

    /// Start the tap chain at depth 0 so the next dictation engages with no
    /// priming gap. Called at launch, whenever the default output changes, and
    /// after releases (which keep the chain warm on their own).
    func prewarmIfNeeded() {
        guard warmWanted, !isEngaged else { return }
        guard #available(macOS 14.2, *) else { return }
        guard let output = Self.defaultOutput(), output.isBluetooth else { return }
        if chainRunning {
            if builtSignature.hasPrefix(output.uid + "|") { return }
            teardown()   // Warm chain belongs to another output; rebuild below.
        }
        processor.clearLevelBins()
        rebuildCount = 0
        if startTap(outputUID: output.uid) {
            processor.depth = 0
            scheduleWarmTeardown()
            muffleNote("chain prewarmed on \(output.name)")
        }
    }

    /// Keep a released chain alive at depth 0 for a few minutes: the next
    /// dictation then starts muffling instantly instead of paying the tap's
    /// priming silence. The route watch keeps it valid across profile flips.
    private func scheduleWarmTeardown() {
        statsTimer?.invalidate()
        statsTimer = nil
        // With warmWanted set, warm is the standing state while a Bluetooth
        // output is present; the route watch owns validity, no timer teardown.
        guard !warmWanted else {
            warmTimer?.invalidate()
            warmTimer = nil
            return
        }
        warmTimer?.invalidate()
        let timer = Timer(timeInterval: 300, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isEngaged, self.chainRunning else { return }
                self.teardown()
                muffleNote("warm chain torn down")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        warmTimer = timer
    }

    /// Start the release when the mic closes. Measured on Nothing Ear (3): the
    /// profile flip back to the music link is gated by the retired mic engines,
    /// not by this replay chain — with the muffle held and the mic closed, the
    /// route flipped and the watcher swapped the replay onto the music link.
    /// So hold the replay through the flip (checkRelease eases out once the
    /// music link is back), and the user never hears the loud voice-link stage
    /// or the renegotiation gap. An idle output or the deadline ends it early.
    func release() {
        guard isEngaged, !isReleasing else { return }
        isReleasing = true
        idleSince = nil
        releaseDeadline = Date().addingTimeInterval(20)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkRelease() }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer
        checkRelease()
    }

    /// Tear the tap down at once. Use on quit and when the user turns the setting off.
    func cancel() {
        releaseGeneration += 1
        releaseTimer?.invalidate()
        releaseTimer = nil
        isReleasing = false
        if chainRunning { teardown() }
        isEngaged = false
    }

    // MARK: Tap and aggregate device

    @available(macOS 14.2, *)
    private func startTap(outputUID: String) -> Bool {
        // A swap builds the new chain while the old one still exists; drop the old
        // chain's timers so only the new chain reports stats and watches the route.
        statsTimer?.invalidate()
        statsTimer = nil
        routeWatchTimer?.invalidate()
        routeWatchTimer = nil
        let ownProcess = Self.ownProcessObject()
        let exclude = ownProcess.map { [$0] } ?? []
        muffleNote("exclude own process: \(ownProcess != nil ? "yes" : "NOT FOUND")")
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        description.name = "Habla Muffle"
        // Fail open: the direct sound is silenced only while our IO cycle actually
        // reads the tap. If the replay ever stalls, the user hears plain audio again
        // instead of dead silence.
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        var newTapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != 0 else {
            muffleNote("tap failed (\(tapStatus)); leaving playback alone")
            return false
        }
        tapID = newTapID
        guard let tapUID = Self.tapUID(newTapID) else {
            muffleNote("tap has no UID; leaving playback alone")
            teardown()
            return false
        }
        // The filter runs at the aggregate's rate, which follows the output device:
        // 44.1/48 kHz on the music link, 16 kHz on the voice link. Configure with the
        // device's real rate, not the tap's, or every cutoff lands at the wrong place.
        let outputNow = Self.defaultOutput()
        builtSignature = outputNow.map { Self.signature($0) } ?? outputUID
        if let format = Self.tapFormat(newTapID) {
            muffleNote("tap format \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) ch")
            let deviceRate = outputNow.map { $0.physicalRate > 0 ? $0.physicalRate : $0.nominalRate } ?? 0
            processor.configure(rate: deviceRate > 0 ? deviceRate : format.mSampleRate,
                                channels: Int(format.mChannelsPerFrame))
        }
        let aggregateUID = "com.whoansi.habla.muffle.\(UUID().uuidString)"
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceNameKey: "Habla Muffle",
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var newAggregateID: AudioObjectID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != 0 else {
            yapdiag("muffle: aggregate failed (\(aggStatus)); leaving playback alone")
            teardown()
            return false
        }
        aggregateID = newAggregateID
        let processor = self.processor
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggregateID, nil) {
            _, inInputData, _, outOutputData, _ in
            processor.process(input: inInputData, output: outOutputData)
        }
        guard procStatus == noErr, let procID = newProcID else {
            yapdiag("muffle: IO proc failed (\(procStatus)); leaving playback alone")
            teardown()
            return false
        }
        ioProcID = procID
        let startStatus = AudioDeviceStart(newAggregateID, procID)
        guard startStatus == noErr else {
            muffleNote("aggregate start failed (\(startStatus)); leaving playback alone")
            teardown()
            return false
        }
        // One stats line per second while engaged: callback rate plus the loudest
        // input and output sample. Zero callbacks means the IO cycle never runs;
        // zero input means the tap delivers silence; zero output means the write
        // path loses the sound.
        let stats = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEngaged else { return }
                let drained = self.processor.drainStats()
                muffleNote("io callbacks=\(drained.callbacks)/s inPeak=\(String(format: "%.3f", drained.inputPeak)) outPeak=\(String(format: "%.3f", drained.outputPeak)) depth=\(String(format: "%.2f", self.processor.depth))")
            }
        }
        RunLoop.main.add(stats, forMode: .common)
        statsTimer = stats
        chainRunning = true
        startRouteWatch()
        return true
    }

    private func teardown() {
        warmTimer?.invalidate()
        warmTimer = nil
        routeWatchTimer?.invalidate()
        routeWatchTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        rampTimer?.invalidate()
        rampTimer = nil
        removeRouteListeners()
        destroyChain(tap: tapID, aggregate: aggregateID, proc: ioProcID)
        tapID = 0
        aggregateID = 0
        ioProcID = nil
        chainRunning = false
        processor.reset()
    }

    /// Stop and destroy one tap chain. The route listeners survive this: a swap
    /// destroys the old chain only after the new one is running.
    private func destroyChain(tap: AudioObjectID, aggregate: AudioObjectID, proc: AudioDeviceIOProcID?) {
        if aggregate != 0, let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != 0 {
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        if tap != 0 {
            if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tap) }
        }
    }

    // MARK: Depth ramp and route watch

    /// Set the muffle depth moving. The processor slews toward the target inside
    /// the IO callback (exponential, zipper-free); this only hands over the target
    /// and, for the ease-out, watches for the slew to land so the release can end.
    private func rampDepth(to target: Float, seconds _: Float) {
        rampTimer?.invalidate()
        rampTimer = nil
        processor.depthTarget = target
        guard target == 0, isReleasing else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.processor.depth <= 0.002 {
                timer.invalidate()
                if self.rampTimer === timer { self.rampTimer = nil }
                self.finishRelease()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rampTimer = timer
    }

    /// True when a route reading is the music link: stereo at a music rate.
    nonisolated static func isMusicLink(rate: Double, channels: Int) -> Bool {
        rate >= 40000 && channels >= 2
    }

    private func checkRelease() {
        guard isEngaged, isReleasing else { return }
        guard let output = Self.defaultOutput() else {
            finishRelease()
            return
        }
        let rate = output.physicalRate > 0 ? output.physicalRate : output.nominalRate
        if Self.isMusicLink(rate: rate, channels: output.channels) {
            releaseTimer?.invalidate()
            releaseTimer = nil
            yapdiag("muffle: music link back; easing out")
            rampDepth(to: 0, seconds: Self.easeOutSeconds)
            // The ramp timer finishes the release; a stalled timer must not
            // leave the tap up, so finish from a deadline too.
            let generation = releaseGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(Self.easeOutSeconds) + 1) { [weak self] in
                guard let self, self.releaseGeneration == generation, self.isReleasing, self.isEngaged else { return }
                self.finishRelease()
            }
            return
        }
        // One idle reading is not enough: during the profile renegotiation the
        // HAL can report the new output object as not running while music is
        // clearly playing (measured: tone at full level, one false idle read,
        // release tore down early). Demand a sustained idle before believing it.
        if !output.isRunning {
            if let idleSince {
                if Date().timeIntervalSince(idleSince) > 1.5 {
                    yapdiag("muffle: output idle; releasing")
                    finishRelease()
                }
            } else {
                idleSince = Date()
            }
            return
        }
        idleSince = nil
        if Date() >= (releaseDeadline ?? .distantFuture) {
            yapdiag("muffle: release deadline hit; releasing")
            finishRelease()
        }
    }

    // MARK: Route watch

    /// Identity of the output route the replay chain was built against.
    nonisolated static func signature(_ output: OutputInfo) -> String {
        let rate = output.physicalRate > 0 ? output.physicalRate : output.nominalRate
        return "\(output.uid)|\(Int(rate))|\(output.channels)"
    }

    /// Watch for the Bluetooth profile flip while engaged. The flip (music link to
    /// voice link when the mic opens) kills the aggregate built on the old format:
    /// its IO cycle never runs again, and the user hears silence. Property
    /// listeners hear the flip the moment it happens; a slow timer backstop also
    /// catches a silent IO cycle, which means the same death with no event.
    private func startRouteWatch() {
        routeWatchTimer?.invalidate()
        lastCallbackTotal = processor.totalCallbacks
        lastCallbackAt = Date()
        installRouteListeners()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkRouteWatch() }
        }
        RunLoop.main.add(timer, forMode: .common)
        routeWatchTimer = timer
    }

    private func installRouteListeners() {
        guard routeListenerBlock == nil else {
            retargetDeviceListener()
            return
        }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.checkRouteWatch() }
        }
        routeListenerBlock = block
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
        retargetDeviceListener()
    }

    /// Keep the rate and stream listeners on whichever device is the output now.
    private func retargetDeviceListener() {
        guard let block = routeListenerBlock,
              let id = Self.systemDevice(kAudioHardwarePropertyDefaultOutputDevice),
              id != listenedDeviceID else { return }
        for (object, var address, listener) in deviceListeners {
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener)
        }
        deviceListeners = []
        listenedDeviceID = id
        let watched: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput),
        ]
        for (selector, scope) in watched {
            var addr = Self.address(selector, scope: scope)
            if AudioObjectAddPropertyListenerBlock(id, &addr, .main, block) == noErr {
                deviceListeners.append((id, addr, block))
            }
        }
    }

    private func removeRouteListeners() {
        if let block = routeListenerBlock {
            var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
            routeListenerBlock = nil
        }
        for (object, var address, listener) in deviceListeners {
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener)
        }
        deviceListeners = []
        listenedDeviceID = 0
    }

    private func checkRouteWatch() {
        guard chainRunning else { return }
        retargetDeviceListener()
        guard let output = Self.defaultOutput() else {
            if !isEngaged { teardown() }
            return
        }
        guard output.isBluetooth else {
            // A warm chain follows the user: if the output leaves Bluetooth,
            // there is nothing to stay warm for.
            if !isEngaged {
                teardown()
                muffleNote("warm chain: output left Bluetooth; torn down")
            }
            return
        }
        let total = processor.totalCallbacks
        if total != lastCallbackTotal {
            lastCallbackTotal = total
            lastCallbackAt = Date()
        }
        // The rebuild budget counts consecutive dead chains, not lifetime swaps:
        // a chain that has run healthily for a few seconds earns the budget back,
        // so route churn (a headset power-cycling on a table) swaps and recovers
        // instead of exhausting the cap and failing open mid-dictation.
        if rebuildCount > 0, total > callbacksAtSwap,
           Date().timeIntervalSince(lastSwapAt) > 3,
           Date().timeIntervalSince(lastCallbackAt) < 0.5 {
            rebuildCount = 0
        }
        let signatureNow = Self.signature(output)
        let stalled = Date().timeIntervalSince(lastCallbackAt) > 1.0
        guard signatureNow != builtSignature || stalled else { return }
        guard rebuildCount < 3 else {
            if isEngaged {
                muffleNote("replay still dead after \(rebuildCount) rebuilds; failing open to direct audio")
                cancel()
            } else {
                muffleNote("warm chain still dead after \(rebuildCount) rebuilds; torn down")
                teardown()
            }
            return
        }
        rebuildCount += 1
        lastSwapAt = Date()
        callbacksAtSwap = total
        muffleNote("route changed or replay stalled (\(builtSignature) -> \(signatureNow), stalled=\(stalled)); swapping replay")
        // Build the new chain first and destroy the old one only once the new IO
        // runs, so the direct path is never left unmuted by our own teardown.
        let depthBefore = processor.depth
        let oldTap = tapID
        let oldAggregate = aggregateID
        let oldProc = ioProcID
        tapID = 0
        aggregateID = 0
        ioProcID = nil
        if #available(macOS 14.2, *), startTap(outputUID: output.uid) {
            processor.depth = depthBefore
            destroyChain(tap: oldTap, aggregate: oldAggregate, proc: oldProc)
        } else if oldAggregate != 0 {
            tapID = oldTap
            aggregateID = oldAggregate
            ioProcID = oldProc
            chainRunning = true
            processor.depth = depthBefore
            startRouteWatch()
            muffleNote("swap failed; keeping previous replay chain")
        } else {
            isEngaged = false
            muffleNote("rebuild failed; leaving playback alone")
        }
    }

    private func finishRelease() {
        guard isEngaged else { return }
        releaseGeneration += 1
        releaseTimer?.invalidate()
        releaseTimer = nil
        idleSince = nil
        isReleasing = false
        isEngaged = false
        // Keep the chain warm at depth 0 (scheduleWarmTeardown owns the eventual
        // teardown): the next dictation must not pay the tap's priming silence.
        scheduleWarmTeardown()
        yapdiag("muffle: released (chain warm)")
    }

    // MARK: Level probe access

    /// The replay level bins the processor recorded since the tap started.
    func probeBins() -> [MuffleProcessor.LevelBin] { processor.levelBins() }

    /// Current filter depth (0 = open, 1 = fully muffled), for probe route samples.
    var probeDepth: Float { processor.depth }
}

// MARK: - HAL reads

extension SystemMuffle {
    struct OutputInfo {
        var uid: String
        var name: String
        var isBluetooth: Bool
        var nominalRate: Double
        var physicalRate: Double
        var channels: Int
        var isRunning: Bool
    }

    static func defaultOutput() -> OutputInfo? {
        guard let id = systemDevice(kAudioHardwarePropertyDefaultOutputDevice),
              let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let transport = uint32(id, kAudioDevicePropertyTransportType) ?? 0
        let nominal = float64(id, kAudioDevicePropertyNominalSampleRate) ?? 0
        var physical: Double = 0
        var channels = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        if let stream = primaryOutputStream(id) {
            physical = stream.rate
            if stream.channels > 0 { channels = stream.channels }
        }
        return OutputInfo(
            uid: uid,
            name: string(id, kAudioObjectPropertyName) ?? "Output",
            isBluetooth: transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE,
            nominalRate: nominal, physicalRate: physical, channels: channels,
            isRunning: (uint32(id, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0)
    }

    /// Any process as a HAL process object, for per-process taps and exclusion lists.
    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var input = pid
        var object: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &input, &size, &object)
        guard status == noErr, object != 0 else { return nil }
        return object
    }

    /// The default output device's volume scalar (0...1), or nil if it has none.
    static func outputVolume() -> Float? {
        guard let id = systemDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// This process as a HAL process object, so the tap can leave our own output out.
    static func ownProcessObject() -> AudioObjectID? {
        var listAddress = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &listAddress, 0, nil, &size) == noErr, size > 0 else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &listAddress, 0, nil, &size, &objects) == noErr else { return nil }
        let ownPID = pid_t(ProcessInfo.processInfo.processIdentifier)
        for object in objects {
            var pidAddress = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(object, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid == ownPID {
                return object
            }
        }
        return nil
    }

    @available(macOS 14.2, *)
    static func tapUID(_ tapID: AudioObjectID) -> String? {
        var addr = address(kAudioTapPropertyUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    @available(macOS 14.2, *)
    static func tapFormat(_ tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var addr = address(kAudioTapPropertyFormat)
        var value = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func primaryOutputStream(_ id: AudioDeviceID) -> (rate: Double, channels: Int)? {
        var addr = address(kAudioDevicePropertyStreams)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &streams) == noErr else { return nil }
        var best: (rate: Double, channels: Int)?
        for stream in streams {
            guard uint32(stream, kAudioStreamPropertyDirection) == 0 else { continue }
            guard let format = streamFormat(stream, kAudioStreamPropertyPhysicalFormat)
                    ?? streamFormat(stream, kAudioStreamPropertyVirtualFormat) else { continue }
            let candidate = (format.mSampleRate, Int(format.mChannelsPerFrame))
            if best == nil || candidate.1 > best!.channels || candidate.0 > best!.rate { best = candidate }
        }
        return best
    }

    private static func streamFormat(_ id: AudioStreamID, _ selector: AudioObjectPropertySelector) -> AudioStreamBasicDescription? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = address(selector)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != 0 }
    }

    private static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func float64(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

// MARK: - Filter

/// The muffle sound on the IO thread: a low-pass that sinks with depth, a high-pass that
/// lifts the floor, a short feedback delay for the room, and a small level drop. State is
/// per channel. All entry points are safe to call from the HAL IO thread.
final class MuffleProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private var _depth: Float = 0
    private var targetDepth: Float = 0
    private var rate: Double = 48000
    private var lowState: [(x1: Float, x2: Float, y1: Float, y2: Float)] = []
    private var highState: [(x1: Float, x2: Float, y1: Float, y2: Float)] = []
    private var delays: [[Float]] = []
    private var delayWrite: [Int] = []
    private var statCallbacks = 0
    private var statInputPeak: Float = 0
    private var statOutputPeak: Float = 0
    private var callbackTotal = 0

    /// Monotonic IO callback count, for stall detection. Call from any thread.
    var totalCallbacks: Int {
        lock.lock()
        defer { lock.unlock() }
        return callbackTotal
    }

    /// One 50 ms slice of input/output level, recorded for the level probe.
    struct LevelBin {
        var t: Double
        var inRMS: Float
        var outRMS: Float
        var inPeak: Float
        var outPeak: Float
        var depth: Float
    }

    private var levelBinList: [LevelBin] = []
    private var binInSq: Double = 0
    private var binOutSq: Double = 0
    private var binInPeak: Float = 0
    private var binOutPeak: Float = 0
    private var binSamples = 0
    private var binFrames = 0

    /// Read the recorded level bins. Call from any thread.
    func levelBins() -> [LevelBin] {
        lock.lock()
        defer { lock.unlock() }
        return levelBinList
    }

    /// Drop all recorded level bins. Call from any thread.
    func clearLevelBins() {
        lock.lock()
        levelBinList = []
        binInSq = 0
        binOutSq = 0
        binInPeak = 0
        binOutPeak = 0
        binSamples = 0
        binFrames = 0
        lock.unlock()
    }

    /// Read and clear the per-second IO counters. Call from any thread.
    func drainStats() -> (callbacks: Int, inputPeak: Float, outputPeak: Float) {
        lock.lock()
        defer { lock.unlock() }
        let drained = (statCallbacks, statInputPeak, statOutputPeak)
        statCallbacks = 0
        statInputPeak = 0
        statOutputPeak = 0
        return drained
    }

    /// The live, smoothed depth the filter is actually at right now.
    var depth: Float {
        get { lock.lock(); defer { lock.unlock() }; return _depth }
        set {
            // Immediate set: actual and target together (chain swaps restore this).
            lock.lock()
            _depth = min(max(newValue, 0), 1)
            targetDepth = _depth
            lock.unlock()
        }
    }

    /// Where the depth is heading. process() slews _depth toward this inside the
    /// IO callback; setting it starts a smooth move with no stepped ticks.
    var depthTarget: Float {
        get { lock.lock(); defer { lock.unlock() }; return targetDepth }
        set { lock.lock(); targetDepth = min(max(newValue, 0), 1); lock.unlock() }
    }

    func configure(rate: Double, channels: Int) {
        lock.lock()
        if rate > 0 { self.rate = rate }
        ensureChannels(max(channels, 1))
        lock.unlock()
    }

    func reset() {
        lock.lock()
        _depth = 0
        targetDepth = 0
        lowState = lowState.map { _ in (0, 0, 0, 0) }
        highState = highState.map { _ in (0, 0, 0, 0) }
        delays = delays.map { [Float](repeating: 0, count: $0.count) }
        delayWrite = delayWrite.map { _ in 0 }
        lock.unlock()
    }

    private func ensureChannels(_ count: Int) {
        // Called with the lock held.
        let size = 16384
        while lowState.count < count {
            lowState.append((0, 0, 0, 0))
            highState.append((0, 0, 0, 0))
            delays.append([Float](repeating: 0, count: size))
            delayWrite.append(0)
        }
    }

    /// Fill the output list with the filtered input. The tap stream is the first input
    /// stream. Any output channel with no matching input stays silent.
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        guard !inputs.isEmpty, !outputs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let inFirst = inputs[0]
        let outFirst = outputs[0]
        // A buffer with more than one channel holds interleaved samples. A stream split
        // into one buffer per channel holds one channel in each buffer.
        let inInterleaved = inFirst.mNumberChannels > 1
        let outInterleaved = outFirst.mNumberChannels > 1
        let inChannels = inInterleaved ? Int(inFirst.mNumberChannels) : inputs.count
        let outChannels = outInterleaved ? Int(outFirst.mNumberChannels) : outputs.count
        guard inChannels > 0, outChannels > 0 else { return }
        let frames = (Int(outFirst.mDataByteSize) / MemoryLayout<Float>.size) / (outInterleaved ? outChannels : 1)
        guard frames > 0 else { return }
        ensureChannels(outChannels)
        // Slew the depth toward its target with an exponential approach (150 ms
        // time constant, ~95% there in 0.45 s). Doing this per block here, instead
        // of 30 stepped timer updates a second, keeps the filter zipper-free —
        // stepped cutoffs tick audibly on full-range audio.
        let blockSeconds = Float(frames) / Float(max(rate, 1))
        let slew = 1 - exp(-blockSeconds / 0.15)
        _depth += (targetDepth - _depth) * slew
        if abs(targetDepth - _depth) < 0.002 { _depth = targetDepth }
        let amount = _depth
        // Coefficients for this block: the low-pass sinks from open to the cutoff as
        // depth grows, on a log scale so the sink sounds even.
        let openHz: Float = 12000
        let closedHz = SystemMuffle.cutoffHz
        let hz = Float(exp(log(Double(openHz)) + (log(Double(closedHz)) - log(Double(openHz))) * Double(amount)))
        let low = Self.biquad(kind: .lowPass, frequency: hz, rate: Float(rate))
        let high = Self.biquad(kind: .highPass, frequency: 180, rate: Float(rate))
        let gain = Float(pow(10.0, Double(-3 * amount) / 20.0))
        let wet = (SystemMuffle.room / 100) * amount * 0.6
        let delayFrames = min(max(Int(0.045 * rate), 1), 16383)
        let muffled = amount > 0.02
        let framesPerBin = max(Int(rate * 0.05), 1)
        statCallbacks += 1
        callbackTotal += 1
        for frame in 0..<frames {
            for channel in 0..<outChannels {
                let source = min(channel, inChannels - 1)
                var value = readSample(inputs, frame: frame, channel: source,
                                       interleaved: inInterleaved)
                if abs(value) > statInputPeak { statInputPeak = abs(value) }
                binInSq += Double(value * value)
                if abs(value) > binInPeak { binInPeak = abs(value) }
                if muffled {
                    value = Self.run(low, state: &lowState[channel], value)
                    value = Self.run(high, state: &highState[channel], value)
                    let ring = delays[channel]
                    let read = ring[(delayWrite[channel] - delayFrames + ring.count) % ring.count]
                    delays[channel][delayWrite[channel]] = value + read * 0.18 * amount
                    delayWrite[channel] = (delayWrite[channel] + 1) % ring.count
                    value = value * (1 - wet) + read * wet
                }
                let outValue = value * gain
                if abs(outValue) > statOutputPeak { statOutputPeak = abs(outValue) }
                binOutSq += Double(outValue * outValue)
                if abs(outValue) > binOutPeak { binOutPeak = abs(outValue) }
                binSamples += 1
                writeSample(outputs, frame: frame, channel: channel,
                            interleaved: outInterleaved, value: outValue)
            }
            binFrames += 1
            if binFrames >= framesPerBin {
                let n = max(binSamples, 1)
                levelBinList.append(LevelBin(
                    t: muffleHostSeconds(),
                    inRMS: Float(sqrt(binInSq / Double(n))),
                    outRMS: Float(sqrt(binOutSq / Double(n))),
                    inPeak: binInPeak, outPeak: binOutPeak, depth: amount))
                binInSq = 0
                binOutSq = 0
                binInPeak = 0
                binOutPeak = 0
                binSamples = 0
                binFrames = 0
                if levelBinList.count > 7200 { levelBinList.removeFirst(600) }
            }
        }
    }

    private func readSample(_ inputs: UnsafeMutableAudioBufferListPointer, frame: Int,
                            channel: Int, interleaved: Bool) -> Float {
        if interleaved {
            let buffer = inputs[0]
            guard let data = buffer.mData else { return 0 }
            let offset = frame * Int(buffer.mNumberChannels) + channel
            guard offset * MemoryLayout<Float>.size < Int(buffer.mDataByteSize) else { return 0 }
            return data.assumingMemoryBound(to: Float.self)[offset]
        }
        guard channel < inputs.count else { return 0 }
        let buffer = inputs[channel]
        guard let data = buffer.mData else { return 0 }
        guard frame * MemoryLayout<Float>.size < Int(buffer.mDataByteSize) else { return 0 }
        return data.assumingMemoryBound(to: Float.self)[frame]
    }

    private func writeSample(_ outputs: UnsafeMutableAudioBufferListPointer, frame: Int,
                             channel: Int, interleaved: Bool, value: Float) {
        if interleaved {
            let buffer = outputs[0]
            guard let data = buffer.mData else { return }
            let offset = frame * Int(buffer.mNumberChannels) + channel
            guard offset * MemoryLayout<Float>.size < Int(buffer.mDataByteSize) else { return }
            data.assumingMemoryBound(to: Float.self)[offset] = value
            return
        }
        guard channel < outputs.count else { return }
        let buffer = outputs[channel]
        guard let data = buffer.mData else { return }
        guard frame * MemoryLayout<Float>.size < Int(buffer.mDataByteSize) else { return }
        data.assumingMemoryBound(to: Float.self)[frame] = value
    }

    private enum BiquadKind { case lowPass, highPass }
    private struct Biquad { var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float }

    private static func biquad(kind: BiquadKind, frequency: Float, rate: Float) -> Biquad {
        let clamped = min(max(frequency, 20), rate * 0.45)
        let w = 2 * Float.pi * clamped / rate
        let alpha = sin(w) / (2 * 0.7071)
        let cosW = cos(w)
        switch kind {
        case .lowPass:
            let a0 = 1 + alpha
            return Biquad(b0: (1 - cosW) / 2 / a0, b1: (1 - cosW) / a0, b2: (1 - cosW) / 2 / a0,
                          a1: -2 * cosW / a0, a2: (1 - alpha) / a0)
        case .highPass:
            let a0 = 1 + alpha
            return Biquad(b0: (1 + cosW) / 2 / a0, b1: -(1 + cosW) / a0, b2: (1 + cosW) / 2 / a0,
                          a1: -2 * cosW / a0, a2: (1 - alpha) / a0)
        }
    }

    private static func run(_ b: Biquad, state: inout (x1: Float, x2: Float, y1: Float, y2: Float), _ x: Float) -> Float {
        let y = b.b0 * x + b.b1 * state.x1 + b.b2 * state.x2 - b.a1 * state.y1 - b.a2 * state.y2
        state.x2 = state.x1; state.x1 = x; state.y2 = state.y1; state.y1 = y
        return y
    }
}

import CoreAudio
import Foundation
import os

private let muffleLogger = Logger(subsystem: "com.whoansi.habla", category: "muffle")

/// Fault-line log for the muffle. The dictation tracer is Debug-only; these lines carry
/// no speech content, so they stay on in Release for field diagnosis.
func muffleNote(_ message: String) {
    muffleLogger.info("\(message, privacy: .public)")
    yapdiag("muffle: \(message)")
}

/// Monotonic host clock in seconds, for the level probe's time series.
func muffleHostSeconds() -> Double {
    struct Timebase { static let info: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }() }
    return Double(mach_absolute_time()) * Double(Timebase.info.numer) / Double(Timebase.info.denom) / 1_000_000_000
}

/// Muffles other apps' audio while dictating on a Bluetooth headset.
///
/// Opening a headset mic drops the headset from its music link to its voice link, and
/// playback turns thin and harsh. This covers the drop: it taps the system mix, mutes
/// the direct path, and plays a low, roomy copy to the headset, so the voice link has
/// little left to damage. A cold tap chain delivers ~0.3 s of silence while the HAL
/// primes it, so the chain stays warm between dictations and engaging only moves the
/// filter depth. One standing tick drives everything; there are no listeners, because
/// the 0.5 s route backstop this replaces already polled at that rate.
///
/// The tap needs macOS 14.2 and the system audio recording permission. Every failure
/// fails open: no muffle, no silence, no retry inside a session.
@MainActor
final class SystemMuffle {
    static let shared = SystemMuffle()

    /// The sound the playground settled on: a 1000 Hz ceiling with a short room echo.
    static let cutoffHz: Float = 1000
    static let room: Float = 35
    /// How long the muffle leads the microphone, so the link drops onto dull sound.
    static let leadSeconds: TimeInterval = 0.30

    /// The whole lifecycle, one case at a time. A chain exists in every case but .off.
    private enum Phase: Equatable {
        case off
        /// Chain live at depth 0. until is when a non-standing warm expires.
        case warm(until: Date?)
        case engaged
        case releasing
    }

    /// Bookkeeping for .releasing: non-nil exactly while phase is .releasing.
    private struct ReleaseState {
        var deadline: Date
        var idleSince: Date?
        var easingOut = false
    }

    /// One built tap chain and the route it was built against.
    private struct Chain {
        var tap: AudioObjectID
        var aggregate: AudioObjectID
        var ioProc: AudioDeviceIOProcID
        var route: RouteKey
    }

    /// Typed identity of an output route.
    struct RouteKey: Equatable {
        var uid: String
        var rate: Int
        var channels: Int
    }

    /// IO health for stall detection and the consecutive-dead-chain budget.
    private struct Health {
        var lastTotal = 0
        var lastAt = Date()
        var rebuilds = 0
        var swapAt: Date = .distantPast
        var callbacksAtSwap = 0
    }

    private var phase: Phase = .off
    private var releaseState: ReleaseState?
    private var chain: Chain?
    private var health = Health()
    private let processor = MuffleProcessor()
    private var tickCount = 0

    /// True while a session is muffling or easing out (probe reads this).
    var isEngaged: Bool { phase == .engaged || phase == .releasing }
    private var isWarm: Bool { if case .warm = phase { return true }; return false }

    /// Keep a chain warm whenever a Bluetooth output is present. Set from the muffle
    /// setting. The standing tick picks up headphones that connect mid-session.
    var warmWanted = false {
        didSet { if warmWanted { prewarmIfNeeded() } }
    }

    private init() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: Session control

    /// Start the muffle if the output is a Bluetooth device. Return true when it runs,
    /// so the caller can hold the microphone for the lead time before it opens.
    func engageIfNeeded() -> Bool {
        switch phase {
        case .engaged:
            return true
        case .releasing:
            // New dictation during the release wait: keep the chain, muffle again.
            releaseState = nil
            phase = .engaged
            health.rebuilds = 0
            processor.depthTarget = 1
            muffleNote("re-engaged during release; keeping the chain")
            return true
        case .off, .warm:
            break
        }
        guard let output = Self.defaultOutput(), output.isBluetooth else {
            muffleNote("output is not Bluetooth; leaving playback alone")
            return false
        }
        guard ensureChain(output: output) else { return false }
        phase = .engaged
        health.rebuilds = 0
        #if DEBUG
        processor.clearLevelBins()
        #endif
        processor.depthTarget = 1
        muffleNote("engaged on \(output.name)")
        return true
    }

    /// Start releasing when the mic closes. The flip back to the music link is gated
    /// by the retired mic engines, not by this chain (measured), so the replay holds
    /// through the flip and eases out on full quality. Idle output or the deadline
    /// ends the wait early.
    func release() {
        guard phase == .engaged else { return }
        releaseState = ReleaseState(deadline: Date().addingTimeInterval(20), idleSince: nil)
        phase = .releasing
        tick()
    }

    /// Tear the tap down at once. Use on quit and when the user turns the setting off.
    func cancel() {
        phase = .off
        releaseState = nil
        teardown()
    }

    /// Prewarm when a Bluetooth output is present and no chain exists. The tick calls
    /// this whenever warmWanted and the chain is down, so connects are covered.
    func prewarmIfNeeded() {
        guard warmWanted, phase == .off,
              let output = Self.defaultOutput(), output.isBluetooth,
              ensureChain(output: output) else { return }
        processor.depth = 0
        phase = .warm(until: nil)
        muffleNote("chain prewarmed on \(output.name)")
    }

    /// Make sure a chain exists for this output, rebuilding on an output change.
    private func ensureChain(output: OutputInfo) -> Bool {
        if let chain {
            if chain.route.uid == output.uid { return true }
            destroy(chain)
            self.chain = nil
            phase = .off
        }
        guard #available(macOS 14.2, *) else {
            muffleNote("needs macOS 14.2; leaving playback alone")
            return false
        }
        guard let built = buildChain(output: output) else { return false }
        chain = built
        return true
    }

    // MARK: Tick

    /// The one heartbeat: prewarm checks, route watch, release progress, warm
    /// expiry, and the per-second IO stats line while engaged.
    private func tick() {
        guard let chain else {
            if warmWanted, phase == .off { prewarmIfNeeded() }
            return
        }
        tickCount += 1
        updateHealth()
        if tickCount % 4 == 0, isEngaged {
            let d = processor.drainStats()
            muffleNote("io callbacks=\(d.callbacks)/s inPeak=\(String(format: "%.3f", d.inputPeak)) outPeak=\(String(format: "%.3f", d.outputPeak)) depth=\(String(format: "%.2f", processor.depth))")
        }
        guard let output = Self.defaultOutput() else {
            if isWarm { teardown() } else if phase == .releasing { finishRelease() }
            return
        }
        guard output.isBluetooth else {
            if isWarm {
                teardown()
                muffleNote("warm chain: output left Bluetooth; torn down")
            }
            return
        }
        tickRoute(output: output, chain: chain)
        if phase == .releasing { tickRelease(output: output) }
        if case .warm(let until) = phase, let until, Date() >= until { teardown() }
    }

    private func updateHealth() {
        let total = processor.totalCallbacks
        if total != health.lastTotal {
            health.lastTotal = total
            health.lastAt = Date()
        }
        // The budget counts consecutive dead chains: a chain healthy for a few
        // seconds earns it back, so route churn swaps instead of failing open.
        if health.rebuilds > 0, total > health.callbacksAtSwap,
           Date().timeIntervalSince(health.swapAt) > 3,
           Date().timeIntervalSince(health.lastAt) < 0.5 {
            health.rebuilds = 0
        }
    }

    /// Swap the chain when the route flips or the IO cycle dies. The flip kills the
    /// aggregate built on the old format; a silent cycle over a second means the
    /// same. The new chain is built before the old one is destroyed.
    private func tickRoute(output: OutputInfo, chain: Chain) {
        let now = Self.routeKey(output)
        let stalled = Date().timeIntervalSince(health.lastAt) > 1.0
        guard now != chain.route || stalled else { return }
        guard health.rebuilds < 3 else {
            if isWarm {
                teardown()
                muffleNote("warm chain still dead after 3 rebuilds; torn down")
            } else {
                muffleNote("replay still dead after 3 rebuilds; failing open to direct audio")
                cancel()
            }
            return
        }
        health.rebuilds += 1
        health.swapAt = Date()
        health.callbacksAtSwap = health.lastTotal
        muffleNote("route changed or replay stalled (\(chain.route) -> \(now), stalled=\(stalled)); swapping replay")
        let depthBefore = processor.depth
        guard #available(macOS 14.2, *), let built = buildChain(output: output) else {
            muffleNote("swap failed; keeping previous replay chain")
            return
        }
        self.chain = built
        processor.depth = depthBefore
        destroy(chain)
    }

    private func tickRelease(output: OutputInfo) {
        guard var state = releaseState else { return }
        let rate = output.physicalRate > 0 ? output.physicalRate : output.nominalRate
        if !state.easingOut, Self.isMusicLink(rate: rate, channels: output.channels) {
            state.easingOut = true
            releaseState = state
            processor.depthTarget = 0
            yapdiag("muffle: music link back; easing out")
            return
        }
        if state.easingOut {
            if processor.depth <= 0.002 { finishRelease() }
            return
        }
        // One idle reading is not enough: during renegotiation the HAL can report
        // the new output as not running while music clearly plays. Demand 1.5 s.
        if !output.isRunning {
            let since = state.idleSince ?? Date()
            state.idleSince = since
            releaseState = state
            if Date().timeIntervalSince(since) > 1.5 {
                yapdiag("muffle: output idle; releasing")
                finishRelease()
            }
            return
        }
        state.idleSince = nil
        releaseState = state
        if Date() >= state.deadline {
            yapdiag("muffle: release deadline hit; releasing")
            finishRelease()
        }
    }

    private func finishRelease() {
        releaseState = nil
        // Stay warm at depth 0: the next dictation must not pay the priming silence.
        phase = .warm(until: warmWanted ? nil : Date().addingTimeInterval(300))
        yapdiag("muffle: released (chain warm)")
    }

    // MARK: Chain build and teardown

    /// Build and start a tap chain against the given output. On any failure the
    /// partial chain is destroyed and nil returned: playback stays untouched.
    @available(macOS 14.2, *)
    private func buildChain(output: OutputInfo) -> Chain? {
        func fail(_ why: String, tap: AudioObjectID = 0, agg: AudioObjectID = 0,
                  proc: AudioDeviceIOProcID? = nil) -> Chain? {
            muffleNote("\(why); leaving playback alone")
            if agg != 0, let proc {
                AudioDeviceStop(agg, proc)
                AudioDeviceDestroyIOProcID(agg, proc)
            }
            if agg != 0 { AudioHardwareDestroyAggregateDevice(agg) }
            if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
            return nil
        }
        let own = Self.processObject(forPID: ProcessInfo.processInfo.processIdentifier)
        muffleNote("exclude own process: \(own != nil ? "yes" : "NOT FOUND")")
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: own.map { [$0] } ?? [])
        description.name = "Habla Muffle"
        // Fail open: direct sound is silenced only while our IO cycle actually
        // reads the tap. A stalled replay returns plain audio, never dead silence.
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        var tapID: AudioObjectID = 0
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr, tapID != 0,
              let tapUID = Self.tapUID(tapID) else {
            return fail("tap creation failed", tap: tapID)
        }
        // The filter runs at the device rate (44.1/48 kHz music, 16 kHz voice),
        // not the tap's, or every cutoff lands at the wrong frequency.
        if let format = Self.tapFormat(tapID) {
            muffleNote("tap format \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) ch")
            let deviceRate = output.physicalRate > 0 ? output.physicalRate : output.nominalRate
            processor.configure(rate: deviceRate > 0 ? deviceRate : format.mSampleRate,
                                channels: Int(format.mChannelsPerFrame))
        }
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "com.whoansi.habla.muffle.\(UUID().uuidString)",
            kAudioAggregateDeviceNameKey: "Habla Muffle",
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var aggregateID: AudioObjectID = 0
        guard AudioHardwareCreateAggregateDevice(spec as CFDictionary, &aggregateID) == noErr,
              aggregateID != 0 else {
            return fail("aggregate creation failed", tap: tapID)
        }
        let processor = self.processor
        var ioProc: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) {
            _, inInputData, _, outOutputData, _ in
            processor.process(input: inInputData, output: outOutputData)
        }
        guard procStatus == noErr, let ioProc else {
            return fail("IO proc creation failed", tap: tapID, agg: aggregateID)
        }
        guard AudioDeviceStart(aggregateID, ioProc) == noErr else {
            return fail("aggregate start failed", tap: tapID, agg: aggregateID, proc: ioProc)
        }
        health.lastTotal = processor.totalCallbacks
        health.lastAt = Date()
        return Chain(tap: tapID, aggregate: aggregateID, ioProc: ioProc, route: Self.routeKey(output))
    }

    private func destroy(_ chain: Chain) {
        AudioDeviceStop(chain.aggregate, chain.ioProc)
        AudioDeviceDestroyIOProcID(chain.aggregate, chain.ioProc)
        AudioHardwareDestroyAggregateDevice(chain.aggregate)
        if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(chain.tap) }
    }

    private func teardown() {
        if let chain { destroy(chain) }
        chain = nil
        phase = .off
        releaseState = nil
        processor.reset()
    }

    // MARK: Level probe access (Debug only, like the probe itself)

    #if DEBUG
    /// The replay level bins the processor recorded since the tap started.
    func probeBins() -> [MuffleProcessor.LevelBin] { processor.levelBins() }

    /// Current filter depth (0 = open, 1 = fully muffled), for probe route samples.
    var probeDepth: Float { processor.depth }
    #endif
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

    nonisolated static func routeKey(_ output: OutputInfo) -> RouteKey {
        let rate = output.physicalRate > 0 ? output.physicalRate : output.nominalRate
        return RouteKey(uid: output.uid, rate: Int(rate), channels: output.channels)
    }

    /// True when a route reading is the music link: stereo at a music rate.
    nonisolated static func isMusicLink(rate: Double, channels: Int) -> Bool {
        rate >= 40000 && channels >= 2
    }

    static func defaultOutput() -> OutputInfo? {
        guard let id = systemDevice(kAudioHardwarePropertyDefaultOutputDevice),
              let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let transport = uint32(id, kAudioDevicePropertyTransportType) ?? 0
        var physical: Double = 0
        var channels = channelCount(id)
        if let stream = primaryOutputStream(id) {
            physical = stream.rate
            if stream.channels > 0 { channels = stream.channels }
        }
        return OutputInfo(
            uid: uid, name: string(id, kAudioObjectPropertyName) ?? "Output",
            isBluetooth: transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE,
            nominalRate: float64(id, kAudioDevicePropertyNominalSampleRate) ?? 0,
            physicalRate: physical, channels: channels,
            isRunning: (uint32(id, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0)
    }

    /// Any process as a HAL process object, for per-process taps and exclusion lists.
    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var input = pid, object: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                         UInt32(MemoryLayout<pid_t>.size), &input,
                                         &size, &object) == noErr, object != 0 else { return nil }
        return object
    }

    /// The default output device's volume scalar (0...1), or nil if it has none.
    static func outputVolume() -> Float? {
        guard let id = systemDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var addr = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        return valueAt(id, &addr, Float32(0))
    }

    @available(macOS 14.2, *)
    static func tapUID(_ tapID: AudioObjectID) -> String? {
        string(tapID, kAudioTapPropertyUID)
    }

    @available(macOS 14.2, *)
    static func tapFormat(_ tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var addr = address(kAudioTapPropertyFormat)
        var value = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = address(selector)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                         &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// One typed property read: get a value of the requested type, or nil.
    private static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 _ initial: T) -> T? {
        var addr = address(selector)
        return valueAt(id, &addr, initial)
    }

    private static func valueAt<T>(_ id: AudioObjectID, _ addr: inout AudioObjectPropertyAddress,
                                   _ initial: T) -> T? {
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var result = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &result) == noErr else { return nil }
        return result
    }

    private static func uint32(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32? {
        value(id, s, UInt32(0))
    }

    private static func float64(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> Double? {
        value(id, s, Float64(0))
    }

    private static func string(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var addr = address(s)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard withUnsafeMutablePointer(to: &value, {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func primaryOutputStream(_ id: AudioDeviceID) -> (rate: Double, channels: Int)? {
        var addr = address(kAudioDevicePropertyStreams)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &streams) == noErr else { return nil }
        var best: (rate: Double, channels: Int)?
        for stream in streams where uint32(stream, kAudioStreamPropertyDirection) == 0 {
            guard let format = streamFormat(stream, kAudioStreamPropertyPhysicalFormat)
                    ?? streamFormat(stream, kAudioStreamPropertyVirtualFormat) else { continue }
            let candidate = (rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
            if best.map({ candidate.channels > $0.channels || candidate.rate > $0.rate }) ?? true {
                best = candidate
            }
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

    private static func channelCount(_ id: AudioDeviceID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Filter

/// The muffle sound on the IO thread: a low-pass that sinks with depth, a high-pass
/// that lifts the floor, a short feedback delay for the room, and a small level drop.
/// All entry points are safe to call from the HAL IO thread.
final class MuffleProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private var _depth: Float = 0
    private var target: Float = 0
    private var rate: Double = 48000
    private var chans: [Chan] = []
    private var statCallbacks = 0
    private var statIn: Float = 0
    private var statOut: Float = 0
    private var callbackTotal = 0

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Monotonic IO callback count, for stall detection.
    var totalCallbacks: Int { locked { callbackTotal } }

    /// The live, smoothed depth the filter is actually at right now.
    var depth: Float {
        get { locked { _depth } }
        set { locked { _depth = min(max(newValue, 0), 1); target = _depth } }
    }

    /// Where the depth is heading. process() slews toward it inside the IO callback,
    /// so the move is zipper-free with no stepped ticks.
    var depthTarget: Float {
        get { locked { target } }
        set { locked { target = min(max(newValue, 0), 1) } }
    }

    /// Read and clear the per-second IO counters.
    func drainStats() -> (callbacks: Int, inputPeak: Float, outputPeak: Float) {
        locked {
            let drained = (statCallbacks, statIn, statOut)
            statCallbacks = 0
            statIn = 0
            statOut = 0
            return drained
        }
    }

    func configure(rate: Double, channels: Int) {
        locked {
            if rate > 0 { self.rate = rate }
            while chans.count < max(channels, 1) { chans.append(Chan()) }
        }
    }

    func reset() {
        locked {
            _depth = 0
            target = 0
            chans = chans.map { _ in Chan() }
        }
    }

    /// Fill the output with the filtered input. The tap stream is the first input.
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        guard !inputs.isEmpty, !outputs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let inFirst = inputs[0], outFirst = outputs[0]
        // A buffer with more than one channel holds interleaved samples. A stream
        // split into one buffer per channel holds one channel in each buffer.
        let inInter = inFirst.mNumberChannels > 1, outInter = outFirst.mNumberChannels > 1
        let inCh = inInter ? Int(inFirst.mNumberChannels) : inputs.count
        let outCh = outInter ? Int(outFirst.mNumberChannels) : outputs.count
        guard inCh > 0, outCh > 0 else { return }
        let frames = (Int(outFirst.mDataByteSize) / MemoryLayout<Float>.size) / (outInter ? outCh : 1)
        guard frames > 0 else { return }
        while chans.count < outCh { chans.append(Chan()) }
        // Slew the depth toward its target with an exponential approach (150 ms
        // time constant, ~95% there in 0.45 s), per block here instead of 30
        // stepped timer updates a second: stepped cutoffs tick audibly.
        let blockSeconds = Float(frames) / Float(max(rate, 1))
        _depth += (target - _depth) * (1 - exp(-blockSeconds / 0.15))
        if abs(target - _depth) < 0.002 { _depth = target }
        let amount = _depth
        // The low-pass sinks from open to the cutoff as depth grows, on a log
        // scale so the sink sounds even.
        let hz = Float(exp(log(12000.0) + (log(Double(SystemMuffle.cutoffHz)) - log(12000.0)) * Double(amount)))
        let low = Biquad(lowPass: true, hz: hz, rate: Float(rate))
        let high = Biquad(lowPass: false, hz: 180, rate: Float(rate))
        let gain = Float(pow(10.0, Double(-3 * amount) / 20.0))
        let wet = (SystemMuffle.room / 100) * amount * 0.6
        let delayFrames = min(max(Int(0.045 * rate), 1), 16383)
        let muffled = amount > 0.02
        let inStride = inInter ? inCh : 1, outStride = outInter ? outCh : 1
        let inPtrs: [UnsafeMutablePointer<Float>?] = (0..<inCh).map {
            inputs[inInter ? 0 : $0].mData?.assumingMemoryBound(to: Float.self)
        }
        let outPtrs: [UnsafeMutablePointer<Float>?] = (0..<outCh).map {
            outputs[outInter ? 0 : $0].mData?.assumingMemoryBound(to: Float.self)
        }
        #if DEBUG
        let framesPerBin = max(Int(rate * 0.05), 1)
        #endif
        statCallbacks += 1
        callbackTotal += 1
        for frame in 0..<frames {
            for ch in 0..<outCh {
                let src = min(ch, inCh - 1)
                var v = inPtrs[src].map { $0[frame * inStride + (inInter ? src : 0)] } ?? 0
                if abs(v) > statIn { statIn = abs(v) }
                #if DEBUG
                binInSq += Double(v * v)
                if abs(v) > binInPeak { binInPeak = abs(v) }
                #endif
                if muffled {
                    v = chans[ch].low.run(low, v)
                    v = chans[ch].high.run(high, v)
                    let w = chans[ch].w, ringCount = chans[ch].ring.count
                    let read = chans[ch].ring[(w - delayFrames + ringCount) % ringCount]
                    chans[ch].ring[w] = v + read * 0.18 * amount
                    chans[ch].w = (w + 1) % ringCount
                    v = v * (1 - wet) + read * wet
                }
                let outValue = v * gain
                if abs(outValue) > statOut { statOut = abs(outValue) }
                #if DEBUG
                binOutSq += Double(outValue * outValue)
                if abs(outValue) > binOutPeak { binOutPeak = abs(outValue) }
                binSamples += 1
                #endif
                outPtrs[ch]?[frame * outStride + (outInter ? ch : 0)] = outValue
            }
            #if DEBUG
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
            #endif
        }
    }

    // MARK: Level bins (Debug only: they feed the level probe)

    #if DEBUG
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

    func levelBins() -> [LevelBin] { locked { levelBinList } }

    func clearLevelBins() {
        locked {
            levelBinList = []
            binInSq = 0
            binOutSq = 0
            binInPeak = 0
            binOutPeak = 0
            binSamples = 0
            binFrames = 0
        }
    }
    #endif

    // MARK: Filter state

    private struct Filter {
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

        mutating func run(_ b: Biquad, _ x: Float) -> Float {
            let y = b.b0 * x + b.b1 * x1 + b.b2 * x2 - b.a1 * y1 - b.a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    private struct Chan {
        var low = Filter()
        var high = Filter()
        var ring = [Float](repeating: 0, count: 16384)
        var w = 0
    }

    private struct Biquad {
        let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float

        init(lowPass: Bool, hz: Float, rate: Float) {
            let f = min(max(hz, 20), rate * 0.45)
            let w = 2 * Float.pi * f / rate
            let alpha = sin(w) / (2 * 0.7071), cosW = cos(w), a0 = 1 + alpha
            let n = lowPass ? (1 - cosW) / 2 : (1 + cosW) / 2
            b0 = n / a0
            b1 = (lowPass ? 2 * n : -2 * n) / a0
            b2 = n / a0
            a1 = -2 * cosW / a0
            a2 = (1 - alpha) / a0
        }
    }
}

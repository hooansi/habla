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
/// little left to damage. Because a cold tap chain delivers ~0.3 s of silence while the
/// HAL primes it, the chain is kept warm between dictations; engaging only moves the
/// filter depth. The lifecycle is one state machine (Phase) driven by one tick.
///
/// The tap needs macOS 14.2 and the system audio recording permission. Every failure
/// fails open: no muffle, no silence, no retry inside a session.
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

    /// Typed identity of an output route (replaces string signatures).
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
    private var tickTimer: Timer?
    private var tickCount = 0
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var listenedDevice: AudioDeviceID = 0

    /// True while a session is muffling or easing out (probe reads this).
    var isEngaged: Bool { phase == .engaged || phase == .releasing }

    /// Keep a chain warm whenever a Bluetooth output is present. Set from the muffle
    /// setting; turning it on installs the standing output observer and prewarms now.
    var warmWanted = false {
        didSet {
            guard warmWanted else { return }
            installOutputListener()
            prewarmIfNeeded()
        }
    }

    private init() {}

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
        guard #available(macOS 14.2, *) else {
            muffleNote("needs macOS 14.2; leaving playback alone")
            return false
        }
        guard let output = Self.defaultOutput(), output.isBluetooth else {
            muffleNote("output is not Bluetooth; leaving playback alone")
            return false
        }
        if let chain, chain.route.uid != output.uid {
            destroy(chain)
            self.chain = nil
            phase = .off
        }
        if chain == nil {
            guard let built = buildChain(output: output) else { return false }
            chain = built
        }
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

    /// Keep the chain warm: prewarm when a Bluetooth output is present. Called at
    /// launch, whenever the default output changes, and after releases.
    func prewarmIfNeeded() {
        guard warmWanted, phase == .off || isWarm else { return }
        guard #available(macOS 14.2, *) else { return }
        guard let output = Self.defaultOutput(), output.isBluetooth else { return }
        if let chain {
            if chain.route.uid == output.uid {
                phase = .warm(until: nil)
                return
            }
            destroy(chain)
            self.chain = nil
        }
        guard let built = buildChain(output: output) else { return }
        chain = built
        processor.depth = 0
        phase = .warm(until: nil)
        muffleNote("chain prewarmed on \(output.name)")
    }

    private var isWarm: Bool {
        if case .warm = phase { return true }
        return false
    }

    // MARK: Tick

    /// One 0.25 s heartbeat for everything time-based while a chain exists: route
    /// watch, release progress, warm expiry, and the per-second IO stats line.
    private func startTick() {
        guard tickTimer == nil else { return }
        tickCount = 0
        health.lastTotal = processor.totalCallbacks
        health.lastAt = Date()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        guard let chain else { return }
        tickCount += 1
        retargetDeviceListener()
        updateHealth()
        if tickCount % 4 == 0, isEngaged { logStats() }

        guard let output = Self.defaultOutput() else {
            if isWarm { teardown() }
            if phase == .releasing { finishRelease() }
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
        // The rebuild budget counts consecutive dead chains: a chain healthy for a
        // few seconds earns it back, so route churn swaps and recovers instead of
        // exhausting the cap mid-dictation.
        if health.rebuilds > 0, total > health.callbacksAtSwap,
           Date().timeIntervalSince(health.swapAt) > 3,
           Date().timeIntervalSince(health.lastAt) < 0.5 {
            health.rebuilds = 0
        }
    }

    private func logStats() {
        let drained = processor.drainStats()
        muffleNote("io callbacks=\(drained.callbacks)/s inPeak=\(String(format: "%.3f", drained.inputPeak)) outPeak=\(String(format: "%.3f", drained.outputPeak)) depth=\(String(format: "%.2f", processor.depth))")
    }

    /// Swap the chain when the route flips or the IO cycle dies. The flip kills the
    /// aggregate built on the old format; a silent cycle for over a second means the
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
        let ownProcess = Self.processObject(forPID: ProcessInfo.processInfo.processIdentifier)
        muffleNote("exclude own process: \(ownProcess != nil ? "yes" : "NOT FOUND")")
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        description.name = "Habla Muffle"
        // Fail open: direct sound is silenced only while our IO cycle actually
        // reads the tap. A stalled replay returns plain audio, never dead silence.
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        var tapID: AudioObjectID = 0
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr, tapID != 0,
              let tapUID = Self.tapUID(tapID) else {
            muffleNote("tap creation failed; leaving playback alone")
            if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
            return nil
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
        guard AudioHardwareCreateAggregateDevice(spec as CFDictionary, &aggregateID) == noErr, aggregateID != 0 else {
            muffleNote("aggregate creation failed; leaving playback alone")
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }
        let processor = self.processor
        var ioProc: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) {
            _, inInputData, _, outOutputData, _ in
            processor.process(input: inInputData, output: outOutputData)
        }
        guard procStatus == noErr, let ioProc else {
            muffleNote("IO proc creation failed (\(procStatus)); leaving playback alone")
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }
        guard AudioDeviceStart(aggregateID, ioProc) == noErr else {
            muffleNote("aggregate start failed; leaving playback alone")
            AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }
        startTick()
        if let id = Self.systemDevice(kAudioHardwarePropertyDefaultOutputDevice) {
            retargetDeviceListener(to: id)
        }
        return Chain(tap: tapID, aggregate: aggregateID, ioProc: ioProc, route: Self.routeKey(output))
    }

    private func destroy(_ chain: Chain) {
        AudioDeviceStop(chain.aggregate, chain.ioProc)
        AudioDeviceDestroyIOProcID(chain.aggregate, chain.ioProc)
        AudioHardwareDestroyAggregateDevice(chain.aggregate)
        if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(chain.tap) }
    }

    private func teardown() {
        tickTimer?.invalidate()
        tickTimer = nil
        removeDeviceListeners()
        if let chain { destroy(chain) }
        chain = nil
        phase = .off
        releaseState = nil
        processor.reset()
    }

    // MARK: Listeners

    /// Standing observer on the default output (installed once, with warmWanted):
    /// headphones connecting mid-session prewarm the chain.
    private func installOutputListener() {
        guard outputListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.prewarmIfNeeded()
                self?.tick()
            }
        }
        outputListener = block
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    /// Device listeners follow the default output while a chain exists: they
    /// hear the profile flip the moment it happens.
    private func retargetDeviceListener() {
        guard chain != nil,
              let id = Self.systemDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return }
        retargetDeviceListener(to: id)
    }

    /// The two device properties whose change means the route flipped.
    private static let watchedDeviceAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                   mScope: kAudioObjectPropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain),
    ]

    private func retargetDeviceListener(to id: AudioDeviceID) {
        guard id != listenedDevice else { return }
        removeDeviceListeners()
        listenedDevice = id
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        deviceListener = block
        for var address in Self.watchedDeviceAddresses {
            AudioObjectAddPropertyListenerBlock(id, &address, .main, block)
        }
    }

    private func removeDeviceListeners() {
        guard let block = deviceListener, listenedDevice != 0 else {
            deviceListener = nil
            listenedDevice = 0
            return
        }
        for var address in Self.watchedDeviceAddresses {
            AudioObjectRemovePropertyListenerBlock(listenedDevice, &address, .main, block)
        }
        deviceListener = nil
        listenedDevice = 0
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

    static func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = address(selector)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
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
            let candidate = (rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
            if let current = best {
                if candidate.channels > current.channels || candidate.rate > current.rate { best = candidate }
            } else {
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
    #endif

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
        #if DEBUG
        let framesPerBin = max(Int(rate * 0.05), 1)
        #endif
        statCallbacks += 1
        callbackTotal += 1
        for frame in 0..<frames {
            for channel in 0..<outChannels {
                let source = min(channel, inChannels - 1)
                var value = readSample(inputs, frame: frame, channel: source,
                                       interleaved: inInterleaved)
                if abs(value) > statInputPeak { statInputPeak = abs(value) }
                #if DEBUG
                binInSq += Double(value * value)
                if abs(value) > binInPeak { binInPeak = abs(value) }
                #endif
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
                #if DEBUG
                binOutSq += Double(outValue * outValue)
                if abs(outValue) > binOutPeak { binOutPeak = abs(outValue) }
                binSamples += 1
                #endif
                writeSample(outputs, frame: frame, channel: channel,
                            interleaved: outInterleaved, value: outValue)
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

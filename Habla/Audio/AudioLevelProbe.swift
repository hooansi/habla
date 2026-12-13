#if DEBUG
import AppKit
import CoreAudio
import Foundation

/// Level probe for muffle diagnosis, driven only by the yap.debug.probestart and
/// yap.debug.probestop hooks. It answers one question with numbers: does the sound
/// the user hears stay continuous across a dictation, or does it drop out?
///
/// Method: an observer process tap (never mutes, excludes this app) records the
/// system mix in 50 ms RMS bins. The muffle processor records its replay output in
/// the same bins. A timer samples the output route (rate, channels, engaged, depth)
/// ten times a second. The dump merges all three into one CSV:
/// heard = replay while the muffle is engaged, the mix otherwise.
///
/// Start runs off the main actor (QA7 M2). A device start can wedge in the
/// HAL with no error. On the main thread that froze the whole app. The build
/// now runs in a detached task. A watchdog degrades a wedged start to an
/// unavailable probe. The app stays responsive at all times.
@available(macOS 14.2, *)
@MainActor
final class AudioLevelProbe {
    static let shared = AudioLevelProbe()

    /// Seconds a start may take before the watchdog gives up on it.
    nonisolated static let probeStartTimeout: TimeInterval = 3

    /// True when an unfinished start has run past the limit.
    nonisolated static func shouldDegradeProbeStart(elapsed: TimeInterval, finished: Bool) -> Bool {
        !finished && elapsed >= probeStartTimeout
    }

    /// True when a finished build may install its taps. A superseded or
    /// wedged attempt must discard its build instead.
    nonisolated static func canAcceptProbeStart(attempt: Int, currentAttempt: Int, wedged: Bool) -> Bool {
        attempt == currentAttempt && !wedged
    }

    private var tapID: AudioObjectID = 0
    private var aggregateID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private let meter = MixMeter()
    private var swTapID: AudioObjectID = 0
    private var swAggregateID: AudioObjectID = 0
    private var swIOProcID: AudioDeviceIOProcID?
    private let swMeter = MixMeter()
    private var routeTimer: Timer?
    private var routeSamples: [(t: Double, rate: Double, channels: Int, running: Bool, engaged: Bool, depth: Float, volume: Float)] = []
    private var startedAt: Double = 0
    private var running = false
    private var startInFlight = false
    private var startAttempt = 0
    private var startWedged = false

    private init() {}

    /// One built tap chain. Carries ids from the detached build back to
    /// the main actor for install.
    private struct BuiltTap: @unchecked Sendable {
        var tapID: AudioObjectID = 0
        var aggregateID: AudioObjectID = 0
        var ioProc: AudioDeviceIOProcID?
    }

    private struct BuildOutcome: @unchecked Sendable {
        var main: BuiltTap?
        var sw: BuiltTap?
        var mainFailure: String?
    }

    private enum BuildResult: @unchecked Sendable {
        case success(BuiltTap)
        case failure(String)
    }

    func start() {
        // Test hosts never build audio taps (see PermissionsManager.isRunningTests).
        guard !PermissionsManager.isRunningTests else { return }
        guard !running, !startInFlight else { return }
        startWedged = false
        startAttempt += 1
        let attempt = startAttempt
        startInFlight = true
        let meter = self.meter
        let swMeter = self.swMeter
        let swPID = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.superduper.superwhisper").first?.processIdentifier
        let watchdogStart = Date()
        // Watchdog: a wedged device start degrades to unavailable. It
        // never holds the main thread hostage (QA7 M2).
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.probeStartTimeout * 1_000_000_000))
            guard let self, startAttempt == attempt, startInFlight, !running else { return }
            let elapsed = Date().timeIntervalSince(watchdogStart)
            guard Self.shouldDegradeProbeStart(elapsed: elapsed, finished: false) else { return }
            startInFlight = false
            startWedged = true
            muffleNote("probe: unavailable — device start wedged past \(Int(Self.probeStartTimeout))s; app stays responsive")
        }
        // The whole HAL build runs off the main actor. AudioDeviceStart
        // is the call that wedged (QA7 M2).
        Task.detached(priority: .userInitiated) {
            let outcome = Self.buildTaps(meter: meter, swMeter: swMeter, swPID: swPID)
            await MainActor.run { self.finishStart(attempt: attempt, outcome: outcome) }
        }
    }

    /// Install a finished build on the main actor, or discard it. A
    /// discarded build tears its taps down off the main thread.
    private func finishStart(attempt: Int, outcome: BuildOutcome) {
        guard Self.canAcceptProbeStart(attempt: attempt, currentAttempt: startAttempt, wedged: startWedged) else {
            muffleNote("probe: unavailable — start discarded (superseded or wedged)")
            let discarded = outcome
            let meter = self.meter
            let swMeter = self.swMeter
            Task.detached(priority: .userInitiated) {
                Self.destroy(discarded)
                meter.reset()
                swMeter.reset()
            }
            return
        }
        startInFlight = false
        guard let main = outcome.main else {
            muffleNote("probe: unavailable — \(outcome.mainFailure ?? "unknown failure")")
            return
        }
        tapID = main.tapID
        aggregateID = main.aggregateID
        ioProcID = main.ioProc
        if let sw = outcome.sw {
            swTapID = sw.tapID
            swAggregateID = sw.aggregateID
            swIOProcID = sw.ioProc
        }
        // The output subdevice gives the aggregate a clock; a tap-only aggregate
        // never runs its IO cycle. The probe writes silence, which adds nothing.
        startedAt = muffleHostSeconds()
        routeSamples = []
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sampleRoute() }
        }
        RunLoop.main.add(timer, forMode: .common)
        routeTimer = timer
        sampleRoute()
        running = true
        muffleNote("probe: started")
    }

    /// Build the mix tap, then the optional Superwhisper tap. Off the
    /// main actor. A Superwhisper failure never fails the mix tap.
    nonisolated private static func buildTaps(meter: MixMeter, swMeter: MixMeter, swPID: pid_t?) -> BuildOutcome {
        var outcome = BuildOutcome()
        let ownProcess = SystemMuffle.processObject(forPID: ProcessInfo.processInfo.processIdentifier)
        let exclude = ownProcess.map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        description.name = "Habla Probe"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        switch buildOne(description: description, aggregateName: "Habla Probe",
                        aggregateUID: "com.whoansi.habla.probe.\(UUID().uuidString)",
                        meter: meter, announceFormat: true) {
        case .success(let tap):
            outcome.main = tap
        case .failure(let reason):
            outcome.mainFailure = reason
            return outcome
        }
        guard let swPID, let object = SystemMuffle.processObject(forPID: swPID) else {
            muffleNote("probe: Superwhisper not running; no per-app tap")
            return outcome
        }
        let swDescription = CATapDescription(stereoMixdownOfProcesses: [object])
        swDescription.name = "Habla Probe SW"
        swDescription.muteBehavior = .unmuted
        swDescription.isPrivate = true
        switch buildOne(description: swDescription, aggregateName: "Habla Probe SW",
                        aggregateUID: "com.whoansi.habla.probe-sw.\(UUID().uuidString)",
                        meter: swMeter, announceFormat: false) {
        case .success(let tap):
            outcome.sw = tap
            muffleNote("probe: Superwhisper tap running (pid \(swPID))")
        case .failure(let reason):
            muffleNote("probe: Superwhisper \(reason)")
        }
        return outcome
    }

    /// Build and start one tap chain. Returns its ids or a failure
    /// reason. A partial build cleans up before it returns.
    nonisolated private static func buildOne(description: CATapDescription, aggregateName: String,
                                             aggregateUID: String, meter: MixMeter,
                                             announceFormat: Bool) -> BuildResult {
        var tap = BuiltTap()
        var newTapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != 0 else {
            return .failure("tap failed (\(tapStatus))")
        }
        tap.tapID = newTapID
        guard let tapUID = SystemMuffle.tapUID(newTapID) else {
            destroy(tap)
            return .failure("tap has no UID")
        }
        if let format = SystemMuffle.tapFormat(newTapID) {
            meter.configure(rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
            if announceFormat {
                muffleNote("probe: mix tap \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) ch")
            }
        }
        guard let outputUID = SystemMuffle.defaultOutput()?.uid else {
            destroy(tap)
            return .failure("no default output")
        }
        // The output subdevice gives the aggregate a clock; a tap-only
        // aggregate never runs its IO cycle. The probe writes silence.
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceNameKey: aggregateName,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var newAggregateID: AudioObjectID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != 0 else {
            destroy(tap)
            return .failure("aggregate failed (\(aggStatus))")
        }
        tap.aggregateID = newAggregateID
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggregateID, nil) {
            _, inInputData, _, outOutputData, _ in
            meter.process(input: inInputData)
            let outputs = UnsafeMutableAudioBufferListPointer(outOutputData)
            for buffer in outputs {
                if let data = buffer.mData {
                    memset(data, 0, Int(buffer.mDataByteSize))
                }
            }
        }
        guard procStatus == noErr, let procID = newProcID else {
            destroy(tap)
            return .failure("IO proc failed (\(procStatus))")
        }
        tap.ioProc = procID
        let startStatus = AudioDeviceStart(newAggregateID, procID)
        guard startStatus == noErr else {
            destroy(tap)
            return .failure("start failed (\(startStatus))")
        }
        return .success(tap)
    }

    nonisolated private static func destroy(_ tap: BuiltTap) {
        if tap.aggregateID != 0, let proc = tap.ioProc {
            AudioDeviceStop(tap.aggregateID, proc)
            AudioDeviceDestroyIOProcID(tap.aggregateID, proc)
        }
        if tap.aggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(tap.aggregateID)
        }
        if tap.tapID != 0 {
            AudioHardwareDestroyProcessTap(tap.tapID)
        }
    }

    nonisolated private static func destroy(_ outcome: BuildOutcome) {
        if let main = outcome.main { destroy(main) }
        if let sw = outcome.sw { destroy(sw) }
    }

    func stopAndDump() {
        // A start still in flight has no bins to dump. Give up on the
        // attempt. Its late build gets discarded in finishStart.
        if startInFlight {
            startAttempt += 1
            startInFlight = false
            startWedged = false
            muffleNote("probe: start cancelled before it finished")
            return
        }
        guard running else { return }
        running = false
        routeTimer?.invalidate()
        routeTimer = nil
        // Read the bins before teardown resets the meters.
        let mix = meter.bins()
        let sw = swMeter.bins()
        let replay = SystemMuffle.shared.probeBins()
        muffleNote("probe: mixBins=\(mix.count) swBins=\(sw.count) replayBins=\(replay.count) routeSamples=\(routeSamples.count)")
        teardown()
        let rows = merge(mix: mix, replay: replay, sw: sw)
        guard let url = writeCSV(rows) else {
            muffleNote("probe: dump failed (no Logs directory)")
            return
        }
        muffleNote("probe: wrote \(rows.count) rows to \(url.path)")
    }

    private func sampleRoute() {
        guard running || startedAt > 0 else { return }
        let output = SystemMuffle.defaultOutput()
        let rate = output.map { $0.physicalRate > 0 ? $0.physicalRate : $0.nominalRate } ?? 0
        routeSamples.append((
            t: muffleHostSeconds(),
            rate: rate,
            channels: output?.channels ?? 0,
            running: output?.isRunning ?? false,
            engaged: SystemMuffle.shared.isEngaged,
            depth: SystemMuffle.shared.probeDepth,
            volume: SystemMuffle.outputVolume() ?? -1))
    }

    private func merge(mix: [(t: Double, rms: Float, peak: Float)],
                       replay: [MuffleProcessor.LevelBin],
                       sw: [(t: Double, rms: Float, peak: Float)]) -> [String] {
        var rows = ["t,mix_rms,mix_peak,replay_rms,replay_peak,replay_in_rms,depth,engaged,route_hz,route_ch,route_running,volume,sw_rms,sw_peak"]
        var ri = 0
        var si = 0
        var wi = 0
        for bin in mix {
            let t = bin.t - startedAt
            guard t >= -0.001 else { continue }
            while ri + 1 < replay.count, abs(replay[ri + 1].t - bin.t) < abs(replay[ri].t - bin.t) { ri += 1 }
            while si + 1 < routeSamples.count, abs(routeSamples[si + 1].t - bin.t) < abs(routeSamples[si].t - bin.t) { si += 1 }
            while wi + 1 < sw.count, abs(sw[wi + 1].t - bin.t) < abs(sw[wi].t - bin.t) { wi += 1 }
            let rep = replay.isEmpty ? nil : replay[min(ri, replay.count - 1)]
            let repFresh = rep.map { abs($0.t - bin.t) < 0.2 } ?? false
            let route = routeSamples.isEmpty ? nil : routeSamples[min(si, routeSamples.count - 1)]
            let swBin = sw.isEmpty ? nil : sw[min(wi, sw.count - 1)]
            let swFresh = swBin.map { abs($0.t - bin.t) < 0.2 } ?? false
            let depth = repFresh ? (rep?.depth ?? 0) : (route?.depth ?? 0)
            rows.append([
                String(format: "%.3f", t),
                String(format: "%.5f", bin.rms),
                String(format: "%.5f", bin.peak),
                repFresh ? String(format: "%.5f", rep?.outRMS ?? 0) : "",
                repFresh ? String(format: "%.5f", rep?.outPeak ?? 0) : "",
                repFresh ? String(format: "%.5f", rep?.inRMS ?? 0) : "",
                String(format: "%.3f", depth),
                (route?.engaged ?? false) ? "1" : "0",
                String(format: "%.0f", route?.rate ?? 0),
                "\(route?.channels ?? 0)",
                (route?.running ?? false) ? "1" : "0",
                String(format: "%.3f", route?.volume ?? -1),
                swFresh ? String(format: "%.5f", swBin?.rms ?? 0) : "",
                swFresh ? String(format: "%.5f", swBin?.peak ?? 0) : "",
            ].joined(separator: ","))
        }
        return rows
    }

    private func writeCSV(_ rows: [String]) -> URL? {
        guard let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let dir = lib.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("muffle-probe.csv")
        do {
            try (rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            muffleNote("probe: write failed (\(error.localizedDescription))")
            return nil
        }
    }

    private func teardown() {
        if swAggregateID != 0, let swIOProcID {
            AudioDeviceStop(swAggregateID, swIOProcID)
            AudioDeviceDestroyIOProcID(swAggregateID, swIOProcID)
        }
        swIOProcID = nil
        if swAggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(swAggregateID)
            swAggregateID = 0
        }
        if swTapID != 0 {
            AudioHardwareDestroyProcessTap(swTapID)
            swTapID = 0
        }
        swMeter.reset()
        if aggregateID != 0, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = 0
        }
        if tapID != 0 {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = 0
        }
        meter.reset()
    }
}

/// RMS meter for the probe taps. Safe to call from the HAL IO thread.
private final class MixMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var rate: Double = 48000
    private var binList: [(t: Double, rms: Float, peak: Float)] = []
    private var sumSq: Double = 0
    private var peak: Float = 0
    private var samples = 0
    private var frames = 0

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func configure(rate: Double, channels: Int) {
        locked { if rate > 0 { self.rate = rate } }
    }

    func bins() -> [(t: Double, rms: Float, peak: Float)] { locked { binList } }

    func reset() {
        locked {
            binList = []
            sumSq = 0
            peak = 0
            samples = 0
            frames = 0
        }
    }

    func process(input: UnsafePointer<AudioBufferList>) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard !inputs.isEmpty else { return }
        let first = inputs[0]
        let interleaved = first.mNumberChannels > 1
        let channelCount = interleaved ? Int(first.mNumberChannels) : inputs.count
        guard channelCount > 0 else { return }
        let frameCount = (Int(first.mDataByteSize) / MemoryLayout<Float>.size) / (interleaved ? channelCount : 1)
        guard frameCount > 0 else { return }
        let stride = interleaved ? channelCount : 1
        let ptrs: [UnsafeMutablePointer<Float>?] = (0..<channelCount).map {
            inputs[interleaved ? 0 : $0].mData?.assumingMemoryBound(to: Float.self)
        }
        lock.lock()
        defer { lock.unlock() }
        let framesPerBin = max(Int(rate * 0.05), 1)
        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                let value = ptrs[channel].map { $0[frame * stride + (interleaved ? channel : 0)] } ?? 0
                sumSq += Double(value * value)
                if abs(value) > peak { peak = abs(value) }
                samples += 1
            }
            frames += 1
            if frames >= framesPerBin {
                let n = max(samples, 1)
                binList.append((t: muffleHostSeconds(), rms: Float(sqrt(sumSq / Double(n))), peak: peak))
                sumSq = 0
                peak = 0
                samples = 0
                frames = 0
                if binList.count > 7200 { binList.removeFirst(600) }
            }
        }
    }
}

#endif

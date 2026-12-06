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
@available(macOS 14.2, *)
@MainActor
final class AudioLevelProbe {
    static let shared = AudioLevelProbe()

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

    private init() {}

    func start() {
        guard !running else { return }
        let ownProcess = SystemMuffle.processObject(forPID: ProcessInfo.processInfo.processIdentifier)
        let exclude = ownProcess.map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        description.name = "Habla Probe"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        var newTapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != 0 else {
            muffleNote("probe: tap failed (\(tapStatus))")
            return
        }
        tapID = newTapID
        guard let tapUID = SystemMuffle.tapUID(newTapID) else {
            muffleNote("probe: tap has no UID")
            teardown()
            return
        }
        if let format = SystemMuffle.tapFormat(newTapID) {
            meter.configure(rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
            muffleNote("probe: mix tap \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) ch")
        }
        guard let outputUID = SystemMuffle.defaultOutput()?.uid else {
            muffleNote("probe: no default output")
            teardown()
            return
        }
        // The output subdevice gives the aggregate a clock; a tap-only aggregate
        // never runs its IO cycle. The probe writes silence, which adds nothing.
        let aggregateUID = "com.whoansi.habla.probe.\(UUID().uuidString)"
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceNameKey: "Habla Probe",
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var newAggregateID: AudioObjectID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != 0 else {
            muffleNote("probe: aggregate failed (\(aggStatus))")
            teardown()
            return
        }
        aggregateID = newAggregateID
        let meter = self.meter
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
            muffleNote("probe: IO proc failed (\(procStatus))")
            teardown()
            return
        }
        ioProcID = procID
        let startStatus = AudioDeviceStart(newAggregateID, procID)
        guard startStatus == noErr else {
            muffleNote("probe: start failed (\(startStatus))")
            teardown()
            return
        }
        startProcessTap(outputUID: outputUID)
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

    /// Tap one app's own output (Superwhisper when it runs): what that app sends
    /// to the device, e.g. its muffle replay. Needs the app to be running.
    private func startProcessTap(outputUID: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.superduper.superwhisper").first,
              let object = SystemMuffle.processObject(forPID: app.processIdentifier) else {
            muffleNote("probe: Superwhisper not running; no per-app tap")
            return
        }
        let description = CATapDescription(stereoMixdownOfProcesses: [object])
        description.name = "Habla Probe SW"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        var newTapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != 0 else {
            muffleNote("probe: Superwhisper tap failed (\(tapStatus))")
            return
        }
        swTapID = newTapID
        guard let tapUID = SystemMuffle.tapUID(newTapID) else {
            muffleNote("probe: Superwhisper tap has no UID")
            return
        }
        if let format = SystemMuffle.tapFormat(newTapID) {
            swMeter.configure(rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
        }
        let aggregateUID = "com.whoansi.habla.probe-sw.\(UUID().uuidString)"
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceNameKey: "Habla Probe SW",
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
        ]
        var newAggregateID: AudioObjectID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != 0 else {
            muffleNote("probe: Superwhisper aggregate failed (\(aggStatus))")
            return
        }
        swAggregateID = newAggregateID
        let swMeter = self.swMeter
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggregateID, nil) {
            _, inInputData, _, outOutputData, _ in
            swMeter.process(input: inInputData)
            let outputs = UnsafeMutableAudioBufferListPointer(outOutputData)
            for buffer in outputs {
                if let data = buffer.mData {
                    memset(data, 0, Int(buffer.mDataByteSize))
                }
            }
        }
        guard procStatus == noErr, let procID = newProcID else {
            muffleNote("probe: Superwhisper IO proc failed (\(procStatus))")
            return
        }
        swIOProcID = procID
        let startStatus = AudioDeviceStart(newAggregateID, procID)
        guard startStatus == noErr else {
            muffleNote("probe: Superwhisper start failed (\(startStatus))")
            return
        }
        muffleNote("probe: Superwhisper tap running (pid \(app.processIdentifier))")
    }

    func stopAndDump() {
        guard running else { return }
        running = false
        routeTimer?.invalidate()
        routeTimer = nil
        // Read the bins before teardown: teardown resets the meter.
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

    /// One CSV row per mix bin; replay and route values come from the nearest sample.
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
            let depth = repFresh ? rep!.depth : (route?.depth ?? 0)
            rows.append([
                String(format: "%.3f", t),
                String(format: "%.5f", bin.rms),
                String(format: "%.5f", bin.peak),
                repFresh ? String(format: "%.5f", rep!.outRMS) : "",
                repFresh ? String(format: "%.5f", rep!.outPeak) : "",
                repFresh ? String(format: "%.5f", rep!.inRMS) : "",
                String(format: "%.3f", depth),
                (route?.engaged ?? false) ? "1" : "0",
                String(format: "%.0f", route?.rate ?? 0),
                "\(route?.channels ?? 0)",
                (route?.running ?? false) ? "1" : "0",
                String(format: "%.3f", route?.volume ?? -1),
                swFresh ? String(format: "%.5f", swBin!.rms) : "",
                swFresh ? String(format: "%.5f", swBin!.peak) : "",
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

/// RMS meter for the probe's mix tap. Safe to call from the HAL IO thread.
private final class MixMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var rate: Double = 48000
    private var channels = 2
    private var binList: [(t: Double, rms: Float, peak: Float)] = []
    private var sumSq: Double = 0
    private var peak: Float = 0
    private var samples = 0
    private var frames = 0

    func configure(rate: Double, channels: Int) {
        lock.lock()
        if rate > 0 { self.rate = rate }
        self.channels = max(channels, 1)
        lock.unlock()
    }

    func bins() -> [(t: Double, rms: Float, peak: Float)] {
        lock.lock()
        defer { lock.unlock() }
        return binList
    }

    func reset() {
        lock.lock()
        binList = []
        sumSq = 0
        peak = 0
        samples = 0
        frames = 0
        lock.unlock()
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
        lock.lock()
        defer { lock.unlock() }
        let framesPerBin = max(Int(rate * 0.05), 1)
        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                let value = readSample(inputs, frame: frame, channel: channel, interleaved: interleaved)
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
}

#endif

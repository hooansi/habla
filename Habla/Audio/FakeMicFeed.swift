#if DEBUG
import Foundation

/// Fake microphone input for debug runs (hook: `yap.debug.fakemic`).
/// Synthesized speech-like audio runs through the real `SpectrumAnalyzer`.
/// `DictationController` publishes `spectrum` and `level` in place of the
/// recorder values while the feed runs. The recorded audio stays real.
/// For machines with no working microphone, such as the Tart VMs.
/// Post the hook with object `on`, `on|0.5` (energy), or `off`.
/// Debug builds only. Release has no feed.
@MainActor
final class FakeMicFeed {
    private(set) var spectrum: SpectrumBands = .zero(26)
    private(set) var level: Float = 0
    var energy: Double = 1   // 0.1 soft voice ... 1 full voice

    private let analyzer = SpectrumAnalyzer(bandCount: 26)
    private var task: Task<Void, Never>?
    private var rngState: UInt64
    private var clock = 0.0
    private var phase = 0.0
    private var roomTone = 0.0
    private var fundamental = 120.0
    private var weights: [Double] = []

    /// Speech train state. A syllable carries its own timing and peak.
    private enum Mode {
        case quiet(until: Double)
        case syllable(start: Double, duration: Double, peak: Double)
    }
    private var mode: Mode = .quiet(until: 0.4)

    init(seed: UInt64 = 0x2545_F491_4F6C_DD1D) {
        rngState = seed == 0 ? 1 : seed
    }

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        analyzer.resetNoiseFloor()
        clock = 0
        mode = .quiet(until: 0.4)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.nextChunk()
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        level = 0
        spectrum = .zero(26)
    }

    /// Synthesize one chunk (about 43 ms). Update `spectrum` and `level`.
    /// The run timer calls this. Tests call it directly.
    func nextChunk() {
        advanceIfNeeded()
        let frames = 2048
        let step = 1.0 / 48_000.0
        var samples = [Float](repeating: 0, count: frames)
        var sumSquares: Float = 0
        for index in samples.indices {
            var value = 0.0
            let amp = envelope()
            if amp > 0.001 {
                for harmonic in weights.indices {
                    value += weights[harmonic] * sin(Double(harmonic + 1) * phase)
                }
                value = (value + 0.16 * rand(-1, 1)) * amp * 0.55
            }
            // Room bed: without it the analyzer floor seeds near -90 dB
            // and every band saturates during speech.
            roomTone += 0.18 * (rand(-1, 1) - roomTone)
            value += roomTone * 0.014
            phase += 2 * Double.pi * fundamental * step
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            samples[index] = Float(value)
            sumSquares += samples[index] * samples[index]
            clock += step
        }
        spectrum = samples.withUnsafeBufferPointer { analyzer.analyze($0.baseAddress!, count: frames) }
        level = AudioRecorder.normalize(sqrt(sumSquares / Float(frames)))
    }

    private func envelope() -> Double {
        guard case .syllable(let start, let duration, let peak) = mode else { return 0 }
        let progress = (clock - start) / duration
        guard progress >= 0, progress < 1 else { return 0 }
        let sine = sin(Double.pi * progress)
        return peak * sine * sine * (3 - 2 * sine)
    }

    private func advanceIfNeeded() {
        switch mode {
        case .quiet(let until) where clock >= until:
            beginSyllable()
        case .syllable(let start, let duration, _) where clock >= start + duration:
            // One roll picks the rest: a beat, a word gap, or a phrase pause.
            let roll = rand(0, 1)
            let rest = roll < 0.62 ? rand(0.06, 0.15) : roll < 0.85 ? rand(0.18, 0.4) : rand(0.6, 1.5)
            mode = .quiet(until: clock + rest)
        default:
            break
        }
    }

    private func beginSyllable() {
        let roll = rand(0, 1)
        var peak = roll < 0.28 ? rand(0.18, 0.45) : roll < 0.8 ? rand(0.5, 0.85) : rand(0.85, 1.1)
        peak *= 0.25 + 0.75 * min(max(energy, 0.1), 1)
        mode = .syllable(start: clock, duration: rand(0.22, 0.42), peak: peak)
        fundamental = rand(95, 165)
        let vowels: [(Double, Double)] = [(730, 1090), (530, 1840), (270, 2290), (300, 870), (640, 1190), (440, 1800)]
        let formants = vowels[Int(rand(0, Double(vowels.count))) % vowels.count]
        weights = (1...24).map { harmonic in
            let freq = Double(harmonic) * fundamental
            func gauss(_ center: Double, _ width: Double) -> Double {
                let delta = (freq - center) / width
                return exp(-0.5 * delta * delta)
            }
            return (0.22 + gauss(formants.0, 110) + 0.65 * gauss(formants.1, 220)) / (1 + Double(harmonic) * 0.18)
        }
        let norm = sqrt(weights.reduce(0) { $0 + $1 * $1 })
        if norm > 0 { weights = weights.map { $0 / norm } }
    }

    /// SplitMix step. A fixed seed gives repeatable runs for tests.
    private func rand(_ low: Double, _ high: Double) -> Double {
        rngState &+= 0x9E37_79B9_7F4A_7C15
        var bits = rngState
        bits = (bits ^ (bits >> 30)) &* 0xBF58_476D_1CE4_E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D0_49BB_1331_11EB
        bits = bits ^ (bits >> 31)
        return low + (high - low) * (Double(bits >> 11) / Double(1 << 53))
    }
}
#endif

import AVFoundation

/// Where retired AVAudioEngines go instead of being released.
///
/// Releasing an AVAudioEngine is not safe while CoreAudio is delivering a device change.
/// `stop()` and `reset()` leave the IO unit's HAL property listener registered; only dealloc
/// removes it. A device change (a headset joining or leaving, sleep/wake, the default input
/// switching) posts a burst of property notifications over several seconds, and each one is
/// dispatched to the IO unit's own queue. If the engine is deallocated on the main thread
/// while one of those blocks is in flight, the block messages a freed object and the app
/// dies in objc_msgSend under AVAudioIOUnit::IOUnitPropertyListener.
///
/// The app's reaction to a device change is to build a fresh engine, so a delayed release of
/// the old one landed inside that exact burst every time (crash of 2026-09-11 14:32, 1.5.1).
/// Retired engines are therefore kept here. They are stopped and tapless, so they cost a
/// little memory and nothing else.
///
/// The hold is short on purpose. An engine that opened a Bluetooth microphone keeps that
/// device in its phone-quality profile for as long as it lives, so a long hold is a long
/// stretch of bad sound after every dictation. Release needs ten seconds with no
/// configuration change (the burst is over by then), and no engine waits more than
/// thirty seconds in total, even if changes keep arriving.
final class EngineGraveyard {
    static let shared = EngineGraveyard()

    /// Seconds with no configuration change before a release is safe.
    static let quietSeconds: TimeInterval = 10
    /// Longest total hold for one batch, even under repeated configuration changes.
    static let maxHoldSeconds: TimeInterval = 30
    /// A change this recent means a burst may still be in flight; never release inside it.
    static let burstSeconds: TimeInterval = 3

    private var engines: [AVAudioEngine] = []
    private var purge: DispatchWorkItem?
    private var capPurge: DispatchWorkItem?
    private var firstBuriedAt: Date?
    private var lastChangeAt = Date.distantPast

    private init() {
        // queue: nil and hop ourselves: a main-queue observer makes AVFAudio's engine queue
        // wait for main, and main waits on the engine queue whenever it touches an engine.
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] _ in DispatchQueue.main.async { self?.deviceActivity() } }
    }

    /// Hand over an engine that has already had its tap removed and been stopped and reset.
    /// Safe from any thread: the block keeps the engine alive until it is on the list.
    func bury(_ engine: AVAudioEngine) {
        DispatchQueue.main.async {
            if self.firstBuriedAt == nil { self.firstBuriedAt = Date() }
            self.engines.append(engine)
            self.deviceActivity()
            self.scheduleCap()
        }
    }

    /// True when a release is safe at `now`: the route has been quiet for the full
    /// window, or the batch has hit its total cap and the last change is not fresh.
    static func shouldRelease(now: Date, lastChange: Date, firstBuried: Date) -> Bool {
        let quietFor = now.timeIntervalSince(lastChange)
        if quietFor >= quietSeconds { return true }
        return now.timeIntervalSince(firstBuried) >= maxHoldSeconds && quietFor >= burstSeconds
    }

    /// Any configuration change pushes the quiet purge out again: a release has to land
    /// in silence. The cap timer is separate and is never pushed out.
    private func deviceActivity() {
        lastChangeAt = Date()
        purge?.cancel()
        purge = nil
        guard !engines.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.purge = nil
            self.releaseIfSafe()
        }
        purge = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietSeconds, execute: item)
    }

    private func scheduleCap() {
        guard capPurge == nil, let firstBuriedAt else { return }
        let delay = max(0, firstBuriedAt.addingTimeInterval(Self.maxHoldSeconds).timeIntervalSinceNow)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.capPurge = nil
            if !self.releaseIfSafe() {
                // A burst is in flight right at the cap. Try again just past it.
                let retry = DispatchWorkItem { [weak self] in
                    self?.capPurge = nil
                    _ = self?.releaseIfSafe()
                    if self?.engines.isEmpty == false { self?.scheduleCap() }
                }
                self.capPurge = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.burstSeconds + 0.5, execute: retry)
            }
        }
        capPurge = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    @discardableResult
    private func releaseIfSafe() -> Bool {
        guard let firstBuriedAt,
              Self.shouldRelease(now: Date(), lastChange: lastChangeAt, firstBuried: firstBuriedAt)
        else { return false }
        let n = engines.count
        engines.removeAll()
        self.firstBuriedAt = nil
        purge?.cancel(); purge = nil
        capPurge?.cancel(); capPurge = nil
        if n > 0 { yapdiag("graveyard: released \(n) retired engine(s); Bluetooth route hold ended") }
        return true
    }
}

import AppKit
import AVFoundation
import ApplicationServices
import Observation

/// Tracks and requests the two TCC grants Habla can use: Microphone (required, to hear
/// you) and Accessibility (optional, to read selected text / detect the active app). Text
/// insertion itself works without Accessibility because it posts to the HID event tap.
@MainActor
@Observable
final class PermissionsManager {
    var microphoneGranted = false
    var accessibilityGranted = false
    /// True when the user refused the microphone, or a profile blocks it.
    /// The system prompt never shows again from this state. The UI must
    /// offer the System Settings pane instead of a dead button.
    var microphoneDenied = false

    /// The one mic-denial sentence. Every surface that reports a denied
    /// microphone reads this string (QA9 L1), so the dictation path, the
    /// file path error, and the welcome strip never diverge. The route it
    /// names is the pane `openMicrophoneSettings()` opens.
    static let microphoneDeniedMessage = String(localized: "Microphone access is needed. Enable it in System Settings > Privacy & Security > Microphone.")

    /// True when the prompt path is closed. Denied and restricted never
    /// prompt again. Not determined can still prompt.
    static func microphoneBlocked(_ status: AVAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    /// Resolve the microphone grant from the cached authorization status and
    /// an optional live probe. The cached status is per-process: after an
    /// external TCC reset (tccutil, a profile) it keeps reporting the old
    /// answer until relaunch, so a live probe result, when present, wins.
    nonisolated static func microphoneGranted(statusGranted: Bool, probeGranted: Bool?) -> Bool {
        probeGranted ?? statusGranted
    }

    /// Resolve the denied flag the same way: a probe that could not capture
    /// counts as denied, a probe that captured clears the denial.
    nonisolated static func microphoneDenied(statusDenied: Bool, probeGranted: Bool?) -> Bool {
        if let probeGranted { return !probeGranted }
        return statusDenied
    }

    func refresh() {
        apply(statusProbe: nil)
    }

    /// Re-read with a live capture probe, for the explicit Recheck taps.
    /// The probe opens the default microphone briefly through a fresh
    /// capture session, so an external TCC reset shows up here instead of
    /// on the next relaunch. Plain refresh() (appear, poll, activation)
    /// stays cache-only: it must never open audio or prompt unasked.
    func refreshWithLiveProbe() async {
        let probe = await Self.liveMicrophoneProbeGranted()
        apply(statusProbe: probe)
    }

    private func apply(statusProbe probeGranted: Bool?) {
        // Assign only on change so re-checks (on activation, on view appear) don't churn views.
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        let mic = Self.microphoneGranted(statusGranted: status == .authorized, probeGranted: probeGranted)
        let denied = Self.microphoneDenied(statusDenied: Self.microphoneBlocked(status), probeGranted: probeGranted)
        let ax = AXIsProcessTrusted()
        if mic != microphoneGranted { microphoneGranted = mic }
        if denied != microphoneDenied { microphoneDenied = denied }
        if ax != accessibilityGranted { accessibilityGranted = ax }
    }

    /// One-shot live check: start a fresh capture session on the default
    /// microphone and report whether a sample buffer arrives. nil when no
    /// probe is possible (test host, no audio device) - the caller then
    /// keeps the cached status. Runs only from an explicit Recheck tap.
    nonisolated static func liveMicrophoneProbeGranted() async -> Bool? {
        guard !isRunningTests else { return nil }
        guard let device = AVCaptureDevice.default(for: .audio) else { return nil }
        let granted: Bool = await withCheckedContinuation { continuation in
            let probe = MicProbe(continuation: continuation)
            probe.start(device: device)
        }
        yapdiag("permissions: live mic probe granted=\(granted)")
        return granted
    }

    var allGranted: Bool { microphoneGranted && accessibilityGranted }

    /// True while the app runs as an XCTest host (`xcodebuild test` on a dev
    /// machine). Test launches must never surface TCC dialogs on the host:
    /// no permission request, no microphone prewarm. Tests that need audio
    /// use files or the fake mic feed (Debug), never the real device.
    nonisolated static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    @discardableResult
    func requestMicrophone() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            microphoneGranted = true
            return true
        }
        // Never prompt from a test host: report the current (denied) state.
        guard !Self.isRunningTests else { return false }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        microphoneGranted = granted
        microphoneDenied = Self.microphoneBlocked(AVCaptureDevice.authorizationStatus(for: .audio))
        return granted
    }

    /// Shows the system Accessibility prompt (only if not already trusted) and opens the pane.
    /// The user must flip the switch themselves; it cannot be granted programmatically.
    func promptAccessibility() {
        guard !Self.isRunningTests else { return }   // no TCC dialogs from a test host
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        guard !Self.isRunningTests else { return }   // no panes from a test host
        // The modern (Ventura+) pane URL, with the classic one as a fallback.
        if !open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            _ = open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    func openMicrophoneSettings() {
        guard !Self.isRunningTests else { return }   // no panes from a test host
        if !open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") {
            _ = open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
    }

    /// Reveal the running app in Finder so the user can drag it into the Accessibility list.
    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    @discardableResult
    private func open(_ string: String) -> Bool {
        guard let url = URL(string: string) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// One-shot capture session behind `liveMicrophoneProbeGranted`. Resumes its
/// continuation exactly once: true on the first sample buffer, false on any
/// setup/runtime failure or after the timeout. Retains itself until it fires.
private final class MicProbe: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let continuation: CheckedContinuation<Bool, Never>
    private let session = AVCaptureSession()
    private var fired = false
    private let lock = NSLock()

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    // Probes retain themselves in this set until they fire: the capture
    // output holds its delegate weakly, and the timeout block is weak too.
    private static var liveProbes: [MicProbe] = []
    private static let liveLock = NSLock()

    func start(device: AVCaptureDevice) {
        Self.liveLock.lock()
        Self.liveProbes.append(self)
        Self.liveLock.unlock()
        autoreleasepool {
            session.beginConfiguration()
            session.sessionPreset = .low
            do {
                let input = try AVCaptureDeviceInput(device: device)
                if session.canAddInput(input) { session.addInput(input) }
                let output = AVCaptureAudioDataOutput()
                output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "habla.micprobe"))
                if session.canAddOutput(output) { session.addOutput(output) }
            } catch {
                finish(false)
                return
            }
            session.commitConfiguration()
        }
        DispatchQueue.global(qos: .userInitiated).async { [session] in
            session.startRunning()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.finish(false)
        }
    }

    private func finish(_ granted: Bool) {
        lock.lock()
        guard !fired else { lock.unlock(); return }
        fired = true
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [session] in
            if session.isRunning { session.stopRunning() }
        }
        Self.liveLock.lock()
        Self.liveProbes.removeAll { $0 === self }
        Self.liveLock.unlock()
        continuation.resume(returning: granted)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        finish(true)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {}
}

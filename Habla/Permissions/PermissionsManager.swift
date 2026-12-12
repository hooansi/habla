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

    /// True when the prompt path is closed. Denied and restricted never
    /// prompt again. Not determined can still prompt.
    static func microphoneBlocked(_ status: AVAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    func refresh() {
        // Assign only on change so re-checks (on activation, on view appear) don't churn views.
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        let mic = status == .authorized
        let denied = Self.microphoneBlocked(status)
        let ax = AXIsProcessTrusted()
        if mic != microphoneGranted { microphoneGranted = mic }
        if denied != microphoneDenied { microphoneDenied = denied }
        if ax != accessibilityGranted { accessibilityGranted = ax }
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

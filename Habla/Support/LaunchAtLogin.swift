import Foundation
import ServiceManagement

/// Wraps SMAppService so the app can register itself as a login item.
enum LaunchAtLogin {
    /// Test seam: replace to simulate the service state without touching BTM.
    static var statusEnabledAction: () -> Bool = { SMAppService.mainApp.status == .enabled }

    static var isEnabled: Bool { statusEnabledAction() }

    /// Test seams: replace to simulate a refused registration.
    static var registerAction: () throws -> Void = { try SMAppService.mainApp.register() }
    static var unregisterAction: () throws -> Void = { try SMAppService.mainApp.unregister() }

    /// Applies the wanted state. Returns the error when the system refused, nil on
    /// success. The caller must surface the error and revert to `isEnabled`;
    /// swallowing it left the toggle showing a state that never took effect.
    @discardableResult
    static func set(_ enabled: Bool) -> Error? {
        do {
            if enabled {
                if !statusEnabledAction() { try registerAction() }
            } else {
                if statusEnabledAction() { try unregisterAction() }
            }
            return nil
        } catch {
            NSLog("Habla: launch-at-login toggle failed: \(error.localizedDescription)")
            return error
        }
    }

    /// One synchronous decision for the settings toggle: apply the request,
    /// then report the state the UI must show (the service's true state) next
    /// to the refusal, if any. Routing the toggle through a binding setter
    /// that consumes this result keeps the error and the revert in the same
    /// transaction; the old onChange-plus-revert-flag pair lost the error
    /// entirely (lane repro: toggle snapped back, no text, no diag).
    static func apply(_ wanted: Bool) -> (applied: Bool, error: Error?) {
        let error = set(wanted)
        if let error {
            yapdiag("launchAtLogin: wanted=\(wanted) refused: \(error.localizedDescription); serviceEnabled=\(isEnabled)")
        }
        return (isEnabled, error)
    }
}

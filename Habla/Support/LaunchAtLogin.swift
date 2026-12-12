import Foundation
import ServiceManagement

/// Wraps SMAppService so the app can register itself as a login item.
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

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
                if SMAppService.mainApp.status != .enabled { try registerAction() }
            } else {
                if SMAppService.mainApp.status == .enabled { try unregisterAction() }
            }
            return nil
        } catch {
            NSLog("Habla: launch-at-login toggle failed: \(error.localizedDescription)")
            return error
        }
    }
}

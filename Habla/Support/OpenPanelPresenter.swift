import AppKit

extension NSSavePanel {   // NSOpenPanel inherits this too
    /// Run this panel modally IN FRONT, wherever it was invoked from. A bare runModal()
    /// inherits the app's activation state: triggered from the menu bar (or with Stage
    /// Manager arranging windows), Habla isn't the active app, so the picker opened
    /// BEHIND the current app's windows and never came forward - it looked like nothing
    /// happened. Activating first and floating the panel guarantees it lands on top and
    /// takes keyboard focus. (Only the PANEL is ordered forward - deliberately not the
    /// glass main window, whose animated ordering is a macOS 26.5 crash path.)
    @discardableResult
    func runModalInFront() -> NSApplication.ModalResponse {
        level = .modalPanel
        center()
        // Never outlive the window it was invoked from: if that main window closes
        // while the picker is up, end the modal session and order the panel out
        // instead of leaving an orphaned floating panel that cannot be cancelled.
        var closeObserver: NSObjectProtocol?
        if let parent = NSApp.keyWindow, !(parent is NSPanel), parent.canBecomeMain {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                guard let self else { return }
                NSApp.stopModal()
                self.orderOut(nil)
                self.level = .normal
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        let response = runModal()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        level = .normal
        return response
    }
}

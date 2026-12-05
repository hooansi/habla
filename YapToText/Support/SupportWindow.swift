import SwiftUI
import AppKit

/// Opens the Support view in its own window. This fork has no tip jar.
/// The view shows links to the upstream project only.
@MainActor
final class SupportWindowController {
    static let shared = SupportWindowController()
    private var window: NSWindow?
    private init() {}

    func show(state: AppState) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: SupportSettingsView()
            .environment(state)
            .background(AppWindowBackground()))
        let win = NSWindow(contentViewController: hosting)
        win.title = String(localized: "Support YapToText")
        win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.setContentSize(hosting.view.fittingSize)
        win.center()
        win.isReleasedWhenClosed = false
        window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }
}

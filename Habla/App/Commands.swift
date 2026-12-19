import SwiftUI
import AppKit

/// Every app-owned menu shortcut as data, so a test can prove no two entries
/// share one combination. `newWindowSystem` is the system File > New Window
/// item (Cmd+N); app entries must never reuse its combination.
enum MenuShortcuts {
    struct Entry: Hashable {
        let id: String
        let shortcut: KeyboardShortcut
        var key: KeyEquivalent { shortcut.key }
        var modifiers: EventModifiers { shortcut.modifiers }
    }

    static let newWindowSystem = Entry(id: "newWindow", shortcut: KeyboardShortcut("n", modifiers: .command))
    static let newMode = Entry(id: "newMode", shortcut: KeyboardShortcut("n", modifiers: [.command, .shift]))
    static let settings = Entry(id: "settings", shortcut: KeyboardShortcut(",", modifiers: .command))
    static let help = Entry(id: "help", shortcut: KeyboardShortcut("?", modifiers: .command))
    static let searchHistory = Entry(id: "searchHistory", shortcut: KeyboardShortcut("k", modifiers: .command))

    static let viewHome = Entry(id: "home", shortcut: KeyboardShortcut("0", modifiers: .command))
    static let viewHistory = Entry(id: "history", shortcut: KeyboardShortcut("y", modifiers: .command))
    static let viewModes = Entry(id: "modes", shortcut: KeyboardShortcut("1", modifiers: .command))
    static let viewDictionaries = Entry(id: "dictionaries", shortcut: KeyboardShortcut("2", modifiers: .command))
    static let viewUtility = Entry(id: "utility", shortcut: KeyboardShortcut("3", modifiers: .command))
    static let viewStats = Entry(id: "stats", shortcut: KeyboardShortcut("4", modifiers: .command))
    static let view: [Entry] = [viewHome, viewHistory, viewModes, viewDictionaries, viewUtility, viewStats]

    static let toggleDictation = Entry(id: "toggleDictation", shortcut: KeyboardShortcut(.space, modifiers: [.command, .option]))
    static let pauseResume = Entry(id: "pauseResume", shortcut: KeyboardShortcut("p", modifiers: [.command, .option]))
    static let cancelDictation = Entry(id: "cancelDictation", shortcut: KeyboardShortcut(.escape, modifiers: .command))
    static let cycleMode = Entry(id: "cycleMode", shortcut: KeyboardShortcut("m", modifiers: [.command, .option]))
    static let regenerateLast = Entry(id: "regenerateLast", shortcut: KeyboardShortcut("r", modifiers: [.command, .shift]))
    static let dictation: [Entry] = [toggleDictation, pauseResume, cancelDictation, cycleMode, regenerateLast]

    static var all: [Entry] { [newWindowSystem, newMode, settings, help, searchHistory] + view + dictation }
}

/// Menu bar commands for the main window. Actions that touch UI state go through
/// NotificationCenter so the ContentView can react.
struct AppCommands: Commands {
    let state: AppState

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Mode") { NotificationCenter.default.post(name: .yapNewMode, object: nil) }
                .keyboardShortcut(MenuShortcuts.newMode.shortcut)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { NotificationCenter.default.post(name: .yapShowSettings, object: nil) }
                .keyboardShortcut(MenuShortcuts.settings.shortcut)
        }
        CommandGroup(before: .sidebar) {
            Button("Show Home") { NotificationCenter.default.post(name: .yapShowHome, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewHome.shortcut)
            Button("Show History") { NotificationCenter.default.post(name: .yapShowHistory, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewHistory.shortcut)
            Button("Show Modes") { NotificationCenter.default.post(name: .yapShowModes, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewModes.shortcut)
            Button("Show Words") { NotificationCenter.default.post(name: .yapShowDictionaries, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewDictionaries.shortcut)
            Button("Show Utility") { NotificationCenter.default.post(name: .yapShowUtility, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewUtility.shortcut)
            Button("Show Statistics") { NotificationCenter.default.post(name: .yapShowStats, object: nil) }
                .keyboardShortcut(MenuShortcuts.viewStats.shortcut)
        }

        CommandMenu("Dictation") {
            Button("Toggle Dictation") { state.controller.toggle() }
                .keyboardShortcut(MenuShortcuts.toggleDictation.shortcut)
            Button("Pause / Resume") { state.controller.togglePause() }
                .keyboardShortcut(MenuShortcuts.pauseResume.shortcut)
            Button("Cancel Dictation") { state.controller.cancel() }
                .keyboardShortcut(MenuShortcuts.cancelDictation.shortcut)
            Button("Cycle Mode") { state.controller.cycleMode() }
                .keyboardShortcut(MenuShortcuts.cycleMode.shortcut)
            Button("Regenerate Last") { state.controller.regenerateLast() }
                .keyboardShortcut(MenuShortcuts.regenerateLast.shortcut)
                .disabled(!state.controller.canRegenerateLast)
        }

        CommandGroup(replacing: .help) {
            Button("Habla Help") { HelpWindowController.shared.show(state: state) }
                .keyboardShortcut(MenuShortcuts.help.shortcut)
        }
    }
}

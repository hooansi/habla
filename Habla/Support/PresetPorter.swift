import Foundation
import AppKit

/// Exports and imports an app-wide preset: everything the user has built in the sandbox -
/// settings, modes, dictionaries, commands, and AI actions - as one shareable JSON file.
/// History and audio are deliberately excluded (personal content, not configuration).
@MainActor
enum PresetPorter {
    private static let settingsKey = "com.whoansi.habla.settings"
    private static let files = ["modes.json", "vocabulary.json", "commands.json", "aiactions.json"]

    struct Bundle_: Codable {
        var format = "habla-preset"
        var version = 1
        var exportedAt: Date = Date()
        /// File name -> its JSON contents (as UTF-8 string).
        var stores: [String: String] = [:]
        /// The raw settings blob (JSON string).
        var settings: String?
    }

    static func export() {
        var bundle = Bundle_()
        for file in files {
            let url = Persistence.url(file)
            if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
                bundle.stores[file] = text
            }
        }
        if let data = UserDefaults.standard.data(forKey: settingsKey) {
            bundle.settings = String(data: data, encoding: .utf8)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Habla Preset.hablapreset.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModalInFront() == .OK, let url = panel.url,
              let data = try? JSONEncoder().encode(bundle) else { return }
        try? data.write(to: url)
    }

    enum ImportDecision: Equatable { case cancelled, invalidFile, proceed }

    /// A cancelled panel stays silent; only an accepted-but-bad file is an error.
    static func importDecision(panelOK: Bool, format: String?) -> ImportDecision {
        guard panelOK else { return .cancelled }
        return format == "habla-preset" ? .proceed : .invalidFile
    }

    /// Restores a preset file over the current configuration, then relaunches the app so
    /// every store reloads cleanly from disk.
    static func importPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModalInFront() == .OK else { return }
        let bundle = panel.url
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Bundle_.self, from: $0) }
        switch importDecision(panelOK: true, format: bundle?.format) {
        case .cancelled:
            return
        case .invalidFile:
            let alert = NSAlert()
            alert.messageText = String(localized: "Not a Habla preset")
            alert.informativeText = String(localized: "That file doesn't look like an exported Habla preset.")
            alert.runModal()
            return
        case .proceed:
            break
        }
        guard let bundle else { return }
        for (file, text) in bundle.stores {
            guard files.contains(file) else { continue }   // never write arbitrary paths
            try? Data(text.utf8).write(to: Persistence.url(file))
        }
        if let settings = bundle.settings {
            UserDefaults.standard.set(Data(settings.utf8), forKey: settingsKey)
        }
        // Say what happened before the relaunch takes the app away.
        let alert = NSAlert()
        alert.messageText = String(localized: "Preset imported")
        alert.informativeText = String(localized: "Habla will restart now to apply the preset.")
        alert.addButton(withTitle: String(localized: "Restart Habla"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        relaunch()
    }

    /// Quit and reopen so all stores pick up the imported files.
    private static func relaunch() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

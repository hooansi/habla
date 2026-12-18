import Foundation
import Observation

/// Root object graph. Owns the stores and the dictation controller and is injected into
/// the SwiftUI environment.
@MainActor
@Observable
final class AppState {
    let settings: AppSettings
    let modeStore: ModeStore
    let vocabulary: VocabularyStore
    let commands: CommandStore
    let actions: AIActionStore
    let history: HistoryStore
    let permissions: PermissionsManager
    let models: ModelLibrary
    let utility: UtilityStore
    let controller: DictationController

    /// False when the global shortcut could not be registered (already claimed elsewhere).
    var mainHotkeyActive = true
    /// False when the dictation-key chord could not be registered.
    var primaryTriggerActive = true
    /// False when the Quick Edit chord could not be registered.
    var quickEditTriggerActive = true

    /// Set true when a grayed-out mode/AI control is tapped while post-transcription analysis
    /// is OFF. ContentView watches this and shows an explanatory alert that offers to turn the
    /// analysis back on (or take the user to the setting). Any disabled mode control routes its
    /// tap through `requestAnalysisControl()` instead of doing nothing silently.
    var analysisOffPromptVisible = false

    /// Set when a debug hook or replay opens the welcome window on purpose
    /// this launch. WelcomeWindowRoot reads it to tell a deliberate replay
    /// from a launch-time appearance, which must yield to completed setup.
    var welcomeOpenedIntentionally = false

    /// Called by a disabled mode/AI control. If analysis is already on, this is a no-op (the
    /// control should be live); otherwise it raises the explanatory prompt.
    func requestAnalysisControl() {
        guard !settings.aiCleanupEnabled else { return }
        analysisOffPromptVisible = true
    }

    init() {
        let settings = AppSettings()
        let modeStore = ModeStore()
        let vocabulary = VocabularyStore()
        // Copy the bundled customer AGENTS.md beside the dictionary data.
        if !Persistence.writesSuspended,
           let source = Bundle.main.url(forResource: "AGENTS", withExtension: "md"),
           let guide = try? Data(contentsOf: source) {
            let target = Persistence.directory.appendingPathComponent("AGENTS.md")
            if (try? Data(contentsOf: target)) != guide { try? guide.write(to: target, options: [.atomic]) }
        }
        let commands = CommandStore()
        let actions = AIActionStore()
        let history = HistoryStore()
        let permissions = PermissionsManager()
        let models = ModelLibrary()
        self.settings = settings
        self.modeStore = modeStore
        self.vocabulary = vocabulary
        self.commands = commands
        self.actions = actions
        self.history = history
        self.permissions = permissions
        self.models = models
        self.utility = UtilityStore()
        self.controller = DictationController(settings: settings, modeStore: modeStore,
                                              vocabulary: vocabulary, commands: commands, history: history,
                                              permissions: permissions, models: models)
        history.applyRetention(settings.historyRetention)
        permissions.refresh()
    }
}

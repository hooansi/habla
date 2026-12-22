import SwiftUI
import AppKit

/// Behind-window vibrancy giving the app a frosted, translucent look: an NSVisualEffectView with the `.hudWindow` material blending behind the window,
/// and the host window made non-opaque so the blur samples the desktop rather than a solid fill.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
        }
    }
}

extension Notification.Name {
    static let yapShowHome = Notification.Name("yapShowHome")
    static let yapShowModes = Notification.Name("yapShowModes")
    static let yapShowDictionaries = Notification.Name("yapShowDictionaries")
    static let yapShowWelcome = Notification.Name("yapShowWelcome")
    static let yapShowMode = Notification.Name("yapShowMode")   // object: the mode's UUID
    static let yapShowHistory = Notification.Name("yapShowHistory")
    static let yapShowUtility = Notification.Name("yapShowUtility")
    static let yapShowStats = Notification.Name("yapShowStats")
    static let yapShowSettings = Notification.Name("yapShowSettings")
    /// Fired after navigating to Settings from an "Edit binding" link: the Shortcuts card
    /// glows green for a moment - "hey, it's over here."
    static let yapHighlightShortcuts = Notification.Name("yapHighlightShortcuts")
    static let yapNewMode = Notification.Name("yapNewMode")
    static let yapTranscribeFile = Notification.Name("yapTranscribeFile")
    /// Start Quick Edit on the last dictation, as the Quick Edit key does.
    static let yapQuickEditLast = Notification.Name("yapQuickEditLast")
    /// Jump to any sidebar destination (object: AppDestination.rawValue). Used by Home's quick tips.
    static let yapShowDestination = Notification.Name("yapShowDestination")
}

/// The top-level places in the app. The sidebar lists these pathways; the middle pane shows
/// the selected one. Modes, dictionaries, history, and settings are all destinations here
/// rather than scattered across a toolbar and a sidebar of presets.
enum AppDestination: String, Hashable, CaseIterable, Identifiable {
    // Models sits ABOVE Modes: chronologically you pick the brain first, then shape how it writes.
    case home, dictation, quickEdit, modes, actions, dictionaries, commands, history, models, energy, utility, stats, settings
    var id: String { rawValue }
    var label: String {
        switch self {
        case .home: return String(localized: "Home")
        case .dictation: return String(localized: "Dictation")
        case .quickEdit: return String(localized: "Quick Edit")
        case .utility: return String(localized: "Utility")
        case .models: return String(localized: "AI Models")
        case .energy: return String(localized: "Energy")
        case .modes: return String(localized: "Modes")
        case .actions: return String(localized: "AI Actions")
        case .dictionaries: return String(localized: "Words")
        case .commands: return String(localized: "Commands")
        case .history: return String(localized: "History")
        case .stats: return String(localized: "Statistics")
        case .settings: return String(localized: "Settings")
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .dictation: return "mic"
        case .quickEdit: return "pencil.line"
        case .utility: return "wrench.and.screwdriver"
        case .models: return "cpu"
        case .energy: return "bolt.badge.clock"
        case .modes: return "square.grid.2x2"
        case .actions: return "wand.and.rays"
        case .dictionaries: return "character.book.closed"
        case .commands: return "text.badge.plus"
        case .history: return "clock.arrow.circlepath"
        case .stats: return "chart.bar.xaxis"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var destination: AppDestination = .home
    @State private var modePath: [UUID] = []
    // The last Settings tab, kept across launches like other window state.
    // @AppStorage matches Home's lightweight UI-state persistence; the raw
    // value maps back with a General fallback for stale or missing data.
    @AppStorage("settings.selectedTab") private var storedSettingsTabRaw: String =
        SettingsView.SettingsTab.general.rawValue
    private var settingsTab: SettingsView.SettingsTab {
        get { SettingsView.SettingsTab.restored(fromRaw: storedSettingsTabRaw) }
        nonmutating set { storedSettingsTabRaw = newValue.rawValue }
    }
    private var settingsTabBinding: Binding<SettingsView.SettingsTab> {
        Binding(get: { settingsTab }, set: { settingsTab = $0 })
    }
    // History search opens from the rail box. The full palette is a later diff.
    @FocusState private var historySearchFocused: Bool
    @State private var showWhatsNew = false
    @State private var hoveredRail: AppDestination?
    var body: some View {
        // One flush rail plus detail. Use no system split view.
        // The system sidebar floats as an inset panel on this OS.
        // Read the mode name once. Both bars share it, so they agree.
        let modeName = state.controller.activeMode.name
        // Read phase and pause here too (QA10 L1): the status bar takes
        // them as values, so every phase change re-renders it. A child
        // read alone once stuck on "Transcribing" while the controller
        // had long returned to idle.
        let phase = state.controller.phase
        let paused = state.controller.isPaused
        let starting = state.controller.isStarting
        // Read the Utility busy word here too (QA22 L2): a Utility run
        // never sets the dictation phase, so the header word must come
        // from the store, passed down like phase.
        let utilityBusyWord = state.utility.headerBusyWord
        // Show the Modes back row only with a pushed mode editor.
        let showsModeBack = destination == .modes && !modePath.isEmpty
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                // Animate only this header stack. An animation on the
                // outer stack also captures the detail stack push and
                // leaves the mode list under the editor.
                VStack(spacing: 0) {
                    if showsModeBack {
                        modeBackRow
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    ShellStatusBar(state: state, modeName: modeName, phase: phase, isPaused: paused, isStarting: starting, utilityBusyWord: utilityBusyWord)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsModeBack)
                // No scroll-fade mask. The status bar caps the pane now,
                // so content cuts clean at its hairline.
                detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // No focusEffectDisabled here: Full Keyboard Access users need the focus ring to
        // see where Tab has taken them.
        .background(AppWindowBackground())
        .toolbarBackground(.hidden, for: .windowToolbar)
        // Hierarchical rendering across the whole app: every colored SF Symbol draws its tint at
        // varying opacities (an element of transparency in the secondary layers) instead of one
        // flat solid fill - no gradients.
        .symbolRenderingMode(.hierarchical)
        // Theme accent, set once for the whole window: every switch reads
        // on by its yellow track (thumb right), in every screen.
        .tint(NothingColor.accent)
        .onAppear {
            yapdiag("onboarding-gate blob=\(state.settings.onboardingLoadBlobCompleted) "
                + "marker=\(state.settings.onboardingLoadMarkerPresent) "
                + "merged=\(state.settings.hasCompletedOnboarding)")
            if Self.shouldPresentWelcomeOnLaunch(hasCompletedOnboarding: state.settings.hasCompletedOnboarding) {
                // First run: the welcome window replaces this one until setup finishes.
                // WelcomeWindowRoot reopens the main window at the end of the flow.
                openWindow(id: HablaWindow.welcome)
                dismissWindow(id: HablaWindow.main)
            } else if state.settings.lastSeenWhatsNewVersion != Changelog.whatsNewKey {
                // Existing user, new version: one What's New sheet, once. New installs never
                // see it (onboarding stamps the version when it completes).
                showWhatsNew = true
            }
        }
        .sheet(isPresented: $showWhatsNew) { WhatsNewView().environment(state) }
        // Debug/marketing hook: open the welcome window. The close form is handled by
        // WelcomeWindowRoot itself, which swaps back to this window.
        .onReceive(publisher(.init("yapDebugShowWelcome"))) { note in
            if Self.welcomeHookOpensWindow(object: note.object as? String) {
                state.welcomeOpenedIntentionally = true
                openWindow(id: HablaWindow.welcome)
            }
        }
        .onReceive(publisher(.init("yapDebugShowWhatsNew"))) { note in showWhatsNew = (note.object as? String) != "close" }
        // Tapping any grayed-out mode/AI control while post-transcription analysis is off raises
        // this - explaining WHY it's disabled and offering to turn it back on or go to the setting.
        .alert("Post-transcription analysis is off", isPresented: Binding(
            get: { state.analysisOffPromptVisible },
            set: { state.analysisOffPromptVisible = $0 })) {
            Button("Turn It On") { state.settings.aiCleanupEnabled = true }
            Button("Open Settings") { destination = .modes }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Modes, voice quick edits, and AI cleanup all run on the post-transcription analysis stage. It's turned off right now, so dictation types your words exactly as spoken - the fastest path. Turn it on to use modes and formatting.")
        }
        .onReceive(publisher(.yapShowWelcome)) { _ in
            state.welcomeOpenedIntentionally = true
            openWindow(id: HablaWindow.welcome)
        }
        .onReceive(publisher(.yapShowHome)) { _ in destination = .home }
        .onReceive(publisher(.yapShowModes)) { _ in destination = .modes }
        .onReceive(publisher(.yapShowDictionaries)) { _ in destination = .dictionaries }
        .onReceive(publisher(.yapShowMode)) { note in
            guard let id = note.object as? UUID else { return }
            destination = .modes
            modePath = [id]
        }
        .onReceive(publisher(.yapShowHistory)) { _ in destination = .history }
        .onReceive(publisher(.yapShowUtility)) { _ in destination = .utility }
        .onReceive(publisher(.yapShowStats)) { _ in destination = .stats }
        .onReceive(publisher(.yapShowSettings)) { note in
            if let tab = note.object as? SettingsView.SettingsTab { settingsTab = tab }
            destination = .settings
        }
        .onReceive(publisher(.yapShowDestination)) { note in
            if let raw = note.object as? String, let dest = AppDestination(rawValue: raw) {
                // Folded pages (Engine diff) land on their Settings tab.
                // Setting the tab here, not in a .task on the destination
                // branch: SettingsView keeps its identity across those
                // branches, so .task would not rerun.
                switch dest {
                case .dictation: settingsTab = .general
                case .quickEdit: settingsTab = .advanced
                case .models: settingsTab = .models
                case .energy: settingsTab = .energy
                default: break
                }
                destination = dest
            }
        }
        .onReceive(publisher(.yapNewMode)) { _ in newMode() }
    }

    private func publisher(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }

    /// Launch gate: Welcome replaces the main window on first run
    /// only. Persisted completion keeps the main window. The debug
    /// welcome hook bypasses this gate on purpose.
    static func shouldPresentWelcomeOnLaunch(hasCompletedOnboarding: Bool) -> Bool {
        !hasCompletedOnboarding
    }

    /// Debug hook decision: open Welcome unless the note says close.
    /// The hook never reads the completion flag.
    static func welcomeHookOpensWindow(object: String?) -> Bool {
        object != "close"
    }

    // MARK: Rail (six places)

    /// The six rail places, in mock order. Show one job per place.
    static let railDestinations: [AppDestination] = [.home, .utility, .history, .modes, .dictionaries, .settings]
    /// Pages with no rail item live elsewhere now: Dictation folds into
    /// General, Quick Edit into Advanced, Models and Energy are tabs, and
    /// AI Actions and Voice Commands link from the mode editor.

    /// Back to the Modes list. One row above the status bar. Show it
    /// only while a mode editor is pushed.
    private var modeBackRow: some View {
        HStack(spacing: 0) {
            Button { modePath.removeLast() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                    Text(AppDestination.modes.label)
                        .font(NothingFont.ui(12, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(NothingColor.ink)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Back to Modes"))
            .accessibilityLabel(String(localized: "Back to Modes"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 36, alignment: .topLeading)
        .background(NothingColor.panelAlt)
    }

    /// The rail item that owns a page. Every page lights exactly one rail
    /// item: its own, or the rail page that leads to it. Sub-pages keep
    /// their parent lit — the Settings-folded pages render the Settings
    /// page itself, the mode editor is a Modes push, AI Actions and Voice
    /// Commands open from the mode editor, and Statistics opens from
    /// Home's Today tiles. One policy for every sub-page (QA4, PR #98).
    /// QA6 re-verified every destination, goto-hook landings included,
    /// against this mapping. Keep the policy; do not flip it per page.
    static func railParent(for destination: AppDestination) -> AppDestination {
        switch destination {
        case .home, .utility, .history, .modes, .dictionaries, .settings:
            return destination
        case .stats:
            return .home
        case .actions, .commands:
            return .modes
        case .dictation, .quickEdit, .models, .energy:
            return .settings
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                StaticMark(size: 30, tint: NothingColor.ink)
                Text("HABLA")
                    .font(NothingFont.dot(15))
                    .tracking(2)
                    .foregroundStyle(NothingColor.ink)
                    .frame(height: 30)
                    // The dot face sits high in its line box. Drop the
                    // caps so their optical center meets the mark center.
                    .offset(y: 2)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
            .accessibilityHidden(true)

            ForEach(Self.railDestinations) { dest in
                railItem(dest)
            }

            Spacer(minLength: 12)

            // Open History search. Build the full palette in a later diff.
            Button { destination = .history; historySearchFocused = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text("Search history").font(NothingFont.ui(12.5)).lineLimit(1)
                    Spacer()
                    Text("⌘K")
                        .font(NothingFont.mono(10, weight: .medium))
                        .foregroundStyle(NothingColor.soft)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(NothingColor.card))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(NothingColor.line, lineWidth: 1))
                }
                .foregroundStyle(NothingColor.faint)
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 8).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(MenuShortcuts.searchHistory.shortcut)
            .accessibilityLabel("Search history")

            HStack(alignment: .top, spacing: 8) {
                Circle().fill(NothingColor.ink).frame(width: 7, height: 7).padding(.top, 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text("On-device").font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                    Text("Nothing leaves this Mac").font(NothingFont.ui(10.5)).foregroundStyle(NothingColor.faint)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
            .padding(.top, 10)
        }
        .padding(.horizontal, 10)
        // The titlebar row above already reserves the traffic-light height.
        // Keep only a small breathing gap so the wordmark sits near the top.
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(width: 200)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(NothingColor.panelAlt)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(NothingColor.lineSoft)
                .frame(width: 1)
                .ignoresSafeArea()
        }
    }

    /// The rail badge name for assistive tech. The History badge
    /// counts every row, cancelled rows included, unlike the
    /// delivered-only counts on Home. The label says so; the
    /// count itself stays as it is.
    static func railAccessibilityLabel(for dest: AppDestination, count: Int?) -> String {
        guard dest == .history, let count, count > 0 else { return dest.label }
        return count == 1
            ? String(localized: "History, 1 recording including cancelled")
            : String(localized: "History, \(count) recordings including cancelled")
    }

    @ViewBuilder
    private func railItem(_ dest: AppDestination) -> some View {
        // Highlight the rail item that owns the visible page.
        let active = Self.railParent(for: destination) == dest
        let count = railCount(for: dest)
        let item = Button { destination = dest } label: {
            HStack(spacing: 10) {
                Image(systemName: dest.icon)
                    .font(.system(size: 15))
                    .frame(width: 18)
                Text(dest.label).font(NothingFont.ui(13.5, weight: .medium)).lineLimit(1)
                Spacer()
                if let count {
                    Text("\(count)")
                        .font(NothingFont.mono(10.5))
                        .foregroundStyle(active ? NothingColor.accentText : NothingColor.soft)
                }
            }
            // Hover darkens the label only. A hover pill looked like a second
            // selection next to the lit item (QA3 114), so only the active
            // item ever carries the pill fill.
            .foregroundStyle(active ? NothingColor.accentText
                           : (hoveredRail == dest ? NothingColor.ink : NothingColor.soft))
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(active ? NothingColor.card : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hoveredRail = $0 ? dest : nil }
        .accessibilityLabel(Self.railAccessibilityLabel(for: dest, count: count))
        // The History label already carries its count. A second
        // count as the value would only repeat it.
        .accessibilityValue(dest == .history ? "" : (count.map { "\($0)" } ?? ""))
        .accessibilityAddTraits(active ? [.isSelected] : [])
        // The History tip names the badge scope for pointer users
        // too. Other rail items carry no tip.
        if dest == .history, let count, count > 0 {
            item.help(Self.railAccessibilityLabel(for: dest, count: count))
        } else {
            item
        }
    }

    /// The count at the rail edge. Hide a zero count.
    private func railCount(for dest: AppDestination) -> Int? {
        let count: Int
        switch dest {
        case .history: count = state.history.records.count
        case .modes: count = state.modeStore.modes.count
        case .dictionaries:
            count = state.vocabulary.dictionaries.reduce(0) { $0 + $1.replacements.count } + state.vocabulary.learned.count
        default: return nil
        }
        return count > 0 ? count : nil
    }

    // MARK: Detail (middle)

    @ViewBuilder
    private var detail: some View {
        switch destination {
        case .home:
            HomeView(modeName: state.controller.activeMode.name)
        case .dictation:
            // Folded into Settings tabs (Engine diff): the old standalone
            // pages redirect to their tab so deep links keep working.
            SettingsView(tab: settingsTabBinding)
        case .quickEdit:
            SettingsView(tab: settingsTabBinding)
        case .utility:
            UtilityView(utility: state.utility)
        case .models:
            SettingsView(tab: settingsTabBinding)
        case .energy:
            SettingsView(tab: settingsTabBinding)
        case .modes:
            ModesView(path: $modePath)
        case .actions:
            ActionsView()
        case .dictionaries:
            VocabularySettingsView()
        case .commands:
            CommandsView()
        case .history:
            HistorySettingsView(searchFocus: $historySearchFocused)
        case .stats:
            StatsView(standalone: true)
        case .settings:
            SettingsView(tab: settingsTabBinding)
        }
    }

    // MARK: Actions

    private func newMode() {
        let mode = Mode(name: String(localized: "New Mode"), iconSystemName: "wand.and.stars",
                        summary: "", usesAI: true, instructions: "", isBuiltIn: false)
        state.modeStore.addCustomMode(mode)
        destination = .modes
        modePath = [mode.id]
    }

}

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
    static let yapShowSettings = Notification.Name("yapShowSettings")
    /// Fired after navigating to Settings from an "Edit binding" link: the Shortcuts card
    /// glows green for a moment - "hey, it's over here."
    static let yapHighlightShortcuts = Notification.Name("yapHighlightShortcuts")
    static let yapNewMode = Notification.Name("yapNewMode")
    static let yapTranscribeFile = Notification.Name("yapTranscribeFile")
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
    @State private var destination: AppDestination = .home
    @State private var modePath: [UUID] = []
    @State private var settingsTab: SettingsView.SettingsTab = .general
    // History search opens from the rail box. The full palette is a later diff.
    @State private var showWhatsNew = false
    @State private var hoveredRail: AppDestination?
    var body: some View {
        // One flush rail plus detail. Use no system split view.
        // The system sidebar floats as an inset panel on this OS.
        HStack(spacing: 0) {
            sidebar
            detail
                // Fade content out under the navigation title as it scrolls up, so a section
                // name like "Commands" never collides with the page content. The fade must span
                // the whole title-bar band (not just the very top), so it's a tall, soft ramp.
                .mask(
                    VStack(spacing: 0) {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black.opacity(0.35), location: 0.45),
                                               .init(color: .black, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 76)
                        Rectangle().fill(.black)
                    }
                    .ignoresSafeArea()
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // No focusEffectDisabled here: Full Keyboard Access users need the focus ring to
        // see where Tab has taken them.
        .background(AppWindowBackground())
        .toolbarBackground(.hidden, for: .windowToolbar)
        // Hierarchical rendering across the whole app: every colored SF Symbol draws its tint at
        // varying opacities (an element of transparency in the secondary layers) instead of one
        // flat solid fill - no gradients.
        .symbolRenderingMode(.hierarchical)
        .onAppear {
            if !state.settings.hasCompletedOnboarding {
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
            if (note.object as? String) != "close" { openWindow(id: HablaWindow.welcome) }
        }
        .onReceive(publisher(.init("yapDebugShowWhatsNew"))) { note in showWhatsNew = (note.object as? String) != "close" }
        // Tapping any grayed-out mode/AI control while post-transcription analysis is off raises
        // this - explaining WHY it's disabled and offering to turn it back on or go to the setting.
        .alert("Post-transcription analysis is off", isPresented: Binding(
            get: { state.analysisOffPromptVisible },
            set: { state.analysisOffPromptVisible = $0 })) {
            Button("Turn It On") { state.settings.aiCleanupEnabled = true }
            Button("Open Settings") { destination = .home }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Modes, Auto formatting, voice quick edits, and AI cleanup all run on the post-transcription analysis stage. It's turned off right now, so dictation types your words exactly as spoken - the fastest path. Turn it on to use modes and formatting.")
        }
        .onReceive(publisher(.yapShowWelcome)) { _ in openWindow(id: HablaWindow.welcome) }
        .onReceive(publisher(.yapShowHome)) { _ in destination = .home }
        .onReceive(publisher(.yapShowModes)) { _ in destination = .modes }
        .onReceive(publisher(.yapShowDictionaries)) { _ in destination = .dictionaries }
        .onReceive(publisher(.yapShowMode)) { note in
            guard let id = note.object as? UUID else { return }
            destination = .modes
            modePath = [id]
        }
        .onReceive(publisher(.yapShowHistory)) { _ in destination = .history }
        .onReceive(publisher(.yapShowSettings)) { note in
            if let tab = note.object as? SettingsView.SettingsTab { settingsTab = tab }
            destination = .settings
        }
        .onReceive(publisher(.yapShowDestination)) { note in
            if let raw = note.object as? String, let dest = AppDestination(rawValue: raw) { destination = dest }
        }
        .onReceive(publisher(.yapNewMode)) { _ in newMode() }
    }

    private func publisher(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }

    // MARK: Rail (five places)

    /// The five rail places, in mock order. Show one job per place.
    private static let railDestinations: [AppDestination] = [.home, .history, .modes, .dictionaries, .settings]
    /// Pages with no rail item. Keep each one link in Settings.
    static let moreDestinations: [AppDestination] = [.dictation, .quickEdit, .actions, .commands, .models, .energy, .utility, .stats]

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                AnimatedMark(size: 30, tint: NothingColor.ink)
                    .frame(width: 30, height: 30)
                Text("HABLA")
                    .font(NothingFont.dot(15))
                    .tracking(2)
                    .foregroundStyle(NothingColor.ink)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
            .accessibilityHidden(true)

            railStatus
                .padding(.horizontal, 8)
                .padding(.bottom, 10)

            ForEach(Self.railDestinations) { dest in
                railItem(dest)
            }

            Spacer(minLength: 12)

            // Open History search. Build the full palette in a later diff.
            Button { destination = .history } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text("Search history").font(NothingFont.ui(12.5))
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
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 10)
        // Clear the traffic lights. The flush rail runs full height.
        .padding(.top, 30)
        .padding(.bottom, 12)
        .frame(width: 200)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(NothingColor.panelAlt)
        .navigationTitle("Habla")
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(NothingColor.lineSoft)
                .frame(width: 1)
                .ignoresSafeArea()
        }
    }

    /// One status line in the rail. Keep transport while recording.
    /// Replace this row with the main-pane strip in the next diff.
    private var railStatus: some View {
        let controller = state.controller
        let dotColor: Color = controller.isRecording && !controller.isPaused
            ? NothingColor.accent : (controller.isBusy || controller.isPaused ? NothingColor.soft : NothingColor.ready)
        return HStack(spacing: 8) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(controller.isPaused ? String(localized: "Paused") : controller.statusText)
                .font(NothingFont.ui(12.5, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(1)
            Text(controller.activeMode.name)
                .font(NothingFont.mono(10.5))
                .foregroundStyle(NothingColor.faint)
                .lineLimit(1)
            Spacer(minLength: 0)
            if controller.isRecording {
                Button { controller.togglePause() } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(NothingColor.soft)
                .accessibilityLabel(controller.isPaused ? "Resume dictation" : "Pause dictation")
                Button { controller.toggle() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(NothingColor.soft)
                .accessibilityLabel("Stop dictation")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(controller.isPaused ? String(localized: "Paused") : controller.statusText)
    }

    private func railItem(_ dest: AppDestination) -> some View {
        // Mark Settings active on each hidden page. The user came from there.
        let active = destination == dest || (dest == .settings && !Self.railDestinations.contains(destination))
        return Button { destination = dest } label: {
            HStack(spacing: 10) {
                Image(systemName: dest.icon)
                    .font(.system(size: 15))
                    .frame(width: 18)
                Text(dest.label).font(NothingFont.ui(13.5, weight: .medium))
                Spacer()
                if let count = railCount(for: dest) {
                    Text("\(count)")
                        .font(NothingFont.mono(10.5))
                        .foregroundStyle(active ? NothingColor.accentText : NothingColor.soft)
                }
            }
            .foregroundStyle(active ? NothingColor.accentText : NothingColor.soft)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(active ? NothingColor.card : (hoveredRail == dest ? NothingColor.cardHover : Color.clear)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hoveredRail = $0 ? dest : nil }
        .accessibilityLabel(dest.label)
        .accessibilityValue(railCount(for: dest).map { "\($0)" } ?? "")
        .accessibilityAddTraits(active ? [.isSelected] : [])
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
            HomeView(onStartDictation: { state.controller.toggle() },
                     onNewMode: { newMode() })
        case .dictation:
            DictationPage()
        case .quickEdit:
            QuickEditPage()
        case .utility:
            UtilityView()
        case .models:
            ModelsSettingsView()
        case .energy:
            EnergySettingsView()
        case .modes:
            ModesView(path: $modePath)
        case .actions:
            ActionsView()
        case .dictionaries:
            VocabularySettingsView()
        case .commands:
            CommandsView()
        case .history:
            HistorySettingsView()
        case .stats:
            StatsView(standalone: true)
        case .settings:
            SettingsView(tab: $settingsTab, onOpenPage: { destination = $0 })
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

/// Sidebar header showing live dictation state, a pause control, and a one-click record
/// toggle. This is the always-visible way to start and stop dictation from inside the app.
struct StatusStrip: View {
    let controller: DictationController
    @Environment(AppState.self) private var state

    /// The strip's icon MIRRORS the user's menu bar icon style in EVERY state - idle,
    /// recording (filled + record-red), and paused - so the app's corner and the menu bar
    /// always tell the same story with the same face.
    private var stripSymbol: String {
        let style = state.settings.menuBarIconStyle
        if controller.isPaused { return "pause.fill" }
        if controller.isRecording {
            switch style {
            case .habla, .microphone: return "mic.fill"
            case .waveform: return "waveform"
            case .bubble: return "bubble.left.fill"
            case .dot: return "circle.fill"
            }
        }
        switch style {
        case .habla, .microphone: return "mic"
        case .waveform: return "waveform"
        case .bubble: return "bubble.left"
        case .dot: return "circle.fill"
        }
    }

    var body: some View {
        let processing = controller.isBusy && !controller.isRecording
        HStack(spacing: 10) {
            // The icon is a status light: style-matched when idle, record-red while listening,
            // and a spinner while processing (the same story the menu bar icon tells). Stable
            // ZStack structure per the glass rules - pieces cross-fade, never swap.
            ZStack {
                if state.settings.menuBarIconStyle == .habla, !controller.isPaused {
                    // The Habla mark in every state, like the menu bar: record-red while listening.
                    Image("HablaGlyph")
                        .renderingMode(.template).resizable().scaledToFit()
                        .padding(5)
                        .iconTint(controller.isRecording ? .yapRecord : .primary)
                        .frame(width: 28, height: 28)
                        .innerWell(radius: Metrics.badgeRadius)
                        .opacity(processing ? 0 : 1)
                        .accessibilityHidden(true)
                } else {
                    IconBadge(symbol: stripSymbol,
                              tint: controller.isRecording && !controller.isPaused ? .yapRecord : .primary,
                              size: 28)
                        .opacity(processing ? 0 : 1)
                }
                ProgressView().controlSize(.small)
                    .opacity(processing ? 1 : 0)
            }
            // Fixed-width text block: "Ready" -> "Listening…" -> "Transcribing…" must swap WITHOUT
            // changing this view's size (phase flips must never relayout the glass window).
            VStack(alignment: .leading, spacing: 1) {
                Text(controller.isPaused ? String(localized: "Paused") : controller.statusText).font(.caption.weight(.medium)).lineLimit(1)
                Text(controller.activeMode.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            // Circular transport controls - the same language as the panel and menu-bar popover.
            // Cancel LEADS the row (the discard escape hatch stays away from stop/insert).
            Button { controller.cancel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.secondary.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(controller.isRecording ? 1 : 0)
            .allowsHitTesting(controller.isRecording)
            .help("Cancel and discard")
            .accessibilityLabel("Cancel dictation")
            .accessibilityHidden(!controller.isRecording)
            Button { controller.togglePause() } label: {
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.secondary.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(controller.isRecording ? 1 : 0)
            .allowsHitTesting(controller.isRecording)
            .help(controller.isPaused ? "Resume" : "Pause")
            .accessibilityLabel(controller.isPaused ? "Resume dictation" : "Pause dictation")
            .accessibilityHidden(!controller.isRecording)
            Button { controller.toggle() } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.red)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.secondary.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(controller.isRecording ? 1 : 0)
            .allowsHitTesting(controller.isRecording)
            .help("Stop dictation")
            .accessibilityLabel("Stop dictation")
            .accessibilityHidden(!controller.isRecording)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(Divider(), alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityValue(controller.isPaused ? String(localized: "Paused") : controller.statusText)
    }
}

import SwiftUI

/// The Quick Edit teaching content for onboarding: the real key row, the real card, and a
/// few example requests - select text, press the key, say what you want, like leaning over
/// to a person at the keyboard and telling them the edit out loud.
struct QuickEditTutorial: View {
    @Environment(AppState.self) private var state
    /// Compact spacing for the sheet; roomier inside onboarding.
    var compact = false

    var body: some View {
        @Bindable var settings = state.settings
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            Text("Select text in any app, press your Quick Edit key, and say the change out loud, as if you were telling an editor at the keyboard. The edit lands in place.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            // The REAL key row, the same control the Quick Edit page uses: on or off, tap or
            // hold, and which key. Choices apply instantly.
            HStack(spacing: 8) {
                Image(systemName: "pencil.line").font(.caption).iconTint(Color.accentColor).frame(width: 16)
                Text("Quick Edit key").font(.callout.weight(.medium))
                Toggle("Quick Edit key", isOn: Binding(
                    get: { settings.quickEditTrigger != .off },
                    set: { on in
                        settings.quickEditTrigger = on ? settings.quickEditPreferredTrigger : .off
                        AppDelegate.shared?.reloadQuickEditKey()
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                if settings.quickEditTrigger != .off {
                    Picker("Quick Edit key behavior", selection: $settings.quickEditTrigger) {
                        ForEach(ModifierTrigger.allCases.filter { $0 != .off }) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize().controlSize(.small)
                    .onChange(of: settings.quickEditTrigger) {
                        if settings.quickEditTrigger != .off { settings.quickEditPreferredTrigger = settings.quickEditTrigger }
                        AppDelegate.shared?.reloadQuickEditKey()
                    }
                }
                Spacer(minLength: 8)
                ModifierKeyRecorderField(key: $settings.quickEditTriggerKey, role: .quickEdit, onTurnOff: {
                    settings.quickEditTrigger = .off
                    AppDelegate.shared?.reloadQuickEditKey()
                })
                    .frame(width: 156, height: 24)
                    .disabled(settings.quickEditTrigger == .off)
                    .onChange(of: settings.quickEditTriggerKey) { AppDelegate.shared?.reloadQuickEditKey() }
            }
            Text(settings.quickEditTrigger == .off
                 ? "Off. Turn it on to edit selected text by voice with a key press."
                 : settings.quickEditTrigger == .pushToTalk
                 ? "Hold \(settings.quickEditTriggerKey.label) while you speak the change; release to apply."
                 : "Tap \(settings.quickEditTriggerKey.label) to start listening, tap again to apply.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // The REAL Quick Edit card, cycling listening -> applying -> done in its own colors.
            QuickEditPopupPreview(settings: settings)

            VStack(alignment: .leading, spacing: 5) {
                exampleRow(String(localized: "\u{201C}Capitalize this word\u{201D}"))
                exampleRow(String(localized: "\u{201C}Make this past tense\u{201D}"))
                exampleRow(String(localized: "\u{201C}Make it sound more friendly\u{201D}"))
                exampleRow(String(localized: "\u{201C}Add this to my dictionary\u{201D}"), note: String(localized: "so it's always spelled and capitalized this way"))
            }
            .padding(10)
            .innerWell(radius: Metrics.sectionRadius)
        }
    }

    struct QuickEditDemo: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            TimelineView(.animation(minimumInterval: 0.5, paused: reduceMotion)) { timeline in
                // A 6-second loop in four beats: plain text -> word selected -> spoken command
                // appears -> the edit lands. Reduce Motion shows the finished frame only.
                let t = reduceMotion ? 5.0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6)
                let beat = Int(t / 1.5)   // 0 plain, 1 selected, 2 speaking, 3 edited
                VStack(alignment: .leading, spacing: 6) {
                    // The word is its OWN view so the selection highlight is sized by the
                    // rendered glyphs themselves - the old hand-tuned rect (76pt at x=92)
                    // drifted with font metrics and "selected" neighboring words too.
                    HStack(spacing: 0) {
                        Text("This report is ")
                        Text(beat >= 3 ? "IMPORTANT" : "important")
                            .fontWeight(beat >= 1 ? .semibold : .regular)
                            .foregroundColor(beat >= 3 ? .primary : (beat >= 1 ? Color.yapOnProminent : .primary))
                            .background {
                                if beat == 1 || beat == 2 {
                                    Color.yapProminentFill.opacity(0.85)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                }
                            }
                        Text(" to me.")
                    }
                    .font(.callout)
                    HStack(spacing: 6) {
                        Image(systemName: beat == 2 ? "waveform" : "option")
                            .font(.caption).iconTint(Color.accentColor)
                        Text(beat >= 3 ? "Done." :
                             beat == 2 ? "\u{201C}Make this entire word in caps\u{201D}" :
                             beat == 1 ? "Hold Right Option\u{2026}" : "Select a word\u{2026}")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .innerWell(radius: Metrics.sectionRadius)
                .animation(.easeInOut(duration: 0.25), value: beat)
            }
        }
    }

    private func exampleRow(_ phrase: String, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "waveform").font(.caption).iconTint(Color.accentColor)
            Text(phrase).font(.callout.weight(.medium))
            if let note {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Layout picker for onboarding. The view shows the real dictation pop-up and the
/// real Quick Edit card. The user picks layout and position. The theme is fixed
/// black with a grey wave, so the view has no color control.
struct AppearanceQuickPicker: View {
    @Environment(AppState.self) private var state
    enum Which: Hashable { case dictation, quickEdit }
    @State private var which: Which = .dictation
    /// Onboarding at a short window: shorter preview box and tighter stack,
    /// so the pickers stay above the chrome instead of under it.
    var compact: Bool = false

    var body: some View {
        @Bindable var settings = state.settings
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Picker("Preview", selection: $which) {
                Text("Dictation pop-up").tag(Which.dictation)
                Text("Quick Edit card").tag(Which.quickEdit)
            }
            .pickerStyle(.segmented).labelsHidden()

            if which == .dictation {
                // The real recording panel, in the layout and position chosen right here.
                // Clipped to its box: the card must never draw over the chrome below.
                DictationPopupPreview(settings: settings, boxHeight: compact ? 235 : 280)
                    .frame(maxWidth: .infinity).clipped()
                HStack(spacing: 12) {
                    Picker("Layout", selection: $settings.panelStyle) {
                        ForEach(PanelStyle.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Position", selection: Binding(
                        get: { settings.panelPosition },
                        set: { v in settings.panelPosition = v; settings.panelDraggedX = nil; settings.panelDraggedY = nil })) {
                        ForEach(PanelPosition.allCases) { Text($0.label).tag($0) }
                    }
                }
                .font(.callout)
            } else {
                // The real Quick Edit card, cycling through its stages.
                QuickEditPopupPreview(settings: settings)
                Text("Position and snap-back live on the Quick Edit page.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }

            HStack {
                Picker("Menu bar icon", selection: Binding(
                    get: { settings.menuBarIconStyle },
                    set: { v in settings.menuBarIconStyle = v; AppDelegate.shared?.refreshStatusIcon() })) {
                    ForEach(MenuBarIconStyle.selectableCases) { Text($0.label).tag($0) }
                }
                .font(.callout)
            }
            Text("Change layout and position any time on the Dictation and Quick Edit pages.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

/// One-time "here's what's new" sheet for people who already finished onboarding, shown once
/// per app version (Changelog.currentVersion is the key): this release's points and Done.
/// The 1.5 sheet had a second "Make it yours" page with the appearance picker; that was a
/// one-release tour and is gone, the picker lives in onboarding and on the Dictation page.
struct WhatsNewView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The points list scrolls past this height instead of growing the sheet without
            // bound; a long release list used to push Done off a short screen.
            ScrollView {
                featuresPage
            }
            .frame(maxHeight: 520)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .pointerCursor()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 400, idealWidth: 480, maxWidth: 560)
        .onDisappear {
            state.settings.lastSeenWhatsNewVersion = Changelog.whatsNewKey
        }
    }

    private var featuresPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AnimatedMark(size: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Welcome to version \(Changelog.currentVersion)").font(.title2.weight(.bold))
                    Text("Here's what's new since your last update.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let latest = Changelog.entries.first {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(latest.points.prefix(10).enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\u{2022}").foregroundStyle(.secondary)
                            ChangelogPoint(text: String(localized: point), font: .caption)
                        }
                    }
                    Text("The full list is under the version number on the Home page.")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(12)
                .yapGlass(in: RoundedRectangle(cornerRadius: Metrics.sectionRadius, style: .continuous))
            }
        }
    }

}

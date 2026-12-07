import SwiftUI

/// The dedicated "Dictation" page: the general dictation controls in one place -
/// trigger keys, cancel behavior, microphone conditioning, and how finished text is
/// delivered. Deeper or rarely-touched options stay in Settings.
struct DictationPage: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var settings = state.settings
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                CardSection("Keys") {
                    AdaptiveRow {
                        HStack(spacing: 8) {
                            Image(systemName: "mic.fill").font(.caption).iconTint(Color.accentColor).frame(width: 16)
                            Text("Dictation key")
                            Picker("Dictation key", selection: $settings.rightCommandTrigger) {
                                ForEach(ModifierTrigger.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: settings.rightCommandTrigger) { AppDelegate.shared?.reloadRightCommandTrigger() }
                        }
                    } trailing: {
                        ModifierKeyRecorderField(key: $settings.primaryTriggerKey, onTurnOff: {
                            settings.rightCommandTrigger = .off
                            AppDelegate.shared?.reloadRightCommandTrigger()
                        })
                            .frame(width: 156, height: 24)
                            .onChange(of: settings.primaryTriggerKey) { AppDelegate.shared?.reloadRightCommandTrigger() }
                    }
                    Toggle("Require pressing Escape twice to cancel", isOn: $settings.doubleEscapeToCancel)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption(settings.doubleEscapeToCancel
                                ? "Escape asks for a second press within a moment before discarding a dictation."
                                : "One press of Escape cancels the dictation immediately.")
                    }
                }

                CardSection("Recording") {
                    SettingSlider(String(localized: "Auto-stop after silence"), value: $settings.silenceTimeout, range: 0...5, step: 0.5,
                                  display: settings.silenceTimeout == 0 ? String(localized: "Off") : String(format: String(localized: "%.1fs"), settings.silenceTimeout))
                    SettingSlider(String(localized: "Maximum length"), value: $settings.maxRecordingSeconds, range: 0...300, step: 15,
                                  display: settings.maxRecordingSeconds == 0 ? String(localized: "Off") : String(localized: "\(Int(settings.maxRecordingSeconds))s"))
                    Toggle("Pause music and video while dictating", isOn: $settings.pauseMediaDuringDictation)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption("App-wide defaults; any mode can override the timings in its editor. Playback pauses when dictation starts and resumes at full quality when it ends.")
                    }
                    Toggle("Use MacBook microphone on Bluetooth headsets", isOn: $settings.useMacMicOnBluetooth)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption("When your headset would be both speaker and mic, Habla listens through the Mac instead, so your music never drops to phone quality and is not paused. Muffle below still applies while you dictate. If we can barely hear you, we will ask whether to switch. A mic you pick yourself always wins.")
                    }
                    Toggle("Muffle other audio while dictating", isOn: $settings.mufflePlayback)
                        .toggleStyle(.switch).controlSize(.small)
                        .onChange(of: settings.mufflePlayback) { _, on in
                            SystemMuffle.shared.warmWanted = on
                            if !on { SystemMuffle.shared.cancel() }
                        }
                    SubOptions {
                        Caption("On a Bluetooth headset, other apps keep playing but sound as if they are in the next room, so the headset's drop to phone quality stays hidden. Needs system audio access. On Bluetooth it replaces Pause above; Pause still applies on wired output.")
                    }

                }

                CardSection("Microphone") {
                    // A slow slide in input quality used to be invisible: the app quietly
                    // compensated and the transcripts just got worse. Now it says so.
                    InputHealthNotice()
                    // "Reduce background noise" is gone: the switch fed a voice-processing path that
                    // is permanently off, so it never changed anything. Noise conditioning runs
                    // for everyone in the transcription pipeline itself.
                    Toggle("Auto-amplify quiet speech", isOn: $settings.autoAmplifyInput)
                        .toggleStyle(.switch).controlSize(.small)
                        .onChange(of: settings.autoAmplifyInput) { InputLevelMonitor.shared.autoAmplify = settings.autoAmplifyInput }
                    SubOptions {
                        Caption("Whisper-quiet speech is lifted to full clarity automatically; both run entirely on device. The input device, level meter, and boost are in Settings.")
                    }
                    InputVolumeNotice()
                }

                CardSection("Delivery") {
                    Toggle("Insert text automatically", isOn: $settings.autoInsert)
                        .toggleStyle(.switch).controlSize(.small)
                    Toggle("Intelligent Insert", isOn: $settings.adaptToSurroundings)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption(settings.adaptToSurroundings
                                ? "Mid-sentence dictation matches the capitalization and spacing around the cursor, and a closing period is dropped when the sentence continues."
                                : "Text is inserted exactly as transcribed, regardless of what surrounds the cursor.")
                        if settings.adaptToSurroundings {
                            BeepNotice()
                            IntelligentInsertPerApp(settings: settings)
                        }
                    }
                }

                CardSection("Pop-up") {
                    if settings.showRecordingPanel {
                        // The real panel, live: layout and position as set below. The
                        // theme is fixed black with a grey wave.
                        DictationPopupPreview(settings: settings)
                    }
                    Toggle("Show the floating recording panel", isOn: $settings.showRecordingPanel).toggleStyle(.switch).controlSize(.small)
                        .onChange(of: settings.showRecordingPanel) { AppDelegate.shared?.reloadPanelVisibility() }
                    if settings.showRecordingPanel {
                        SubOptions {
                            Picker("Layout", selection: $settings.panelStyle) {
                                ForEach(PanelStyle.allCases) { Text($0.label).tag($0) }
                            }
                            .onChange(of: settings.panelStyle) { AppDelegate.shared?.refreshPanelSize() }
                            HStack {
                                Picker("Position", selection: $settings.panelPosition) {
                                    ForEach(PanelPosition.allCases) { Text($0.label).tag($0) }
                                }
                                .onChange(of: settings.panelPosition) { forgetPanelDrag(settings) }
                                Button("Show pop-up") { AppDelegate.shared?.previewRecordingPanel() }
                                    .buttonStyle(.solidSecondary).controlSize(.small)
                            }
                            Toggle("Snap back to this position", isOn: $settings.panelSnapsBack)
                                .toggleStyle(.switch).controlSize(.small)
                            Caption(settings.panelSnapsBack
                                    ? "The pop-up returns here for every dictation, even after you drag it."
                                    : "The pop-up stays wherever you drag it, across dictations and launches.")
                            if !settings.panelSnapsBack, settings.panelDraggedX != nil {
                                Button("Reset position") { forgetPanelDrag(settings) }
                                    .buttonStyle(.solidSecondary).controlSize(.small)
                            }
                            Caption("The panel has pause, stop, and cancel buttons while you dictate.")
                        }
                    }
                }

                LinkCaption("Every remaining option - insertion method, input device, sounds, backup shortcuts - lives in [Settings](yap://settings).")
                .padding(.horizontal, 4)
            }
            .padding(Space.l)
            .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Dictation")
    }

    private func forgetPanelDrag(_ settings: AppSettings) {
        settings.panelDraggedX = nil
        settings.panelDraggedY = nil
    }

}

/// A labeled slider with its value readout, shared by the Dictation page and Settings.
struct SettingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, display: String) {
        self.title = title; self._value = value; self.range = range; self.step = step; self.display = display
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(display).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(display)
        }
    }
}


/// Shown on the Dictation page when the measured microphone signal is meaningfully worse than
/// this machine's own history. Silent when the input is healthy, which is almost always.
struct InputHealthNotice: View {
    @State private var diagnosis: InputHealth.Diagnosis?

    var body: some View {
        Group {
            if let d = diagnosis {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "waveform.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        Text(d.headline).font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Caption(verbatim: d.detail)
                }
                .padding(.bottom, 2)
            }
        }
        .onAppear { diagnosis = InputHealth.diagnose() }
    }
}


/// The apps where Intelligent Insert is switched off, as a plain list of exceptions.
///
/// This was a row of switches, and it was ambiguous: the heading said the feature was off for
/// these apps while every switch sat in the off position, so "on" could equally have meant
/// "on here" or "off here". A list has no polarity to misread. Being in it means off; removing
/// an app turns it back on.
struct IntelligentInsertPerApp: View {
    @Bindable var settings: AppSettings

    private struct Row: Identifiable { let bundleID: String; let isBuiltIn: Bool; var id: String { bundleID } }

    /// Everything currently off: the built-in terminals, minus any the user switched back on,
    /// plus any app they turned off themselves.
    private var offRows: [Row] {
        let builtInOff = InsertionContext.readIsDestructive
            .filter { settings.appAdaptOverrides[$0] != true }
            .map { Row(bundleID: $0, isBuiltIn: true) }
        let userOff = settings.appAdaptOverrides
            .filter { !$0.value && !InsertionContext.readIsDestructive.contains($0.key) }
            .keys.map { Row(bundleID: $0, isBuiltIn: false) }
        return (builtInOff + userOff).sorted { AppCatalog.name(for: $0.bundleID) < AppCatalog.name(for: $1.bundleID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Caption("Intelligent Insert is off in these apps. Terminals are added automatically, because the keystrokes it uses are shortcuts there rather than text selection.")
            ForEach(offRows) { row in
                HStack(spacing: 8) {
                    AppIconView(bundleID: row.bundleID)
                    Text(AppCatalog.name(for: row.bundleID)).font(.callout).lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        // Turning a built-in back on needs an explicit yes; a user's own entry
                        // just goes away.
                        if row.isBuiltIn { settings.appAdaptOverrides[row.bundleID] = true }
                        else { settings.appAdaptOverrides.removeValue(forKey: row.bundleID) }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Turn Intelligent Insert back on in \(AppCatalog.name(for: row.bundleID))").accessibilityLabel("Turn Intelligent Insert back on in \(AppCatalog.name(for: row.bundleID))")
                }
            }
            if offRows.isEmpty {
                Caption("It is on everywhere.").foregroundStyle(.tertiary)
            }
            Menu {
                ForEach(AppCatalog.runningApps().filter { candidate in !offRows.contains { $0.bundleID == candidate.bundleID } }, id: \.bundleID) { app in
                    Button(app.name) { settings.appAdaptOverrides[app.bundleID] = false }
                }
            } label: {
                Label("Turn off in another app", systemImage: "plus")
            }
            .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
        }
        .padding(.top, 2)
    }
}

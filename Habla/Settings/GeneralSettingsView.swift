import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppState.self) private var state
    /// Green "it's over here" glow on the Shortcuts card, fired by the Home page's
    /// Edit binding links. Fades out on its own.
    @State private var highlightShortcuts = false
    @State private var launchAtLoginError: String?

    /// The toggle writes through `LaunchAtLogin.apply` so a refused
    /// registration reverts to the service's true state and surfaces its
    /// error in the same transaction (the old onChange revert lost both).
    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { state.settings.launchAtLogin },
            set: { wanted in
                let result = LaunchAtLogin.apply(wanted)
                state.settings.launchAtLogin = result.applied
                launchAtLoginError = result.error.map {
                    String(localized: "Could not change launch at login: \($0.localizedDescription)")
                }
            })
    }

    var body: some View {
        @Bindable var settings = state.settings
        let startStop = Binding<KeyCombo?>(
            get: { settings.hotkey },
            set: { if let combo = $0 { settings.hotkey = combo } })   // never cleared (allowsEmpty: false)
        SettingsPage {
            CardSection("Shortcuts") {
                // The dictation key is in Keys below (folded in, Engine diff);
                // the Quick Edit key lives in Advanced. This card holds the rest.
                Caption("The dictation key is in Keys below. The Quick Edit key is in Advanced settings.")
                hotkeyRow(String(localized: "Backup shortcut"), combo: startStop, allowsEmpty: false,
                          defaultCombo: .default,
                          onChange: { AppDelegate.shared?.reloadHotkey() })
                SubOptions {
                    Picker("Backup behavior", selection: $settings.hotkeyBehavior) {
                        ForEach(HotkeyBehavior.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: settings.hotkeyBehavior) { AppDelegate.shared?.reloadHotkey() }
                }
                if !state.mainHotkeyActive {
                    Caption("That shortcut is already in use by another app. Pick a different one.")
                }
                if settings.rightCommandTrigger != .off,
                   settings.primaryTriggerKey.watchesThroughAccessibility,
                   !state.permissions.accessibilityGranted {
                    Caption("The dictation key needs Accessibility. Grant it on the Home screen; the backup works without it.")
                }
                FlatHairline().padding(.vertical, 6)

                // GROUP 2 - editing by voice.
                hotkeyRow(String(localized: "Redo last dictation"), combo: $settings.redoLastHotkey, allowsEmpty: true,
                          onChange: { AppDelegate.shared?.reloadRedoHotkey() })

                FlatHairline().padding(.vertical, 6)

                // GROUP 3 - while dictating.
                hotkeyRow(String(localized: "Pause / resume"), combo: $settings.pauseHotkey, allowsEmpty: true,
                          onChange: { AppDelegate.shared?.reloadPauseHotkey() })
                hotkeyRow(String(localized: "Cycle mode"), combo: $settings.cycleModeHotkey, allowsEmpty: true,
                          onChange: { AppDelegate.shared?.reloadCycleHotkey() })
                Toggle("Number keys switch modes", isOn: $settings.digitModeSwitching)
                    .toggleStyle(.switch).controlSize(.small)
                Toggle("Esc cancels dictation", isOn: $settings.cancelOnDoubleEscape)
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: settings.cancelOnDoubleEscape) { AppDelegate.shared?.reloadCancelKey() }

                FlatHairline().padding(.vertical, 6)

                // GROUP 4 - afterwards.
                hotkeyRow(String(localized: "Paste recent dictation"), combo: $settings.historyPaletteHotkey, allowsEmpty: true,
                          onChange: { AppDelegate.shared?.reloadHistoryHotkey() })
                Caption("Click a field, hold any modifiers, then press a key. Right-click to clear or reset.")
            }
            .overlay(
                RoundedRectangle(cornerRadius: NothingRadius.card, style: .continuous)
                    .strokeBorder(NothingColor.ready, lineWidth: 2)
                    .opacity(highlightShortcuts ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .animation(.easeInOut(duration: 0.5), value: highlightShortcuts)
            .onReceive(NotificationCenter.default.publisher(for: .yapHighlightShortcuts)) { _ in
                highlightShortcuts = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                    highlightShortcuts = false
                }
            }

            CardSection("Auto mode") {
                Toggle("Adapt to what you're saying", isOn: $settings.autoContextMode)
                    .toggleStyle(.switch).controlSize(.small)
                if settings.autoContextMode, settings.userName.trimmingCharacters(in: .whitespaces).isEmpty {
                    SubOptions {
                        Text("One thing Auto mode needs: your name, so emails are signed by you and never with a made-up placeholder.")
                            .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                            .fixedSize(horizontal: false, vertical: true)
                        NameCaptureField()
                    }
                }
                Caption("Each dictation gets the right treatment on its own: emails become emails, chat stays as spoken. End with \u{201C}make that formal\u{201D} to steer it, or select text first for a fitting reply.")
                Button("Edit it here") {
                    NotificationCenter.default.post(name: .yapShowMode, object: BuiltInModes.auto.id)
                }
                .buttonStyle(FlatSmallButtonStyle())
            }

            CardSection("Microphone") {
                Picker("Input source", selection: $settings.inputDeviceUID) {
                    Text("System default").tag(String?.none)
                    ForEach(AudioInputDevices.all()) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                .onChange(of: settings.inputDeviceUID) {
                    // The meter below must follow the pick, or the page looks like it never updated.
                    InputLevelMonitor.shared.deviceUID = settings.inputDeviceUID
                    InputLevelMonitor.shared.restart()
                }
                Caption("Which microphone Habla listens to. If the chosen one is unplugged, it falls back to the system default.")
                Text("Live input level").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                LiveInputMeter()   // isolated observer - only the bar re-renders
                MicHealthReadout() // live SNR verdict + guidance, same render isolation
                InputVolumeNotice()
                // Folded in from the dictation sections (Engine diff): the health
                // notice and auto-amplify live with the rest of the mic controls.
                InputHealthNotice()
                Toggle("Auto-amplify quiet speech", isOn: $settings.autoAmplifyInput)
                    .toggleStyle(.switch).controlSize(.small)
                    .font(NothingFont.ui(13.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                    .onChange(of: settings.autoAmplifyInput) { InputLevelMonitor.shared.autoAmplify = settings.autoAmplifyInput }
                SubOptions {
                    Caption("Whisper-quiet speech is lifted to full clarity automatically; both run entirely on device.")
                }
                Toggle("Keep the microphone warm", isOn: $settings.keepMicWarm)
                    .toggleStyle(.switch).controlSize(.small)
                SubOptions {
                    if settings.keepMicWarm {
                        HStack {
                            Text("Stay warm for").font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                            Slider(value: $settings.micWarmMinutes, in: 1...30, step: 1).accessibilityLabel("Stay warm for")
                            Text("\(Int(settings.micWarmMinutes)) min").font(NothingFont.mono(11)).foregroundStyle(NothingColor.soft).monospacedDigit()
                                .frame(width: 48, alignment: .trailing)
                        }
                        Caption("Ready instantly for the next dictation. The mic indicator stays on while warm.")
                    } else {
                        Caption("The mic shuts off after each dictation; the next one may miss the first second.")
                    }
                }
                Caption("Noise reduction runs in the transcription pipeline.")
                HStack(spacing: Space.m) {
                    Text("Input boost").frame(width: 84, alignment: .leading)
                    Slider(value: $settings.inputGain, in: 1...12).accessibilityLabel("Input boost")
                        .onChange(of: settings.inputGain) { InputLevelMonitor.shared.gain = Float(settings.inputGain) }
                    Text(String(format: "%.1f\u{00D7}", settings.inputGain))
                        .font(NothingFont.mono(11)).foregroundStyle(NothingColor.soft).monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
                Caption("Speak now and watch the meter. Raise the boost until normal speech reaches the green-to-yellow zone without sitting in the red.")
            }
            .onAppear {
                InputLevelMonitor.shared.gain = Float(settings.inputGain)
                InputLevelMonitor.shared.autoAmplify = settings.autoAmplifyInput
                InputLevelMonitor.shared.deviceUID = settings.inputDeviceUID
                InputLevelMonitor.shared.start()
            }
            .onDisappear { InputLevelMonitor.shared.stop() }

            CardSection("Sounds") {
                Toggle("Play start and stop sounds", isOn: $settings.playSounds).toggleStyle(.switch).controlSize(.small)
                if settings.playSounds {
                    SubOptions {
                        soundPicker(String(localized: "Start sound"), $settings.soundStart)
                        soundPicker(String(localized: "Stop sound"), $settings.soundStop)
                        soundPicker(String(localized: "Error sound"), $settings.soundError)
                        Caption("Picking a sound plays it, so you can audition each one.")
                    }
                }
            }

            LanguageCard()

            CardSection("System") {
                Toggle("Launch Habla at login", isOn: launchAtLoginBinding)
                    .toggleStyle(.switch).controlSize(.small)
                if let message = launchAtLoginError {
                    Caption(verbatim: message).foregroundStyle(NothingColor.alert)
                }
                Toggle("Menu bar icon", isOn: $settings.showMenuBarIcon)
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: settings.showMenuBarIcon) { AppDelegate.shared?.reloadStatusItem() }
                if settings.showMenuBarIcon {
                    Picker("Menu bar icon", selection: $settings.menuBarIconStyle) {
                        ForEach(MenuBarIconStyle.selectableCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: settings.menuBarIconStyle) { AppDelegate.shared?.refreshStatusIcon() }
                    Toggle("Colored status in the menu bar", isOn: $settings.menuBarColoredStatus)
                        .toggleStyle(.switch).controlSize(.small)
                        .onChange(of: settings.menuBarColoredStatus) { AppDelegate.shared?.refreshStatusIcon() }
                    SubOptions {
                        Caption(settings.menuBarColoredStatus
                                ? "The icon tints with the dictation state: red while recording, green on insert. The Habla mark always stays plain."
                                : "The icon stays monochrome in every state and adapts to the menu bar.")
                    }
                }
                Toggle("Dock icon", isOn: $settings.showDockIcon)
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: settings.showDockIcon) { AppDelegate.shared?.reloadDockIcon() }
                SubOptions {
                    Caption(settings.showDockIcon
                            ? "The icon leaves the Dock when you close the window. Reopen the window from the menu bar icon."
                            : "Reopen this window from the menu bar icon or your dictation key.")
                }
                HStack(spacing: 12) {
                    permissionPill(granted: state.permissions.microphoneGranted, on: String(localized: "Microphone"), off: String(localized: "Microphone needed"))
                    permissionPill(granted: state.permissions.accessibilityGranted, on: String(localized: "Accessibility on"), off: String(localized: "Accessibility needed to paste"), optional: true)
                    Spacer()
                    Button("Review setup") { NotificationCenter.default.post(name: .yapShowHome, object: nil) }
                        .buttonStyle(FlatSmallButtonStyle())
                }
            }

            DictationSections()
        }
        .onAppear {
            state.permissions.refresh()
            // The persisted preference can drift from the service (the app
            // moved, BTM dropped the item). Show the service's true state.
            let actual = LaunchAtLogin.isEnabled
            if state.settings.launchAtLogin != actual {
                state.settings.launchAtLogin = actual
                yapdiag("launchAtLogin: synced toggle to service state \(actual)")
            }
        }
    }

    private func soundPicker(_ label: String, _ selection: Binding<String>) -> some View {
        Picker(label, selection: Binding(
            get: { selection.wrappedValue },
            set: { selection.wrappedValue = $0; Sound.preview($0) }   // choosing = hearing
        )) {
            ForEach(Sound.options, id: \.self) { Text($0).tag($0) }
        }
    }

    private func hotkeyRow(_ title: String, combo: Binding<KeyCombo?>, allowsEmpty: Bool,
                           placeholder: String = String(localized: "Not set"),
                           defaultCombo: KeyCombo? = nil,
                           onChange: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            HotkeyRecorderField(combo: combo, allowsEmpty: allowsEmpty, placeholder: placeholder,
                                defaultCombo: defaultCombo)
                .frame(width: 156, height: 24)
                .onChange(of: combo.wrappedValue) { onChange() }
                .accessibilityLabel("\(title) shortcut")
                .accessibilityValue(combo.wrappedValue?.displayString ?? String(localized: "Not set"))
        }
    }


    private func permissionPill(granted: Bool, on: String, off: String, optional: Bool = false) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(granted ? NothingColor.ready : (optional ? NothingColor.faint : NothingColor.alert))
                .frame(width: 7, height: 7)
            Text(granted ? on : off).font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
        }
    }
}


/// Settings > General > Language: the app's own language among the ones it is translated
/// into. "Same as the system" follows System Settings; a choice applies at the next launch,
/// and Restart Now does that on the spot.
private struct LanguageCard: View {
    @State private var choice: String = AppLanguage.chosen ?? ""
    @State private var showRestart = false

    var body: some View {
        CardSection("Language") {
            HStack {
                Picker("Language", selection: $choice) {
                    Text("Same as the system").tag("")
                    ForEach(AppLanguage.codes, id: \.self) { code in
                        Text(verbatim: AppLanguage.nativeName(code)).tag(code)
                    }
                }
                .frame(maxWidth: 320)
                .onChange(of: choice) { _, new in
                    AppLanguage.choose(new.isEmpty ? nil : new)
                    showRestart = AppLanguage.nextLaunch != AppLanguage.current
                }
                Spacer()
                if showRestart {
                    Button("Restart Now") { AppLanguage.relaunch() }
                        .controlSize(.small)
                }
            }
            .onAppear { showRestart = AppLanguage.nextLaunch != AppLanguage.current }
            Caption(showRestart
                    ? "The new language shows after Habla restarts."
                    : "Habla is translated into every language listed here.")
        }
    }
}

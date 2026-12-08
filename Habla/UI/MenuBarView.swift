import SwiftUI
import AppKit

/// The menu bar popover: the 5-second version of the app.
/// Same flat language as the main window. Start, check, reuse, without opening the window.
/// 340 px wide, anchored to the Habla menu bar icon.
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @State private var inputDevices: [AudioInputDevices.Device] = []

    private var controller: DictationController { state.controller }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            DictateStrip(controller: controller, modeName: controller.activeMode.name)
            selectors
            quickActions
            recentSection
            footer
        }
        .padding(14)
        .frame(width: 340)
        .focusEffectDisabled()   // nothing pre-selected when the popover opens
        .yapWindowBackground()
    }

    // MARK: Header (glyph, state, context, elapsed)

    private var header: some View {
        HStack(spacing: 8) {
            AnimatedMark(size: 20, tint: NothingColor.soft)
                .accessibilityHidden(true)
            PulsingDot(color: dotColor, pulses: controller.isRecording && !controller.isPaused)
            Text(ShellStatusBar.stateWord(controller))
                .font(NothingFont.ui(13, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(1)
            Text(contextText)
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(contextText)
            Spacer(minLength: 8)
            if controller.isRecording {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text(ShellStatusBar.clock(controller.recordingElapsed))
                        .font(NothingFont.dot(15))
                        .foregroundStyle(controller.isPaused ? NothingColor.soft : NothingColor.accentText)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
    }

    private var dotColor: Color {
        if case .error = controller.phase { return NothingColor.alert }
        if controller.isRecording && !controller.isPaused { return NothingColor.accent }
        if controller.isBusy || controller.isPaused { return NothingColor.soft }
        return NothingColor.ready
    }

    private var contextText: String {
        if case .error(let message) = controller.phase { return message }
        let mode = controller.activeMode.name
        if controller.phase == .idle { return "\(mode) · this Mac only" }
        if controller.isRecording {
            return controller.isPaused
                ? "\(mode) · paused"
                : "\(mode) · speak now"
        }
        if let detail = controller.statusDetail { return detail }
        switch controller.phase {
        case .transcribing: return String(localized: "Cleaning up…")
        case .transforming: return String(localized: "Cleaning up…")
        case .inserting: return String(localized: "Inserting…")
        default: return mode
        }
    }

    // MARK: Mode + microphone selectors

    private var selectors: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                caption("Mode")
                Menu {
                    // Numbered to match the 1-9 keys that switch modes MID-DICTATION, so the menu
                    // itself teaches the keyboard shortcut.
                    let switchable = controller.switchableModes
                    Section("Press its number while dictating:") {
                        ForEach(Array(switchable.prefix(9).enumerated()), id: \.element.id) { index, mode in
                            let isAuto = mode.id == BuiltInModes.auto.id
                            let isCurrent = isAuto ? state.settings.autoContextMode
                                                   : (!state.settings.autoContextMode && mode.id == state.settings.activeModeID)
                            Button {
                                controller.selectMode(mode)
                            } label: {
                                Label("\(index + 1)   \(mode.name)",
                                      systemImage: isCurrent ? "checkmark" : mode.iconSystemName)
                            }
                        }
                    }
                    let unnumbered = state.modeStore.allModes.filter { mode in
                        !switchable.prefix(9).contains { $0.id == mode.id }
                    }
                    if !unnumbered.isEmpty {
                        Section("More modes:") {
                            ForEach(unnumbered) { mode in
                                Button {
                                    controller.selectMode(mode)
                                } label: {
                                    Label(mode.name, systemImage: mode.id == state.settings.activeModeID ? "checkmark" : mode.iconSystemName)
                                }
                            }
                        }
                    }
                } label: {
                    selectorBox(controller.activeMode.name)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Switch how your words get formatted")
                .accessibilityLabel("Mode: \(controller.activeMode.name)")
                .analysisGated(state)   // modes do nothing while post-transcription analysis is off
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                caption("Microphone")
                Menu {
                    Button {
                        state.settings.inputDeviceUID = nil
                    } label: {
                        Label("System Default", systemImage: state.settings.inputDeviceUID == nil ? "checkmark" : "")
                    }
                    Divider()
                    ForEach(inputDevices) { device in
                        Button {
                            state.settings.inputDeviceUID = device.uid
                        } label: {
                            Label(device.name, systemImage: state.settings.inputDeviceUID == device.uid ? "checkmark" : "mic")
                        }
                    }
                } label: {
                    selectorBox(currentInputName)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Which microphone Habla listens to")
                .accessibilityLabel("Microphone: \(currentInputName)")
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear { inputDevices = AudioInputDevices.all() }
    }

    private func caption(_ text: String) -> some View {
        Text(text.uppercased())
            .font(NothingFont.mono(10, weight: .medium))
            .tracking(1.2)
            .foregroundStyle(NothingColor.soft)
    }

    /// A filled selector box: the value as plain text, a chevron at the right.
    private func selectorBox(_ value: String) -> some View {
        HStack(spacing: 6) {
            Text(value)
                .font(NothingFont.ui(13, weight: .medium))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(NothingColor.soft)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .frame(maxWidth: .infinity)
        .innerWell(radius: 8)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var currentInputName: String {
        guard let uid = state.settings.inputDeviceUID else { return String(localized: "System Default") }
        return inputDevices.first { $0.uid == uid }?.name
            ?? AudioInputDevices.device(forUID: uid)?.name
            ?? String(localized: "System Default")
    }

    // MARK: Quick actions (three square buttons, inline)

    private var quickActions: some View {
        HStack(spacing: 10) {
            insertLastButton
            regenerateButton
            squareButton(String(localized: "Transcribe file"), "square.and.arrow.up") {
                NotificationCenter.default.post(name: .yapTranscribeFile, object: nil)
            }
        }
    }

    /// Types the most recent dictation into the app you were last using, straight from the menu
    /// bar. Grays out until there is something in History to insert.
    private var insertLastButton: some View {
        let last = state.history.records.first
        let busy = controller.insertLastBusy
        return squareButton(busy ? String(localized: "Inserting\u{2026}") : String(localized: "Insert last"), "arrow.down.to.line") {
            guard !busy, let text = last?.finalText else { return }
            AppDelegate.shared?.insertIntoLastApp(text)
        }
        .overlay(alignment: .topTrailing) {
            if busy { ProgressView().controlSize(.small).padding(6) }
        }
        .disabled(last == nil || busy)
        .opacity(last == nil ? 0.35 : 1)
        .help(last == nil ? "Nothing to insert yet - dictate something first"
                          : "Type your last dictation into the app you were just using")
    }

    /// Regenerates the most recent dictation in place. Detailed options live in the row's
    /// Details in the main window; this button stays a one-tap redo.
    private var regenerateButton: some View {
        let busy = !controller.regeneratingIDs.isEmpty
        let hasLast = !state.history.records.isEmpty
        return squareButton(String(localized: "Regenerate"), "arrow.clockwise") {
            guard hasLast, !busy else { return }
            AppDelegate.shared?.closeMenuPopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                controller.regenerateLast()
            }
        }
        .disabled(!hasLast || busy)
        .opacity(!hasLast ? 0.35 : 1)
        .help(hasLast ? "Regenerate your last dictation with AI"
                      : "Dictate something first")
    }

    private func squareButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(NothingColor.ink)
                Text(title)
                    .font(NothingFont.ui(12))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .innerWell(radius: 10)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            caption("Recent")
                .padding(.bottom, 2)
            if state.history.records.isEmpty {
                Text("No dictations yet. Press \(state.settings.hotkey.displayString) and start talking.")
                    .font(NothingFont.ui(12.5))
                    .foregroundStyle(NothingColor.soft)
                    .padding(.top, 6)
            } else {
                ForEach(Array(state.history.records.prefix(3))) { record in
                    hairline
                    recentRow(record)
                }
            }
        }
    }

    private var hairline: some View {
        Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
    }

    private func recentRow(_ record: DictationRecord) -> some View {
        let words = record.finalText.split(whereSeparator: { $0.isWhitespace }).count
        let parts = Calendar.current.dateComponents([.hour, .minute], from: record.date)
        let stamp = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.finalText)
                    .font(NothingFont.ui(13))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(stamp) · \(record.modeName) · \(words) words")
                    .font(NothingFont.mono(11))
                    .foregroundStyle(NothingColor.soft)
                    .lineLimit(1)
            }
            Button {
                TextInserter.setClipboard(record.finalText)
            } label: {
                Text(String(localized: "Copy"))
                    .font(NothingFont.ui(12, weight: .medium))
                    .foregroundStyle(NothingColor.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .innerWell(radius: 6)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Copy"))
            .accessibilityLabel(String(localized: "Copy dictation"))
        }
        .padding(.vertical, 9)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 12) {
            hairline
            HStack(spacing: 18) {
                footerButton(String(localized: "Open window")) { openMainWindow(destination: .yapShowHome) }
                footerButton(String(localized: "Settings")) { openMainWindow(destination: .yapShowSettings) }
                Spacer()
                footerButton(String(localized: "Quit Habla")) { NSApplication.shared.terminate(nil) }
            }
        }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(NothingFont.ui(13))
                .foregroundStyle(NothingColor.ink)
        }
        .buttonStyle(.plain)
        .help(title)
    }

    // MARK: Helpers

    /// The menu bar is a separate scene, so opening the app means bringing the main window
    /// forward and asking ContentView to switch to the right destination.
    private func openMainWindow(destination: Notification.Name) {
        NSApp.activate(ignoringOtherApps: true)
        let existing = NSApp.windows.filter { $0.canBecomeMain }
        if existing.isEmpty {
            // The window was CLOSED and SwiftUI destroyed it - makeKeyAndOrderFront has nothing
            // to raise (this was "the menu bar buttons don't reopen the app"). A reopen event -
            // the same thing clicking the Dock icon sends - makes SwiftUI recreate the window.
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                               configuration: NSWorkspace.OpenConfiguration())
            // Give the new window a beat to exist before ContentView is asked to navigate.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                NotificationCenter.default.post(name: destination, object: nil)
            }
            return
        }
        for window in existing { window.makeKeyAndOrderFront(nil) }
        NotificationCenter.default.post(name: destination, object: nil)
    }
}

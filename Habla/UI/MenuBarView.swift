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
            DictateStrip(controller: controller, modeName: controller.activeMode.name, isHold: state.settings.dictationIsHold)
            selectors
            quickActions
            recentSection
            footer
        }
        .padding(14)
        .frame(width: 340)
        .focusEffectDisabled()   // nothing pre-selected when the popover opens
        .textSelection(.enabled)
        .yapWindowBackground()
        // Same theme accent as the main window: on switches read yellow.
        .tint(NothingColor.accent)
    }

    // MARK: Header (glyph, state, context, elapsed)

    private var header: some View {
        let live = LiveState(controller)
        let context = contextText
        let ownLine = Self.headerContextOnOwnLine(live: live, contextText: context)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                StaticMark(size: 20, tint: NothingColor.ink)
                    .accessibilityHidden(true)
                PulsingDot(color: live.dotColor, pulses: live.pulses)
                Text(live.word)
                    .font(NothingFont.ui(13, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(1)
                if !ownLine {
                    Text(context)
                        .font(NothingFont.ui(12.5))
                        .foregroundStyle(NothingColor.soft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(context)
                }
                Spacer(minLength: 8)
                if controller.isRecording {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text(ShellStatusBar.clock(controller.recordingElapsed))
                            .font(NothingFont.dot(15))
                            .foregroundStyle(live.clockColor)
                    }
                }
            }
            if ownLine {
                // A long status gets the full width and wraps (QA17 L4).
                // The inline slot beside the word cut mid-sentence.
                Text(context)
                    .font(NothingFont.ui(12.5))
                    .foregroundStyle(NothingColor.soft)
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(context)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
    }

    /// Whether the header context drops to its own full-width line.
    /// An error always drops, so its message reads in full.
    /// A non-error drops past 40 chars. Short lines stay inline,
    /// so the default header layout does not change.
    static func headerContextOnOwnLine(live: LiveState, contextText: String) -> Bool {
        if case .error = live { return true }
        return contextText.count > 40
    }

    private var contextText: String {
        let mode = controller.activeMode.name
        let live = LiveState(controller)
        switch live {
        case .error(let message): return message
        case .starting: return "\(mode) · starting\u{2026}"
        case .idle:
            // A benign info flash shows here for a beat (QA18 L2).
            if let detail = controller.statusDetail { return detail }
            return "\(mode) · this Mac only"
        case .listening: return "\(mode) · speak now"
        case .paused: return "\(mode) · paused"
        case .busy:
            if let detail = controller.statusDetail { return detail }
            // Transcription reads as clean-up in this line; the header carries the stage word.
            return controller.phase == .transcribing ? String(localized: "Cleaning up…") : "\(live.word)…"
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
        // An empty last record stays tappable: the tap flashes
        // "Nothing to insert" instead of doing nothing silently
        // (QA17 L1). Only a missing record disables the button.
        let hasInsertable = last.map { DictationController.hasInsertableText($0.finalText) } ?? false
        return squareButton(busy ? String(localized: "Inserting\u{2026}") : String(localized: "Insert last"), "arrow.down.to.line") {
            guard !busy, let text = last?.finalText else { return }
            AppDelegate.shared?.insertIntoLastApp(text, recordID: last?.id)
        }
        .overlay(alignment: .topTrailing) {
            if busy { ProgressView().controlSize(.small).padding(6) }
        }
        .disabled(last == nil || busy)
        .opacity(last == nil ? 0.35 : 1)
        .help(last == nil ? "Nothing to insert yet - dictate something first"
                          : (hasInsertable ? "Type your last dictation into the app you were just using"
                                           : "Nothing to insert"))
    }

    /// Regenerates the most recent dictation in place. Detailed options live in the row's
    /// Details in the main window; this button stays a one-tap redo.
    private var regenerateButton: some View {
        let busy = !controller.regeneratingIDs.isEmpty
        let last = state.history.records.first
        let hasLast = last != nil
        // An empty last record stays tappable: the tap flashes
        // "Nothing to regenerate" instead of doing nothing silently
        // (QA18 M1, as with Insert last in QA17). Only a missing
        // record disables the button.
        let hasRegeneratable = last.map { DictationController.hasRegeneratableText($0.rawText) } ?? false
        return squareButton(String(localized: "Regenerate"), "arrow.clockwise") {
            guard hasLast, !busy else { return }
            // A guard-blocked tap keeps the popover open. The info
            // flash shows in the header (QA19 L1). A tap with text
            // dismisses the popover and proceeds, as before.
            if !Self.regenerateDismissesPopover(hasLast: hasLast,
                                                hasRegeneratableText: hasRegeneratable,
                                                busy: busy) {
                controller.flashInfoStatus(String(localized: "Nothing to regenerate"))
                return
            }
            AppDelegate.shared?.closeMenuPopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                controller.regenerateLast()
            }
        }
        .disabled(!hasLast || busy)
        .opacity(!hasLast ? 0.35 : 1)
        .help(hasLast ? (hasRegeneratable ? "Regenerate your last dictation with AI"
                                          : "Nothing to regenerate")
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

    /// Ellipsize at a word boundary, never mid-word ("...start ta..."). Text
    /// up to the limit is unchanged; longer text backs off to the last space
    /// inside the limit and ends with a single ellipsis. A single word longer
    /// than the limit hard-cuts (stem + ellipsis).
    static func previewText(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0, text.count > maxCharacters else { return text }
        var stem = String(text.prefix(maxCharacters))
        let next = text.dropFirst(stem.count).first
        if let next, next != " ", !stem.hasSuffix(" ") {
            if let lastSpace = stem.lastIndex(of: " ") {
                stem = String(stem[..<lastSpace])
            }
        }
        while stem.hasSuffix(" ") { stem.removeLast() }
        return stem + "\u{2026}"
    }

    /// Whether a Regenerate tap closes the popover. A tap with
    /// regeneratable text closes it and proceeds. A guard-blocked
    /// tap stays open, so the info flash shows in the header
    /// (QA19 L1). A busy tap or a tap with no last record closes
    /// nothing.
    static func regenerateDismissesPopover(hasLast: Bool, hasRegeneratableText: Bool, busy: Bool) -> Bool {
        hasLast && hasRegeneratableText && !busy
    }

    /// Whether a Recent row marks its record as cancelled.
    /// History badges the same outcome (QA4 M1). The rule
    /// stays in one place with the row badge.
    static func showsCancelledMarker(outcome: String?) -> Bool {
        DictationRow.showsCancelledBadge(outcome: outcome)
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            caption("Recent")
                .padding(.bottom, 2)
            if state.history.records.isEmpty {
                Text(Self.previewText("No dictations yet. Press \(state.settings.hotkey.displayString) and start talking.", maxCharacters: 52))
                    .font(NothingFont.ui(12.5))
                    .foregroundStyle(NothingColor.soft)
                    .lineLimit(1)
                    .truncationMode(.tail)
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
        FlatHairline()
    }

    private func recentRow(_ record: DictationRecord) -> some View {
        let words = record.finalText.split(whereSeparator: { $0.isWhitespace }).count
        let parts = Calendar.current.dateComponents([.hour, .minute], from: record.date)
        let stamp = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.previewText(record.finalText, maxCharacters: 70))
                    .font(NothingFont.ui(13))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text("\(stamp) · \(record.modeName) · \(ShellStatusBar.wordsText(words))")
                        .font(NothingFont.mono(11))
                        .foregroundStyle(NothingColor.soft)
                        .lineLimit(1)
                    // Match History: a cancelled record must not
                    // read as delivered (QA14 L2).
                    if Self.showsCancelledMarker(outcome: record.outcome) {
                        Text(String(localized: "Cancelled"))
                            .font(NothingFont.mono(11))
                            .foregroundStyle(NothingColor.alert)
                            .padding(.horizontal, 8).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(NothingColor.alert, lineWidth: 1))
                            .lineLimit(1)
                    }
                }
            }
            Button {
                // Empty text copies nothing (QA17 M1). The popover has
                // no row notice; the header status flash says so.
                guard DictationController.hasCopyableText(record.finalText) else {
                    controller.flashInfoStatus(String(localized: "Nothing to copy"))
                    return
                }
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
            HStack(spacing: 4) {
                footerButton(String(localized: "Open"), icon: "arrow.up.forward.app", iconTrailing: true) { openMainWindow(destination: .yapShowHome) }
                Spacer()
                HStack(spacing: 12) {
                    footerButton(String(localized: "Settings"), icon: "gearshape") { openMainWindow(destination: .yapShowSettings) }
                    footerButton(String(localized: "Quit Habla"), icon: "power") { NSApplication.shared.terminate(nil) }
                }
            }
        }
    }

    private func footerButton(_ title: String, icon: String, iconTrailing: Bool = false, action: @escaping () -> Void) -> some View {
        FooterLink(title: title, icon: icon, iconTrailing: iconTrailing, action: action)
    }

    // MARK: Helpers

    /// The menu bar is a separate scene, so opening the app means bringing the main window
    /// forward and asking ContentView to switch to the right destination. The delegate
    /// owns the closed-window case (recreate, then navigate); see `showMainWindow`.
    private func openMainWindow(destination: Notification.Name) {
        AppDelegate.shared?.showMainWindow(destination: destination)
    }
}

private struct FooterLink: View {
    let title: String
    let icon: String
    var iconTrailing: Bool = false
    let action: () -> Void
    @State private var hovering = false

    private var symbol: some View {
        Image(systemName: icon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(NothingColor.ink)
    }

    private var label: some View {
        Text(title)
            .font(NothingFont.ui(13))
            .foregroundStyle(NothingColor.ink)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if iconTrailing {
                    label
                    symbol
                } else {
                    symbol
                    label
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? NothingColor.cardHover : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            if inside {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            if hovering {
                hovering = false
                NSCursor.pop()
            }
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

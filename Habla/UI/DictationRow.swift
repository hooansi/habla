import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One dictation, as a flat card. The text and meta are the copy target;
/// clicks inside Details never copy. Hover or keyboard focus adds Copy
/// and Insert. Details hide the raw transcript and the deep actions until
/// wanted: Edit, Regenerate, playback where audio was kept, Copy cleaned.
/// Home shows the newest rows.
/// Where a row sits. Home rows stay lean (today only, no delete). History
/// rows carry the full meta, export, delete, and the expand hook.
enum RowContext {
    case home
    case history(onDelete: () -> Void, expanded: Bool)
}

struct DictationRow: View {
    var record: DictationRecord
    var context: RowContext = .home

    private var onDelete: (() -> Void)? {
        if case .history(let delete, _) = context { return delete }
        return nil
    }
    private var showsExport: Bool {
        if case .history = context { return true }
        return false
    }
    private var showsFullMeta: Bool {
        if case .history = context { return true }
        return false
    }
    private var autoExpand: Bool {
        if case .history(_, let expanded) = context { return expanded }
        return false
    }
    @Environment(AppState.self) private var state
    @State private var hovering = false
    @FocusState private var focused: Bool
    @State private var showDetails = false
    @State private var copied = false
    @State private var insertNotice = false
    @State private var editing = false
    @State private var draft = ""

    private var isPlaying: Bool { HistoryAudioPlayer.shared.playingID == record.id }
    private var isRegenerating: Bool { state.controller.regeneratingIDs.contains(record.id) }
    private var justUpdated: Bool { state.controller.lastRegeneratedID == record.id }
    private var canRegenerate: Bool { state.controller.regenerationMode(for: record) != nil }
    private var words: Int { record.finalText.split(whereSeparator: \.isWhitespace).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            copyTarget
            detailsButton
            if showDetails { details }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card)
            .fill(hovering || focused ? NothingColor.cardHover : NothingColor.card))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card)
            .strokeBorder(justUpdated ? NothingColor.ready
                        : (hovering || focused ? NothingColor.line : NothingColor.lineSoft), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.card))
        .focusable()
        .focused($focused)
        // Debug screenshot hook (yap.debug.historyexpand): open the first row.
        // Inline publisher, not a stored one: stored publishers on a view
        // struct do not deliver in practice (the goto hook works inline).
        .onReceive(NotificationCenter.default.publisher(for: .init("yapDebugHistoryExpand"))) { _ in
            if record.id == state.history.records.first?.id { showDetails = true }
        }
        // The History page sets this from its own page-level hook (a lazy
        // List row may not exist yet when the note fires, or may already
        // have appeared - cover both orderings).
        .onAppear { if autoExpand { showDetails = true } }
        .onChange(of: autoExpand) { _, expand in
            if expand { showDetails = true }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.18), value: showDetails)
        .animation(.easeInOut(duration: 0.3), value: justUpdated)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Copy dictation: \(String(record.finalText.prefix(60)))")
        .accessibilityHint(String(localized: "Tap to copy"))
        .accessibilityAction(named: String(localized: "Copy")) { copy() }
        .accessibilityAction(named: String(localized: "Insert")) {
            insert()
        }
    }

    // The copy target: text, meta, playback progress. Details sit
    // outside it, so clicks on stage text or the editor never copy.
    // The text selects on drag/double-click; taps elsewhere copy all.
    private var copyTarget: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.finalText)
                .font(NothingFont.ui(13.5))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            metaLine
            if isPlaying { progressLine }
        }
        .contentShape(Rectangle())
        .onTapGesture { copy() }
    }

    /// History spans days, so its meta carries the date; Home is today.
    private var dateText: String {
        if showsFullMeta {
            return record.date.formatted(.dateTime.month().day().hour().minute())
        }
        return record.date.formatted(.dateTime.hour().minute())
    }

    private var metaLine: some View {
        HStack(spacing: 8) {
            Text(dateText)
            // Mode names are user text: cap the pill so a long one truncates
            // instead of pushing the words, clock, and Copy/Insert out.
            Text(record.modeName)
                .lineLimit(1)
                .frame(maxWidth: 160)
                .padding(.horizontal, 8).padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(NothingColor.line, lineWidth: 1))
            Text(String(localized: "\(words) words"))
            Text(ShellStatusBar.clock(record.durationSeconds))
            if showsFullMeta && record.usedAI { Text(String(localized: "AI")) }
            // Recovery records carry a sentence as their app name. Do not show it as a target.
            if record.ending == .recovered {
                Text(String(localized: "Recovered")).lineLimit(1)
            } else if let app = record.appName, !app.isEmpty {
                Text("→ \(app)").lineLimit(1)
            }
            Spacer(minLength: 8)
            if insertNotice {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 10, weight: .semibold))
                    Text(String(localized: "Copied — needs Accessibility to paste"))
                }
                .font(NothingFont.ui(11.5, weight: .medium))
                .foregroundStyle(NothingColor.alert)
            } else if copied {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    Text(String(localized: "Copied"))
                }
                .font(NothingFont.ui(11.5, weight: .medium))
                .foregroundStyle(NothingColor.ready)
            } else {
                // Always present (Home rows included) so hover never changes
                // row height; visibility only fades them in place. History
                // rows keep them shown (showsFullMeta).
                let buttonsVisible = showsFullMeta || hovering || focused
                HStack(spacing: 8) {
                    Button(String(localized: "Copy")) { copy() }
                        .buttonStyle(FlatSmallButtonStyle())
                        .help(String(localized: "Copy to the clipboard"))
                    Button(String(localized: "Insert")) { insert() }
                        .buttonStyle(FlatSmallButtonStyle())
                        .help(String(localized: "Insert into the previous app"))
                }
                .opacity(buttonsVisible ? 1 : 0)
                .disabled(!buttonsVisible)
                .allowsHitTesting(buttonsVisible)
                .accessibilityHidden(!buttonsVisible)
            }
        }
        .frame(height: 26)
        .font(NothingFont.mono(10.5))
        .foregroundStyle(NothingColor.soft)
    }

    private var progressLine: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(NothingColor.lineSoft)
                Capsule().fill(NothingColor.soft)
                    .frame(width: max(3, geo.size.width * HistoryAudioPlayer.shared.progress))
            }
        }
        .frame(height: 3)
    }

    private var detailsButton: some View {
        Button {
            showDetails.toggle()
            if !showDetails { editing = false }
        } label: {
            HStack(spacing: 4) {
                Text(String(localized: "Details"))
                Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(NothingFont.ui(11.5, weight: .medium))
            .foregroundStyle(NothingColor.soft)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showDetails ? String(localized: "Hide details") : String(localized: "Show details"))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlatHairline()
            // Raw first, then the buttons - as in the mock.
            stageField(String(localized: "Raw transcript"), "“\(record.rawText)”")
            if record.finalText != record.rawText {
                stageField(record.usedAI ? String(localized: "Cleaned transcript")
                                         : String(localized: "Processed transcript"),
                           record.finalText)
            }
            if let delivered = record.deliveredText,
               delivered.trimmingCharacters(in: .whitespaces) != record.finalText.trimmingCharacters(in: .whitespaces) {
                stageField(String(localized: "Delivered text"), delivered)
            }
            if !record.hasAudio { noAudioNote }
            if record.hasAudio { transport }
            actions
            if editing { editor }
            Text(factLine)
                .font(NothingFont.mono(10))
                .foregroundStyle(NothingColor.soft)
                .fixedSize(horizontal: false, vertical: true)
            if !extraFacts.isEmpty {
                Text(extraFacts)
                    .font(NothingFont.mono(10))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.opacity)
    }

    /// The default case: most rows keep text only. Point at the switch.
    private var noAudioNote: some View {
        Button {
            NotificationCenter.default.post(name: .yapShowSettings,
                                            object: SettingsView.SettingsTab.advanced)
        } label: {
            Text(String(localized: "◌ Audio not saved, text only. Turn on audio saving in Settings › Advanced."))
                .font(NothingFont.ui(12))
                .foregroundStyle(NothingColor.soft)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .help(String(localized: "Open audio saving in Settings"))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(String(localized: "Edit")) {
                // Opening seeds the draft; closing keeps typed changes until Save.
                if editing { editing = false } else { draft = record.finalText; editing = true }
            }
            .buttonStyle(FlatSmallButtonStyle())
            if isRegenerating {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "Regenerating…"))
                        .font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                }
            } else if canRegenerate {
                Button(String(localized: "Regenerate")) { state.controller.regenerate(record) }
                    .buttonStyle(FlatSmallButtonStyle())
                    .help(String(localized: "Regenerate with AI"))
            }
            Button(String(localized: "Copy cleaned")) { copy() }
                .buttonStyle(FlatSmallButtonStyle())
                .help(String(localized: "Copy the cleaned text"))
            if showsExport {
                Button(String(localized: "Insert")) { insert() }
                    .buttonStyle(FlatSmallButtonStyle())
                    .help(String(localized: "Insert into the previous app"))
            }
            exportMenu
            Spacer()
            if let onDelete {
                Button(String(localized: "Delete"), action: onDelete)
                    .buttonStyle(FlatSmallButtonStyle(destructive: true))
                    .help(String(localized: "Delete this dictation"))
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft)
                .accessibilityLabel(String(localized: "Edited dictation"))
                .font(NothingFont.ui(13))
                .frame(height: 72)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
            HStack(spacing: 8) {
                Button(String(localized: "Save")) {
                    var edited = record
                    edited.finalText = draft
                    state.history.update(edited)
                    editing = false
                }
                .buttonStyle(FlatSmallButtonStyle())
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(String(localized: "Cancel")) { editing = false }
                    .buttonStyle(FlatSmallButtonStyle())
                Spacer()
            }
        }
    }

    private func stageField(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(NothingFont.mono(9.5, weight: .medium)).tracking(1)
                .foregroundStyle(NothingColor.soft)
            Text(value)
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The stored identifier reads en_US (or longer). Show at most
    /// language-region: en-US. Script and variant drop away.
    private var languageText: String {
        let locale = Locale(identifier: record.localeIdentifier)
        guard let code = locale.language.languageCode?.identifier, code != "und" else {
            return record.localeIdentifier
        }
        if let region = locale.region?.identifier {
            return "\(code)-\(region)"
        }
        return code
    }

    private var factLine: String {
        var parts = [record.date.formatted(.dateTime.month().day().hour().minute())]
        if let outcome = record.outcome {
            parts.append(String(localized: "Delivery: \(outcome)"))
        }
        if let secs = record.processSeconds {
            parts.append(String(localized: "Stop to text: \(String(format: "%.1fs", secs))"))
        }
        parts.append(String(localized: "Language: \(languageText)"))
        return parts.joined(separator: " · ")
    }

    /// The built-in player, in Details: play/pause, scrub, elapsed/total,
    /// then Reveal and Share for the recording file.
    private var transport: some View {
        let player = HistoryAudioPlayer.shared
        let current = player.playingID == record.id
        return HStack(spacing: 8) {
            Button { player.skip(record, by: -5) } label: {
                Image(systemName: "gobackward.5")
            }
            .buttonStyle(.plain).foregroundStyle(NothingColor.soft)
            .disabled(!current)
            .help(String(localized: "Back 5 seconds"))
            .accessibilityLabel(String(localized: "Back 5 seconds"))
            Button { player.playPause(record) } label: {
                Image(systemName: current && !player.isPaused ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(NothingColor.ink)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(current && !player.isPaused ? String(localized: "Pause") : String(localized: "Play"))
            Text(current ? ShellStatusBar.clock(player.currentTime) : "0:00")
                .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.soft).monospacedDigit()
            Slider(value: Binding(
                get: { current ? player.progress : 0 },
                set: { player.seek(record, toFraction: $0) }
            ))
            .accessibilityLabel(String(localized: "Playback position"))
            Text(ShellStatusBar.clock(current ? player.duration : record.durationSeconds))
                .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.soft).monospacedDigit()
            Button { player.skip(record, by: 5) } label: {
                Image(systemName: "goforward.5")
            }
            .buttonStyle(.plain).foregroundStyle(NothingColor.soft)
            .disabled(!current)
            .help(String(localized: "Forward 5 seconds"))
            .accessibilityLabel(String(localized: "Forward 5 seconds"))
            if let name = record.audioFileName {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AudioStore.url(for: name)])
                } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain).foregroundStyle(NothingColor.soft)
                    .help(String(localized: "Show the recording in Finder"))
                    .accessibilityLabel(String(localized: "Show the recording in Finder"))
                ShareLink(item: AudioStore.url(for: name)) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.plain).foregroundStyle(NothingColor.soft)
                .help(String(localized: "Share the recording"))
                .accessibilityLabel(String(localized: "Share the recording"))
            }
        }
    }

    /// History rows only: export the text, the audio, or copy the raw transcript.
    @ViewBuilder
    private var exportMenu: some View {
        if showsExport {
            Menu {
                Button(String(localized: "Export Text…")) { exportText() }
                Button(String(localized: "Export Audio…")) { exportAudio() }
                    .disabled(!record.hasAudio)
                Divider()
                Button(String(localized: "Copy Raw Transcript")) {
                    TextInserter.setClipboard(record.rawText)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(String(localized: "Export"))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                    .font(NothingFont.ui(12, weight: .medium))
                    .foregroundStyle(NothingColor.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
                    .overlay(RoundedRectangle(cornerRadius: NothingRadius.button)
                        .strokeBorder(NothingColor.line, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(String(localized: "Export this dictation"))
            .accessibilityLabel(String(localized: "Export this dictation"))
        }
    }

    private static let exportNameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter
    }()

    private func exportText() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Dictation \(Self.exportNameFormatter.string(from: record.date)).txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        try? record.finalText.data(using: .utf8)?.write(to: url)
    }

    private func exportAudio() {
        guard let name = record.audioFileName else { return }
        let source = AudioStore.url(for: name)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Dictation \(Self.exportNameFormatter.string(from: record.date)).caf"
        panel.allowedContentTypes = [UTType(filenameExtension: "caf") ?? .audio]
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.copyItem(at: source, to: url)
    }

    /// The deeper forensics, only when the record carries them: Auto verdict,
    /// cleanup engine, and the per-stage latency split.
    private var extraFacts: String {
        var parts: [String] = []
        if let verdict = record.autoVerdict {
            parts.append(String(localized: "Auto: \(verdict)"))
        }
        if let model = record.cleanupModel { parts.append(model) }
        var stages: [String] = []
        if let whisper = record.whisperSeconds {
            stages.append(String(localized: "Transcription \(String(format: "%.1fs", whisper))"))
        }
        if let cleanup = record.cleanupSeconds {
            stages.append(String(localized: "AI cleanup \(String(format: "%.1fs", cleanup))"))
        }
        if let delivery = record.deliverySeconds {
            stages.append(String(localized: "Delivery \(String(format: "%.1fs", delivery))"))
        }
        if !stages.isEmpty { parts.append(stages.joined(separator: " · ")) }
        if showsFullMeta {
            parts.append(record.hasAudio ? String(localized: "Audio saved with this entry")
                                         : String(localized: "Audio not kept"))
        }
        return parts.joined(separator: " · ")
    }

    private func copy() {
        TextInserter.setClipboard(record.finalText)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            copied = false
        }
    }

    /// What Insert does first. Without Accessibility trust macOS drops
    /// the synthetic paste, so the text goes to the clipboard instead.
    enum InsertPlan: Equatable {
        case paste
        case copyNeedsAccessibility
    }

    static func insertPlan(accessibilityTrusted: Bool, method: InsertionMethod) -> InsertPlan {
        (method != .clipboardOnly && !accessibilityTrusted) ? .copyNeedsAccessibility : .paste
    }

    private func insert() {
        state.permissions.refresh()
        switch Self.insertPlan(accessibilityTrusted: state.permissions.accessibilityGranted,
                               method: state.settings.insertionMethod) {
        case .copyNeedsAccessibility:
            // Do not hide the window for a paste that cannot land. Put
            // the text on the clipboard and say why, in the row.
            TextInserter.setClipboard(record.finalText)
            insertNotice = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                insertNotice = false
            }
        case .paste:
            Self.insert(record, settings: state.settings,
                        flash: { state.controller.flashStatus($0) },
                        announce: { state.controller.announceStatus($0) })
        }
    }

    /// Insert into the app in front before Habla. Same path as the History row.
    static func insert(_ record: DictationRecord, settings: AppSettings,
                       flash: @escaping (String) -> Void = { _ in },
                       announce: @escaping (String) -> Void = { _ in }) {
        let text = record.finalText
        let method = settings.insertionMethod
        let restore = settings.restoreClipboard
        NSApp.hide(nil)
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Bundle.main.bundleIdentifier { break }
            }
            let outcome = await TextInserter.deliver(text, target: .insertAtCursor, method: method, restoreClipboard: restore)
            switch outcome {
            case .inserted:
                break
            case .copiedNoPasteTarget:
                flash(String(localized: "Couldn't paste there. Copied to clipboard."))
            case .copied:
                announce(String(localized: "Copied to clipboard"))
            }
        }
    }
}

/// The small flat outline button used across the redesigned pages.
struct FlatSmallButtonStyle: ButtonStyle {
    /// Destructive actions stay flat but read in red.
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(NothingFont.ui(12, weight: .medium))
            .foregroundStyle(destructive ? Color.red : NothingColor.ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button)
                .fill(configuration.isPressed ? NothingColor.cardHover : NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
    }
}

import SwiftUI

/// One dictation, as a flat card. The whole row is the copy target.
/// Hover adds Insert. Details hide the deep actions until wanted:
/// Edit, Regenerate, the raw transcript, and playback where audio was kept.
/// Home shows the newest rows. History reuses the same row.
struct DictationRow: View {
    var record: DictationRecord
    @Environment(AppState.self) private var state
    @State private var hovering = false
    @State private var showDetails = false
    @State private var copied = false
    @State private var editing = false
    @State private var draft = ""

    private var isPlaying: Bool { HistoryAudioPlayer.shared.playingID == record.id }
    private var isRegenerating: Bool { state.controller.regeneratingIDs.contains(record.id) }
    private var justUpdated: Bool { state.controller.lastRegeneratedID == record.id }
    private var canRegenerate: Bool { state.controller.regenerationMode(for: record) != nil }
    private var words: Int { record.finalText.split(whereSeparator: \.isWhitespace).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.finalText)
                .font(NothingFont.ui(13.5))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            metaLine
            if isPlaying { progressLine }
            detailsButton
            if showDetails { details }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.card))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card)
            .strokeBorder(justUpdated ? NothingColor.ready : NothingColor.lineSoft, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.card))
        .onTapGesture { copy() }
        // Debug screenshot hook (yap.debug.historyexpand): open the first row.
        .onReceive(NotificationCenter.default.publisher(for: .init("yapDebugHistoryExpand"))) { _ in
            if record.id == state.history.records.first?.id { showDetails = true }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: showDetails)
        .animation(.easeInOut(duration: 0.3), value: justUpdated)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(record.finalText)
        .accessibilityHint(String(localized: "Tap to copy"))
    }

    private var metaLine: some View {
        HStack(spacing: 8) {
            Text(record.date.formatted(.dateTime.hour().minute()))
            Text(record.modeName)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(NothingColor.line, lineWidth: 1))
            Text(String(localized: "\(words) words"))
            Text(ShellStatusBar.clock(record.durationSeconds))
            // Recovery records carry a sentence as their app name. Do not show it as a target.
            if record.outcome == "recovered" {
                Text(String(localized: "Recovered")).lineLimit(1)
            } else if let app = record.appName, !app.isEmpty {
                Text("→ \(app)").lineLimit(1)
            }
            Spacer(minLength: 8)
            if copied {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    Text(String(localized: "Copied"))
                }
                .font(NothingFont.ui(11.5, weight: .medium))
                .foregroundStyle(NothingColor.ready)
            } else if hovering {
                Button(String(localized: "Insert")) { Self.insert(record, settings: state.settings) }
                    .buttonStyle(FlatSmallButtonStyle())
                    .help(String(localized: "Insert into the previous app"))
            }
        }
        .font(NothingFont.mono(10.5))
        .foregroundStyle(NothingColor.faint)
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
            Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
            actions
            if editing { editor }
            stageField(String(localized: "Raw transcript"), record.rawText)
            if record.finalText != record.rawText {
                stageField(record.usedAI ? String(localized: "Cleaned transcript")
                                         : String(localized: "Processed transcript"),
                           record.finalText)
            }
            if let delivered = record.deliveredText,
               delivered.trimmingCharacters(in: .whitespaces) != record.finalText.trimmingCharacters(in: .whitespaces) {
                stageField(String(localized: "Delivered text"), delivered)
            }
            Text(factLine)
                .font(NothingFont.mono(10))
                .foregroundStyle(NothingColor.faint)
        }
        .transition(.opacity)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if record.hasAudio {
                Button {
                    HistoryAudioPlayer.shared.toggle(record)
                } label: {
                    Label(isPlaying ? String(localized: "Stop") : String(localized: "Play"),
                          systemImage: isPlaying ? "stop.fill" : "play.fill")
                }
                .buttonStyle(FlatSmallButtonStyle())
            }
            Button(String(localized: "Edit")) {
                draft = record.finalText
                editing.toggle()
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
            Spacer()
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft)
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
                .foregroundStyle(NothingColor.faint)
            Text(value)
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var factLine: String {
        var parts = [record.date.formatted(.dateTime.month().day().hour().minute())]
        if let outcome = record.outcome { parts.append(outcome) }
        if let secs = record.processSeconds {
            parts.append(String(localized: "stop to text \(String(format: "%.1fs", secs))"))
        }
        parts.append(record.localeIdentifier)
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

    /// Insert into the app in front before Habla. Same path as the History row.
    static func insert(_ record: DictationRecord, settings: AppSettings) {
        let text = record.finalText
        let method = settings.insertionMethod
        let restore = settings.restoreClipboard
        NSApp.hide(nil)
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Bundle.main.bundleIdentifier { break }
            }
            await TextInserter.deliver(text, target: .insertAtCursor, method: method, restoreClipboard: restore)
        }
    }
}

/// The small flat outline button used across the redesigned pages.
struct FlatSmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(NothingFont.ui(12, weight: .medium))
            .foregroundStyle(NothingColor.ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button)
                .fill(configuration.isPressed ? NothingColor.cardHover : NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
    }
}

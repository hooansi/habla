import SwiftUI
import AppKit

/// Home: Dictate, Today tiles, Recent 8. Start, proof it works, reuse.
/// One scroll: banners, the dictate card, tiles, then rows.
/// Settings cards that used to live here now live on their own pages.
struct HomeView: View {
    @Environment(AppState.self) private var state
    /// Shared with the shell bars. See ShellStatusBar.modeName.
    var modeName: String
    @AppStorage("homeRecoveredNoticeSeenID") private var recoveredSeenID = ""
    /// The delivered banner hides for this record once Undo runs. The fresh
    /// window hides it on its own a breath later.
    @State private var bannerDismissedID = ""
    /// The record that waits for delete confirmation, with its text in the dialog.
    @State private var recordToDelete: DictationRecord?
    /// The record deleted most recently, held for Undo.
    @State private var pendingDelete: DictationRecord?
    @State private var deleteTask: Task<Void, Never>?

    private var controller: DictationController { state.controller }
    private var needsSetup: Bool {
        !(state.permissions.microphoneGranted && state.permissions.accessibilityGranted)
    }
    private var recoveredRecord: DictationRecord? {
        guard let first = state.history.records.first,
              first.ending == .recovered,
              recoveredSeenID != first.id.uuidString else { return nil }
        return first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if needsSetup { setupCard }
                deliveryBanner
                if let recovered = recoveredRecord { recoveredBanner(recovered) }
                if let suggestion = state.vocabulary.pendingSuggestion {
                    correctionSuggestion(suggestion)
                }
                dictateCard
                todaySection
                deleteBanner
                recentSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { state.permissions.refresh() }
        // Leaving the page settles a pending delete: the banner goes away
        // with this view, so Undo must not outlive it.
        .onDisappear { commitPending() }
        .animation(.easeOut(duration: 0.18), value: pendingDelete?.id)
        .confirmationDialog("Delete this dictation?", isPresented: Binding(
            get: { recordToDelete != nil },
            set: { if !$0 { recordToDelete = nil } }),
            titleVisibility: .visible, presenting: recordToDelete) { record in
            Button("Delete", role: .destructive) { delete(record) }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text(HistorySettingsView.deleteConfirmationMessage(preview: HistorySettingsView.previewText(for: record)))
        }
    }

    // MARK: Dictate card

    /// The dictate heading follows the session, as in the mock:
    /// listening, paused, and working each name their own state.
    private var dictateHead: String {
        if controller.isPaused { return String(localized: "Paused. Nothing lost.") }
        if controller.isRecording { return String(localized: "Habla is listening.") }
        if controller.isBusy { return String(localized: "Turning speech into text.") }
        return String(localized: "Welcome")
    }

    private var dictateSub: String {
        Self.dictateSubText(isPaused: controller.isPaused, isRecording: controller.isRecording,
                            isBusy: controller.isBusy, isHold: state.settings.dictationIsHold,
                            keyName: dictationKeyName)
    }

    /// The hero subline follows the configured trigger: under hold-to-talk the
    /// key is released to finish, never tapped again (QA3 029). Paused and
    /// busy lines do not mention the key and stay mode-independent.
    static func dictateSubText(isPaused: Bool, isRecording: Bool, isBusy: Bool,
                               isHold: Bool, keyName: String) -> String {
        if isPaused {
            return String(localized: "Your words so far are kept. Resume when you're ready, or finish and insert what you have.")
        }
        if isRecording {
            return isHold
                ? String(localized: "Keep talking. Release \(keyName) and the text lands where you left it.")
                : String(localized: "Keep talking. Tap \(keyName) again and the text lands where you left it.")
        }
        if isBusy {
            return String(localized: "On this Mac, nothing uploaded. Usually under two seconds.")
        }
        return isHold
            ? String(localized: "Hold the key to talk. Release it to insert.")
            : String(localized: "Press the key to talk, press again to insert.")
    }

    private var dictateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(dictateHead)
                        .font(NothingFont.display(27))
                        .foregroundStyle(NothingColor.ink)
                    Text(dictateSub)
                        .font(NothingFont.ui(12.5))
                        .foregroundStyle(NothingColor.soft)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(String(localized: "Mode").uppercased())
                        .font(NothingFont.mono(9, weight: .medium)).tracking(1)
                        .foregroundStyle(NothingColor.faint)
                    modeMenu
                }
            }
            DictateStrip(controller: controller, modeName: modeName, isHold: state.settings.dictationIsHold)
            liveLine
            cardFooter
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.panel))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
    }

    private var modeSelection: Binding<UUID> {
        Binding(get: { controller.activeMode.id },
                set: { id in
                    if let mode = state.modeStore.allModes.first(where: { $0.id == id })
                        ?? (id == BuiltInModes.auto.id ? BuiltInModes.auto : nil) {
                        // Mid-dictation this is a one-off override for this session;
                        // at rest it is the persistent choice. switchMode handles both.
                        controller.switchMode(mode)
                    }
                })
    }

    /// Auto always leads the menu: it is virtual, so switchableModes only
    /// contains it while Auto routing is already on.
    private var menuModes: [Mode] {
        [BuiltInModes.auto] + controller.switchableModes.filter { $0.id != BuiltInModes.auto.id }
    }

    private var modeMenu: some View {
        Menu {
            Picker(String(localized: "Mode"), selection: modeSelection) {
                ForEach(menuModes) { mode in
                    Text(mode.name).tag(mode.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                // Mode names are user text: cap the menu label so a long one
                // truncates instead of squeezing the dictate heading.
                Text(modeName)
                    .font(NothingFont.ui(12.5, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .trailing)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(NothingColor.ink)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "Mode"))
        .accessibilityValue(modeName)
    }

    @ViewBuilder private var liveLine: some View {
        if controller.isRecording, !controller.liveText.isEmpty {
            Text(controller.liveText)
                .font(NothingFont.display(15, italic: true))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        } else if controller.isBusy, !controller.isRecording {
            // The detail names the running stage; without one, still show
            // the line so plain transcribing reads as work, not rest.
            // While recording with no words yet, show nothing instead.
            Text(controller.statusDetail ?? String(localized: "Cleaning up filler words…"))
                .font(NothingFont.display(15, italic: true))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        }
    }

    private var cardFooter: some View {
        HStack(spacing: 6) {
            Text(String(localized: "Hold or tap"))
            FlatKeycap(text: dictationKeyName, size: .small)
            if state.settings.rightCommandTrigger != .off {
                Text(String(localized: "anywhere · custom key"))
                FlatKeycap(text: state.settings.hotkey.displayString, size: .small)
            } else {
                Text(String(localized: "anywhere"))
            }
            Spacer(minLength: 10)
            if let mic = micName {
                Text(String(localized: "MIC · \(mic.uppercased())"))
                    .font(NothingFont.mono(9.5)).tracking(0.5)
                    .lineLimit(1)
            }
        }
        .font(NothingFont.ui(11.5))
        .foregroundStyle(NothingColor.faint)
    }

    /// The key that starts dictation right now, so the card never lies
    /// after the trigger changes.
    private var dictationKeyName: String {
        if state.settings.rightCommandTrigger != .off { return state.settings.primaryTriggerKey.label }
        return state.settings.hotkey.displayString
    }

    private var micName: String? {
        let uid = state.settings.inputDeviceUID ?? AudioInputDevices.defaultInputUID()
        guard let uid else { return nil }
        return AudioInputDevices.device(forUID: uid)?.name
    }

    // MARK: Today tiles

    private var todaySection: some View {
        let stats = TodayStats(records: state.history.records, now: Date())
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(localized: "Today"))
                    .font(NothingFont.ui(13, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Text(Self.todayLabel)
                    .font(NothingFont.mono(10)).tracking(1)
                    .foregroundStyle(NothingColor.faint)
                Spacer()
                Button {
                    NotificationCenter.default.post(name: .yapShowDestination,
                                                    object: AppDestination.stats.rawValue)
                } label: {
                    Text(String(localized: "Full statistics →"))
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                }
                .buttonStyle(.plain)
            }
            HStack(alignment: .top, spacing: 10) {
                tile(label: String(localized: "Words today"),
                     value: Self.grouped(stats.words), unit: nil,
                     caption: stats.dictations == 1
                        ? String(localized: "Across 1 dictation")
                        : String(localized: "Across \(stats.dictations) dictations"))
                tile(label: String(localized: "Time speaking"),
                     value: Stats.duration(Double(stats.speakingMinutes * 60 + stats.speakingSeconds)), unit: nil,
                     caption: String(localized: "Short bursts, all day"))
                tile(label: String(localized: "Pace"),
                     value: stats.paceWPM > 0 ? "\(stats.paceWPM)" : "–", unit: "WPM",
                     caption: stats.paceHint ?? String(localized: "Typing pace ≈ 40 wpm"),
                     captionLineLimit: stats.paceHint == nil ? 1 : 2)
                tile(label: String(localized: "Time saved"),
                     value: "\(stats.savedMinutes)", unit: "MIN",
                     caption: String(localized: "Vs. typing it yourself"))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func tile(label: String, value: String, unit: String?, caption: String,
                      captionLineLimit: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(NothingFont.mono(9.5, weight: .medium)).tracking(1.2)
                .foregroundStyle(NothingColor.faint)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(NothingFont.dot(28))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let unit {
                    Text(unit)
                        .font(NothingFont.dot(12))
                        .foregroundStyle(NothingColor.faint)
                        .lineLimit(1)
                }
            }
            Text(caption)
                .font(NothingFont.ui(11))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(captionLineLimit)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.card))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
    }

    /// "TUE 7 DEC" in the mock. No commas, day before month.
    private static var todayLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: Date()).uppercased()
    }

    private static func grouped(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }

    // MARK: Recent

    private var recentSection: some View {
        let empty = state.history.records.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(String(localized: "Recent"))
                    .font(NothingFont.ui(13, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Spacer()
                // The quick actions below already offer Transcribe when empty;
                // doubling them in the header crowds the empty state.
                if !empty {
                    Button(String(localized: "Transcribe file…")) {
                        NotificationCenter.default.post(name: .yapTranscribeFile, object: nil)
                    }
                    .buttonStyle(FlatSmallButtonStyle())
                    Button(String(localized: "Open History")) {
                        NotificationCenter.default.post(name: .yapShowDestination,
                                                        object: AppDestination.history.rawValue)
                    }
                    .buttonStyle(FlatSmallButtonStyle())
                }
            }
            if empty {
                emptyState
            } else {
                let recent = Array(state.history.records.prefix(8))
                VStack(spacing: 10) {
                    ForEach(recent) { record in
                        DictationRow(record: record,
                                     context: .home(onDelete: { recordToDelete = record }))
                            .transition(.opacity)
                    }
                }
                .animatedListChanges(value: recent.map(\.id))
            }
            quickActions
        }
    }

    // MARK: Delete with Undo

    @ViewBuilder private var deleteBanner: some View {
        if pendingDelete != nil {
            HStack(spacing: 10) {
                Text(String(localized: "Dictation deleted"))
                    .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.soft)
                Spacer()
                Button(String(localized: "Undo")) { undoDelete() }
                    .buttonStyle(FlatSmallButtonStyle())
                Button { commitPending() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(NothingColor.faint)
                .accessibilityLabel(String(localized: "Dismiss"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
            .transition(.opacity)
        }
    }

    private func delete(_ record: DictationRecord) {
        // A second delete settles the first: only the newest waits for Undo.
        commitPending()
        if HistoryAudioPlayer.shared.playingID == record.id {
            HistoryAudioPlayer.shared.stop()
        }
        guard let removed = state.history.removeKeepingAudio(record) else { return }
        pendingDelete = removed
        deleteTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            commitPending()
        }
    }

    private func undoDelete() {
        deleteTask?.cancel(); deleteTask = nil
        if let pending = pendingDelete {
            state.history.restore(pending)
        }
        pendingDelete = nil
    }

    private func commitPending() {
        deleteTask?.cancel(); deleteTask = nil
        if let pending = pendingDelete { state.history.commitDelete(pending) }
        pendingDelete = nil
    }

    /// Actions, not destinations: always under Recent, as in the mock.
    /// The mock lays the three cards in one horizontal row (qa-row):
    /// equal thirds, 8pt gaps, 18pt above the row (10pt stack spacing
    /// plus 8pt here). Quick Edit last needs a last dictation, so it
    /// waits while empty.
    private var quickActions: some View {
        let empty = state.history.records.isEmpty
        return HStack(alignment: .top, spacing: 8) {
            QuickActionCard(symbol: "square.and.arrow.up",
                            title: String(localized: "Transcribe a file"),
                            subtitle: String(localized: "Drop in an .m4a, .mp3 or .wav file.")) {
                NotificationCenter.default.post(name: .yapTranscribeFile, object: nil)
            }
            QuickActionCard(symbol: "pencil.line",
                            title: String(localized: "Quick Edit last"),
                            subtitle: String(localized: "Fix the last dictation in place."),
                            disabled: empty) {
                NotificationCenter.default.post(name: .yapQuickEditLast, object: nil)
            }
            QuickActionCard(symbol: "plus",
                            title: String(localized: "Teach a word"),
                            subtitle: String(localized: "Names and jargon Habla should never miss.")) {
                NotificationCenter.default.post(name: .yapShowDestination,
                                                object: AppDestination.dictionaries.rawValue)
            }
        }
        .padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("· · · · ·")
                .font(NothingFont.mono(12))
                .foregroundStyle(NothingColor.faint)
            Text(String(localized: "Nothing here yet."))
                .font(NothingFont.display(20))
                .foregroundStyle(NothingColor.ink)
            (Text(String(localized: state.settings.dictationIsHold ? "Hold " : "Tap "))
             + Text(dictationKeyName).font(NothingFont.mono(12, weight: .medium))
             + Text(String(localized: " and talk. Your first dictation lands here, and in whatever app you were typing in.")))
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Banners

    /// The delivery notification, as in the mock: what just landed, with Undo
    /// and a way back to the app it went into. Same fresh window as the old
    /// status-bar ending it replaces. Recovered rows never land here.
    @ViewBuilder private var deliveryBanner: some View {
        if controller.phase == .idle,
           let record = state.history.records.first,
           bannerDismissedID != record.id.uuidString,
           ShellStatusBar.endingText(for: record, at: Date()) != nil {
            banner(icon: "checkmark", title: deliveryTitle(for: record), body: deliveryBody(for: record), lineLimit: 2) {
                Button(String(localized: "Undo")) { undoDelivery(record) }
                    .buttonStyle(FlatSmallButtonStyle())
                if let app = record.appName, !app.isEmpty {
                    // App names are unbounded: cap the button so a long one
                    // truncates instead of eating the banner text.
                    Button { viewDelivery(record) } label: {
                        Text(String(localized: "View in \(app)"))
                            .lineLimit(1)
                            .frame(maxWidth: 180)
                    }
                    .buttonStyle(.solid)
                    .help(app)
                }
                Button { bannerDismissedID = record.id.uuidString } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NothingColor.soft)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Dismiss"))
                .accessibilityLabel(String(localized: "Dismiss notification"))
            }
        }
    }

    /// The one banner card: icon tile, title and body, trailing actions.
    private func banner(icon: String, title: String, body: String, lineLimit: Int? = nil,
                        @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(NothingColor.panel)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(NothingColor.ink))
            VStack(alignment: .leading, spacing: 3) {
                // The title carries the app name ("Pasted into …"): one line
                // with an ellipsis, never a wrap that crowds the actions.
                Text(title)
                    .font(NothingFont.ui(12.5, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                Text(body)
                    .font(NothingFont.ui(12))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(lineLimit)
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) { actions() }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.panelAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.line, lineWidth: 1))
    }

    private func deliveryTitle(for record: DictationRecord) -> String {
        ShellStatusBar.endingText(for: record, at: Date()) ?? String(localized: "Delivered")
    }

    private func deliveryBody(for record: DictationRecord) -> String {
        if record.ending == .copied {
            return ShellStatusBar.copiedBodyText(for: record)
        }
        let words = record.finalText.split(whereSeparator: \.isWhitespace).count
        var excerpt = String(record.finalText.prefix(110))
        if record.finalText.count > 110, let cut = excerpt.lastIndex(of: " ") {
            excerpt = String(excerpt[..<cut]) + "…"
        }
        return String(localized: "“\(excerpt)” · \(ShellStatusBar.wordsText(words)) · just now")
    }

    private func undoDelivery(_ record: DictationRecord) {
        bannerDismissedID = record.id.uuidString
        if record.ending == .copied {
            // Nothing was inserted: the clipboard is the delivery. Take it
            // back only while it still holds our text.
            if NSPasteboard.general.string(forType: .string) == record.finalText {
                NSPasteboard.general.clearContents()
            }
        } else {
            Task { _ = await state.controller.undoLastInsert() }
        }
    }

    private func viewDelivery(_ record: DictationRecord) {
        guard let name = record.appName, !name.isEmpty,
              let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })
        else { return }
        app.activate()
    }

    /// Crash recovery already restored the words at launch.
    /// This banner only says so. Dismiss hides it for this record.
    private func recoveredBanner(_ record: DictationRecord) -> some View {
        banner(icon: "arrow.counterclockwise",
               title: String(localized: "Recovered 1 dictation"),
               body: recoveredBody(record)) {
            Button(String(localized: "Dismiss")) { recoveredSeenID = record.id.uuidString }
                .buttonStyle(FlatSmallButtonStyle())
        }
    }

    private func recoveredBody(_ record: DictationRecord) -> String {
        let time = record.date.formatted(.dateTime.hour().minute())
        if record.hasAudio {
            return String(localized: "Habla quit while you were talking at \(time). The audio was kept. The words weren't lost.")
        }
        return String(localized: "Habla quit while you were talking at \(time). The words weren't lost. They are in History and on the clipboard.")
    }

    /// Surfaced when the user has corrected the same mishear enough times:
    /// offer to make it a permanent fix. Home is the only surface for this.
    private func correctionSuggestion(_ correction: LearnedCorrection) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Make this correction stick?"))
                    .font(NothingFont.ui(12.5, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Text(String(localized: "You've changed \u{201C}\(correction.from)\u{201D} to \u{201C}\(correction.to)\u{201D} more than once. Add it and Habla will spell it that way automatically - and listen for it, so it's heard right in the first place."))
                    .font(NothingFont.ui(12))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(String(localized: "Add it")) { state.vocabulary.acceptSuggestion() }
                        .buttonStyle(FlatSmallButtonStyle())
                    Button(String(localized: "Not now")) { state.vocabulary.dismissSuggestion() }
                        .buttonStyle(FlatSmallButtonStyle())
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.panelAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.lineSoft, lineWidth: 1))
    }

    // MARK: Setup card (only while a grant is missing)

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Get set up"))
                .font(NothingFont.ui(13, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
            setupRow(title: String(localized: "Microphone"),
                     subtitle: String(localized: "Required so Habla can hear you."),
                     granted: state.permissions.microphoneGranted,
                     // 5.1.1(iv): pre-permission buttons must use neutral wording
                     // ("Continue"), never "Allow" - App Review flagged this.
                     actionTitle: String(localized: "Continue")) {
                Task {
                    // If it was previously denied, requestAccess can't re-prompt -
                    // send the user straight to System Settings instead of no-op.
                    let granted = await state.permissions.requestMicrophone()
                    if !granted { state.permissions.openMicrophoneSettings() }
                }
            }
            FlatHairline()
            setupRow(title: String(localized: "Accessibility (needed for auto-paste)"),
                     subtitle: String(localized: "Required to paste your words into other apps automatically, for the Right \u{2318} key, and for reading selected text. Without it, dictations are copied to the clipboard instead."),
                     granted: state.permissions.accessibilityGranted,
                     actionTitle: String(localized: "Grant")) {
                state.permissions.promptAccessibility()
                state.permissions.openAccessibilitySettings()
            }
            if !state.permissions.accessibilityGranted {
                HStack(spacing: 8) {
                    Text(String(localized: "Accessibility not sticking? Reveal the app to drag it into the list."))
                        .font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(String(localized: "Show in Finder")) { state.permissions.revealAppInFinder() }
                        .buttonStyle(FlatSmallButtonStyle())
                }
            }
            HStack(spacing: 8) {
                Text(String(localized: "Granted something in System Settings and it isn't showing here yet?"))
                    .font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                Spacer()
                Button {
                    // Live probe, not the cached status: an external TCC reset
                    // must show here, not only after a relaunch.
                    Task {
                        await state.permissions.refreshWithLiveProbe()
                        AppDelegate.shared?.reloadRightCommandTrigger()
                        AppDelegate.shared?.reloadHotkey()
                    }
                } label: {
                    Label(String(localized: "Recheck"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(FlatSmallButtonStyle())
                .help(String(localized: "Re-read permissions and re-arm the shortcuts"))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.panelAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.line, lineWidth: 1))
        // Poll while the card is visible: TCC grants made in System Settings don't push a
        // notification, so without this the card looked stale until the app was reactivated.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let before = state.permissions.accessibilityGranted
                state.permissions.refresh()
                if !before && state.permissions.accessibilityGranted {
                    AppDelegate.shared?.reloadRightCommandTrigger()
                    AppDelegate.shared?.reloadHotkey()
                }
            }
        }
    }

    private func setupRow(title: String, subtitle: String, granted: Bool,
                          actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NothingFont.ui(12.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                Text(subtitle).font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NothingColor.ready)
                    .accessibilityLabel(String(localized: "Granted"))
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(FlatSmallButtonStyle())
            }
        }
    }
}

/// The four Today numbers, from today's delivered records only. Pure.
/// Tests pin it. Cancelled rows archive in History and count nowhere,
/// as in Statistics (QA11 M1).
struct TodayStats: Equatable {
    var words = 0
    var dictations = 0
    var speakingMinutes = 0
    var speakingSeconds = 0
    /// Total delivered speech today, in seconds. The pace gate reads
    /// it, as Statistics reads its own total (QA22 L1).
    var totalSeconds: Double = 0
    var paceWPM = 0
    var savedMinutes = 0

    /// Why the Pace tile shows a dash, when the dash is only the pace
    /// gate. The same hint Statistics shows (QA22 L1).
    var paceHint: String? {
        StatsView.paceHint(wpm: paceWPM, totalSeconds: totalSeconds)
    }

    init(records: [DictationRecord], now: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: now)
        let todays = records.filter { $0.date >= start && $0.date <= now && $0.isDelivered }
        dictations = todays.count
        words = todays.reduce(0) { $0 + $1.finalText.split(whereSeparator: \.isWhitespace).count }
        let seconds = todays.reduce(0.0) { $0 + max(0, $1.durationSeconds) }
        totalSeconds = seconds
        speakingMinutes = Int(seconds) / 60
        speakingSeconds = Int(seconds) % 60
        // One pace gate for Home and Statistics (QA22 L1): under it
        // the tile shows a dash and names the gate, as Statistics does.
        if Stats.meetsPaceGate(seconds) {
            paceWPM = Int((Double(words) / (seconds / 60)).rounded())
        }
        // Typing the same words at 40 wpm, minus the time spent speaking.
        savedMinutes = max(0, Int((Double(words) / 40 - seconds / 60).rounded()))
    }
}

/// One quick-action card in the mock qa-row: symbol and semibold title
/// on one line, subtitle under it. cardAlt fill with a lineSoft border;
/// hover lifts the fill to card, as the mock hover does.
private struct QuickActionCard: View {
    var symbol: String
    var title: String
    var subtitle: String
    var disabled = false
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(NothingColor.soft)
                    Text(title)
                        .font(NothingFont.ui(13, weight: .semibold))
                        .foregroundStyle(NothingColor.ink)
                }
                Text(subtitle)
                    .font(NothingFont.ui(11.5))
                    .foregroundStyle(NothingColor.soft)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: NothingRadius.card)
                .fill(hovering ? NothingColor.card : NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.card)
                .strokeBorder(NothingColor.lineSoft, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.card))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

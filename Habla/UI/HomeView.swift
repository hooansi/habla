import SwiftUI
import AppKit

/// Home: Dictate, Today tiles, Recent 8. Start, proof it works, reuse.
/// The dictate card stays fixed under the status bar. Tiles and rows scroll.
/// Settings cards that used to live here now live on their own pages.
struct HomeView: View {
    @Environment(AppState.self) private var state
    /// Shared with the shell bars. See ShellStatusBar.modeName.
    var modeName: String
    @AppStorage("homeRecoveredNoticeSeenID") private var recoveredSeenID = ""

    private var controller: DictationController { state.controller }
    private var needsSetup: Bool {
        !(state.permissions.microphoneGranted && state.permissions.accessibilityGranted)
    }
    private var recoveredRecord: DictationRecord? {
        guard let first = state.history.records.first,
              first.outcome == "recovered",
              recoveredSeenID != first.id.uuidString else { return nil }
        return first
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                if needsSetup { setupCard }
                if let recovered = recoveredRecord { recoveredBanner(recovered) }
                if let suggestion = state.vocabulary.pendingSuggestion {
                    correctionSuggestion(suggestion)
                }
                dictateCard
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    todaySection
                    recentSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("Home")
        .onAppear { state.permissions.refresh() }
    }

    // MARK: Dictate card

    private var dictateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "Welcome"))
                        .font(NothingFont.display(27))
                        .foregroundStyle(NothingColor.ink)
                    Text(String(localized: "Press the key to talk, press again to insert."))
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
            DictateStrip(controller: controller, modeName: modeName)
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
                        controller.selectMode(mode)
                    }
                })
    }

    private var modeMenu: some View {
        Menu {
            Picker(String(localized: "Mode"), selection: modeSelection) {
                ForEach(controller.switchableModes) { mode in
                    Text(mode.name).tag(mode.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(modeName).font(NothingFont.ui(12.5, weight: .medium))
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
        } else if controller.isBusy, let detail = controller.statusDetail {
            Text(detail)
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
            keyChip(dictationKeyName)
            if state.settings.rightCommandTrigger != .off {
                Text(String(localized: "anywhere · custom key"))
                keyChip(state.settings.hotkey.displayString)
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

    private func keyChip(_ text: String) -> some View {
        Text(text)
            .font(NothingFont.mono(10.5, weight: .medium))
            .foregroundStyle(NothingColor.soft)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(NothingColor.line, lineWidth: 1))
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
                Text(Date().formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased())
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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                      spacing: 10) {
                tile(label: String(localized: "Words today"),
                     value: Self.grouped(stats.words), unit: nil,
                     caption: String(localized: "Across \(stats.dictations) dictations"))
                tile(label: String(localized: "Time speaking"),
                     value: "\(stats.speakingMinutes)", unit: "M \(stats.speakingSeconds)S",
                     caption: String(localized: "Short bursts, all day"))
                tile(label: String(localized: "Pace"),
                     value: stats.paceWPM > 0 ? "\(stats.paceWPM)" : "–", unit: "WPM",
                     caption: String(localized: "Typing pace ≈ 40 wpm"))
                tile(label: String(localized: "Time saved"),
                     value: "\(stats.savedMinutes)", unit: "MIN",
                     caption: String(localized: "Vs. typing it yourself"))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func tile(label: String, value: String, unit: String?, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(NothingFont.mono(9.5, weight: .medium)).tracking(1.2)
                .foregroundStyle(NothingColor.faint)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(NothingFont.dot(25))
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
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.card))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value) \(unit ?? "")")
    }

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(String(localized: "Recent"))
                    .font(NothingFont.ui(13, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Spacer()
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
            if state.history.records.isEmpty {
                emptyState
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(state.history.records.prefix(8))) { record in
                        DictationRow(record: record)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("· · · · ·")
                .font(NothingFont.mono(12))
                .foregroundStyle(NothingColor.faint)
            Text(String(localized: "Nothing here yet."))
                .font(NothingFont.display(20))
                .foregroundStyle(NothingColor.ink)
            (Text(String(localized: "Tap "))
             + Text(dictationKeyName).font(NothingFont.mono(12, weight: .medium))
             + Text(String(localized: " and talk. Your first dictation lands here, and in whatever app you were typing in.")))
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                emptyAction(symbol: "square.and.arrow.up",
                            title: String(localized: "Transcribe a file"),
                            subtitle: String(localized: "Drop in an .m4a, .mp3 or .wav file.")) {
                    NotificationCenter.default.post(name: .yapTranscribeFile, object: nil)
                }
                Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
                emptyAction(symbol: "pencil.line",
                            title: String(localized: "Quick Edit last"),
                            subtitle: String(localized: "Fix the last dictation in place.")) {
                    NotificationCenter.default.post(name: .yapQuickEditLast, object: nil)
                }
                Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
                emptyAction(symbol: "plus",
                            title: String(localized: "Teach a word"),
                            subtitle: String(localized: "Names and jargon Habla should never miss.")) {
                    NotificationCenter.default.post(name: .yapShowDestination,
                                                    object: AppDestination.dictionaries.rawValue)
                }
            }
            .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.card))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyAction(symbol: String, title: String, subtitle: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(NothingColor.soft)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(NothingFont.ui(12.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                    Text(subtitle).font(NothingFont.ui(11.5)).foregroundStyle(NothingColor.soft)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Banners

    /// Crash recovery already restored the words at launch.
    /// This banner only says so. Dismiss hides it for this record.
    private func recoveredBanner(_ record: DictationRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "Recovered 1 dictation"))
                    .font(NothingFont.ui(12.5, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Text(recoveredBody(record))
                    .font(NothingFont.ui(12))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(String(localized: "Dismiss")) { recoveredSeenID = record.id.uuidString }
                .buttonStyle(FlatSmallButtonStyle())
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: NothingRadius.card).fill(NothingColor.panelAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card).strokeBorder(NothingColor.line, lineWidth: 1))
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
    private func correctionSuggestion(_ s: LearnedCorrection) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Make this correction stick?"))
                    .font(NothingFont.ui(12.5, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Text(String(localized: "You've changed \u{201C}\(s.from)\u{201D} to \u{201C}\(s.to)\u{201D} more than once. Add it and Habla will spell it that way automatically - and listen for it, so it's heard right in the first place."))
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
                    let ok = await state.permissions.requestMicrophone()
                    if !ok { state.permissions.openMicrophoneSettings() }
                }
            }
            Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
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
                    state.permissions.refresh()
                    AppDelegate.shared?.reloadRightCommandTrigger()
                    AppDelegate.shared?.reloadHotkey()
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

/// The four Today numbers, from today's records only. Pure. Tests pin it.
struct TodayStats: Equatable {
    var words = 0
    var dictations = 0
    var speakingMinutes = 0
    var speakingSeconds = 0
    var paceWPM = 0
    var savedMinutes = 0

    init(records: [DictationRecord], now: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: now)
        let todays = records.filter { $0.date >= start && $0.date <= now }
        dictations = todays.count
        words = todays.reduce(0) { $0 + $1.finalText.split(whereSeparator: \.isWhitespace).count }
        let seconds = todays.reduce(0.0) { $0 + $1.durationSeconds }
        speakingMinutes = Int(seconds) / 60
        speakingSeconds = Int(seconds) % 60
        if seconds > 0 {
            paceWPM = Int((Double(words) / (seconds / 60)).rounded())
        }
        // Typing the same words at 40 wpm, minus the time spent speaking.
        savedMinutes = max(0, Int((Double(words) / 40 - seconds / 60).rounded()))
    }
}

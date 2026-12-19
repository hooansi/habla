import SwiftUI

// The two shell bars. Keep both bars flat. Use hairlines, not shadows.
// Yellow marks the live microphone only: the dot, the wave, the timer.

/// THE ONE CONDENSE CLOCK: the pill's glass shrink and the wave's winding must flow as
/// one motion, so both read this single timestamp - set exactly once when the condense
/// begins. Two independent stopwatches (SwiftUI's onChange delivery vs a task sleep on
/// the panel side) drifted apart under main-thread load, and the pill visibly led or
/// lagged the line ends on some runs.
@MainActor
enum CondenseClock {
    static var start: Date?
}

/// The wave's color treatment: which palette, how vivid, and the RGB dials.
/// Kept for the settings surface and the Quick Edit verdict tint now that
/// every recording wave draws as SpectrumDotWave dots.
struct WaveStyle: Equatable {
    /// nil (the implicit default) = the fixed grey palette.
    var tint: Color?
    /// Cycle the spectrum instead of using a fixed palette.
    var rainbow: Bool = false
    /// 0 = washed-out pastel, 1 = full saturation.
    var strength: Double = 1
    /// RGB only: cycle rate, and how far apart the ribbons sit in hue.
    var rgbSpeed: Double = 1
    var rgbSpread: Double = 0.12
    /// Verdict mode: the tint applies EXACTLY, with no analogous spread -
    /// a success/failure marker must read unmistakably green or red.
    var uniformFamily: Bool = false
    static let plain = WaveStyle()
}

/// The state dot. Pulse while the mic is live. Hold still under Reduce Motion.
struct PulsingDot: View {
    var color: Color
    var pulses: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = true

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(pulses && !reduceMotion ? (lit ? 1 : 0.35) : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { lit.toggle() }
            }
            .accessibilityHidden(true)
    }
}

/// One presence state for every surface. Derived once from the controller
/// phase; surfaces read the word, dot, tint, and pulse from it instead of
/// branching on phase again.
enum LiveState: Equatable {
    case idle, listening, paused
    /// A start is in flight: the mic ask, the capture-first arm,
    /// the speech session warm-up. Surfaces read Starting until
    /// the session arms or fails.
    case starting
    /// Busy carrying its stage word, so surfaces never re-switch on phase.
    case busy(String)
    case error(String)

    @MainActor init(_ controller: DictationController) {
        self.init(phase: controller.phase, isPaused: controller.isPaused, isStarting: controller.isStarting)
    }

    /// Pure phase mapping. The shell bar takes this from values its
    /// parent read (QA10 L1), so the bar re-renders on every phase
    /// change even when SwiftUI skips a child update.
    /// `utilityBusyWord` names a live Utility run (QA22 L2). A Utility
    /// run never sets the dictation phase, so its word wins over every
    /// dictation processing phase: no stale dictation label survives
    /// into the run. A live recording still wins over Utility work.
    @MainActor init(phase: DictationController.Phase, isPaused: Bool, isStarting: Bool = false,
                    utilityBusyWord: String? = nil) {
        // Paused wins over error, as the old state word did: a paused mic
        // with a late error still reads Paused. The dot follows the case.
        // Error wins over starting: a failed arm keeps its error
        // surface, never a calm Starting word.
        if isPaused {
            self = .paused
        } else if case .error(let message) = phase {
            self = .error(message)
        } else if isStarting {
            self = .starting
        } else if phase != .recording, let utilityBusyWord {
            self = .busy(utilityBusyWord)
        } else {
            switch phase {
            case .idle: self = .idle
            case .recording: self = .listening
            case .transcribing: self = .busy(String(localized: "Transcribing"))
            case .transforming: self = .busy(String(localized: "Cleaning up"))
            case .inserting: self = .busy(String(localized: "Inserting"))
            case .error(let message): self = .error(message)
            }
        }
    }

    var word: String {
        switch self {
        case .idle: return String(localized: "Ready")
        case .starting: return String(localized: "Starting\u{2026}")
        case .listening: return String(localized: "Listening")
        case .paused: return String(localized: "Paused")
        case .busy(let stage): return stage
        case .error: return String(localized: "Needs attention")
        }
    }

    var dotColor: Color {
        switch self {
        case .idle: return NothingColor.ready
        case .listening: return NothingColor.accent
        case .paused, .busy, .starting: return NothingColor.soft
        case .error: return NothingColor.alert
        }
    }

    /// Wave and timer tint while live work runs.
    var waveTint: Color { self == .listening ? NothingColor.accent : NothingColor.soft }
    var clockColor: Color { self == .listening ? NothingColor.accentText : NothingColor.soft }
    var pulses: Bool { self == .listening }
}

/// What a finished record did, as a typed value. The controller writes outcome
/// strings; parse them here, once, instead of contains-checks at every surface.
enum RecordEnding: Equatable {
    case pasted(app: String?)
    case copied
    case recovered
}

extension DictationRecord {
    var ending: RecordEnding? {
        guard let outcome else { return nil }
        if outcome.contains("copied") { return .copied }
        if outcome == "recovered" { return .recovered }
        if outcome == "pasted" || outcome == "typed" || outcome == "live-typed" {
            return .pasted(app: appName.flatMap { $0.isEmpty ? nil : $0 })
        }
        return nil
    }
}

/// The fixed status bar at the top of the main pane.
/// Answer one question at a glance: what is Habla doing now?
struct ShellStatusBar: View {
    var state: AppState
    /// Read once by the shell and shared with the dictate strip.
    /// One read keeps the two mode labels in agreement.
    var modeName: String
    /// Phase and pause read by the parent body (QA10 L1). Passed as
    /// values, so a phase change always re-renders the bar; a child
    /// read alone could stick on an old word while the controller
    /// had long returned to idle.
    var phase: DictationController.Phase
    var isPaused: Bool
    var isStarting: Bool
    /// Live Utility run word, read by the parent as a value like phase
    /// (QA22 L2). Nil when no Utility run is live.
    var utilityBusyWord: String?
    /// Modes back button inputs. The parent reads and passes them like
    /// phase (QA10 L1), so each push and pop re-renders the bar. A nil
    /// title hides the button.
    var modeBackTitle: String?
    var onModeBack: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var controller: DictationController { state.controller }
    private var live: LiveState {
        LiveState(phase: phase, isPaused: isPaused, isStarting: isStarting,
                  utilityBusyWord: utilityBusyWord)
    }

    var body: some View {
        let context = contextText
        let ownLine = Self.contextOnOwnLine(live: live, contextText: context)
        return VStack(alignment: .leading, spacing: 3) {
            if let modeBackTitle, let onModeBack {
                HStack(spacing: 0) {
                    modeBackButton(title: modeBackTitle, action: onModeBack)
                    Spacer(minLength: 0)
                }
                .frame(height: 36, alignment: .topLeading)
                .transition(.asymmetric(
                    insertion: .move(edge: .top).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)))
            }
            HStack(spacing: 10) {
                PulsingDot(color: live.dotColor, pulses: live.pulses)
                statusWord
                if !ownLine {
                    Text(context)
                        .font(NothingFont.ui(12.5))
                        .foregroundStyle(NothingColor.soft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(context)
                }
                Spacer(minLength: 12)
                trailing
            }
            // Give the Ready row height when the back row sits above
            // it. The indicator then keeps clear of the hairline.
            .frame(minHeight: modeBackTitle != nil ? 32 : nil)
            if ownLine {
                // A long status gets the full width and wraps.
                // The inline slot beside the word cut mid-sentence
                // at a narrow window width (QA18 L1).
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
        .padding(.horizontal, 16)
        .padding(.top, ownLine ? 7 : 0)
        .padding(.bottom, ownLine ? 7 : (modeBackTitle != nil ? 6 : 0))
        .frame(minHeight: 44)
        // Animate the whole shell bar. The back row height, fade, and
        // slide move together. The detail pane glides with the height.
        // The sidebar sits outside this bar and does not move.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: modeBackTitle != nil)
        .background(NothingColor.panelAlt)
        .overlay(FlatHairline(), alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
        .accessibilityValue(accessibilityText)
    }

    /// Whether the status context drops to its own full-width line.
    /// An error always drops, so its message reads in full.
    /// A non-error drops past 40 chars. Short lines stay inline,
    /// so the default layout does not change. Mirrors the popover
    /// header rule (QA17 L4, extended to the shell strip in QA18 L1).
    static func contextOnOwnLine(live: LiveState, contextText: String) -> Bool {
        if case .error = live { return true }
        return contextText.count > 40
    }

    /// The state word. In the error state it is a button to the pane that
    /// fixes the error, like the Home section headers. At rest it is text.
    @ViewBuilder private var statusWord: some View {
        if case .error(let message) = live {
            let destination = Self.destination(forErrorMessage: message)
            Button {
                NotificationCenter.default.post(name: .yapShowDestination,
                                                object: destination.rawValue)
            } label: {
                Text(live.word)
                    .font(NothingFont.ui(13, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Open \(destination.label)"))
            .accessibilityLabel(String(localized: "\(live.word). Open \(destination.label)"))
        } else {
            Text(live.word)
                .font(NothingFont.ui(13, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .lineLimit(1)
        }
    }

    /// Where an error message is fixed. Model failures land on AI Models;
    /// everything else (microphone, accessibility, transcription) lands
    /// on Home, which carries the setup card and the dictate card.
    static func destination(forErrorMessage message: String) -> AppDestination {
        message.lowercased().contains("model") ? .models : .home
    }

    /// Controls only. Progress lives in the dictate strip below: the wave
    /// and clock there say the same thing, so the bar does not repeat it.
    @ViewBuilder private var trailing: some View {
        if phase == .recording {
            transportButton(isPaused ? String(localized: "Resume") : String(localized: "Pause")) { controller.togglePause() }
            // Listening reads Pause / Stop / Cancel. Paused reads Resume /
            // Finish / Discard: Finish inserts what you have, Discard drops it.
            transportButton(isPaused ? String(localized: "Finish") : String(localized: "Stop")) { controller.toggle() }
            // "Discard" only when cancel truly discards; with canceled
            // dictations kept, the honest word is "Cancel" (QA4 M1).
            transportButton(isPaused && !state.settings.recordCancelledDictations
                            ? String(localized: "Discard") : String(localized: "Cancel")) { controller.cancel() }
        }
        // At rest and while busy the bar stays clean: the strip carries the
        // wave, and the delivery banner below it carries the ending.
    }

    /// Back to the Modes list, in a row above the Ready indicator.
    /// The button uses the transport chip surface. The row animates
    /// with the bar, so show and hide read as one glide, not a jump.
    private func modeBackButton(title: String, action: @escaping () -> Void) -> some View {
        Button {
            if reduceMotion {
                action()
            } else {
                withAnimation(.easeInOut(duration: 0.25)) { action() }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(NothingFont.ui(12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(NothingColor.ink)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
        }
        .buttonStyle(.plain)
        .help(String(localized: "Back to \(title)"))
        .accessibilityLabel(String(localized: "Back to \(title)"))
    }

    private func transportButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(NothingFont.ui(12, weight: .medium))
                .foregroundStyle(NothingColor.ink)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: NothingRadius.button).strokeBorder(NothingColor.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
        }
        .buttonStyle(.plain)
    }

    /// One state word for the bar and the strip. Keep the two in one voice.
    static func stateWord(_ controller: DictationController) -> String {
        LiveState(controller).word
    }

    /// The mode name with its "mode" suffix. A name that already ends in
    /// "Mode" keeps its own word instead of doubling it (QA7 L-b).
    static func modeLabel(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasSuffix("mode") { return trimmed }
        return String(localized: "\(trimmed) mode")
    }

    private var contextText: String {
        if case .error(let message) = phase { return message }
        // At rest, name the active mode and the mic. Match the dictate strip.
        // The controller detail can name a past session mode. Do not show it at rest.
        let mode = Self.modeLabel(modeName)
        if phase == .idle {
            // A benign info flash shows here for a beat (QA18 L2).
            if let detail = controller.statusDetail { return detail }
            // A fresh delivery rewrites the context, as in the mock: landed
            // names the landing, a fallback names why it fell back.
            if let fresh = freshRecord {
                if fresh.ending == .copied {
                    return Self.copiedHeaderText(for: fresh)
                }
                if Self.endingText(for: fresh, at: Date()) != nil {
                    return String(localized: "Last dictation landed · \(mode)")
                }
            }
            if let mic = micName { return "\(mode) · \(mic)" }
            return mode
        }
        // While work runs, the detail carries warnings. Show it.
        if let detail = controller.statusDetail { return detail }
        if isPaused { return String(localized: "\(mode) · your words so far are kept") }
        return mode
    }

    private var micName: String? {
        let uid = state.settings.inputDeviceUID ?? AudioInputDevices.defaultInputUID()
        guard let uid else { return nil }
        return AudioInputDevices.device(forUID: uid)?.name
    }

    /// The newest record, while its ending can still show.
    private var freshRecord: DictationRecord? {
        guard phase == .idle, let last = state.history.records.first,
              Date().timeIntervalSince(Self.deliveryInstant(of: last)) < 7 else { return nil }
        return last
    }

    /// Why a copied ending was copied, as the header names it. The cause
    /// must match the History fact line. A missing Accessibility grant is
    /// Habla's own missing trust, not the target app's refusal.
    static func copiedHeaderText(for record: DictationRecord) -> String {
        let outcome = record.outcome ?? ""
        if outcome.contains("needs Accessibility") {
            return String(localized: "Needs Accessibility to paste")
        }
        if outcome.contains("no paste target") {
            return String(localized: "Insert wasn't available in that app")
        }
        return String(localized: "Copied to clipboard")
    }

    /// Body line for a copied delivery banner. It names the recorded
    /// cause, so the banner never blames the target app for a missing
    /// Accessibility grant.
    static func copiedBodyText(for record: DictationRecord) -> String {
        let outcome = record.outcome ?? ""
        if outcome.contains("needs Accessibility") {
            return String(localized: "Habla needs Accessibility to paste into other apps, so the text is on your clipboard instead. Nothing was lost.")
        }
        if outcome.contains("no paste target") {
            return String(localized: "That app didn't accept a direct insert, so the text is on your clipboard instead. Nothing was lost.")
        }
        return String(localized: "The text is on your clipboard. Paste it anywhere.")
    }

    /// Map one record to its ending line. Keep this pure. Tests pin it. The
    /// Home delivery banner titles itself from this while it is fresh.
    static func endingText(for record: DictationRecord, at now: Date) -> String? {
        guard (0..<7).contains(now.timeIntervalSince(deliveryInstant(of: record))) else { return nil }
        switch record.ending {
        case .copied:
            return (record.outcome ?? "").contains("needs Accessibility")
                ? String(localized: "Copied, needs Accessibility to paste")
                : String(localized: "Copied, paste anywhere")
        case .pasted(let app): return app.map { String(localized: "Pasted into \($0)") } ?? String(localized: "Pasted")
        case .recovered, nil: return nil
        }
    }

    /// When the text landed. Paused time is not in durationSeconds,
    /// so prefer the stamped instant when the record carries one.
    static func deliveryInstant(of record: DictationRecord) -> Date {
        record.deliveredAt ?? (record.date + record.durationSeconds + (record.processSeconds ?? 0))
    }

    private var accessibilityText: String {
        var parts = [live.word, contextText]
        if phase == .recording { parts.append(Self.clock(controller.recordingElapsed)) }
        if phase == .idle, let last = state.history.records.first,
           let ending = Self.endingText(for: last, at: Date()) { parts.append(ending) }
        return parts.joined(separator: ", ")
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// "1 word" / "2 words". One phrase for every surface that counts a dictation.
    static func wordsText(_ count: Int) -> String {
        count == 1 ? String(localized: "\(count) word") : String(localized: "\(count) words")
    }
}

/// The tap-to-talk strip. At rest it names the key. Live, it is the readout.
/// Tap it to start. Tap it again to stop and insert.
struct DictateStrip: View {
    var controller: DictationController
    /// Shared with the status bar. See ShellStatusBar.modeName.
    var modeName: String
    /// Hold-to-talk trigger: the idle strip reads Hold to talk, not Tap
    /// (QA3 029). Callers pass AppSettings.dictationIsHold.
    var isHold = false

    var body: some View {
        // Paused taps resume; the mock reads PAUSED · TAP TO RESUME.
        // Finishing stays on the shell bar's Stop, not on the strip.
        Button {
            if controller.isPaused { controller.togglePause() } else if !controller.isBusy || controller.isRecording { controller.toggle() }
        } label: {
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                // Mode names are user text: cap the label so a long one
                // truncates instead of squeezing the strip's leading side.
                Text(modeName.uppercased())
                    .font(NothingFont.mono(10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(NothingColor.soft)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .padding(.leading, 10)
                    .overlay(Rectangle().fill(NothingColor.line).frame(width: 1).padding(.vertical, 2), alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 54)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: NothingRadius.strip).fill(NothingColor.accentSoft))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.strip).strokeBorder(NothingColor.accentText.opacity(0.85), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.strip))
        }
        .buttonStyle(.plain)
        .disabled(controller.isBusy && !controller.isRecording)
        .accessibilityLabel({
            if controller.isPaused { return String(localized: "Resume dictation") }
            if controller.isRecording { return String(localized: "Stop dictation") }
            if controller.isBusy || controller.isStarting { return ShellStatusBar.stateWord(controller) }
            return String(localized: isHold ? "Hold to talk" : "Tap to talk")
        }())
        .accessibilityValue(ShellStatusBar.stateWord(controller))
    }

    @ViewBuilder private var leading: some View {
        if controller.isRecording {
            let live = LiveState(controller)
            PulsingDot(color: live.dotColor, pulses: live.pulses)
            SpectrumDotWave(controller: controller, tint: live.waveTint)
                .frame(maxWidth: .infinity)
                .frame(height: SpectrumDotWave.height)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(ShellStatusBar.clock(controller.recordingElapsed))
                    .font(NothingFont.dot(15))
                    .foregroundStyle(live.clockColor)
            }
        } else if controller.isBusy || controller.isStarting {
            SpectrumDotWave(controller: controller, tint: NothingColor.soft)
                .frame(maxWidth: .infinity)
                .frame(height: SpectrumDotWave.height)
            Text(ShellStatusBar.stateWord(controller).uppercased())
                .font(NothingFont.dot(13))
                .foregroundStyle(NothingColor.soft)
                .lineLimit(1)
        } else {
            Rectangle()
                .strokeBorder(NothingColor.accentText, lineWidth: 1.5)
                .frame(width: 9, height: 9)
            Text(String(localized: isHold ? "Hold to talk" : "Tap to talk").uppercased())
                .font(NothingFont.dot(17))
                .tracking(2)
                .foregroundStyle(NothingColor.accentText)
                .lineLimit(1)
                // At popover width the strip must shrink the action text,
                // never truncate it to "TAP TO T...".
                .minimumScaleFactor(0.55)
                .layoutPriority(1)
        }
    }
}

/// The menu-bar dot waveform, used by every recording surface: the panel
/// layouts, the status strip, the scratchpad, the onboarding demo, and
/// Quick Edit. Same inputs and same math as MenuBarIcon.renderWaveform:
/// the raw spectrum folds to 13 peak-relative targets, exponential easing
/// smooths them, and each column lights up to three rows each way from
/// the centre. While transcribing or cleaning up, the voice rows give
/// way to a flat centre line that pulses in a heartbeat rhythm (a tall
/// beat, a shorter beat, then a rest) while a white-to-grey shine sweeps
/// across it. The 13 eased amplitudes interpolate across the drawn
/// columns, so the shape fills the surface width at a fixed dot pitch.
/// Contrast shaping (shapedAmps) keeps voiced ranges from saturating
/// into a solid block. Live dots draw in `tint` at full strength (white
/// on the dark panel, as the template icon does on a dark bar); loading
/// dots vary in strength with the pulse and the shine.
struct SpectrumDotWave: View {
    private let controller: DictationController?
    private let data: AudioVisualData
    private let explicitPhase: DictationController.Phase?
    private let explicitPaused: Bool
    private let spinFromClock: Bool
    var tint: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(controller: DictationController, tint: Color = .white) {
        self.controller = controller
        self.data = controller.visualData
        self.explicitPhase = nil
        self.explicitPaused = false
        self.spinFromClock = false
        self.tint = tint
    }

    /// Demo and preview surfaces drive the wave from synthetic data and a
    /// mapped phase instead of a live controller.
    init(data: AudioVisualData, phase: DictationController.Phase, isPaused: Bool = false,
         tint: Color = .white, spinFromClock: Bool = false) {
        self.controller = nil
        self.data = data
        self.explicitPhase = phase
        self.explicitPaused = isPaused
        self.spinFromClock = spinFromClock
        self.tint = tint
    }

    private var phase: DictationController.Phase { controller?.phase ?? explicitPhase ?? .idle }
    private var paused: Bool { controller?.isPaused ?? explicitPaused }

    /// Reference-type easing state: the Canvas draw mutates it every frame.
    /// A value-type @State write there would publish mid-render.
    final class EaseState {
        var amps: [Float] = []
        var lastFrame: Date?
        /// The loading clock, advanced by each frame's own step while the
        /// pulse runs. The spin clock ticks in coarse steps (about 14 per
        /// second), so reading it directly made the beat jump; this clock
        /// starts at the spin value and then moves with the 30 fps frames.
        var loadTime: Double?
        var wasLoading = false
        /// The eased loading height. It chases the heartbeat height with
        /// the same kind of exponential ease the voice rows use, so a
        /// beat grows and settles instead of snapping between rows.
        var loadHeight: Double = 0
    }
    @State private var ease = EaseState()

    static let pitch: CGFloat = 4.5
    static let dotSide: CGFloat = 3.1
    /// Seven rows (three each way) on the fixed pitch.
    static var height: CGFloat { CGFloat(2 * MenuBarIcon.dotWaveMaxHalf) * pitch + dotSide }

    /// The loading pulse runs only while transcribing or cleaning up.
    /// This matches the menu-bar icon's processing phases exactly.
    /// The name is historic: it gates the loading animation, not a curve.
    static func showsLoadingCurve(phase: DictationController.Phase) -> Bool {
        phase == .transcribing || phase == .transforming
    }

    /// One heartbeat cycle, in seconds: a tall beat, a shorter beat,
    /// then a rest. The shine sweeps once per cycle, so the two stay
    /// in step on every surface.
    static let heartbeatCycle: Double = 1.5
    /// The spin clock rate: `menuSpin` and the preview clock both
    /// advance at this many turns per second. Divide a spin value by
    /// this rate to get elapsed seconds for the pulse math.
    static let spinPerSecond: Double = 0.786

    /// Heartbeat strength (0...1) at `time` seconds. Two Gaussian
    /// beats sit in each cycle: a full beat near the start and a
    /// weaker beat just after it. The rest of the cycle stays near
    /// zero, so the line rests between beats. Non-finite time reads
    /// as the rest point.
    static func heartbeatPulse(time: Double) -> Double {
        guard time.isFinite else { return 0 }
        var phase = time.truncatingRemainder(dividingBy: heartbeatCycle)
        if phase < 0 { phase += heartbeatCycle }
        func beat(_ centre: Double, _ width: Double, _ height: Double) -> Double {
            let offset = (phase - centre) / width
            return height * exp(-offset * offset)
        }
        return min(1, beat(0.14, 0.12, 1) + beat(0.46, 0.12, 0.62))
    }

    /// Continuous lit height (0...2 rows each way) for the loading line
    /// at `time`. Unlike the rounded half-height, this value moves in
    /// small steps, so rows can fade in and out instead of popping.
    static func heartbeatHeight(time: Double) -> Double {
        heartbeatPulse(time: time) * 2
    }

    /// Lit half-height (0...2 rows each way) for the loading line at
    /// `time`. The tall beat reaches two rows, the shorter beat one
    /// row, and the rest sits on the centre row alone.
    static func heartbeatHalfHeight(time: Double) -> Int {
        Int(heartbeatHeight(time: time).rounded())
    }

    /// Strength (0...1) of one row of the loading line at a continuous
    /// `height`. The centre row reads full at every height. A side row
    /// fades in as the height grows past it and fades out as the height
    /// falls back, so a beat swells and settles with no hard edge.
    static func loadingRowStrength(row: Int, height: Double) -> Double {
        guard height.isFinite else { return row == 0 ? 1 : 0 }
        let past = height - Double(abs(row)) + 1
        return min(1, max(0, past))
    }

    /// Shine strength (0...1) for one column at `time`. A bright band
    /// travels from left to right once per heartbeat cycle and fades
    /// at both ends of the row. A single-column row takes the pulse
    /// alone, with no travel to show.
    static func shimmerBrightness(column: Int, columns: Int, time: Double) -> Double {
        guard columns > 1, time.isFinite else { return 0 }
        var progress = (time / heartbeatCycle).truncatingRemainder(dividingBy: 1)
        if progress < 0 { progress += 1 }
        let position = Double(column) / Double(columns - 1)
        let centre = -0.15 + 1.3 * progress
        let offset = (position - centre) / 0.18
        return exp(-offset * offset)
    }

    /// Dot strength (0...1) for one loading column at `time`: a grey
    /// base, lifted by the heartbeat and by the passing shine. The
    /// shine peak reads near full white; the resting line stays grey.
    static func loadingDotAlpha(column: Int, columns: Int, time: Double) -> Double {
        let base = 0.38 + 0.30 * heartbeatPulse(time: time)
            + 0.40 * shimmerBrightness(column: column, columns: columns, time: time)
        return min(1, max(0, base))
    }

    /// Contrast shaping. The soft-knee spectrum saturates whole voiced
    /// ranges near its ceiling, so raw targets read as a solid block.
    /// A power curve deepens the valleys between peaks. The frame peak
    /// is preserved (divided back out), so quiet speech keeps the height
    /// the loudness scaling gave it. Non-finite reads as zero.
    static func shapedAmps(_ amps: [Float]) -> [Float] {
        func clamped(_ value: Float) -> Float { value.isFinite ? min(max(value, 0), 1) : 0 }
        guard let peak = amps.map(clamped).max(), peak > 0 else { return amps.map { _ in 0 } }
        let gamma = 2.5
        let divisor = pow(Double(peak), gamma - 1)
        return amps.map { min(1, Float(pow(Double(clamped($0)), gamma) / divisor)) }
    }

    /// Spread eased amplitudes across the drawn columns. Linear between
    /// neighbours, clamped at both ends. Non-finite reads as zero.
    static func interpolatedAmps(_ amps: [Float], columns: Int) -> [Float] {
        guard columns > 0 else { return [] }
        guard !amps.isEmpty else { return [Float](repeating: 0, count: columns) }
        func clamped(_ value: Float) -> Float { value.isFinite ? min(max(value, 0), 1) : 0 }
        if amps.count == 1 { return [Float](repeating: clamped(amps[0]), count: columns) }
        return (0..<columns).map { col in
            let pos = (Double(col) + 0.5) / Double(columns) * Double(amps.count) - 0.5
            let lowIdx = max(0, min(amps.count - 1, Int(pos.rounded(.down))))
            let highIdx = min(amps.count - 1, lowIdx + 1)
            let frac = Float(max(0, min(1, pos - Double(lowIdx))))
            return clamped(amps[lowIdx]) * (1 - frac) + clamped(amps[highIdx]) * frac
        }
    }

    private var isRunning: Bool {
        switch phase {
        case .idle, .error: return false
        default: return true
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isRunning)) { timeline in
            Canvas { context, size in
                // Ease toward this frame's targets. Wall-time based, so the
                // shape matches the menu-bar icon on the same audio.
                let now = timeline.date
                let recording = phase == .recording && !paused
                let target = MenuBarIcon.dotWaveTargets(spectrum: data.bands.raw,
                                                        level: data.level,
                                                        recording: recording)
                let elapsed = ease.lastFrame.map { now.timeIntervalSince($0) } ?? (1.0 / 30.0)
                ease.lastFrame = now
                ease.amps = MenuBarIcon.easedDotWaveLevels(current: ease.amps, target: target, elapsed: elapsed)
                let columns = max(8, Int(size.width / Self.pitch))
                let drawn = Self.shapedAmps(Self.interpolatedAmps(ease.amps, columns: columns))
                let heights = MenuBarIcon.dotHalfHeights(drawn)
                let loading = Self.showsLoadingCurve(phase: phase)
                // Preview and demo surfaces never advance menuSpin (no
                // timers); derive the same spin rate from the timeline
                // clock there. Reduce Motion holds the line at its rest
                // point; the voice rows still ease, as the menu icon does.
                let useClockSpin = spinFromClock || controller?.isPreviewInstance == true
                let spin = useClockSpin ? now.timeIntervalSinceReferenceDate * Self.spinPerSecond
                    : (controller?.menuSpin ?? 0)
                // The pulse clock: start at the spin value when loading
                // begins, then advance by each frame's own step. Reading
                // the spin value on every frame made the beat move in
                // coarse ticks, because that clock updates about 14
                // times per second while this canvas draws at 30.
                let frameStep = min(max(elapsed, 0), 0.05)
                let loadTime: Double
                if reduceMotion {
                    loadTime = Self.heartbeatCycle * 0.72
                    ease.loadTime = nil; ease.wasLoading = false; ease.loadHeight = 0
                } else if loading {
                    if ease.wasLoading, let held = ease.loadTime {
                        loadTime = held + frameStep
                    } else {
                        loadTime = spin / Self.spinPerSecond
                        ease.loadHeight = Self.heartbeatHeight(time: loadTime)
                    }
                    ease.loadTime = loadTime; ease.wasLoading = true
                    // Ease the height toward the beat, as the voice rows
                    // ease: fast in, slower out, never a snap.
                    let targetHeight = Self.heartbeatHeight(time: loadTime)
                    let tau = targetHeight > ease.loadHeight ? 0.070 : 0.14
                    ease.loadHeight += (targetHeight - ease.loadHeight) * (1 - exp(-frameStep / tau))
                } else {
                    loadTime = spin / Self.spinPerSecond
                    ease.loadTime = nil; ease.wasLoading = false; ease.loadHeight = 0
                }
                let centreY = size.height / 2
                func dot(column: Int, row: Double, alpha: Double = 1, swell: Double = 1) {
                    // Snap origins to the half-point grid, as the icon does.
                    // A swelling dot grows from its own centre, so the
                    // snapped origin follows the drawn side.
                    let side = Self.dotSide * CGFloat(swell)
                    let originX = ((CGFloat(column) * Self.pitch + (Self.pitch - side) / 2) * 2).rounded() / 2
                    let originY = ((centreY + CGFloat(row) * Self.pitch - side / 2) * 2).rounded() / 2
                    let rect = CGRect(x: originX, y: originY, width: side, height: side)
                    context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)))
                }
                if loading {
                    // The heartbeat line takes the whole row: one flat
                    // line, one eased height for every column, one shine
                    // that sweeps across it. Each side row fades and
                    // swells in as the height grows past it, and fades
                    // out as it falls. The voice shape stays out of it.
                    for column in 0..<columns {
                        let alpha = Self.loadingDotAlpha(column: column, columns: columns, time: loadTime)
                        for row in -2...2 {
                            let strength = Self.loadingRowStrength(row: row, height: ease.loadHeight)
                            guard strength > 0.02 else { continue }
                            dot(column: column, row: Double(row),
                                alpha: alpha * strength, swell: 0.55 + 0.45 * strength)
                        }
                    }
                } else {
                    for column in 0..<columns {
                        let half = heights[column]
                        for row in -half...half { dot(column: column, row: Double(row)) }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

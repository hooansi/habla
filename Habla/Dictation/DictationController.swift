import Foundation
import AppKit
import SwiftUI
import AVFoundation
import Observation
import Accessibility

/// The heart of the app: orchestrates record -> transcribe -> (AI clean up) -> insert ->
/// save-to-history for a single dictation, and exposes observable state for the UI.
@MainActor
@Observable
final class DictationController {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case transforming
        case inserting
        case error(String)

        /// Single source of truth for the phase label, shared by the menu bar and the panel.
        /// The busy phases pull from small pools of fun variations - a fresh one per session
        /// (stable within a session so the label never flickers mid-thought).
        var userFacingLabel: String {
            switch self {
            case .idle: return String(localized: "Ready")
            case .recording: return Phase.pick(Phase.listeningLines)
            case .transcribing: return Phase.pick(Phase.transcribingLines)
            case .transforming: return Phase.pick(Phase.transformingLines)
            case .inserting: return Phase.pick(Phase.insertingLines)
            case .error(let message): return message
            }
        }

        static let listeningLines = [String(localized: "Listening…"), String(localized: "All ears…"), String(localized: "Go ahead, yap…"), String(localized: "Hearing you out…")]
        static let transcribingLines = [String(localized: "Transcribing…"), String(localized: "Deciphering the yap…"), String(localized: "Untangling the words…"),
                                        String(localized: "Writing it all down…"), String(localized: "Catching every word…")]
        static let transformingLines = [String(localized: "Cleaning up…"), String(localized: "Reading the room…"), String(localized: "Polishing the yap…"),
                                        String(localized: "Making you sound great…"), String(localized: "Dotting the i's…")]
        static let insertingLines = [String(localized: "Inserting…"), String(localized: "Delivering the goods…"), String(localized: "Sliding it in place…")]

        /// One variation per dictation: reseeded when a session starts, constant until the next.
        nonisolated(unsafe) static var sessionSeed = 0
        static func pick(_ pool: [String]) -> String { pool[sessionSeed % pool.count] }
    }

    private(set) var phase: Phase = .idle {
        didSet { announceTransition(from: oldValue, to: phase) }
    }

    /// A second controller built only to drive the in-app pop-up previews (Dictation and
    /// Quick Edit pages): it looks like a live recording to the panel views, never arms
    /// audio, never inserts, makes no announcements, and its transport is inert.
    private(set) var isPreviewInstance = false
    func configureForPreview(liveText: String) {
        isPreviewInstance = true
        panelIsPresented = true
        self.liveText = liveText
        phase = .recording
        resetPreviewElapsed()
    }
    /// Restart the elapsed clock for a fresh stage show. Preview
    /// instances reuse one controller across shows, so the clock must
    /// restart at each show. Real sessions set the clock at recording
    /// start and never call this.
    func resetPreviewElapsed() {
        guard isPreviewInstance else { return }
        sessionStart = Date()
        pausedAccumulated = 0
        pauseStartedAt = Date()
    }
    func setPreviewLiveText(_ text: String) {
        guard isPreviewInstance else { return }
        liveText = text
    }
    #if DEBUG
    /// Marketing staging: show a chosen mode as the current chip on the preview panel.
    func setPreviewMode(_ mode: Mode) {
        guard isPreviewInstance else { return }
        activeMode = mode
    }
    #endif
    /// The onboarding demo walks the real panel through its stages: recording (live wave),
    /// transcribing (the wave winds into the ring), and back.
    func setPreviewPhase(_ newPhase: Phase) {
        guard isPreviewInstance, phase != newPhase else { return }
        phase = newPhase
    }
    private(set) var liveText: String = ""
    /// When the loud-room notice last went out; at most once every ten minutes.
    private var loudRoomNoticeAt: Date?
    private(set) var level: Float = 0
    /// Rolling window of real microphone levels (one entry per audio buffer), oldest first.
    /// This is what the panel's waveform draws, so it moves with actual input, not a timer.
    private(set) var levelHistory: [Float] = []
    /// True while the recording panel is playing its close choreography: the expanded
    /// layout fades its transcript/bottom bar and leaves the wave to carry the exit.
    var panelIsClosing = false
    /// Set by cancel() just before dismissing: the panel's close choreography must join
    /// the wave's cancel farewell (flatten + pull to center), not the finished-session
    /// collapse into a ring that never formed. Read-and-cleared by RecordingPanel.hide().
    var closeIsCancel = false
    /// True from show() until the panel actually orders out (set by RecordingPanel).
    /// The condense latch reads it: releasing the latch while the panel is still on
    /// screen snapped the ring back into a full-width wave in front of the user.
    var panelIsPresented = false
    /// Insert Last in flight (menu bar): drives the button's spinner so the click has
    /// INSTANT feedback while the target app comes forward and the paste lands.
    var insertLastBusy = false
    static let levelHistoryLength = 48
    private(set) var activeMode: Mode
    private(set) var lastError: String?
    /// Inline error for the Utility scratchpad card after ITS session
    /// failed to start (QA6 M2). The error phase auto-clears and the
    /// card never rendered it, so a failed Dictate read as a clean
    /// Ready state. Set only for scratchpad starts; cleared by the
    /// next start attempt, so the card keeps the failure visible
    /// beside its retry button.
    private(set) var scratchpadError: String?
    /// Extra status shown during the finishing pipeline (.transcribing / .transforming) when
    /// something non-obvious is happening - loading the speech model, loading the cleanup model,
    /// or Auto reading context - so a slow step reads as progress instead of looking stuck (users
    /// were cancelling). nil = show the plain phase label.
    private(set) var statusDetail: String?
    /// True while recording is held (phase stays `.recording`, but audio is dropped).
    private(set) var isPaused = false
    /// Auto mode: a mid-dictation digit pick suspends auto routing for THIS session only.
    private var sessionAutoSuspended = false
    /// True when the frontmost app has an explicit mode binding: the binding wins
    /// over Auto routing for this session (QA4 M3).
    private var sessionAppBindingWins = false
    /// Live typing (experimental): when this session qualifies, newly FINALIZED words are typed
    /// at the cursor while dictation continues. `liveTypedText` is everything already typed, so
    /// finish() can deliver only the remainder and can never duplicate what's on screen.
    private var sessionLiveTyping = false
    private var liveTypedText = ""
    /// True for a dictation started from the in-app Utility scratchpad (not a global dictation), so
    /// the Utility card shows its inline recording UI ONLY for its own session and never lights up
    /// for a background global dictation. Cleared when the whole session ends.
    private(set) var isScratchpadSession = false
    /// True only while a picker file job runs. The panel reads it to
    /// show the mini pill for the whole job (QA7 L-b). Cancel reads it
    /// to name the abandonment (QA7 L-c).
    private(set) var isFileTranscription = false
    /// Identity of the in-flight Utility file job. The gate is thread
    /// safe. The stage races poll it from detached tasks. A Utility job
    /// sets no phase and no panel. It runs on its own engine. The busy
    /// guard in `cancel()` cannot see it (QA8). The gate gives `cancel()`
    /// a second entry that reaches the job.
    private let utilityFileJobGate = UtilityFileJobGate()
    /// Liveness for the picker file job (transcribeFile). Same gate
    /// shape as the Utility job. `cancel()` abandons it, so pass loops
    /// stop between passes (QA13). One picker job runs at a time.
    private let pickerFileJobGate = UtilityFileJobGate()
    /// True while a Utility file job runs. Read from the gate, so the
    /// flag cannot drift from the job identity.
    var isUtilityFileTranscribing: Bool { utilityFileJobGate.isActive }
    /// History records currently being regenerated (drives the row spinner), and the last one
    /// that just finished (drives the brief green "updated" flash in History).
    private(set) var regeneratingIDs: Set<UUID> = []
    private(set) var lastRegeneratedID: UUID?
    /// Drives the menu bar mark's recording pulse. A low-rate timer flips this only while
    /// recording; a display-linked animation in the menu bar label would peg the CPU.
    private(set) var menuPulseLevel = 0.0
    /// Rotation for the menu bar's little processing spinner (advances only while transcribing or
    /// cleaning up). Unbounded; the renderer takes it mod 360.
    private(set) var menuSpin: Double = 0
    /// The app that was frontmost when recording began - the one the user is dictating into.
    /// finish() re-activates it before pasting so text lands there, not in whatever happens to
    /// be frontmost when transcription completes (a window the user clicked, or Habla).
    private var sessionTargetApp: NSRunningApplication?
    /// Every regular app the user brought forward during this session, newest last. A
    /// switch made while the microphone is open, or in the moment after the key is
    /// released, is the user's and is followed at once (the pre-read and the paste both go
    /// where they are now looking). An app that comes forward later, while the words are
    /// being transcribed, is not: a window that popped up during the decode used to catch
    /// the whole dictation.
    private var sessionActivations: [(app: NSRunningApplication, at: Date)] = []
    private var activationObserver: NSObjectProtocol?
    /// How long after the recording ends a switch still counts as the user's.
    private static let switchGraceAfterStop: TimeInterval = 2.5
    /// Quick edit: what the last dictation left on screen (and where), so a follow-up
    /// "scratch that" or "replace X with Y" can act on it instead of being typed.
    private var lastInsert: (text: String, date: Date, pid: pid_t?)?
    /// Forensics for the history record: what was actually delivered and how it went.
    private var sessionDelivered: String?
    private var sessionOutcome: String?
    private var sessionCleanupModel: String?
    /// True only when runCleanup accepted its output for the final text. History
    /// records usedAI from this flag, not from mode or engine availability: a
    /// GGUF cleanup counts, a discarded cleanup does not.
    private var sessionCleanupApplied = false
    /// Why the last cleanup fell back to the raw transcript. The preview and
    /// Transform cards show this reason. Nil when cleanup applied, or when
    /// the mode does not use AI at all. Live delivery ignores this value.
    private var sessionCleanupFallbackReason: String?
    /// The smart-insert surround read, started in parallel with AI cleanup.
    /// Live width of the compact layout's trailing control block, reported by the view -
    /// the panel's cancel pinch uses it to aim at the wave band's true center.
    var compactTrailingWidth: CGFloat = 120
    private var sessionSurroundTask: Task<InsertionContext.Surround, Never>?
    /// The stage stopwatch, per session: transcription / cleanup / delivery seconds.
    private var sessionWhisperSeconds: Double?
    private var sessionCleanupSeconds: Double?
    private var sessionDeliverySeconds: Double?
    private var sessionAutoVerdict: String?
    /// True when the dictation began with Habla itself frontmost - delivery falls back to the
    /// clipboard (see beginRecording for the crash rationale).
    private var sessionStartedFromSelf = false
    /// Whether the session's audio file outlives the session (user has history + audio saving on).
    /// The file itself is ALWAYS written while recording as the crash-recovery net.
    private var keepSessionAudio = false

    /// Set by AppDelegate to show/hide the floating panel.
    var onPresentPanel: (() -> Void)?
    var onDismissPanel: (() -> Void)?
    /// Fired when active recording begins/ends. AppDelegate uses these to arm the
    /// double-Escape cancel key only while the user is actually dictating.
    var onRecordingDidStart: (() -> Void)?
    var onRecordingDidStop: (() -> Void)?
    /// Fired at a start attempt, before the mic-permission await and the
    /// synchronous start prologue. AppDelegate arms the digit tap here so a
    /// digit in that window is swallowed instead of typed into the target
    /// app (QA5 M6). Escape stays armed at .recording as before.
    var onStartSession: (() -> Void)?

    /// The digit mode-switch tap and the Escape cancel key arm when the phase
    /// BECOMES .recording - the panel and its mode chips are on screen from
    /// that instant, while the speech session is still arming in the
    /// background (capture-first). Arming only once the session finished
    /// arming left a seconds-long window where a digit typed into the target
    /// app instead of switching modes, and Escape did nothing.
    static func armsRecordingHooks(phase: Phase, isPreviewInstance: Bool) -> Bool {
        phase == .recording && !isPreviewInstance
    }

    /// Fired when the whole pipeline returns to idle (after recording AND any processing). Used to
    /// keep the Escape cancel key armed through transcription/cleanup so a stuck run can be killed.
    var onDidBecomeIdle: (() -> Void)?
    /// Fired when a picker file job starts with its panel showing. A
    /// file job never passes through .recording, so the recording
    /// hooks never arm Escape for it; the app arms the cancel key
    /// here instead (QA8 L3).
    var onFileJobDidStart: (() -> Void)?
    /// Fired whenever the menu-bar icon's inputs change (phase, blink, spinner tick). AppDelegate
    /// redraws the NSStatusItem image directly in AppKit - deliberately NOT observation-driven, so
    /// the icon never creates SwiftUI render transactions in the system's glass menu bar.
    var onMenuStateChanged: (() -> Void)?

    private let settings: AppSettings
    private let modeStore: ModeStore
    private let vocabulary: VocabularyStore
    private let commands: CommandStore
    private let history: HistoryStore
    private let permissions: PermissionsManager
    private let models: ModelLibrary

    /// True while this session holds the system muffle. Released when the session ends.
    private var muffleActive = false
    /// Non-nil exactly while this session records through the Mac mic instead
    /// of the headset's (see MicSubstitution).
    private var sessionHeadset: MicSubstitution.Headset?
    private var sessionPeakLevel: Float = 0
    private let recorder = AudioRecorder()
    private let aiTransformer = FoundationModelsTransformer()
    /// Live FFT spectrum + level for the panel visualizer, read every display frame.
    let visualData = AudioVisualData(bands: 26)
    private var engine: WhisperEngine?

    private var sessionStart = Date()
    private var sessionMode: Mode
    private var sessionBundleID: String?
    private var sessionAudioFileName: String?
    private var context = TransformContext()
    private var isFinishing = false
    /// When set, the next completed dictation is delivered here (the Utility hub's in-app
    /// scratchpad) instead of being typed into another app, and the floating panel is suppressed.
    private var scratchpadSink: ((String) -> Void)?
    private var autoStopMonitor: Task<Void, Never>?
    private var errorResetTask: Task<Void, Never>?
    private var menuPulseTimer: Task<Void, Never>?
    /// Energy saver: unloads the cached speech/AI models after the configured idle time.
    private var modelCooldownTask: Task<Void, Never>?
    private var lastVoiceAt = Date()
    /// Wall-clock time spent paused this session, subtracted from the hard length cap and the
    /// saved duration so both count only the audio we actually captured.
    private var pausedAccumulated: TimeInterval = 0
    /// When the mic actually stopped. History durations (and the words-per-minute stat built
    /// on them) use this, so transcription/AI time can never inflate speaking time.
    private var recordingEndedAt: Date?
    private var pauseStartedAt = Date()

    /// Monotonic id for the current dictation. Bumped by start() and cancel() so a
    /// finishing Task can tell if the session it belongs to was cancelled out from under it.
    private var sessionID = 0
    /// True while start()'s async prologue (mic prompt) runs before phase == .recording.
    private(set) var startInFlight = false
    /// Set when a push-to-talk key is released before recording has actually begun, so we
    /// can stop as soon as it does (otherwise a quick tap records forever).
    private var stopRequested = false

    init(settings: AppSettings, modeStore: ModeStore, vocabulary: VocabularyStore,
         commands: CommandStore, history: HistoryStore, permissions: PermissionsManager, models: ModelLibrary) {
        self.settings = settings
        self.modeStore = modeStore
        self.vocabulary = vocabulary
        self.commands = commands
        self.history = history
        self.permissions = permissions
        self.models = models
        let mode = modeStore.mode(withID: settings.activeModeID) ?? BuiltInModes.raw
        self.activeMode = Self.restingMode(autoContextMode: settings.autoContextMode, stored: mode)
        self.sessionMode = mode
    }

    var isRecording: Bool { phase == .recording }
    /// True from the start press until the session arms or fails.
    /// Status surfaces read Starting for this window. The phase
    /// already says recording during capture-first arm, and idle
    /// during the mic ask, so neither word alone is honest here.
    var isStarting: Bool { startInFlight }
    /// Seconds on the dictation clock. Held time does not count.
    var recordingElapsed: TimeInterval {
        guard phase != .idle else { return 0 }
        let held = pausedAccumulated + (isPaused ? Date().timeIntervalSince(pauseStartedAt) : 0)
        return max(0, Date().timeIntervalSince(sessionStart) - held)
    }
    var isBusy: Bool {
        switch phase {
        case .idle, .error: return false
        default: return true
        }
    }
    /// True while a stopped dictation is transcribing or being AI-cleaned (the finishing pipeline).
    /// A trigger-key press during this window must be IGNORED, never turned into a cancel - cancelling
    /// here silently discards the recording the user is waiting on. Deliberate cancel = Esc / panel.
    var isProcessing: Bool { isFinishing }
    private var isErrorPhase: Bool { if case .error = phase { return true }; return false }

    /// EVERY phase / live-text mutation goes through these, inside a no-animation transaction.
    /// These observables re-render views in the glass-heavy MAIN WINDOW (StatusStrip and friends);
    /// when the mutation arrives as an ANIMATED SwiftUI transaction, AppKit runs the layout under
    /// NSAnimationContext and macOS 26.5's DesignLibrary glass renderer can segfault mid-flush -
    /// the remaining crash surface when dictating with our own window focused. A non-animated
    /// transaction takes the plain layout path.
    private func setPhase(_ new: Phase) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { phase = new }
        // Dictation over (or never started): hand the mic tap back to a
        // wanted Settings meter, and restore the resting mode so no surface
        // keeps naming the finished session's resolved mode. Preview
        // instances must not touch either.
        if new == .idle, !isPreviewInstance {
            restoreRestingMode()
            InputLevelMonitor.shared.resume()
        }
        // Keep any loading/status detail during the finishing pipeline; clear it everywhere else.
        switch new {
        case .transcribing, .transforming: break
        default: statusDetail = nil
        }
    }

    private func setLiveText(_ new: String) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { liveText = new }
    }

    var statusText: String { phase.userFacingLabel }

    // MARK: Mode selection

    /// The mode every surface names at rest. With Auto routing on, "Auto" IS
    /// the active mode as far as the UI is concerned; the stored
    /// activeModeID keeps the user's last real mode for when Auto turns off.
    /// A running session may name its resolved mode instead (per-app
    /// override, one-off switch); idle always returns here, so the header,
    /// panel, and popover agree at rest and after relaunch.
    static func restingMode(autoContextMode: Bool, stored: Mode) -> Mode {
        autoContextMode ? BuiltInModes.auto : stored
    }

    private func restoreRestingMode() {
        activeMode = Self.restingMode(
            autoContextMode: settings.autoContextMode,
            stored: modeStore.mode(withID: settings.activeModeID) ?? BuiltInModes.raw)
    }

    func refreshActiveMode() {
        restoreRestingMode()
        if !settings.autoContextMode, settings.aiCleanupEnabled, activeMode.usesAI {
            aiTransformer.prewarm(instructions: activeMode.instructions)
        }
    }

    /// Deliberate selection (menus, panel): picking Auto turns Auto routing on; picking any real
    /// mode is an explicit manual choice, so Auto routing turns off.
    func selectMode(_ mode: Mode) {
        if mode.id == BuiltInModes.auto.id {
            settings.autoContextMode = true
        } else {
            settings.autoContextMode = false
            settings.activeModeID = mode.id
        }
        refreshActiveMode()
    }

    /// Modes offered by the panel / switcher (engaged only). When Auto mode is enabled it takes
    /// slot 1 everywhere (digit keys, menu bar numbering); everything else shifts down. When it's
    /// off it disappears from switchers but stays available on the Modes page and in Settings.
    var switchableModes: [Mode] {
        (settings.autoContextMode ? [BuiltInModes.auto] : []) + modeStore.allModes.filter(\.isEngaged)
    }

    /// Switch modes from the floating panel, mid-dictation included: the in-flight session
    /// adopts the new mode's AI cleanup, dictionaries, and output. (The transcription model
    /// and language can't change mid-session; they apply from the next dictation.)
    func switchMode(_ mode: Mode) {
        guard !isPreviewInstance else { return }   // preview panels are inert
        // Mid-dictation, with Auto on, a digit pick is a ONE-OFF override: this session uses the
        // chosen mode, Auto stays on for the next dictation. Digit 1 (Auto) restores routing.
        if isBusy, settings.autoContextMode {
            if mode.id == BuiltInModes.auto.id {
                sessionAutoSuspended = false
                activeMode = BuiltInModes.auto
            } else {
                sessionAutoSuspended = true
                sessionMode = mode
                activeMode = mode
            }
            return
        }
        selectMode(mode)
        if isBusy { sessionMode = mode }
    }

    func cycleMode() {
        // Only cycle through engaged modes; a mode turned off in its editor is skipped.
        let modes = switchableModes
        guard !modes.isEmpty else { return }
        let idx = modes.firstIndex { $0.id == settings.activeModeID } ?? -1
        selectMode(modes[(idx + 1) % modes.count])
    }

    // MARK: Recording lifecycle

    /// The primary control: while recording it stops and finishes; while transcribing, cleaning
    /// up, or inserting it CANCELS the in-flight work (pressing the key mid-process means "never
    /// mind"); otherwise it starts a new dictation.
    func toggle() {
        guard !isPreviewInstance else { return }   // preview panels are inert
        yapdiag("toggle: isRecording=\(isRecording) phase=\(phase.userFacingLabel) isFinishing=\(isFinishing)")
        if isRecording {
            stop()
        } else if isFinishing {
            // Transcription / AI cleanup is already running. A stray, double, or spammed press here
            // used to hit the `cancel()` branch and THROW AWAY the in-flight result - the recording
            // never got saved or inserted. Ignore it instead: the work finishes and lands normally.
            // Deliberate cancellation is still available via the panel's Stop/X or double-Escape.
            yapdiag("toggle: ignored press during \(phase.userFacingLabel); letting it finish")
            // Answer honestly while the work is stuck (QA13): a wedged
            // engine names itself and the restart route. The press still
            // does not cancel the in-flight result.
            if let reason = LlamaEngine.healthSnapshotNonBlocking().wedgedReason {
                flashStatus(Self.wedgedStatusText(reason: reason))
            }
        } else if isBusy || startInFlight {
            cancel()
        } else {
            // Warn now, not at stop time (QA13): recording still works
            // while the cleanup engine is wedged, and cleanup then fails
            // fast to the raw transcript.
            if let reason = LlamaEngine.healthSnapshotNonBlocking().wedgedReason {
                flashStatus(Self.wedgedStatusText(reason: reason))
            }
            start()
        }
    }

    func start() {
        guard !isPreviewInstance else { return }   // preview panels are inert
        modelCooldownTask?.cancel()
        yapdiag("start: phase=\(phase.userFacingLabel)")
        guard phase == .idle || isErrorPhase else { yapdiag("start: BAILED (phase not idle)"); return }
        // Release the Settings input meter's mic tap so our recorder owns the input alone.
        // Suspend, not stop: the meter stays wanted and resumes at idle, or a
        // dictation would kill it for the rest of the Settings visit.
        InputLevelMonitor.shared.suspend()
        lastError = nil
        scratchpadError = nil
        errorResetTask?.cancel()
        sessionID += 1
        startInFlight = true
        stopRequested = false
        isPaused = false
        recorder.isPaused = false
        // Arm the digit tap NOW, before the mic await below: a digit in
        // the start window must be swallowed, not typed into the target
        // app (QA5 M6). The mic-denied branch disarms it again.
        if Self.digitTapArmed(isPreviewInstance: isPreviewInstance, startInFlight: true, isRecording: false) {
            onStartSession?()
        }
        Task {
            let granted = await permissions.requestMicrophone()
            guard granted else {
                startInFlight = false
                onRecordingDidStop?()   // disarm the digit tap armed above; no session ran
                // A denial never prompts again. Open the pane where the
                // grant turns back on, and keep the visible error beside it.
                permissions.openMicrophoneSettings()
                let message = PermissionsManager.microphoneDeniedMessage
                if isScratchpadSession { scratchpadError = message }
                setError(message, autoClear: false)
                return
            }
            await beginRecording()
        }
    }

    private func beginRecording() async {
        // Frontmost app is a fast, sandbox-safe read; do it synchronously.
        let (appName, bundleID) = AccessibilityReader.frontmostApp()
        // Remember the app to paste back into. We must NEVER paste into our own window (synthesizing
        // a Cmd-V into our glass window is a CONFIRMED macOS 26.5 DesignLibrary crash), so when the
        // dictation starts with Habla frontmost - e.g. the user just opened the app and started
        // talking - the target is the app they were in BEFORE us. Only when there is truly nowhere
        // to paste does delivery fall back to the clipboard.
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier == Bundle.main.bundleIdentifier {
            sessionTargetApp = AppDelegate.shared?.previousApp()
            sessionStartedFromSelf = sessionTargetApp == nil
        } else {
            sessionTargetApp = front
            sessionStartedFromSelf = false
        }
        sessionActivations = []
        installActivationObserverIfNeeded()
        yapdiag("beginRecording: front=\(front?.localizedName ?? "nil") lastOther=\(AppDelegate.shared?.lastActiveOtherApp?.localizedName ?? "nil") target=\(sessionTargetApp?.localizedName ?? "nil") fromSelf=\(sessionStartedFromSelf)")
        let mode = modeStore.resolvedMode(activeID: settings.activeModeID,
                                          appBundleID: bundleID,
                                          overrides: settings.perAppModeOverrides)
        sessionMode = mode
        sessionAutoSuspended = false
        sessionAppBindingWins = !modeStore.autoRoutingApplies(autoContextMode: settings.autoContextMode,
                                                              appBundleID: bundleID,
                                                              overrides: settings.perAppModeOverrides)
        // Live typing now arms for EVERY insert-at-cursor session, including AI and Auto modes
        // (the old raw-only gate made the toggle appear to do nothing for anyone using Auto).
        // For AI sessions the stream is typed live and finish() reconciles: when cleanup changed
        // the text, the typed stream is backspaced away and the final version delivered.
        liveTypedText = ""
        sessionLiveTyping = settings.liveTyping && settings.autoInsert
            && mode.outputTarget == .insertAtCursor
            && !sessionStartedFromSelf && AXIsProcessTrusted()
        if sessionLiveTyping { yapdiag("live typing: armed for this session (AI=\(mode.usesAI || settings.autoContextMode))") }
        // With Auto routing on, the UI keeps saying "Auto"; sessionMode stays the resolved real
        // mode as the routing fallback. An explicit app binding wins over Auto, so the
        // UI names the bound mode instead.
        activeMode = (settings.autoContextMode && !sessionAppBindingWins) ? BuiltInModes.auto : mode
        sessionBundleID = bundleID
        // Selected-text is a synchronous Accessibility IPC that can stall on a busy target
        // app; read it off the main actor so it never delays the start of recording.
        context = TransformContext(
            appName: appName,
            selectedText: nil,
            clipboard: mode.includeClipboard ? NSPasteboard.general.string(forType: .string) : nil,
            userName: settings.userName)

        // If this session's cleanup runs on a GGUF, start loading it NOW, in parallel with the
        // recording, so the model is warm by the time transcription finishes. Loading at app
        // launch instead kept ~2GB resident for users who never touch an AI mode.
        if settings.aiCleanupEnabled, mode.usesAI || settings.autoContextMode {
            let cleanupID = resolvedLanguageModelID(for: mode)
            if cleanupID != "apple", let cleanupModel = models.model(id: cleanupID),
               cleanupModel.runtime == .llamaCpp,
               let cleanupURL = models.downloads.localURL(for: cleanupModel) {
                // After a cooldown eviction only the weights were being prewarmed; the
                // context build, shader compile and guardrail prefill (~1.4s) then landed on
                // the stop-to-paste path of the first dictation after idle. Do the full warm
                // whenever the model is not resident - it overlaps the user still talking.
                if LlamaEngine.isCached(modelPath: cleanupURL.path) {
                    LlamaEngine.prewarm(modelPath: cleanupURL.path)
                } else {
                    LlamaEngine.fullWarm(modelPath: cleanupURL.path)
                }
            }
        }
        // An explicit mic pick always wins over the Mac-mic rule (MicSubstitution).
        sessionPeakLevel = 0
        switch applyMicChoice() {
        case .normal:
            sessionHeadset = nil
        case .macMic(_, let headset):
            sessionHeadset = headset
            yapdiag("mic: using Mac microphone instead of \(headset.name) (music link kept)")
        }
        recorder.inputGain = Float(settings.inputGain)
        recorder.autoAmplify = settings.autoAmplifyInput
        recorder.reduceNoise = settings.reduceBackgroundNoise
        recorder.keepWarm = settings.keepMicWarm
        recorder.warmSeconds = settings.micWarmMinutes * 60
        // CALL RULE: another app captures the mic now (FaceTime, Zoom,
        // Teams, a browser call). Its voice unit owns the input route.
        // Capture direct, and leave playback alone for this session:
        // no muffle. See CallActivity.
        let callPlan = CallActivity.plan(otherCaptureActive: CallActivity.isOtherAppCapturingInput())
        recorder.preferDirectCapture = callPlan.preferDirectCapture
        if callPlan.suppressPlaybackInterference {
            yapdiag("call: another app captures the microphone (\(CallActivity.otherAppNames().joined(separator: ", "))) - direct capture, playback left alone")
        }
        // The FFT/spectrum pipeline only feeds the waveform visualizers. When no visualizer can
        // be on screen this session, skip the per-buffer analysis entirely. Start-time gate on
        // purpose: the tap captures the callback by value, so a mid-session change couldn't take
        // effect anyway. The disabled waveform style never keeps it on alone.
        var wantSpectrum = scratchpadSink != nil || settings.showRecordingPanel || settings.menuBarIconStyle == .waveform
        #if DEBUG
        wantSpectrum = wantSpectrum || fakeMic != nil
        #endif
        if wantSpectrum {
            recorder.onSpectrum = { [weak self] bands in
                guard let self else { return }
                #if DEBUG
                if let fake = self.fakeMic { self.visualData.bands = fake.spectrum; return }
                #endif
                self.visualData.bands = bands
            }
        } else {
            recorder.onSpectrum = nil
        }
        let locale = mode.localeIdentifier ?? settings.localeIdentifier
        let engine = makeEngine(for: mode)
        self.engine = engine

        setLiveText("")
        level = 0
        levelHistory = Array(repeating: 0, count: Self.levelHistoryLength)
        setPhase(.recording)
        sessionStart = Date()
        recordingEndedAt = nil
        sessionDelivered = nil
        sessionOutcome = nil
        sessionCleanupModel = nil
        sessionCleanupApplied = false
        sessionCleanupFallbackReason = nil
        sessionSurroundTask = nil
        sessionWhisperSeconds = nil
        sessionCleanupSeconds = nil
        sessionDeliverySeconds = nil
        sessionAutoVerdict = nil
        Phase.sessionSeed &+= 1   // fresh fun-label variation each dictation
        // Muffle always, with one exception: a live call. It applies on
        // any output and with any mic, Mac mic included. Playback never
        // pauses. Muffle leads the mic, so a Bluetooth link drops onto
        // dull sound. During a call the call plan suppresses the muffle:
        // the call owns playback for this session. See CallActivity.
        // From here the session is live: a cold muffle chain must not spend
        // its first tap (and TCC prompt) under the panel. See SystemMuffle.
        SystemMuffle.shared.dictationActive = true
        if !callPlan.suppressPlaybackInterference {
            muffleActive = SystemMuffle.shared.engageIfNeeded()
            if muffleActive {
                let sidAtEngage = sessionID
                try? await Task.sleep(nanoseconds: UInt64(SystemMuffle.leadSeconds * 1_000_000_000))
                guard sidAtEngage == sessionID else {
                    muffleActive = false
                    SystemMuffle.shared.dictationEnded()
                    startInFlight = false
                    return
                }
            }
        }
        lastVoiceAt = Date()
        pausedAccumulated = 0

        // ALWAYS record the session to disk (.caf streams incrementally, so a crash mid-sentence
        // leaves a readable file): this is the crash-recovery net. If the user has audio saving
        // off, the file is deleted at every CLEAN end of the session - it only ever survives an
        // actual crash, where the next launch recovers and then discards it.
        keepSessionAudio = settings.saveHistory && settings.saveAudio
        let audioName = AudioStore.newFileName()
        sessionAudioFileName = audioName
        let audioURL: URL? = AudioStore.url(for: audioName)

        if settings.playSounds { Sound.playStart() }
        // The Utility hub scratchpad shows its own inline waveform, so skip the floating panel.
        if settings.showRecordingPanel, scratchpadSink == nil, case .recording = phase {
            // A cancel racing the arm sequence must not re-present a panel that the
            // cancel just dismissed - nobody would ever dismiss it again (stuck pill).
            onPresentPanel?()
        }

        if mode.includeSelectedText || settings.autoContextMode {
            let sid = sessionID
            Task.detached(priority: .userInitiated) { [weak self] in
                let selected = AccessibilityReader.focusedSelectedText()
                await MainActor.run { [weak self] in
                    guard let self, self.sessionID == sid else { return }
                    self.context.selectedText = selected
                }
            }
        }

        let sid = sessionID
        var failedAtRecorderStart = false
        do {
            // CAPTURE FIRST, WARM UP SECOND: the recorder starts immediately - waveform moving,
            // audio rolling - while the speech session arms in parallel. Buffers that arrive
            // before the session is ready are held in `pending` and flushed in afterwards, so
            // the first words are never lost to engine warm-up.
            let pending = PendingAudio()
            let recorderBuffer: (AVAudioPCMBuffer) -> Void = { [weak engine] buffer in
                if pending.gate(buffer) { engine?.append(buffer) }
            }
            let recorderLevel: (Float) -> Void = { [weak self] rawLevel in
                guard let self, !self.isPaused else { return }   // ignore any late tap that lands after pause()
                // Publish-time NaN/Inf guard: `level` is @Observable state read by several views;
                // a non-finite value here becomes a bogus CGFloat in the view graph.
                var level = rawLevel.isFinite ? min(max(rawLevel, 0), 1) : 0
                #if DEBUG
                if let fake = self.fakeMic { level = fake.level }
                #endif
                if level > self.sessionPeakLevel { self.sessionPeakLevel = level }
                self.level = level
                self.visualData.level = level
                self.levelHistory.append(level)
                if self.levelHistory.count > Self.levelHistoryLength { self.levelHistory.removeFirst() }
                if level > 0.12 { self.lastVoiceAt = Date() }
            }
            // NEVER start the audio engine on the main thread: AVAudioEngine.start() is
            // synchronous and has been seen HANGING inside CoreAudio (frozen app, End button
            // dead, sample shows the main thread parked in engine start). Run it detached with
            // its own timeout; on timeout the session fails visibly and the next one gets a
            // fresh engine, while the UI stays alive throughout.
            // BUDGETS (QA8): the recorder enforces a prepare budget and a start
            // budget per attempt. A retry that succeeds inside its own budgets
            // is accepted even when total time passes the old 5 s mark. The
            // outer timeout is the recorder total budget. It only releases
            // the UI on a truly wedged arm. On throw or timeout the failed-arm
            // cleanup releases the route; stop() alone returned at once when
            // no session went live and left the tossed engine running.
            let recorder = self.recorder
            do {
                try await Self.withArmTimeout(seconds: AudioRecorder.armTotalBudgetSeconds) {
                    try await Task.detached(priority: .userInitiated) {
                        try recorder.start(onBuffer: recorderBuffer, onLevel: recorderLevel, writeTo: audioURL)
                    }.value
                }
            } catch {
                recorder.cleanupFailedArm()   // release the failed/timed-out route; next start gets a fresh engine
                failedAtRecorderStart = true
                throw error
            }
            yapdiag("beginRecording: recorder LIVE (capture-first), arming speech session…")
            // DEAD-ROUTE WATCHDOG: a session's input route can come up delivering buffers of pure
            // zeros for its entire life. If no genuine signal arrives quickly, rebuild the
            // recorder on a brand-new engine WITHOUT ending the session.
            Task { [weak self] in
                guard let self else { return }
                // Noise reduction outputs PURE ZEROS during silence, so under it this
                // watchdog needs a LONGER fuse (a quiet first second is normal) - but it
                // must still exist: with it fully disabled, a genuinely dead route after
                // long uptime left the app PERMANENTLY deaf (caught live: "Listening..."
                // with a flat wave, all-zero buffers, no rescue).
                // (Voice processing is permanently off, so silence never means a VP gate
                // is eating the signal - a short fuse is safe on every route now.)
                let fuse = 1.0
                if await self.recorder.waitUntilLive(timeout: fuse) { return }
                guard sid == self.sessionID, self.phase == .recording, !self.isPaused else { return }
                // Rescue INSTANTLY on the plain route: skip voice processing for the
                // rebuild (enabling it costs 1-2s of deafness), and do NOT poison the
                // next session - the fresh engine here is the whole fix.
                self.recorder.reduceNoise = false
                yapdiag("beginRecording: route DEAD after \(fuse)s (all-zero buffers); rebuilding engine")
                self.recorder.stop()
                do {
                    // Keep writing the SAME session file: crash recovery and saved-audio
                    // history must cover the rescued remainder, not reference a stub.
                    try self.recorder.start(onBuffer: recorderBuffer, onLevel: recorderLevel,
                                            writeTo: audioURL, forceFreshEngine: true)
                    if await self.recorder.waitUntilLive(timeout: 2.5) {
                        yapdiag("beginRecording: rebuilt route is LIVE")
                    } else {
                        yapdiag("beginRecording: rebuilt route STILL dead")
                        self.flashStatus(String(localized: "The microphone isn't delivering audio. Try again, or pick another input in Settings."))
                    }
                } catch {
                    yapdiag("beginRecording: dead-route rebuild failed: \(error)")
                }
            }
            // STALL WATCHDOG: a live route can also stop delivering audio partway through a
            // dictation, with no device change, no error, and the microphone still running
            // (2026-10-13 23:26: five minutes of "Listening..." and nothing captured, so the
            // text ended mid-sentence). Two seconds without a single buffer while not paused
            // means the capture is gone: rebuild it in place, keep the same session, and say
            // so on the pop-up.
            Task { [weak self] in
                var rescues = 0
                while true {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self, sid == self.sessionID, self.phase == .recording else { return }
                    guard !self.isPaused, let quiet = self.recorder.secondsSinceLastBuffer, quiet > 2.0 else { continue }
                    yapdiag("recorder: STALL - no audio from the microphone (\(self.recorder.stallReport))")
                    guard rescues < 3 else {
                        self.flashStatus(String(localized: "The microphone stopped sending audio. Stop and start the dictation again."))
                        return
                    }
                    rescues += 1
                    let recovered = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                        self.recorder.recoverStalledCapture { done.resume(returning: $0) }
                    }
                    guard sid == self.sessionID, self.phase == .recording else { return }
                    yapdiag("recorder: stall rescue \(rescues) \(recovered ? "rebuilt the capture" : "FAILED")")
                    self.flashStatus(recovered
                        ? String(localized: "The microphone stopped sending audio, so Habla restarted it. Check the last few words.")
                        : String(localized: "The microphone stopped sending audio. Stop and start the dictation again."))
                    if !recovered { return }
                }
            }
            // Arm timeout: beginSession can hang FOREVER when audio input is broken (seen live:
            // no mic attribution -> SpeechAnalyzer never returns, startInFlight stuck true, the
            // app reads as crashed/frozen while every keypress logs a useless stop()). 12s is
            // far beyond any legitimate cold start; after that, fail visibly instead.
            try await Self.withArmTimeout(seconds: 12) {
            try await engine.beginSession(localeIdentifier: locale) { [weak self] update in
                Task { @MainActor in
                    guard let self else { return }
                    self.setLiveText(update.combined)
                    // Live typing: type only NEWLY FINALIZED text (volatile guesses still change,
                    // so they never touch the target app). Only clean prefix growth is typed; a
                    // revision of already-typed text stops further live output for the session -
                    // what's on screen stays, and finish() reconciles without duplicating.
                    if self.sessionLiveTyping, self.isRecording, !self.isPaused {
                        // Whisper only ever streams VOLATILE text (finalized arrives at the very
                        // end), so live typing follows whichever stream exists - typing new words
                        // as they come and backspacing the tail when the engine revises a guess.
                        var stream = update.finalized.isEmpty ? update.volatile : update.finalized
                        let windowed = stream.hasPrefix("\u{2026}")
                        if windowed { stream.removeFirst() }   // preview-window ellipsis
                        let typed = self.liveTypedText
                        if windowed, !stream.isEmpty {
                            // The preview WINDOW slid: older sentences fell out of `stream`, so a
                            // plain diff would "delete" them off screen. Align instead: find the
                            // longest tail of what's typed that starts this window, and APPEND
                            // only what's new. Never deletes earlier text.
                            var overlap = min(typed.count, stream.count)
                            while overlap > 0, !typed.hasSuffix(String(stream.prefix(overlap))) { overlap -= 1 }
                            let delta = String(stream.dropFirst(overlap))
                            if !delta.isEmpty, overlap > 0 || typed.isEmpty {
                                self.liveTypedText = typed + delta
                                TextInserter.typeLive(delta)
                            }
                        } else if !stream.isEmpty, stream != typed {
                            let common = zip(typed, stream).prefix(while: { $0 == $1 }).count
                            let deletes = typed.count - common
                            if deletes > 24 {
                                // NEVER eat earlier sentences: whisper's preview window slides
                                // (older text drops out of it), so a big "revision" is usually
                                // the window moving, not the words changing. Anything beyond a
                                // small tail correction freezes live output; finish() reconciles
                                // once with the real final text.
                                yapdiag("live typing: large revision (\(deletes) chars); freezing live output")
                                self.sessionLiveTyping = false
                            } else {
                                if deletes > 0 { TextInserter.deleteBackward(count: deletes) }
                                let delta = String(stream.dropFirst(common))
                                self.liveTypedText = stream
                                if !delta.isEmpty { TextInserter.typeLive(delta) }
                            }
                        }
                    }
                }
            }
            }
            // cancel() bumped sessionID while beginSession was awaiting: this session is dead.
            // The recorder is ALREADY capturing (capture-first), so it must be stopped here too.
            guard sid == sessionID else {
                yapdiag("beginRecording: session cancelled during prologue, aborting")
                startInFlight = false
                recorder.stop()
                muffleActive = false; SystemMuffle.shared.dictationEnded()
                await engine.cancel()
                if self.engine === engine { self.engine = nil }
                return
            }
            // Session armed: flush everything captured while it warmed up, then go direct.
            let queued = pending.arm()
            for buffer in queued { engine.append(buffer) }
            yapdiag("beginRecording: session armed; flushed \(queued.count) buffered chunks")
            startAutoStopMonitor()
            startInFlight = false
            // onRecordingDidStart fired when the phase became .recording
            // (announceTransition): the Escape/digit hooks have been armed
            // since the panel appeared, not only now that the session is armed.
            // Recording is live and the file is filling: drop the crash-recovery marker so a
            // sudden quit can be recovered on the next launch.
            writeRecoveryMarker(RecoveryMarker(audioFileName: audioName, startedAt: sessionStart,
                                               modeID: sessionMode.id, localeIdentifier: locale))
            yapdiag("beginRecording: ARMED (recorder running=\(recorder.isRunning))")
            announce(String(localized: "Listening"))
            // A push-to-talk key released during the async prologue lands here.
            if stopRequested { stopRequested = false; stop() }
        } catch {
            yapdiag("beginRecording: THREW \(error)")
            startInFlight = false
            muffleActive = false; SystemMuffle.shared.dictationEnded()
            recorder.stop()
            await engine.cancel()
            self.engine = nil
            clearRecoveryMarker()
            AudioStore.delete(sessionAudioFileName)
            sessionAudioFileName = nil
            // The recording hooks armed when the phase became .recording;
            // disarm them here or the digit tap would keep swallowing keys
            // into a dead session.
            onRecordingDidStop?()
            onDismissPanel?()   // unconditional: if the setting was toggled off mid-session, the panel must still go away
            // A failed start must not read as idle-ready (QA6 M2): keep
            // the error phase until the next attempt, name the failure
            // with its retry, and mirror it into the scratchpad card
            // when this session was the card's own.
            let message = Self.startFailureMessage(failedAtRecorder: failedAtRecorderStart,
                                                   rawMessage: Self.message(for: error))
            if isScratchpadSession { scratchpadError = message }
            setError(message, autoClear: false)
        }
    }

    /// Capture-first buffering: audio recorded while the speech session is still arming.
    /// The tap calls gate() on the audio thread; once the session is ready, arm() hands the
    /// backlog over exactly once and every later buffer flows straight through.
    private final class PendingAudio: @unchecked Sendable {
        private let lock = NSLock()
        private var buffers: [AVAudioPCMBuffer] = []
        private var armed = false

        /// Returns true when the buffer should go directly to the engine (session armed).
        func gate(_ buffer: AVAudioPCMBuffer) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if armed { return true }
            if buffers.count < 700 { buffers.append(buffer) }   // ~30s cap; beyond that, oldest-first is fine to drop
            return false
        }

        /// Mark the session live and return everything captured while it warmed up.
        func arm() -> [AVAudioPCMBuffer] {
            lock.lock(); defer { lock.unlock() }
            armed = true
            let queued = buffers
            buffers = []
            return queued
        }
    }

    /// Race `operation` against a wall clock. beginSession has no timeout of its own, and a
    /// hung one bricks the whole controller (startInFlight never clears).
    private static func withArmTimeout(seconds: Double, _ operation: @escaping () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TranscriptionError.unavailable(String(localized: "The microphone or speech engine didn't start. Check the Microphone permission in System Settings > Privacy, then try again."))
            }
            try await group.next()
            group.cancelAll()
        }
    }

    /// How long the mic stays open AFTER the stop key, so words spoken as/just after the
    /// press are not clipped. Mirrors the pre-roll that protects the first words. Kept short
    /// enough that it reads as "finishing", not lag.
    private static let trailingCaptureSeconds: Double = 0.4

    func stop() {
        guard !isPreviewInstance else { return }   // preview panels are inert
        yapdiag("stop: phase=\(phase.userFacingLabel) startInFlight=\(startInFlight) isFinishing=\(isFinishing) engine=\(engine != nil)")
        yapdiag("stop: levelHistory n=\(levelHistory.count) max=\(String(format: "%.2f", levelHistory.max() ?? 0)) min=\(String(format: "%.2f", levelHistory.min() ?? 0)) rawPeak=\(String(format: "%.4f", recorder.sessionPeakRawRMS))")
        // Key released before recording is FULLY armed: remember it and bail. This must be
        // checked BEFORE the phase guard - phase flips to .recording early in beginRecording's
        // async prologue, so a quick tap's release could land here with startInFlight still true
        // and run the whole stop path against a half-initialized session (endSession racing
        // beginSession, recorder.stop before recorder.start -> orphaned recorder). That race
        // segfaulted the audio engine (rc=139, caught in the live diagnostic trail).
        if startInFlight { stopRequested = true; return }
        guard phase == .recording else { return }
        guard !isFinishing, let engine else { return }
        isFinishing = true
        let sid = sessionID
        stopAutoStopMonitor()

        // IMMEDIATE UI teardown: the instant the stop key is pressed, collapse the panel and its
        // mode menu, update the menu-bar icon, and disarm the in-recording key taps. This is
        // DECOUPLED from the trailing audio capture below - the visuals must never wait out the
        // tail (they used to, so menus lingered ~0.4s after the press). Only the microphone
        // keeps running; everything the user SEES responds to the keypress now.
        onRecordingDidStop?()
        setPhase(.transcribing)
        announce(String(localized: "Transcribing"))

        Task {
            // SMART TRAILING CAPTURE (audio only): people finish a word right as - or a hair
            // after - they press the stop key, and cutting the mic on the keypress clipped those
            // last words. Hold only the MIC open for a short tail to cover the mismatch (the
            // pre-roll guards the START of a dictation the same way). But a FIXED tail is a dead
            // wait when you already stopped talking - the common case - which read as "slow". So
            // poll the live level and close the tail the instant speech drops off, measured
            // RELATIVE to how loud this dictation actually was (adapts to any room), capped at
            // trailingCaptureSeconds. Near-zero wait when you're done; full capture when a word
            // is still coming. A cancel during the tail bumps the sessionID and stops the
            // recorder itself, so we bail.
            if Self.trailingCaptureSeconds > 0, !isPaused {
                let talkingLevel = max(0.08, (levelHistory.suffix(40).max() ?? 0.5) * 0.35)
                let deadline = Date().addingTimeInterval(Self.trailingCaptureSeconds)
                // Already quiet at the keypress (the common case: the sentence ended a beat
                // ago) starts one tick in, so the floor is 75ms rather than a flat 100ms.
                var quietTicks = level < talkingLevel ? 1 : 0
                while Date() < deadline {
                    try? await Task.sleep(nanoseconds: 25_000_000)   // 25 ms
                    if level < talkingLevel { quietTicks += 1 } else { quietTicks = 0 }
                    if quietTicks >= 4 { break }                     // ~100 ms below your speaking level = done
                }
            }
            guard sid == sessionID, isFinishing else { return }
            recorder.stop()
            recordingEndedAt = Date()   // audio truly ends after the trailing tail
            // SMART-INSERT PRE-READ starts HERE, not at the cleanup stage. Hooking it to
            // cleanup meant any dictation that skips the AI pass - anything Auto routes to
            // "keep as spoken", or every dictation with post-transcription analysis off -
            // never read its surroundings at all, so smart insert silently did nothing
            // (caught in Safari: deliveries with no insertctx line whatsoever). Started at
            // stop it overlaps transcription as well, so it costs even less than before.
            if sessionSurroundTask == nil, settings.adaptToSurroundings,
               deliveryTargetIsFrontmost() {
                sessionSurroundTask = Task { @MainActor in await InsertionContext.readSurroundings(patient: true) }
            }
            if isPaused { pausedAccumulated += Date().timeIntervalSince(pauseStartedAt) }
            isPaused = false
            // If the speech model still has to load (cold Whisper context), say so - a slow first
            // transcribe used to look frozen. An engine with nothing to load reports nil.
            statusDetail = engine.modelLoadingDetail
            // OVERLAP: classify the committed prefix beside the tail decode (see
            // startEarlyVerdict). The verdict point below re-runs the deterministic
            // stages on the FULL text and only consumes this task when they still
            // don't settle it - a trailing directive or sign-off still wins.
            let earlyVerdict = startEarlyVerdict(engine: engine)
            do {
                // STAGE STOPWATCH: one line per stage so "where did the time go" is
                // answerable from the diagnostics alone.
                let stageClock = Date()
                // RAW SILENCE GATE: the AGC can amplify room dither into a
                // speech-shaped envelope that passes every post-gain check
                // (measured: 56 s of virtual-device silence transcribed to a
                // full invented paragraph). The raw pre-gain peak is the one
                // measure gain cannot fake: no voice ever reached it, so the
                // decode never runs and the empty result takes the existing
                // "Nothing heard" feedback path below.
                let raw: String
                let rawStats = recorder.rawLevelStats()
                // Carried into finish(): a gated (silent) stop records a
                // cancelled entry when archiving is on (QA5 B1), without
                // ever delivering or saving invented words.
                let silenceGateTripped = !Self.rawVoicePresent(rawStats)
                // Set when the transcription budget abandons the decode
                // (QA12). The empty result then takes the no-voice path
                // in finish(), with the timeout named and no delivery.
                var transcriptionAbandoned = false
                if silenceGateTripped {
                    yapdiag(String(format: "silence gate: no raw voice evidence (peak %.4f floor %.4f peak92 %.4f active %.1fs duration %.1fs densest %.2fs); transcription skipped",
                                     rawStats.peak, rawStats.floor, rawStats.peak92, rawStats.activeSeconds,
                                     rawStats.durationSeconds, rawStats.densestWindowActiveSeconds))
                    earlyVerdict?.cancel()
                    // Detached, never awaited (QA5 B1): preview teardown can
                    // stall for minutes behind a slow decode in a VM, and
                    // the gated finish below must still run - it records
                    // the cancelled entry and shows the error card. The
                    // cancel path already discards the engine this way.
                    Task { await engine.cancel() }
                    raw = ""
                } else {
                    // BOUNDED TRANSCRIPTION (QA12): endSession had no
                    // deadline, so one beam decode over noise could pin
                    // the phase at Transcribing with no progress line
                    // until the user pressed Escape. The budget scales
                    // with the clip, so a long dictation on slow
                    // hardware keeps its room. On expiry the race
                    // resolves at once and the abort flag stops the
                    // decode itself; its late result lands nowhere.
                    // Escape still wins through the session check
                    // below, exactly as before.
                    let clipSeconds = max(0, (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - pausedAccumulated)
                    let budget = Self.dictationTranscriptionBudgetSeconds(clipSeconds: clipSeconds)
                    yapdiag(String(format: "stage: whisper start clip=%.1fs budget=%.0fs", clipSeconds, budget))
                    switch await Self.budgetedOutcome(seconds: budget, work: { try await engine.endSession() }) {
                    case .value(let text):
                        raw = text
                    case .timedOut:
                        yapdiag(String(format: "stage: whisper TIMED OUT after %.0fs on a %.1fs clip; transcription abandoned, decode aborted", budget, clipSeconds))
                        transcriptionAbandoned = true
                        earlyVerdict?.cancel()
                        Task { await engine.cancel() }
                        raw = ""
                    case .cancelled:
                        yapdiag("stage: whisper cancelled by caller; transcription abandoned, decode aborted")
                        transcriptionAbandoned = true
                        earlyVerdict?.cancel()
                        Task { await engine.cancel() }
                        raw = ""
                    case .failed(let error):
                        throw error
                    }
                }
                let tWhisper = Date().timeIntervalSince(stageClock)
                sessionWhisperSeconds = tWhisper
                statusDetail = nil   // model is warm now; let the cleanup phase set its own detail
                yapdiag(String(format: "stage: whisper %.2fs", tWhisper))
                yapdiag("stop: endSession raw.len=\(raw.count) sid==cur:\(sid == sessionID)")
                guard sid == sessionID else { return }   // cancelled while finishing

                // A CODE, not prose: digits spoken one at a time ("one, three, five, seven, two,
                // one") go in as bare digits, with no mode, cleanup, or punctuation touching
                // them, so a verification code lands in its field cleanly.
                if let code = SpokenDigits.collapse(raw) {
                    yapdiag("digits: \(code.count) spoken digits -> \(code)")
                    earlyVerdict?.cancel()
                    sessionAutoVerdict = nil
                    await finish(sid: sid, raw: raw, final: code)
                    return
                }

                // AUTO MODE: pick the post-processor from what was said, where it's going, and
                // how the user asked. Signals, cheapest first: trailing spoken directive ->
                // heuristic text screen -> destination-app bias -> one-word AI tiebreak.
                var source = raw
                // Post-transcription analysis (the whole mode/AI system) is the master switch.
                // OFF = extremely rapid transcription: no Auto routing, no cleanup, raw verbatim.
                if settings.aiCleanupEnabled, settings.autoContextMode, !sessionAutoSuspended,
                   !sessionAppBindingWins,
                   !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var extras: [String] = []

                    // Trailing spoken directive ("... make that formal") is a command, not content.
                    if let (stripped, directive) = AutoContext.extractDirective(source) {
                        source = stripped
                        extras.append(directive)
                        yapdiag("auto: directive=\(directive)")
                    }

                    let verdict: AutoContext.Verdict
                    if let quick = AutoContext.screen(source) {
                        verdict = quick
                    } else if let bias = AutoContext.destinationBias(bundleID: sessionBundleID) {
                        verdict = bias
                        yapdiag("auto: destination bias from \(sessionBundleID ?? "?")")
                    } else {
                        setPhase(.transforming)
                        statusDetail = String(localized: "Reading the room…")
                        // The early task (started before the tail decode) classified the
                        // same first 400 characters this call would read; take its answer.
                        if let earlyVerdict {
                            verdict = await earlyVerdict.value
                            yapdiag("auto: verdict from early classify")
                        } else {
                            verdict = await classifyForAutoMode(source)
                        }
                        statusDetail = nil
                    }
                    guard sid == sessionID else { return }

                    var chosen: Mode
                    switch verdict {
                    case .email:   chosen = modeStore.mode(withID: BuiltInModes.email.id) ?? BuiltInModes.email
                    case .message: chosen = modeStore.mode(withID: BuiltInModes.rawTranscriptionID) ?? BuiltInModes.raw
                    case .note:    chosen = modeStore.mode(withID: BuiltInModes.note.id) ?? BuiltInModes.note
                    case .code:    chosen = modeStore.mode(withID: BuiltInModes.code.id) ?? BuiltInModes.code
                    case .cleanup:
                        // Auto's default pass repairs the transcript, it does NOT edit the user's
                        // voice: Clean Up's rewrite instructions are replaced with a conservative
                        // fix-what-was-misheard prompt.
                        chosen = modeStore.mode(withID: BuiltInModes.clean.id) ?? BuiltInModes.clean
                        chosen.instructions = AutoContext.conservativeCleanup
                    }
                    // The thinking pipeline, narrated: the pop-up says WHAT Auto detected and
                    // what it's doing about it, instead of a generic "cleaning up".
                    switch verdict {
                    case .email:   statusDetail = String(localized: "Email detected - formatting and signing\u{2026}")
                    case .message: statusDetail = String(localized: "Casual message detected - keeping it as spoken\u{2026}")
                    case .note:    statusDetail = String(localized: "Note detected - structuring it\u{2026}")
                    case .code:    statusDetail = String(localized: "Code comment detected - formatting for code\u{2026}")
                    case .cleanup: statusDetail = String(localized: "Cleaning up what was misheard - nothing rewritten\u{2026}")
                    }

                    // Formatting verdicts may change LAYOUT, never the user's wording or tone -
                    // unless the user explicitly spoke a directive, which takes precedence.
                    if verdict != .message, extras.isEmpty {
                        extras.append(AutoContext.preserveGuard)
                    }

                    // Letter-shaped text: carry the recipient into the formatting.
                    if verdict == .email, let name = AutoContext.recipient(in: source) {
                        extras.append("The recipient's name is \(name). Address them naturally.")
                    }
                    // A directive forces an AI pass even when the base verdict keeps words as spoken.
                    if !extras.isEmpty, !chosen.usesAI {
                        chosen = modeStore.mode(withID: BuiltInModes.clean.id) ?? BuiltInModes.clean
                    }
                    if chosen.usesAI {
                        chosen.includeSelectedText = true   // reply context captured at record start
                        extras.append("Write in the same language the user dictated. Do not translate.")
                        if context.selectedText?.isEmpty == false {
                            extras.append("The user is replying to the text they had selected (provided as reference). Write their message accordingly; output ONLY their message.")
                        }
                        chosen.instructions += "\n" + extras.map { "- " + $0 }.joined(separator: "\n")
                    }
                    sessionAutoVerdict = verdict.rawValue
                    yapdiag("auto: verdict=\(verdict.rawValue) mode=\(chosen.name) extras=\(extras.count) replyCtx=\(context.selectedText?.count ?? 0)")
                    sessionMode = chosen
                }

                var text = vocabulary.apply(to: source, dictionaryIDs: sessionMode.dictionaryIDs)
                // Spoken punctuation resolves BEFORE cleanup: the model sees "working now?"
                // rather than the words "question mark", which it treated as filler and
                // deleted (the "?" then never appeared). Everything else runs after.
                text = commands.apply(to: text, only: .punctuation)

                if settings.aiCleanupEnabled, sessionMode.usesAI, cleanupAvailable(for: sessionMode), !text.isEmpty {
                    // Cold GGUF load: tell the user what the wait is, so they don't cancel.
                    let cleanupID = resolvedLanguageModelID(for: sessionMode)
                    if cleanupID != "apple", let m = models.model(id: cleanupID), m.runtime == .llamaCpp,
                       let url = models.downloads.localURL(for: m), !LlamaEngine.isCached(modelPath: url.path) {
                        statusDetail = String(localized: "Loading the AI model (first time only)…")
                    }
                    setPhase(.transforming)
                    // Fallback kickoff: normally the read already started at stop (above).
                    // This covers paths that arrive at cleanup without a recording stop,
                    // such as regenerating an old dictation.
                    if sessionSurroundTask == nil, settings.adaptToSurroundings,
                       deliveryTargetIsFrontmost() {
                        sessionSurroundTask = Task { @MainActor in await InsertionContext.readSurroundings(patient: true) }
                    }
                    let cleaned = await runCleanup(text, mode: sessionMode, context: context)
                    guard sid == sessionID else { return }
                    if cleaned != text {
                        text = vocabulary.apply(to: cleaned, dictionaryIDs: sessionMode.dictionaryIDs)
                    }
                }
                // Spoken-symbol commands run LAST so an AI rewrite can't drop or reflow an emoji.
                text = commands.apply(to: text)
                if sessionMode.trimTrailingNewlines ?? settings.trimTrailingNewlines {
                    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                yapdiag("stop: raw=\(raw.prefix(90).debugDescription)")
        yapdiag("stop: final.len=\(text.count) -> finish")
                await finish(sid: sid, raw: raw, final: text, silenceGateTripped: silenceGateTripped,
                             transcriptionAbandoned: transcriptionAbandoned)
            } catch {
                earlyVerdict?.cancel()
                yapdiag("stop: THREW \(error)")
                guard sid == sessionID else { return }
                self.engine = nil
                isFinishing = false
                // Transcription failed but the app is alive: the error is surfaced right now, so
                // don't leave a recovery marker that would re-surface this session next launch.
                clearRecoveryMarker()
                if !keepSessionAudio { AudioStore.delete(sessionAudioFileName) }
                sessionAudioFileName = nil
                onDismissPanel?()   // unconditional: if the setting was toggled off mid-session, the panel must still go away
                setError(Self.message(for: error))
            }
        }
    }

    private func installActivationObserverIfNeeded() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.noteActivation(app)
        }
    }

    /// An app came forward during a session: follow it if the user did that while dictating
    /// or right after stopping, ignore it if it merely popped up during processing.
    private func noteActivation(_ app: NSRunningApplication) {
        guard isRecording || isBusy,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              app.activationPolicy == .regular, !app.isTerminated else { return }
        sessionActivations.append((app, Date()))
        let graceEnd = (recordingEndedAt ?? .distantFuture).addingTimeInterval(Self.switchGraceAfterStop)
        guard isRecording || Date() <= graceEnd else {
            yapdiag("target: \(app.localizedName ?? "?") came forward during processing - ignored, delivering to \(sessionTargetApp?.localizedName ?? "nil")")
            return
        }
        guard app.processIdentifier != sessionTargetApp?.processIdentifier else { return }
        yapdiag("target: following you to \(app.localizedName ?? "?") (\(isRecording ? "while dictating" : "right after stop"))")
        sessionTargetApp = app
        sessionBundleID = app.bundleIdentifier
    }

    /// Re-activate the app captured at record-start and wait (up to ~1.2s, via activate()) until it
    /// is actually frontmost, so a paste can't miss. No-op if we never had a target or it's already frontmost.
    /// Bring the session's target app forward. Returns false only when there IS a known target
    /// and it refused to come frontmost - the caller then falls back to the clipboard instead of
    /// pasting into whatever random window is in front.
    private func focusTargetApp() async -> Bool {
        guard let app = sessionTargetApp else { return true }
        // A terminated target can never come frontmost. Returning true here
        // pasted into whatever window happened to be in front instead.
        guard !app.isTerminated else { return false }
        return await activate(app)
    }

    /// Whether a paste may go out right now, as a pure pid decision. With a
    /// known target, exactly that app must be frontmost. Without one (the
    /// dictation started from our own window and no earlier app was found),
    /// any other app in front may receive it, but never Habla itself: a
    /// Cmd+V into our own window lands nowhere and was recorded as pasted.
    nonisolated static func canPaste(frontmostPID: Int32?, targetPID: Int32?, selfPID: Int32) -> Bool {
        if let targetPID { return frontmostPID == targetPID }
        guard let frontmostPID else { return false }
        return frontmostPID != selfPID
    }

    /// The app identity one History record carries. The resolved session
    /// target wins: it names the app the dictation was for, even when the
    /// session starts with Habla frontmost. The frontmost snapshot then
    /// says "Habla" for a delivery into TextEdit (QA15 L3). With no
    /// target, the fallback is the frontmost app captured at record
    /// start. The outcome field still says pasted or copied. This pair
    /// only names the destination.
    nonisolated static func recordAppIdentity(targetName: String?, targetBundleID: String?,
                                              fallbackName: String?, fallbackBundleID: String?) -> (appName: String?, bundleID: String?) {
        if targetName != nil || targetBundleID != nil {
            return (appName: targetName, bundleID: targetBundleID)
        }
        return (appName: fallbackName, bundleID: fallbackBundleID)
    }

    /// Whether delivery must send a fresh activation nudge to a known target
    /// before it posts keys, as a pure pid decision. Only a target that is NOT
    /// already frontmost gets the nudge (yield + activateIgnoringOtherApps):
    /// yielding to an already-frontmost app makes WindowServer deactivate and
    /// reactivate it asynchronously, and the target's key window is dead
    /// during that transition - keys posted then land nowhere (QA9 classic2
    /// lane: read keys landed, the paste 150 ms after the read did not; the
    /// palette path landed only because it posts ~45 ms after its nudge,
    /// before the transition lands). An already-frontmost target keeps the
    /// key window it has.
    nonisolated static func mustActivateBeforePost(frontmostPID: Int32?, targetPID: Int32?) -> Bool {
        guard let targetPID else { return false }
        return frontmostPID != targetPID
    }

    /// The History outcome for a delivery, mapped from what `deliver` actually
    /// did — never from the target/method guess. A clipboard-only method used
    /// to fall through both mappings and record "pasted" for text that was
    /// only copied (QA4 B1).
    nonisolated static func deliveredOutcomeString(_ delivery: TextInserter.DeliveryOutcome, method: InsertionMethod) -> String {
        switch delivery {
        case .inserted: return method == .type ? "typed" : "pasted"
        case .copied, .copiedNoPasteTarget: return "copied to clipboard"
        case .copiedNeedsAccessibility: return "failed: needs Accessibility, copied instead"
        }
    }

    /// The `finish()` outcome string, with its two failure causes named.
    /// `copiedForNoTarget` covers both the pre-delivery frontmost gate and a
    /// `.copiedNoPasteTarget` return from delivery itself.
    nonisolated static func finishOutcomeString(delivery: TextInserter.DeliveryOutcome, method: InsertionMethod,
                                                axFallback: Bool, copiedForNoTarget: Bool) -> String {
        if axFallback { return "failed: needs Accessibility, copied instead" }
        if copiedForNoTarget { return "failed: no paste target, copied instead" }
        return deliveredOutcomeString(delivery, method: method)
    }

    /// The History outcome after a re-insert (Insert Last, History Insert,
    /// the history palette) delivered the text again. Mapped from THAT
    /// delivery, never the finish-time guess: a record born
    /// clipboard-only must stop underclaiming once a paste lands
    /// (QA6 M1), and a delivery that only copied must never record as
    /// pasted (QA4 #100 direction, kept).
    nonisolated static func reinsertOutcomeString(_ delivery: TextInserter.DeliveryOutcome, method: InsertionMethod) -> String {
        if delivery == .copiedNoPasteTarget { return "failed: no paste target, copied instead" }
        return deliveredOutcomeString(delivery, method: method)
    }

    /// Whether `text` can insert anything. Whitespace-only text counts
    /// as empty: it carries no words (QA16 M1).
    nonisolated static func hasInsertableText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether `text` can copy anything. Same content rule as insert:
    /// whitespace-only text carries no words, so it copies nothing
    /// and must not clobber the clipboard (QA17 M1).
    nonisolated static func hasCopyableText(_ text: String) -> Bool {
        hasInsertableText(text)
    }

    /// Whether `text` can regenerate. Same content rule as copy:
    /// whitespace-only text carries no words, so Regenerate on it
    /// must not run cleanup or touch the clipboard (QA18 M1).
    nonisolated static func hasRegeneratableText(_ text: String) -> Bool {
        hasCopyableText(text)
    }

    /// The record after Regenerate. Only `finalText` and `usedAI`
    /// change. Regenerate stamps no delivery outcome. A cancelled
    /// record stays cancelled. A delivered record keeps its stamp
    /// (QA18 M1, QA16 policy).
    nonisolated static func regeneratedRecord(_ record: DictationRecord, finalText: String,
                                              usedAI: Bool) -> DictationRecord {
        var updated = record
        updated.finalText = finalText
        updated.usedAI = usedAI
        return updated
    }

    /// Write regenerated text to the clipboard, or write nothing.
    /// An empty source or an empty result writes nothing. The
    /// clipboard keeps what it holds (QA18 M1). Returns whether
    /// the clipboard was written.
    nonisolated static func writeRegeneratedToClipboard(sourceRawText: String, cleanedText: String,
                                                        setClipboard: (String) -> Void) -> Bool {
        guard hasRegeneratableText(sourceRawText), hasCopyableText(cleanedText) else { return false }
        setClipboard(cleanedText)
        return true
    }

    /// The record after a re-insert delivery stamps its outcome, or nil
    /// when this delivery must stamp nothing (QA16 M1). Empty text
    /// delivered nothing, so it stamps nothing. A cancelled record
    /// keeps its outcome: `cancelled` is a session fact, not a delivery
    /// attempt. Insert on a cancelled record with text still delivers
    /// the text; only the stamp is skipped. Delivered records stamp
    /// from THIS delivery (#107), legacy nil-outcome rows included.
    nonisolated static func reinsertStampedRecord(_ record: DictationRecord, delivery: TextInserter.DeliveryOutcome,
                                                  method: InsertionMethod, now: Date) -> DictationRecord? {
        guard hasInsertableText(record.finalText), record.isDelivered else { return nil }
        var stamped = record
        stamped.outcome = reinsertOutcomeString(delivery, method: method)
        stamped.deliveredAt = now
        return stamped
    }

    /// The duration a cancelled record stores. It freezes at the cancel
    /// instant (QA16 L1): the end of the take, not the end of the
    /// archive drain that saves the row.
    nonisolated static func cancelledRecordDuration(start: Date, paused: TimeInterval, endedAt: Date) -> Double {
        max(0, endedAt.timeIntervalSince(start) - paused)
    }

    /// The visible message for a failed session start. A recorder throw
    /// surfaces as a raw CoreAudio description (`kAUStartIO`) that names
    /// neither the microphone nor a way forward, so map it to the honest
    /// sentence with the retry. Session-arm failures keep their own
    /// message (the arm timeout already names the permission and retry).
    nonisolated static func startFailureMessage(failedAtRecorder: Bool, rawMessage: String) -> String {
        if failedAtRecorder {
            return String(localized: "The microphone couldn't start. Check that no other app is using it, then try again.")
        }
        return rawMessage
    }

    /// Whether `cancel()` archives the session to History instead of
    /// discarding it. A genuine mic session in recording or processing
    /// archives (QA5 B1: an Esc during transcription saves its entry too,
    /// as the panel and welcome copy promise). Scratchpad tool input
    /// never enters History.
    nonisolated static func shouldArchiveCancelled(recordCancelledDictations: Bool, phase: Phase,
                                                   hasEngine: Bool, isScratchpad: Bool) -> Bool {
        guard recordCancelledDictations, hasEngine, !isScratchpad else { return false }
        switch phase {
        case .recording, .transcribing, .transforming: return true
        case .idle, .inserting, .error: return false
        }
    }

    /// Whether an archived cancel writes its History row. Text plays no
    /// part on purpose (QA5 B1): a silent cancel drains to empty text and
    /// still records its badged entry. Recording is not delivering; no
    /// text goes to any app on this path.
    nonisolated static func shouldRecordCancelled(saveHistory: Bool, archiveCancelled: Bool) -> Bool {
        saveHistory && archiveCancelled
    }

    /// Whether a file job still owns the session. Cancel bumps the
    /// session id. A job with a stale id must not deliver or record
    /// (QA7 L-c).
    nonisolated static func fileJobStillLive(fileSession: Int, currentSession: Int) -> Bool {
        fileSession == currentSession
    }

    /// Whether Escape arms for a picker file job. The job shows its
    /// panel for the whole run, and the panel is the job's only
    /// surface, so Escape grabs only while that panel is up. With
    /// the panel setting off the job runs invisibly and Escape stays
    /// with the apps (QA8 L3).
    nonisolated static func escapeArmsForFileJob(isFileTranscription: Bool, panelIsPresented: Bool,
                                                 isBusy: Bool) -> Bool {
        isFileTranscription && panelIsPresented && isBusy
    }

    /// Whether a silence-gated stop records a cancelled History entry
    /// beside the no-save timing in `finish()` (QA5 B1). The gate still
    /// skips transcription, so no invented words are ever delivered or
    /// saved; the entry only proves the session ran and heard nothing.
    /// With the archive setting off this stays a true discard.
    nonisolated static func shouldRecordSilentCancelled(recordCancelledDictations: Bool, saveHistory: Bool,
                                                        isToolSession: Bool, silenceGateTripped: Bool) -> Bool {
        recordCancelledDictations && saveHistory && !isToolSession && silenceGateTripped
    }

    /// The digit-tap arming window (QA5 M6): armed from the start attempt
    /// through recording, so no digit leaks into the target app while the
    /// mic permission and start prologue run. Disarmed after stop, when
    /// the keyboard belongs to the user again. Preview panels never arm.
    nonisolated static func digitTapArmed(isPreviewInstance: Bool, startInFlight: Bool, isRecording: Bool) -> Bool {
        !isPreviewInstance && (startInFlight || isRecording)
    }

    /// Whether a swallowed digit switches modes. Only while recording:
    /// a digit in the start window is swallowed without effect, so it
    /// neither types into the document nor changes the stored mode.
    nonisolated static func digitSwitchApplies(isRecording: Bool) -> Bool {
        isRecording
    }

    /// The panel cancel control's label, matching what `cancel()` will do
    /// under the current setting (QA4 M1): with archiving on, the button
    /// must not promise a discard it does not perform.
    nonisolated static func cancelActionLabel(recordCancelledDictations: Bool) -> String {
        recordCancelledDictations
            ? String(localized: "Cancel and save to History")
            : String(localized: "Cancel and discard")
    }

    /// Bring `app` to the front and wait (up to ~1.2s, with re-nudges) until it actually is,
    /// so a paste/type can't miss. Returns true once it reads frontmost.
    /// The nudge fires even when `app` already reads frontmost: frontmost
    /// equality says nothing about key-window readiness after a dictation
    /// session, and the palette path (yield + activateIgnoringOtherApps)
    /// lands the same paste where a bare already-frontmost check posted keys
    /// into the void. Mirrors `AppDelegate.waitUntilFrontmost`.
    private func activate(_ app: NSRunningApplication) async -> Bool {
        func nudge() {
            // Cooperative activation (macOS 14+): hand activation over explicitly;
            // a bare activate() from the active app is refused, and a yield from
            // an inactive app is harmless. Always yield, always nudge.
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: app) }
            app.activate(options: [.activateIgnoringOtherApps])
        }
        guard Self.mustActivateBeforePost(
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            targetPID: app.processIdentifier) else { return true }
        nudge()
        for attempt in 0..<48 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                // Frontmost is necessary but not sufficient: give the key window a beat to
                // actually accept events before any keystroke is posted.
                try? await Task.sleep(nanoseconds: 60_000_000)
                return true
            }
            if attempt == 16 || attempt == 32 { nudge() }   // re-nudges
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    // MARK: Review before insert

    /// When the History record is written. A reviewed dictation is saved only
    /// on commit, with the edited text; a discarded review saves nothing.
    /// (Saving at finish time stored discarded text as a sent dictation.)
    enum HistorySaveTiming {
        case immediate, onReviewCommit, never
    }

    static func historySaveTiming(saveHistory: Bool, isToolSession: Bool,
                                  textIsEmpty: Bool, reviewHandled: Bool) -> HistorySaveTiming {
        guard saveHistory, !isToolSession, !textIsEmpty else { return .never }
        return reviewHandled ? .onReviewCommit : .immediate
    }

    /// Show the finished text in the floating review buffer. Return (or the Insert button)
    /// delivers the possibly-edited text into the app the user dictated into; Esc discards.
    /// `record` is the deferred History record (nil when history is off): commit
    /// saves it with the edited text, discard deletes the session audio instead.
    private func presentReview(_ text: String, target: OutputTarget, record: DictationRecord?) {
        let app = sessionTargetApp
        let method = sessionMode.insertionMethod ?? settings.insertionMethod
        let restore = settings.restoreClipboard
        let audioName = sessionAudioFileName
        let keepAudio = keepSessionAudio
        ReviewWindow.shared.present(text: text, appName: app?.localizedName, commit: { [weak self] edited in
            Task { @MainActor [weak self] in
                let trimmed = edited
                guard !trimmed.isEmpty else {
                    // Committing empty text is a discard: no record, no audio left.
                    AudioStore.delete(audioName)
                    if self?.sessionAudioFileName == audioName { self?.sessionAudioFileName = nil }
                    return
                }
                // Verify the target is actually frontmost before pasting. The
                // old fire-and-forget activateIgnoringOtherApps (a no-op
                // since macOS 14 when Habla itself is active) plus a fixed
                // sleep pasted into our own review window when activation
                // did not take, and History still recorded "pasted".
                var targetFrontmost = true
                if target != .clipboardOnly, method != .clipboardOnly {
                    if let app, !app.isTerminated {
                        targetFrontmost = await activate(app)
                    } else {
                        targetFrontmost = false
                    }
                }
                let outcome: TextInserter.DeliveryOutcome
                if targetFrontmost {
                    outcome = await TextInserter.deliver(trimmed, target: target, method: method, restoreClipboard: restore,
                                                         expectedFrontmostPID: app?.processIdentifier)
                } else {
                    TextInserter.setClipboard(trimmed)
                    outcome = .copiedNoPasteTarget
                    yapdiag("review: target app never came frontmost; text left on clipboard")
                }
                if outcome == .copiedNoPasteTarget {
                    self?.flashStatus(String(localized: "Couldn't paste there. Copied to clipboard."))
                } else if outcome == .copiedNeedsAccessibility {
                    self?.flashStatus(String(localized: "Copied — needs Accessibility to paste"))
                } else if outcome == .copied {
                    self?.announce(String(localized: "Copied to clipboard"))
                } else {
                    self?.announce(String(localized: "Inserted"))
                }
                if var record {
                    record.finalText = trimmed
                    record.deliveredText = trimmed
                    // From the actual delivery, never the method guess: a
                    // clipboard-only method records "copied", not "pasted".
                    record.outcome = Self.deliveredOutcomeString(outcome, method: method)
                    record.deliveredAt = Date()
                    self?.history.add(record)
                    if !keepAudio { AudioStore.delete(audioName) }
                } else {
                    AudioStore.delete(audioName)
                }
                if self?.sessionAudioFileName == audioName { self?.sessionAudioFileName = nil }
            }
        }, discard: { [weak self] in
            AudioStore.delete(audioName)
            if self?.sessionAudioFileName == audioName { self?.sessionAudioFileName = nil }
            self?.announce(String(localized: "Discarded"))
        })
    }

    // MARK: Quick edit ("scratch that" / "replace X with Y")

    private enum QuickEdit {
        case scratch
        case replace(from: String, to: String)
    }

    /// Recognize an utterance that is EXACTLY an edit phrase - never a sentence containing one,
    /// so ordinary dictation is never intercepted.
    private static func parseQuickEdit(_ utterance: String) -> QuickEdit? {
        var t = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".,!?".contains(last) { t.removeLast() }
        let lower = t.lowercased()
        let scratchPhrases = ["scratch that", "delete that", "undo that", "erase that",
                              "never mind", "nevermind", "forget that"]
        if scratchPhrases.contains(lower) { return .scratch }
        // "replace A with B" / "change A to B" - matched on the original text so B keeps its casing.
        if let regex = try? NSRegularExpression(pattern: "^(?:replace|change)\\s+(.+?)\\s+(?:with|to)\\s+(.+)$",
                                                options: [.caseInsensitive]),
           let m = regex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let fromRange = Range(m.range(at: 1), in: t), let toRange = Range(m.range(at: 2), in: t) {
            return .replace(from: String(t[fromRange]), to: String(t[toRange]))
        }
        return nil
    }

    /// If `utterance` is an edit phrase aimed at the text we just inserted (same app, within 30s),
    /// perform it in place and return true. Any doubt at all -> return false and the utterance is
    /// delivered normally.
    private func performQuickEdit(utterance: String) async -> Bool {
        guard let edit = DictationController.parseQuickEdit(utterance),
              let last = lastInsert,
              Date().timeIntervalSince(last.date) < 30,
              !last.text.isEmpty, last.text.count <= 600,
              sessionTargetApp?.processIdentifier == last.pid else { return false }
        if case .replace(let from, _) = edit,
           !last.text.lowercased().contains(from.lowercased()) {
            // The phrase parsed like an edit but doesn't refer to the last insert -
            // it's probably real content ("replace the filter with a new one"). Deliver it.
            return false
        }
        guard await focusTargetApp() else { return false }
        switch edit {
        case .scratch:
            TextInserter.deleteBackward(count: last.text.count)
            lastInsert = nil
            announce(String(localized: "Scratched"))
            yapdiag("quickEdit: scratched \(last.text.count) chars")
        case .replace(let from, let to):
            guard let range = last.text.range(of: from, options: [.caseInsensitive, .backwards]) else { return false }
            let corrected = last.text.replacingCharacters(in: range, with: to)
            TextInserter.deleteBackward(count: last.text.count)
            TextInserter.typeLive(corrected)
            lastInsert = (text: corrected, date: Date(), pid: last.pid)
            announce(String(localized: "Replaced"))
            yapdiag("quickEdit: replaced '\(from)' -> '\(to)'")
            // Learn from it: a mishear the user fixes repeatedly becomes a suggested dictionary
            // entry, which then primes Whisper to hear it right in the first place.
            vocabulary.noteCorrection(from: from, to: to)
        }
        return true
    }

    private func finish(sid: Int, raw: String, final text: String, silenceGateTripped: Bool = false,
                        transcriptionAbandoned: Bool = false) async {
        // The user's own name, spelled the way they gave it, wins over the recognizer's guess
        // in a sign-off - in every mode, including raw transcription.
        let text = settings.userName.trimmingCharacters(in: .whitespaces).isEmpty
            ? text : Self.fixSignOffName(in: text, userName: settings.userName)
        yapdiag("finish: text.len=\(text.count) autoInsert=\(settings.autoInsert)")
        guard sid == sessionID else { return }   // cancelled: do not insert or record
        // No Inserting stage: delivery prep keeps the transcribing/cleaning
        // phase until the tail below goes idle. No readout can stick on
        // Inserting, and every busy-phase guard keeps working unchanged.
        // Scratchpad sessions (Quick Edit instructions, the Utility page) are TOOL INPUT,
        // not dictations: they must never enter History. Left recorded, an instruction
        // like "capitalize everything" became the "last dictation" - Insert Last pasted
        // it and Regenerate rewrote it.
        let isToolSession = scratchpadSink != nil
        // Hoisted: the History save at the tail reads it to defer reviewed
        // dictations (saved on commit, never on discard).
        var reviewHandled = false
        if let sink = scratchpadSink {
            // In-app scratchpad (Utility hub): hand the text to the view; never type into another app.
            scratchpadSink = nil
            sink(text)
            announce(text.isEmpty
                     ? (transcriptionAbandoned
                        ? Self.emptyTranscriptMessage(transcriptionAbandoned: true)
                        : String(localized: "Nothing heard"))
                     : String(localized: "Ready"))
        } else {
            let target: OutputTarget = (settings.autoInsert && !sessionStartedFromSelf)
                ? sessionMode.outputTarget : .clipboardOnly
            var quickEditHandled = false
            if !text.isEmpty, settings.quickEditDetection, target == .insertAtCursor,
               liveTypedText.isEmpty, AXIsProcessTrusted() {
                quickEditHandled = await performQuickEdit(utterance: text)
                if quickEditHandled { sessionOutcome = "voice quick edit" }
            }
            // Delivery found no editable focus (desktop, page with no input): the text
            // went to the clipboard instead. The closing announcement must not claim
            // "Inserted" for it.
            var copiedForNoTarget = false
            // Any non-inserted delivery (clipboard-only method, AX fallback,
            // drifted focus): the closing announcement must say so via the
            // paths below, never "Inserted".
            var deliveryLandedOnClipboard = false
            if !text.isEmpty, !quickEditHandled, settings.reviewBeforeInsert,
               target != .clipboardOnly, liveTypedText.isEmpty,
               // Long-only scope: short phrases auto-insert; the long ones - where a silent
               // wrong guess actually hurts - stop for a look first.
               !settings.reviewLongTextOnly || text.count >= 200 {
                reviewHandled = true
                sessionOutcome = "sent to review buffer"
                // Deferred History record: built now from this session's
                // forensics, saved by the review commit closure with the
                // edited text. Nil when history is off (timing .never).
                let reviewIdentity = Self.recordAppIdentity(
                    targetName: sessionTargetApp?.localizedName,
                    targetBundleID: sessionTargetApp?.bundleIdentifier,
                    fallbackName: context.appName,
                    fallbackBundleID: sessionBundleID)
                let reviewRecord: DictationRecord? = Self.historySaveTiming(
                    saveHistory: settings.saveHistory, isToolSession: isToolSession,
                    textIsEmpty: text.isEmpty, reviewHandled: true) == .onReviewCommit
                    ? DictationRecord(
                        date: sessionStart,
                        rawText: raw,
                        finalText: text,
                        modeName: sessionMode.name,
                        modeID: sessionMode.id,
                        durationSeconds: max(0, (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - pausedAccumulated),
                        appName: reviewIdentity.appName,
                        appBundleID: reviewIdentity.bundleID,
                        localeIdentifier: sessionMode.localeIdentifier ?? settings.localeIdentifier,
                        usedAI: sessionMode.usesAI && FoundationModelsTransformer.isAvailable,
                        audioFileName: keepSessionAudio ? sessionAudioFileName : nil,
                        deliveredText: nil,
                        outcome: sessionOutcome,
                        processSeconds: recordingEndedAt.map { max(0, Date().timeIntervalSince($0)) },
                        cleanupModel: sessionCleanupModel,
                        whisperSeconds: sessionWhisperSeconds,
                        cleanupSeconds: sessionCleanupSeconds,
                        deliverySeconds: nil,
                        autoVerdict: sessionAutoVerdict,
                        deliveredAt: Date())
                    : nil
                presentReview(text, target: target, record: reviewRecord)
            }
            if !text.isEmpty, !quickEditHandled, !reviewHandled {
                // Live typing reconciliation: some or all of this text is ALREADY on screen.
                // Deliver only the remainder when the final text cleanly extends what was typed;
                // if processing (vocabulary, commands) changed it, keep what's typed rather than
                // duplicating - History always holds the fully processed version.
                var liveAlreadyDelivered = false
                var liveRemainder: String? = nil
                if !liveTypedText.isEmpty, target == .insertAtCursor {
                    if text == liveTypedText {
                        liveAlreadyDelivered = true
                    } else if text.hasPrefix(liveTypedText) {
                        liveRemainder = String(text.dropFirst(liveTypedText.count))
                    } else if liveTypedText.count <= 600, await focusTargetApp() {
                        // Cleanup (AI, dictionaries, commands) rewrote the text: erase the typed
                        // stream and let the final version deliver normally in its place. This is
                        // what makes live typing usable WITH AI modes - live words while you
                        // speak, polished words the moment it's done.
                        yapdiag("live typing: cleanup rewrote text; replacing \(liveTypedText.count) typed chars")
                        TextInserter.deleteBackward(count: liveTypedText.count)
                        liveTypedText = ""
                    } else {
                        liveAlreadyDelivered = true
                        yapdiag("live typing: final text diverged from typed stream; not re-delivering")
                    }
                }
                // Trailing space so back-to-back dictations don't run together. Only when typing
                // at the cursor, and only if the text doesn't already end in whitespace.
                var delivered = liveRemainder ?? text
                if settings.appendSpaceAfterInsert, target == .insertAtCursor,
                   let last = (delivered.isEmpty ? liveTypedText : delivered).last, !last.isWhitespace {
                    delivered += " "
                }
                // Make sure the app the user dictated into is frontmost before we paste, so the
                // text can't land in a window they clicked mid-transcription (or in Habla).
                if liveAlreadyDelivered || (liveRemainder != nil && delivered.isEmpty) {
                    // Everything is already on screen from live typing; nothing left to deliver.
                    // (The shared announce below still says "Inserted".)
                } else {
                var deliveryTarget = target
                // Synthetic paste/type events are silently DROPPED by macOS without the
                // Accessibility permission - and the clipboard restore would then erase the text
                // entirely. Degrade honestly: leave the text on the clipboard and say so.
                // Per-app override first: some apps hate simulated paste (or typing) and the
                // user can pin the method that works for them in Advanced settings.
                let method = settings.appInsertionOverrides[sessionBundleID ?? ""]
                    ?? sessionMode.insertionMethod ?? settings.insertionMethod
                var announcedAXFallback = false
                if target != .clipboardOnly, method != .clipboardOnly, !AXIsProcessTrusted() {
                    yapdiag("finish: no Accessibility permission; delivering to clipboard instead")
                    deliveryTarget = .clipboardOnly
                    announcedAXFallback = true
                    announce(String(localized: "Copied to clipboard. Grant Accessibility in Settings to paste automatically."))
                }
                if deliveryTarget != .clipboardOnly {
                    // A deliberate switch was adopted the moment it happened (noteActivation),
                    // so the target is where the user was last looking while dictating or just
                    // after. Whatever is in front now is brought back to that app: a window
                    // that popped up during the decode, or Habla's own window, never
                    // receives the text.
                    let front = NSWorkspace.shared.frontmostApplication
                    if let front, front.processIdentifier != sessionTargetApp?.processIdentifier {
                        yapdiag("finish: \(front.localizedName ?? "?") is in front; returning to \(sessionTargetApp?.localizedName ?? "nil")")
                    }
                    let focused = await focusTargetApp()
                    if !focused {
                        // The target never came forward. Pasting now would dump the text into
                        // whatever IS forward - worse than not pasting. Keep it on the clipboard
                        // and say so.
                        yapdiag("finish: target app never came frontmost; falling back to clipboard")
                        deliveryTarget = .clipboardOnly
                    }
                }
                yapdiag("finish: delivering \(delivered.count) chars target=\(deliveryTarget) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") frontPID=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) targetPID=\(sessionTargetApp?.processIdentifier ?? -1) method=\(method.rawValue)")
                let deliverClock = Date()
                defer {
                    sessionDeliverySeconds = Date().timeIntervalSince(deliverClock)
                    yapdiag(String(format: "stage: delivery %.2fs", Date().timeIntervalSince(deliverClock)))
                }
                // Use the surround read that ran during cleanup, but ONLY if the same app
                // is still frontmost - a focus change makes the cached context a lie.
                var presurround: InsertionContext.Surround?
                if let task = sessionSurroundTask {
                    sessionSurroundTask = nil
                    if deliveryTargetIsFrontmost() {
                        // BOUNDED WAIT (QA13): the pre-read budgets itself,
                        // but delivery must never hang on it. Past the
                        // budget the late read below still runs.
                        switch await Self.budgetedOutcome(seconds: Self.surroundPreReadBudgetSeconds,
                                                          work: { await task.value }) {
                        case .value(let surround):
                            presurround = surround
                        default:
                            yapdiag("insertctx: pre-read wait exceeded budget; reading again at delivery")
                        }
                    } else { task.cancel() }
                }
                // The pre-read ran alongside the decode, and a web editor starved by it can
                // answer the copy before it has moved its selection: an EMPTY read, and the
                // dictation lands unadapted mid-sentence ("system I'm going to..." in Gmail,
                // caught live 2026-09-16). The Mac is quiet now, so read once more, without
                // the probe and with a short settle: about 150ms when the app answers.
                if let p = presurround, p.retryAtDelivery, deliveryTargetIsFrontmost() {
                    yapdiag("insertctx: pre-read got no usable answer during the decode - reading again now that the Mac is quiet")
                    // A pre-read whose selection check went unanswered sent no selection keys;
                    // the check runs again here, when the app can answer, so a selected word is
                    // replaced instead of pasted after.
                    if p.probeUnanswered, InsertionContext.unansweredRead != nil {
                        _ = await InsertionContext.settleUnansweredRead(budget: 0.4)
                    }
                    presurround = await InsertionContext.readSurroundings(retry: true, probeOnRetry: p.probeUnanswered)
                }
                // No usable pre-read: the user switched apps mid-dictation (the read never
                // started, or ran in the wrong app). Read the app that is in front NOW, before
                // the clipboard is loaded, so a switched-to app still gets its spacing and
                // capitalization instead of "matey.Is this" (caught live).
                if presurround == nil, settings.adaptToSurroundings, deliveryTarget != .clipboardOnly,
                   let front = NSWorkspace.shared.frontmostApplication,
                   front.bundleIdentifier != Bundle.main.bundleIdentifier {
                    yapdiag("insertctx: late read in \(front.localizedName ?? "?") (no pre-read for this app)")
                    presurround = await InsertionContext.readSurroundings(patient: true)
                }
                // A read the target never answered is still queued inside it. Wait for the
                // late copy (up to 1.5s) before the clipboard is loaded, or the paste puts the
                // target's own words back and the dictation vanishes.
                if presurround == nil || presurround?.available == false, InsertionContext.unansweredRead != nil,
                   let late = await InsertionContext.settleUnansweredRead() {
                    presurround = late
                }
                if presurround != nil {
                    do {
                        // DRAIN before pasting. The surround read posts Cmd+C and
                        // Opt+Shift+arrow events; the read RETURNING only means our own
                        // timeouts expired, not that the target consumed those keys. A
                        // slow app can service a queued Cmd+C AFTER delivery has put the
                        // transcript on the clipboard - the copy overwrites it with the
                        // app's own selection, and the Cmd+V that follows pastes that
                        // instead of the dictation. That is the "it pasted something from
                        // my clipboard" report, and it got far more likely once the
                        // pre-read started running on every dictation rather than only
                        // those with an AI cleanup stage. A short settle lets any late
                        // keys land BEFORE the clipboard is loaded. Only the REMAINDER of
                        // that window is paid, measured from the last key the read actually
                        // posted - and nothing when it posted none (skipped app, Secure
                        // Input, AX answered), which was a flat 140ms tax on every dictation.
                        if let lastKey = InsertionContext.lastSyntheticKeyAt {
                            let remaining = 0.14 - Date().timeIntervalSince(lastKey)
                            if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                        }
                    }
                }
                // Re-verify NOW, after every read and settle await above.
                // Focus checked before those awaits says nothing about the
                // app in front at paste time: a click back into Habla (to
                // watch History) during the waits used to paste into our
                // own window while the record said "pasted".
                if deliveryTarget != .clipboardOnly,
                   !Self.canPaste(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                  targetPID: sessionTargetApp?.processIdentifier,
                                  selfPID: ProcessInfo.processInfo.processIdentifier) {
                    if sessionTargetApp != nil, await focusTargetApp() {
                        presurround = nil   // read in the app that was in front; stale now
                        yapdiag("finish: re-activated target after focus drifted during delivery prep")
                    } else {
                        yapdiag("finish: target not frontmost at paste time (front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil") pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) targetPID=\(sessionTargetApp?.processIdentifier ?? -1)); copying to clipboard instead")
                        deliveryTarget = .clipboardOnly
                        copiedForNoTarget = true
                        flashStatus(String(localized: "Couldn't paste there. Copied to clipboard."))
                    }
                }
                let outcome = await TextInserter.deliver(delivered, target: deliveryTarget,
                                     method: method,
                                     restoreClipboard: settings.restoreClipboard,
                                     presurround: presurround,
                                     expectedFrontmostPID: sessionTargetApp?.processIdentifier)
                // Nowhere to paste: the transcript is on the clipboard and stays
                // there (deliver restores nothing on this path). Treat the delivery
                // as clipboard-only from here on - no lastInsert, no after-insert
                // Return into a window that received no text - and show it. The old
                // behavior pasted into the void, restored the user's clipboard over
                // the transcript, and still said "Inserted".
                if outcome == .copiedNoPasteTarget {
                    copiedForNoTarget = true
                    flashStatus(String(localized: "Couldn't paste there. Copied to clipboard."))
                }
                // ANY non-inserted delivery went to the clipboard — a
                // clipboard-only method included. From here on the record,
                // the announcement, lastInsert and the after-insert key all
                // follow that fact; mapping the outcome from the
                // target/method guess instead recorded "pasted" for text
                // that was only copied (QA4 B1).
                if outcome != .inserted {
                    deliveryTarget = .clipboardOnly
                    deliveryLandedOnClipboard = true
                }
                sessionDelivered = delivered
                sessionOutcome = Self.finishOutcomeString(delivery: outcome, method: method,
                                                         axFallback: announcedAXFallback,
                                                         copiedForNoTarget: copiedForNoTarget)
                if deliveryTarget == .clipboardOnly, target != .clipboardOnly, !announcedAXFallback, !copiedForNoTarget {
                    announce(String(localized: "Copied to clipboard"))
                }
                if deliveryTarget != .clipboardOnly {
                    // Remember what just landed on screen so a follow-up "scratch that" /
                    // "replace X with Y" can act on it.
                    lastInsert = (text: liveTypedText + (TextInserter.lastDelivered ?? delivered), date: Date(),
                                  pid: sessionTargetApp?.processIdentifier)
                    // AFTER-INSERT ACTION: the per-app "send it" key. Only when real text
                    // landed, and only while the app it was meant for is still in front - a
                    // Return posted into some other window would submit whatever is there.
                    if let bundle = sessionBundleID,
                       let action = settings.appAfterInsert[bundle], action != .none,
                       !delivered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       deliveryTargetIsFrontmost() {
                        // Let the paste land before the key: a Return that arrives ahead of
                        // the pasted text sends an empty message.
                        try? await Task.sleep(nanoseconds: 180_000_000)
                        if deliveryTargetIsFrontmost() {
                            TextInserter.postKey(0x24, flags: action == .commandReturn ? .maskCommand : [])
                            yapdiag("after-insert: pressed \(action.rawValue) in \(bundle)")
                        }
                    }
                }
                }
                if liveAlreadyDelivered || (liveRemainder != nil && delivered.isEmpty) {
                    lastInsert = (text: liveTypedText, date: Date(),
                                  pid: sessionTargetApp?.processIdentifier)
                    sessionDelivered = liveTypedText
                    sessionOutcome = "live-typed"
                }
            }
            if text.isEmpty {
                announce(transcriptionAbandoned
                         ? Self.emptyTranscriptMessage(transcriptionAbandoned: true)
                         : String(localized: "Nothing heard"))
            } else if reviewHandled {
                announce(String(localized: "Ready to review"))
            } else if !quickEditHandled, !copiedForNoTarget,
                      !deliveryLandedOnClipboard || target == .clipboardOnly {
                // copiedForNoTarget already flashed (and announced) its own message.
                // A delivery that landed on the clipboard under an insert
                // target already announced "Copied" above (or the AX-fallback
                // message); only a clipboard-only TARGET still needs this line.
                announce(target == .clipboardOnly ? String(localized: "Copied to clipboard") : String(localized: "Inserted"))
            }
            // Say it the moment it happens, not on a settings page later: under the measured
            // floor the words on screen may be wrong, and the fix is the microphone, not a retry.
            if InputHealth.lastSNR < InputHealth.lowMarginDB,
               loudRoomNoticeAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                loudRoomNoticeAt = Date()
                yapdiag(String(format: "input: loud room, %.1f dB margin, under the %.0f dB floor", InputHealth.lastSNR, InputHealth.lowMarginDB))
                announce(String(localized: "Loud room: this microphone is struggling to hear you, so check the words. The Dictation page explains."))
            }
        }
        clearRecoveryMarker()   // clean end: this session no longer needs crash recovery
        // Reviewed dictations save on commit (see presentReview); discarded
        // ones save nothing and their audio is deleted by the discard path.
        let recordIdentity = Self.recordAppIdentity(
            targetName: sessionTargetApp?.localizedName,
            targetBundleID: sessionTargetApp?.bundleIdentifier,
            fallbackName: context.appName,
            fallbackBundleID: sessionBundleID)
        switch Self.historySaveTiming(saveHistory: settings.saveHistory, isToolSession: isToolSession,
                                      textIsEmpty: text.isEmpty, reviewHandled: reviewHandled) {
        case .immediate:
            history.add(DictationRecord(
                date: sessionStart,
                rawText: raw,
                finalText: text,
                modeName: sessionMode.name,
                modeID: sessionMode.id,
                durationSeconds: max(0, (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - pausedAccumulated),
                appName: recordIdentity.appName,
                appBundleID: recordIdentity.bundleID,
                localeIdentifier: sessionMode.localeIdentifier ?? settings.localeIdentifier,
                usedAI: Self.recordedUsedAI(modeUsesAI: sessionMode.usesAI, cleanupModel: sessionCleanupModel, cleanupApplied: sessionCleanupApplied),
                audioFileName: keepSessionAudio ? sessionAudioFileName : nil,
                deliveredText: sessionDelivered,
                outcome: sessionOutcome,
                processSeconds: recordingEndedAt.map { max(0, Date().timeIntervalSince($0)) },
                cleanupModel: sessionCleanupModel,
                whisperSeconds: sessionWhisperSeconds,
                cleanupSeconds: sessionCleanupSeconds,
                deliverySeconds: sessionDeliverySeconds,
                autoVerdict: sessionAutoVerdict,
                deliveredAt: Date()))
            if !keepSessionAudio { AudioStore.delete(sessionAudioFileName) }   // recovery-only file
        case .onReviewCommit:
            break   // the review closures own the record and the audio file now
        case .never:
            // QA5 B1: a silence-gated stop heard nothing and delivered
            // nothing, but with "Keep canceled dictations" on it still
            // records its badged cancelled entry, like an Esc cancel.
            // The gate skipped transcription, so the entry holds no
            // invented words. Archiving off keeps the true discard.
            // A budget-abandoned stop (QA12) records the same way: an
            // empty cancelled entry, never a success.
            if Self.shouldRecordSilentCancelled(
                recordCancelledDictations: settings.recordCancelledDictations,
                saveHistory: settings.saveHistory,
                isToolSession: isToolSession,
                silenceGateTripped: silenceGateTripped || transcriptionAbandoned) {
                history.add(DictationRecord(
                    date: sessionStart,
                    rawText: raw,
                    finalText: text,
                    modeName: sessionMode.name,
                    modeID: sessionMode.id,
                    durationSeconds: max(0, (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - pausedAccumulated),
                    appName: recordIdentity.appName,
                    appBundleID: recordIdentity.bundleID,
                    localeIdentifier: sessionMode.localeIdentifier ?? settings.localeIdentifier,
                    usedAI: false,
                    audioFileName: keepSessionAudio ? sessionAudioFileName : nil,
                    outcome: "cancelled",
                    processSeconds: recordingEndedAt.map { max(0, Date().timeIntervalSince($0)) },
                    cleanupModel: sessionCleanupModel,
                    whisperSeconds: sessionWhisperSeconds,
                    cleanupSeconds: sessionCleanupSeconds,
                    deliverySeconds: sessionDeliverySeconds,
                    autoVerdict: sessionAutoVerdict))
                if !keepSessionAudio { AudioStore.delete(sessionAudioFileName) }
            } else {
                AudioStore.delete(sessionAudioFileName)   // no record kept: don't orphan the audio
            }
        }
        sessionAudioFileName = nil
        if settings.playSounds { Sound.playStop() }
        presentMicNoticeIfNeeded()
        engine = nil
        isFinishing = false
        if text.isEmpty {
            // An empty transcript used to end SILENTLY, which reads as "the app didn't paste".
            // Say so, visibly - and HOLD the panel open long enough to actually read it. The
            // old order dismissed the panel first, so the message flashed for a blink and
            // vanished before anyone could see what went wrong.
            setError(Self.emptyTranscriptMessage(transcriptionAbandoned: transcriptionAbandoned))
            Task { @MainActor [weak self] in
                // Hold long enough to read (QA5 low): 3.5 s under the 4 s
                // error reset. A silent stop must not vanish in a blink.
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard let self else { return }
                // Never yank a panel a NEW dictation has since re-opened.
                if !self.isBusy { self.onDismissPanel?() }
            }
        } else {
            onDismissPanel?()   // unconditional: if the setting was toggled off mid-session, the panel must still go away
            setPhase(.idle)
        }
        setLiveText("")
        level = 0
        sessionTargetApp = nil
        isScratchpadSession = false
        muffleActive = false; SystemMuffle.shared.dictationEnded()
        scheduleModelCooldown()
    }

    func cancel() {
        guard !isPreviewInstance else { return }   // preview panels are inert
        // A Utility file job runs outside the dictation phase. The busy
        // guard below cannot see it. It used to return at once, so the
        // panel cancel, Escape path, and debug cancel all missed the job
        // (QA8 wedge). Abandon the job first. Its stage race then throws
        // cancelled and the card resolves. A decode parked inside
        // AVAssetReader may keep running on its thread. The race drops
        // its late result. Nothing saves from it.
        // Honest wedged state on the cancel path too (QA13): cancel still
        // stops the session at once; it just names why cleanup then
        // fails fast until Habla restarts.
        if let reason = LlamaEngine.healthSnapshotNonBlocking().wedgedReason {
            yapdiag("cancel: engine wedged (\(reason)); session cancel proceeds regardless")
        }
        let abandonedUtilityJob = abandonUtilityFileJobIfActive()
        // The picker file job checks liveness between whisper passes.
        // Abandon its gate so no new pass starts (QA13). An empty gate
        // changes nothing for a plain dictation cancel.
        pickerFileJobGate.abandonActive()
        guard isBusy || startInFlight else {
            if abandonedUtilityJob {
                flashStatus(String(localized: "Transcribe cancelled — nothing saved."))
            }
            return
        }
        // A picker file job names its abandonment in the status strip
        // (QA7 L-c). Its session bump below stops the job task.
        let wasFileJob = isFileTranscription
        isFileTranscription = false
        // "Keep canceled dictations": file the cancelled session in History
        // (never inserted anywhere, never AI-processed - the user cancelled,
        // so we do the minimum: preserve what was said). A recording-phase
        // cancel drains the engine for the raw transcript. A processing-
        // phase cancel saves the live preview, because the decode is
        // discarded (QA5 B1). Silent audio records an empty cancelled entry
        // either way: the raw silence gate also guards the drain, so silence
        // is never decoded into invented words for the archive.
        let archiveCancelled = Self.shouldArchiveCancelled(
            recordCancelledDictations: settings.recordCancelledDictations,
            phase: phase,
            hasEngine: engine != nil,
            isScratchpad: isScratchpadSession)
        let archiveDrain = archiveCancelled && phase == .recording
        if archiveDrain, let engineToDrain = engine {
            let start = sessionStart
            let mode = sessionMode
            let bundleID = sessionTargetApp?.bundleIdentifier ?? sessionBundleID
            let appName = sessionTargetApp?.localizedName
            let paused = pausedAccumulated + (isPaused ? Date().timeIntervalSince(pauseStartedAt) : 0)
            let keepAudio = settings.saveAudio && settings.saveHistory
            let audioFile = sessionAudioFileName
            let saveHistory = settings.saveHistory
            let localeID = mode.localeIdentifier ?? settings.localeIdentifier
            recorder.stop()
            // Freeze the record duration at the cancel instant (QA16
            // L1). The drain Task saves after the decode; a clock read
            // there inflated one record to 4:55 for a 2:56 take.
            let recordDuration = Self.cancelledRecordDuration(start: start, paused: paused, endedAt: Date())
            let voicePresent = Self.rawVoicePresent(recorder.rawLevelStats())
            // Drain the engine on its own Task; it holds its own reference so nulling self.engine
            // below is safe. Independent of sessionID (the archive completes regardless of cancel).
            Task { [weak self] in
                let raw: String
                if voicePresent {
                    // The drain gets the same scaled budget as a stop
                    // (QA12): an archive decode must not spin either.
                    // On expiry the abort flag stops the decode and the
                    // cancelled entry records empty.
                    let clipSeconds = recordDuration
                    let budget = Self.dictationTranscriptionBudgetSeconds(clipSeconds: clipSeconds)
                    yapdiag(String(format: "cancel drain: whisper start clip=%.1fs budget=%.0fs", clipSeconds, budget))
                    switch await Self.budgetedOutcome(seconds: budget, work: { try await engineToDrain.endSession() }) {
                    case .value(let text):
                        raw = text
                    case .timedOut:
                        yapdiag("cancel drain: whisper TIMED OUT; archive records empty, decode aborted")
                        Task { await engineToDrain.cancel() }
                        raw = ""
                    case .cancelled:
                        yapdiag("cancel drain: whisper cancelled by caller; archive records empty, decode aborted")
                        Task { await engineToDrain.cancel() }
                        raw = ""
                    case .failed:
                        raw = ""
                    }
                } else {
                    // No raw voice evidence: never decode silence into
                    // invented words, even for the archive. The cancelled
                    // entry below still records, with empty text. Detached
                    // teardown, as in the silence gate: never awaited here.
                    Task { await engineToDrain.cancel() }
                    raw = ""
                }
                guard let self else { return }
                if Self.shouldRecordCancelled(saveHistory: saveHistory, archiveCancelled: archiveCancelled) {
                    self.history.add(DictationRecord(
                        date: start, rawText: raw, finalText: raw,
                        modeName: mode.name, modeID: mode.id,
                        durationSeconds: recordDuration,
                        appName: appName, appBundleID: bundleID,
                        localeIdentifier: localeID, usedAI: false,
                        audioFileName: keepAudio ? audioFile : nil,
                        outcome: "cancelled"))
                    if !keepAudio { AudioStore.delete(audioFile) }
                } else {
                    AudioStore.delete(audioFile)
                }
            }
        } else if archiveCancelled {
            // Processing-phase cancel: the finishing Task is discarded by
            // the session bump below, so save the live preview text now.
            // An empty preview (silent audio) still records its entry.
            let raw = liveText
            if Self.shouldRecordCancelled(saveHistory: settings.saveHistory, archiveCancelled: archiveCancelled) {
                let keepAudio = settings.saveAudio && settings.saveHistory
                let paused = pausedAccumulated + (isPaused ? Date().timeIntervalSince(pauseStartedAt) : 0)
                history.add(DictationRecord(
                    date: sessionStart, rawText: raw, finalText: raw,
                    modeName: sessionMode.name, modeID: sessionMode.id,
                    durationSeconds: max(0, (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - paused),
                    appName: sessionTargetApp?.localizedName,
                    appBundleID: sessionTargetApp?.bundleIdentifier ?? sessionBundleID,
                    localeIdentifier: sessionMode.localeIdentifier ?? settings.localeIdentifier,
                    usedAI: false,
                    audioFileName: keepAudio ? sessionAudioFileName : nil,
                    outcome: "cancelled"))
                if !keepAudio { AudioStore.delete(sessionAudioFileName) }
            } else {
                AudioStore.delete(sessionAudioFileName)
            }
        }
        sessionID += 1            // invalidate any in-flight finishing Task
        startInFlight = false
        stopRequested = false
        sessionLiveTyping = false
        liveTypedText = ""
        errorResetTask?.cancel()
        stopAutoStopMonitor()
        if !archiveDrain { recorder.stop() }   // drain path already stopped the recorder
        isPaused = false
        scratchpadSink = nil
        isScratchpadSession = false
        onRecordingDidStop?()
        clearRecoveryMarker()   // deliberate cancel: the user chose to discard, nothing to recover
        muffleActive = false; SystemMuffle.shared.dictationEnded()
        scheduleModelCooldown()
        if !archiveCancelled { AudioStore.delete(sessionAudioFileName) }   // archive path owns the audio
        sessionAudioFileName = nil
        sessionTargetApp = nil
        let engine = self.engine
        self.engine = nil
        isFinishing = false
        if !archiveDrain { Task { await engine?.cancel() } }   // drain path drains its own engine; a processing cancel aborts it
        // A file-job cancel flashes its status below, and that path
        // plays the error sound. One sound is enough.
        if settings.playSounds, !wasFileJob { Sound.playError() }
        // PHASE FIRST, THEN DISMISS. Every close choreography in RecordingPanel.hide() is
        // gated on the session being over (!isRecording / !isBusy); dismissing while the
        // phase still said .recording skipped all of them, so a cancel got no glass pinch,
        // no card collapse - the panel just blinked out while the wave played its farewell.
        setPhase(.idle)
        setLiveText("")
        level = 0
        closeIsCancel = true
        onDismissPanel?()   // unconditional: if the setting was toggled off mid-session, the panel must still go away
        if wasFileJob {
            flashStatus(String(localized: "Transcribe cancelled — nothing saved."))
        } else {
            announce(archiveCancelled ? String(localized: "Canceled, saved to History") : String(localized: "Canceled"))
        }
    }

    /// After a substituted Mac-mic session that stayed very quiet, offer the switch
    /// back to the headset mic: the user may be far from the Mac, or speaking
    /// toward the earbuds. "Keep" is remembered per headset, so it asks once.
    private func presentMicNoticeIfNeeded() {
        guard let headset = sessionHeadset else { return }
        sessionHeadset = nil
        let headsetName = headset.name
        let headsetMicUID = headset.micUID
        let baseUID = headset.baseUID
        let duration = (recordingEndedAt ?? Date()).timeIntervalSince(sessionStart) - pausedAccumulated
        guard duration >= 2, sessionPeakLevel < 0.05 else { return }
        guard settings.macMicDismissedHeadsetUID != baseUID else { return }
        yapdiag("mic: substituted session was quiet (peak \(String(format: "%.3f", sessionPeakLevel))); offering headset mic")
        let alert = NSAlert()
        alert.messageText = String(localized: "We could barely hear you")
        alert.informativeText = String(localized: "Habla used your MacBook microphone instead of \(headsetName), so your music kept its full quality. If you were speaking toward your earbuds, the headset mic may hear you better.")
        alert.addButton(withTitle: String(localized: "Use Headset Mic"))
        alert.addButton(withTitle: String(localized: "Keep MacBook Mic"))
        if alert.runModal() == .alertFirstButtonReturn {
            settings.inputDeviceUID = headsetMicUID
        } else {
            settings.macMicDismissedHeadsetUID = baseUID
        }
    }

    // MARK: Pause / resume

    /// Hold the recording: keep the session and engine alive but stop feeding it audio, so
    /// nothing spoken while paused is transcribed or saved. Auto-stop is suspended too.
    func pause() {
        guard phase == .recording, !isPaused else { return }
        isPaused = true
        recorder.isPaused = true
        pauseStartedAt = Date()
        stopAutoStopMonitor()
        level = 0
        announce(String(localized: "Paused"))
    }

    func resume() {
        guard phase == .recording, isPaused else { return }
        isPaused = false
        recorder.isPaused = false
        pausedAccumulated += Date().timeIntervalSince(pauseStartedAt)
        lastVoiceAt = Date()   // don't let the silence timer fire on the gap we just skipped
        startAutoStopMonitor()
        announce(String(localized: "Resumed"))
    }

    #if DEBUG
    func debugSimulateStall() { recorder.debugSimulateStall() }

    /// Fake microphone feed (debug hook `yap.debug.fakemic`). While a feed
    /// exists, the recorder callbacks publish its bands and level instead of
    /// the live inputs. The recorded audio stays real. See FakeMicFeed.
    private(set) var fakeMic: FakeMicFeed?

    func setFakeMic(active: Bool) {
        if active {
            let feed = fakeMic ?? FakeMicFeed()
            fakeMic = feed
            feed.start()
            yapdiag("fakemic: on")
        } else {
            fakeMic?.stop()
            fakeMic = nil
            yapdiag("fakemic: off")
        }
    }

    /// Lane repro assist (debug hook `yap.debug.fakefinish`, object = the
    /// canned transcript). Guest microphones capture silence, so the raw
    /// silence gate stops every lane dictation before delivery and no
    /// delivery gate can be exercised there. This runs the same stop tail
    /// `stop()` runs after a decode (capture ends, the surround pre-read
    /// starts, the engine session is cancelled detached like the silence
    /// path), then calls the real `finish()` with the canned text. Every
    /// delivery gate inside `finish()` and `TextInserter` runs for real.
    func debugFinishWithCannedText(_ canned: String) async {
        guard phase == .recording, !isFinishing else {
            yapdiag("fakefinish: ignored (phase=\(phase.userFacingLabel) finishing=\(isFinishing))")
            return
        }
        stopAutoStopMonitor()
        onRecordingDidStop?()
        isFinishing = true
        setPhase(.transcribing)
        announce(String(localized: "Transcribing"))
        recorder.stop()
        recordingEndedAt = Date()
        if sessionSurroundTask == nil, settings.adaptToSurroundings,
           deliveryTargetIsFrontmost() {
            sessionSurroundTask = Task { @MainActor in await InsertionContext.readSurroundings(patient: true) }
        }
        if let eng = engine {
            Task { await eng.cancel() }   // detached, like the silence-gate path in stop()
        }
        yapdiag("fakefinish: delivering canned text len=\(canned.count) to finish()")
        await finish(sid: sessionID, raw: canned, final: canned)
    }
    #endif

    func togglePause() {
        guard !isPreviewInstance else { return }   // preview panels are inert
        guard phase == .recording else { return }
        isPaused ? resume() : pause()
    }

    // MARK: Engine + auto-stop

    /// Warm the ACTIVE mode's whisper model into RAM in the background. Called at launch
    /// and on user activity, so a cooldown-evicted (or never-loaded) model is resident
    /// again BEFORE the next dictation instead of stalling its "Transcribing…" for seconds.
    /// Set (with a deadline) when memory pressure evicted the models: activity re-warm
    /// must NOT reload gigabytes while the system is still under pressure.
    var suppressModelWarmUntil = Date.distantPast


    private func deliveryTargetIsFrontmost() -> Bool {
        guard let target = sessionTargetApp else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
    }

    /// The single place the active speech model is decided, now power-aware.
    /// Order: the mode's battery override (on battery) -> the mode's model -> the
    /// energy-adaptive global pair -> the plain global selection.
    func resolvedSpeechModelID(for mode: Mode) -> String {
        let onAC = PowerMonitor.shared.onACPower
        // "apple" was the removed Apple Speech engine. A pick of it saved by an older version
        // now means "no override here": fall through to the next choice down.
        func live(_ id: String?) -> String? { id == "apple" ? nil : id }
        if !onAC, let batteryOverride = live(mode.speechModelIDBattery) { return batteryOverride }
        if let modeModel = live(mode.speechModelID) { return modeModel }
        if settings.energyAdaptive {
            if onAC, let plugged = live(settings.speechModelPluggedID) { return plugged }
            if !onAC, let battery = live(settings.speechModelBatteryID) { return battery }
        }
        return live(settings.selectedSpeechModelID) ?? "whisper-large-v3-turbo-q5"
    }

    /// The cleanup model for right now, same precedence as speech: a mode's own choice
    /// wins, then the power-source pair, then the main selection.
    func resolvedLanguageModelID(for mode: Mode) -> String {
        if let modeModel = mode.languageModelID { return modeModel }
        if settings.energyAdaptive {
            let onAC = PowerMonitor.shared.onACPower
            if onAC, let plugged = settings.languageModelPluggedID { return plugged }
            if !onAC, let battery = settings.languageModelBatteryID { return battery }
        }
        return settings.selectedLanguageModelID
    }

    func warmSpeechModel() {
        guard Date() >= suppressModelWarmUntil else { return }
        guard let (_, url) = resolvedWhisperModel(for: activeMode) else { return }
        WhisperEngine.warmContext(at: url.path)
        // The re-warmed model must not become PERMANENTLY resident: the eviction clock
        // restarts, exactly as it does after a dictation. Without this, one keystroke
        // after a cooldown eviction parked 1.6GB in RAM until quit.
        scheduleModelCooldown()
    }

    /// Warm the CLEANUP model (Phi/GGUF) the same way, so the first dictation's AI cleanup -
    /// the single biggest cold cost (~1.4s of context build + shader compile) - is already warm.
    /// Apple-Intelligence modes need no GGUF warm (their own prewarm handles that). Shares the
    /// eviction clock so an unused launch never parks the model in RAM.
    /// The master post-transcription-analysis switch, surfaced for the UI's gating.
    var analysisEnabled: Bool { settings.aiCleanupEnabled }

    func warmLanguageModel() {
        guard settings.aiCleanupEnabled else { return }   // nothing to warm when analysis is off
        guard Date() >= suppressModelWarmUntil else { return }
        let modelID = resolvedLanguageModelID(for: activeMode)
        guard modelID != "apple", let model = models.model(id: modelID), model.runtime == .llamaCpp,
              let url = models.downloads.localURL(for: model) else { return }
        LlamaEngine.fullWarm(modelPath: url.path)
        scheduleModelCooldown()
    }

    /// THE single answer to "which speech model actually runs", used by both makeEngine and
    /// everything that needs to know without building an engine. Deliberately ONE function:
    /// the previous split let a second copy of this rule drift out of step with the first,
    /// and a stale `settings.engine` then woke Apple's speech services for users running
    /// Whisper. Nothing may re-derive this from settings independently.
    func resolvedWhisperModel(for mode: Mode) -> (model: ModelInfo, url: URL)? {
        let modelID = resolvedSpeechModelID(for: mode)
        guard let model = models.model(id: modelID), model.runtime != .apple,
              let url = models.downloads.localURL(for: model) else { return nil }
        return (model, url)
    }

    /// One line for the launch log and the diagnostics report: which Whisper file would run
    /// right now, or "none" when no model is on disk.
    var resolvedSpeechEngineDescription: String {
        resolvedWhisperModel(for: activeMode).map { "whisper:\($0.model.id)" } ?? "none"
    }

    private func makeEngine(for mode: Mode, livePreview: Bool? = nil) -> WhisperEngine {
        // The one engine construction site (selected, fallback, and no-model cases).
        // The engine is fully configured at init; nothing mutates it afterwards.
        func make(_ url: URL?, _ name: String, bias: String? = nil) -> WhisperEngine {
            WhisperEngine(modelURL: url, modelName: name,
                          livePreview: livePreview ?? settings.livePreviewEnabled, promptBias: bias)
        }
        let modelID = resolvedSpeechModelID(for: mode)
        do {
            // Only hand off to whisper when the selected file is actually on disk; otherwise
            // any other downloaded Whisper model stands in, so dictation keeps working while
            // the chosen one downloads.
            if let (model, url) = resolvedWhisperModel(for: mode) {
                yapdiag("makeEngine: WHISPER \(model.displayName) at \(url.path)")
                // VOCABULARY PRIMING: bias Whisper toward the user's own words up front, so it
                // hears names/jargon right instead of the dictionary only fixing them afterward.
                // Dictionary terms plus the LIVE working vocabulary: distinctive words and
                // repeated phrases from the last few dictations, so a term you just used
                // is heard correctly the next time you say it.
                // Dictionary terms first (the user asked for those explicitly), recent terms
                // after, under ONE 200-character budget for the whole prompt. whisper.cpp
                // keeps the TAIL of an over-long initial_prompt, so an unbudgeted append
                // could push the user's own dictionary out in favor of last week's chatter.
                // And only the trailing terminator is stripped: the old whole-string
                // replacingOccurrences(".") deleted the dots INSIDE terms like "v1.3.1" or
                // "Dr. Ng" and primed Whisper toward the very misspelling the entry fixes.
                var terms: [String] = []
                if let dict = vocabulary.primingPrompt(dictionaryIDs: mode.dictionaryIDs) {
                    var body = dict.hasPrefix("Glossary:") ? String(dict.dropFirst("Glossary:".count)) : dict
                    if body.hasSuffix(".") { body.removeLast() }
                    terms = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
                let recent = history.recentDistinctiveTerms()
                var seenTerm = Set(terms.map { $0.lowercased() })
                for t in recent where seenTerm.insert(t.lowercased()).inserted { terms.append(t) }
                // Spoken punctuation NAMES last: the decoder must hear "exclamation point"
                // as those exact words for the command to fire, and in a noisy room it was
                // hearing "exclusive night". Only multi-word punctuation triggers (the ones
                // that fire without the insert prefix), only when commands are on.
                if commands.isEnabled {
                    let names = commands.commands(in: .punctuation).filter(\.enabled)
                        .flatMap(\.triggers)
                        .filter { $0.split(whereSeparator: { $0.isWhitespace }).count >= 2 }
                    for t in names where seenTerm.insert(t.lowercased()).inserted { terms.append(t) }
                }
                var kept: [String] = []
                var budget = 0
                for t in terms {
                    let cost = t.count + 2
                    if budget + cost > 200 { break }
                    kept.append(t); budget += cost
                }
                // No "Glossary:" prefix. A "Label: words" prime taught the decoder that shape,
                // and with the user's name in the list it opened dictations with "Ryleigh:",
                // "Ryannick:", "Reinhardt:" (Sep 12 to 16, 2026). A plain comma list reads as a
                // prior sentence, which is all the prime is meant to be.
                let bias: String? = kept.isEmpty ? nil : kept.joined(separator: ", ") + "."
                if let bias { yapdiag("makeEngine: primed \(bias.count) chars (recent: \(recent.joined(separator: "|")))") }
                return make(url, model.displayName, bias: bias)
            }
            yapdiag("makeEngine: model \(modelID) selected but NOT on disk")
        }
        // Whisper is the only speech engine. Reach for ANY downloaded Whisper model rather
        // than dead-ending, and log which one took over so a mishearing is traceable.
        if let fallback = models.catalogFallbackWhisperURL() {
            yapdiag("makeEngine: WHISPER fallback \(fallback.name) at \(fallback.url.path)")
            return make(fallback.url, fallback.name)
        }
        yapdiag("makeEngine: no Whisper model on disk at all")
        return make(nil, "No speech engine")
    }

    /// Hard ceiling on a single dictation, independent of the user's own limits. Nobody
    /// dictates for half an hour in one press; a session this long means a stop was lost,
    /// and left alone it grows until the app runs out of memory. The transcript is still
    /// produced and saved - this ends the recording, it does not discard it.
    static let runawaySessionSeconds: TimeInterval = 30 * 60

    /// Maximum length applied when the user limit is off (0). Five minutes
    /// matches the settings slider's own ceiling: a recording with no user
    /// limit still stops itself instead of running until the runaway backstop.
    static let hardMaximumRecordingSeconds: TimeInterval = 300

    /// A session that never reaches voice presence stops itself after this
    /// long. It covers the lost-stop shape the QA caught: minutes of room
    /// noise with no words, which the off-by-default silence limit never
    /// ended. The audio captured so far is still transcribed and saved.
    static let noVoiceAutoStopSeconds: TimeInterval = 20

    /// Voice shows two ways. The envelope way: levels rise clearly
    /// above the session floor for a real stretch. The loud way: a loud
    /// peak plus sustained active time. The loud way covers a loud
    /// stretch in a long hold. Percentiles then stay at the floor.
    /// Active time separates speech from a spike. QA13: one noise spike
    /// held raw peak 0.0339 with no sustained activity. The peak alone
    /// passed it, and whisper invented a fluent sentence from noise.
    /// QA14: a 107 s noise-only hold held raw peak 0.1027 and 2.7 s of
    /// active time. Whole-session accumulation passed that shape too.
    /// Whisper invented 648 characters from it. The loud way now needs
    /// sustained density or a concentrated burst. Density: active
    /// time reaches 10 percent of the session. Burst: one 5 s window
    /// holds 1 s of active time. Long dither meets neither bar.
    /// Pause-heavy dictation (5 s of speech in 30 s) meets density.
    /// One loud stretch in a long hold meets the burst bar.
    /// Short sessions meet density on the 0.4 s bar alone.
    /// The envelope way needs no density term. Its percentile
    /// already proves the top 8 percent of buffers rose. Speech
    /// below that share relies on the loud way, as before.
    /// Post-gain levels cannot serve either half: the AGC
    /// carries a converged gain across sessions and amplifies
    /// virtual-device noise to speech level AND envelope (measured in
    /// the VM lane: raw device noise peaked at 0.0060 raw RMS while
    /// reading level 0.30...0.54 amplified, with 24.4 active seconds
    /// post-gain). The same evidence gates transcription at stop.
    static let loudRawPeakRMS: Float = 0.02
    /// Fraction of the session that must be active on the loud way.
    static let loudDensityFraction = 0.10
    /// Active seconds inside one 5 s window that pass the loud way.
    static let loudBurstActiveSeconds = 1.0

    static func rawVoicePresent(_ stats: RawLevelStats) -> Bool {
        // One 0.4s bar on both halves. A shorter rise is a blip.
        guard stats.activeSeconds >= 0.4 else { return false }
        if stats.peak >= loudRawPeakRMS {
            let sustained = stats.activeSeconds >= stats.durationSeconds * loudDensityFraction
            let burst = stats.densestWindowActiveSeconds >= loudBurstActiveSeconds
            if sustained || burst { return true }
        }
        // 3x, the same rise quietButReal asks post-gain: measured device
        // noise sat at 2.44x, too close to a 2.5x bar for comfort.
        return stats.peak92 >= max(0.003, stats.floor * 3)
    }

    enum AutoStopReason {
        case runaway, maximum, silence, noVoice
    }

    /// The one auto-stop decision, pure so the limits stay under test.
    /// `elapsed` excludes held (paused) time; nothing fires while paused.
    static func autoStopReason(elapsed: TimeInterval, isPaused: Bool, rawVoice: Bool,
                               userMaxDuration: TimeInterval, userSilence: TimeInterval,
                               secondsSinceVoice: TimeInterval) -> AutoStopReason? {
        guard !isPaused else { return nil }
        if elapsed >= runawaySessionSeconds { return .runaway }
        let cap = userMaxDuration > 0 ? userMaxDuration : hardMaximumRecordingSeconds
        if elapsed >= cap { return .maximum }
        if userSilence > 0, elapsed > 1.0, secondsSinceVoice >= userSilence { return .silence }
        if elapsed >= noVoiceAutoStopSeconds, !rawVoice { return .noVoice }
        return nil
    }

    private func startAutoStopMonitor() {
        // Per-mode overrides win; nil falls back to the app-wide preference.
        let silence = sessionMode.silenceTimeout ?? settings.silenceTimeout
        let maxDuration = sessionMode.maxRecordingSeconds ?? settings.maxRecordingSeconds
        // The monitor ALWAYS runs, even with both limits off: the runaway
        // backstop, the hard maximum, and the no-voice stop all apply with no
        // user limit set. A session whose stop never fired (a swallowed key
        // release, a trigger monitor rebuilt mid-hold) otherwise records
        // until the app dies.
        autoStopMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.phase == .recording else { return }
                // recordingElapsed excludes held time, so a long pause can
                // never trip a limit by itself.
                let elapsed = self.recordingElapsed
                // Raw envelope evidence is only consulted once the no-voice
                // window opens; before that the decision cannot use it.
                let rawVoice = elapsed >= Self.noVoiceAutoStopSeconds
                    ? Self.rawVoicePresent(self.recorder.rawLevelStats()) : true
                let reason = Self.autoStopReason(
                    elapsed: elapsed, isPaused: self.isPaused,
                    rawVoice: rawVoice,
                    userMaxDuration: maxDuration, userSilence: silence,
                    secondsSinceVoice: Date().timeIntervalSince(self.lastVoiceAt))
                switch reason {
                case .runaway:
                    yapdiag("autostop: RUNAWAY session hit \(Int(elapsed))s - stopping and keeping the audio")
                    self.flashStatus(String(localized: "Dictation ran for \(Int(elapsed / 60)) minutes and was stopped automatically"))
                case .noVoice:
                    yapdiag("autostop: no voice heard in \(Int(elapsed))s (raw peak \(String(format: "%.4f", self.recorder.sessionPeakRawRMS))) - stopping and keeping the audio")
                    self.flashStatus(String(localized: "No voice was heard, so the recording stopped. Check the microphone."))
                case .maximum, .silence:
                    yapdiag("autostop: \(reason == .maximum ? "maximum" : "silence") limit at \(Int(elapsed))s - stopping and keeping the audio")
                case nil:
                    continue
                }
                self.stop()
                return
            }
        }
    }

    private func stopAutoStopMonitor() {
        autoStopMonitor?.cancel()
        autoStopMonitor = nil
    }

    /// Set the recorder input choice from the live devices. The Mac-mic
    /// rule applies at every warmth path too. Idle warmth must never open
    /// a Bluetooth headset mic that a dictation would bypass. Opening it
    /// drops the headset to the voice link. It also pins a multipoint
    /// headset to this Mac. With the Mac mic chosen, the recorder engine
    /// guard keeps the engine off the system default device.
    @discardableResult
    private func applyMicChoice() -> MicSubstitution.Decision {
        let decision = MicSubstitution.decideNow(
            enabled: settings.useMacMicOnBluetooth,
            explicitPick: settings.inputDeviceUID)
        switch decision {
        case .normal:
            recorder.preferredDeviceUID = settings.inputDeviceUID
        case .macMic(let deviceUID, _):
            recorder.preferredDeviceUID = deviceUID
        }
        return decision
    }

    /// Warm the microphone route at launch (see AudioRecorder.prewarmRoute).
    /// Activity ping from AppDelegate's global input monitor: user is at the keyboard,
    /// keep the route hot for the next few moments.
    func holdMicWarmForActivity() {
        recorder.reduceNoise = settings.reduceBackgroundNoise
        applyMicChoice()
        recorder.holdWarmForActivity()
    }

    func prewarmAudioInput() {
        // Test hosts never open the microphone (see PermissionsManager.isRunningTests).
        guard !PermissionsManager.isRunningTests else { return }
        // The prewarm engine MUST match the session's voice-processing state: arm() toggling
        // it later on the running warm engine fails (-10849) and leaves the route dead - the
        // "app is deaf for 2 seconds after launch" bug (0 buffers for 1s, then a 1.6s fresh-
        // engine rebuild). Warm the route in its final configuration instead.
        recorder.reduceNoise = settings.reduceBackgroundNoise
        // Set the input choice before any warmth can open a device. The
        // Mac-mic rule counts here. A Bluetooth headset mic must stay
        // closed at idle when a dictation would bypass it.
        applyMicChoice()
        // Only pre-open the mic when the user opted into keep-warm. With it off (the
        // default), the mic opens when a dictation starts and never before: launch and
        // app-foreground must not flash the recording indicator.
        // Sync warmth from settings BEFORE the keep-alive can revive anything: the
        // recorder used to default to warm, so the launch heartbeat re-opened the mic for
        // users who had keep-warm off - until their first dictation synced the flag.
        recorder.keepWarm = settings.keepMicWarm
        recorder.warmSeconds = settings.micWarmMinutes * 60
        if settings.keepMicWarm { recorder.prewarmRoute() }
        recorder.installKeepAlive()   // revive the route after sleep/lock/device changes
    }

    // MARK: Crash recovery

    /// If the app dies mid-dictation (crash, force quit, power loss), the words must not be lost:
    /// audio streams to a .caf on disk during EVERY session, and this marker names the live
    /// session. It's removed at every clean end (finish / cancel / error), so its presence at
    /// launch means the last session never finished - recover it.
    private struct RecoveryMarker: Codable {
        var audioFileName: String
        var startedAt: Date
        var modeID: UUID?
        var localeIdentifier: String
    }

    private static var recoveryMarkerURL: URL { Persistence.url("recovery-session.json") }

    private func writeRecoveryMarker(_ marker: RecoveryMarker) {
        try? JSONEncoder().encode(marker).write(to: Self.recoveryMarkerURL, options: .atomic)
    }

    private func clearRecoveryMarker() {
        try? FileManager.default.removeItem(at: Self.recoveryMarkerURL)
    }

    /// Called once at launch. If a recovery marker survives from a crashed session, transcribe the
    /// audio that made it to disk through the normal pipeline, keep the result in History (when
    /// history is on) and on the clipboard, then clean up. The audio file itself is kept only if
    /// the user saves audio; otherwise it's discarded after the text is rescued.
    func recoverCrashedSessionIfNeeded() {
        guard let data = try? Data(contentsOf: Self.recoveryMarkerURL),
              let marker = try? JSONDecoder().decode(RecoveryMarker.self, from: data) else { return }
        clearRecoveryMarker()
        let url = AudioStore.url(for: marker.audioFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let keep = settings.saveHistory && settings.saveAudio
        let mode = marker.modeID.flatMap { modeStore.mode(withID: $0) } ?? activeMode
        yapdiag("recovery: found crashed session \(marker.audioFileName), transcribing")
        UserDefaults.standard.set(true, forKey: "diag.lastUncleanMidDictation")
        Task {
            // Anything under ~half a second of audio is a stray tap, not lost words.
            let duration: Double = (try? AVAudioFile(forReading: url)).map {
                Double($0.length) / $0.processingFormat.sampleRate
            } ?? 0
            guard duration >= 0.5 else { AudioStore.delete(marker.audioFileName); return }
            sessionCleanupModel = nil
            sessionCleanupApplied = false
            sessionCleanupFallbackReason = nil
            do {
                let text = try await transcribe(fileURL: url, mode: mode).text
                guard !text.isEmpty else { AudioStore.delete(marker.audioFileName); return }
                if settings.saveHistory {
                    history.add(DictationRecord(
                        date: marker.startedAt, rawText: text, finalText: text,
                        modeName: mode.name, modeID: mode.id, durationSeconds: duration,
                        appName: String(localized: "Recovered after a crash"), appBundleID: nil,
                        localeIdentifier: marker.localeIdentifier,
                        usedAI: Self.recordedUsedAI(modeUsesAI: mode.usesAI, cleanupModel: sessionCleanupModel, cleanupApplied: sessionCleanupApplied),
                        audioFileName: keep ? marker.audioFileName : nil,
                        outcome: "recovered",
                        deliveredAt: Date()))
                }
                if !keep { AudioStore.delete(marker.audioFileName) }
                TextInserter.setClipboard(text)
                announce(String(localized: "Recovered your last dictation. It's in History and on the clipboard."))
                yapdiag("recovery: rescued \(text.count) chars")
            } catch {
                yapdiag("recovery: transcription failed: \(error)")
                if !keep { AudioStore.delete(marker.audioFileName) }
            }
        }
    }

    // MARK: Regenerate

    /// Re-run the AI transform for a past dictation, update its history entry, and copy the
    /// new text to the clipboard. Works from the History list or the menu bar.
    /// The AI mode Regenerate uses for a record, in priority order: the record's own mode if it's
    /// AI, else the current mode if it's AI, else the built-in Clean Up - so Regenerate can always
    /// reformat a dictation, even a plain Raw one. Returns nil only when NO cleanup model is
    /// available at all (Apple Intelligence off and nothing downloaded) - the one case the button
    /// should stay greyed.
    func regenerationMode(for record: DictationRecord) -> Mode? {
        // 1) the record's own AI mode, then 2) the current mode if AI - use whichever can run now.
        let direct: [Mode?] = [
            record.modeID.flatMap { modeStore.mode(withID: $0) }.flatMap { $0.usesAI ? $0 : nil },
            activeMode.usesAI ? activeMode : nil,
        ]
        for case let mode? in direct where cleanupAvailable(for: mode) { return mode }
        // 3) fall back to Clean Up so even a Raw dictation can be reformatted. Point it at whatever
        //    cleanup engine is actually available: its default (Apple Intelligence) if that works,
        //    otherwise the first downloaded language model.
        var clean = modeStore.mode(withID: BuiltInModes.clean.id) ?? BuiltInModes.clean
        if cleanupAvailable(for: clean) { return clean }
        if let llm = models.languageModels.first(where: { models.isSelectable($0) && !$0.isBuiltIn }) {
            clean.languageModelID = llm.id
            if cleanupAvailable(for: clean) { return clean }
        }
        return nil
    }

    func regenerate(_ record: DictationRecord) {
        guard let mode = regenerationMode(for: record) else {
            announce(String(localized: "Turn on Apple Intelligence or download a cleanup model to regenerate."))
            return
        }
        performRegenerate(record, mode: mode)
    }

    /// Regenerate the most recent dictation with an EXPLICIT AI mode (the menu-bar mode picker),
    /// updating History and copying the result to the clipboard.
    func regenerateLast(using mode: Mode) {
        guard let last = history.records.first else { return }
        guard mode.usesAI, cleanupAvailable(for: mode) else {
            announce(String(localized: "That mode has no cleanup engine available right now."))
            return
        }
        performRegenerate(last, mode: mode)
    }

    private func performRegenerate(_ record: DictationRecord, mode: Mode) {
        // Empty source text regenerates nothing (QA18 M1). Run no
        // cleanup. Store no empty result. Write no clipboard. The
        // buttons stay enabled so the tap can say so.
        guard Self.hasRegeneratableText(record.rawText) else {
            flashInfoStatus(String(localized: "Nothing to regenerate"))
            return
        }
        guard !regeneratingIDs.contains(record.id) else { return }
        regeneratingIDs.insert(record.id)
        Task {
            defer { regeneratingIDs.remove(record.id) }
            do {
                let punctuated = commands.apply(to: record.rawText, only: .punctuation)
                let cleaned = await runCleanup(punctuated, mode: mode, context: TransformContext(userName: promptUserName(for: mode)))
                var text = cleaned
                text = vocabulary.apply(to: text, dictionaryIDs: mode.dictionaryIDs)
                text = commands.apply(to: text)
                if mode.trimTrailingNewlines ?? settings.trimTrailingNewlines { text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                // A cleanup result with no words stores nothing and
                // writes nothing (QA18 M1).
                guard Self.hasCopyableText(text) else {
                    flashInfoStatus(String(localized: "Nothing to regenerate"))
                    return
                }
                let updated = Self.regeneratedRecord(record, finalText: text,
                    usedAI: Self.recordedUsedAI(modeUsesAI: mode.usesAI, cleanupModel: sessionCleanupModel, cleanupApplied: sessionCleanupApplied))
                history.update(updated)
                // If the ORIGINAL of this record is still sitting on screen from the last
                // insert, swap it in place - regenerate should visibly produce output, not
                // silently park it on the clipboard (the old behavior read as "nothing happened").
                if record.id == history.records.first?.id, await replaceLastInsert(with: text) {
                    announce(String(localized: "Regenerated and replaced"))
                } else {
                    _ = Self.writeRegeneratedToClipboard(sourceRawText: record.rawText, cleanedText: text, setClipboard: TextInserter.setClipboard)
                    announce(String(localized: "Regenerated. Copied to clipboard."))
                }
                // Brief green "updated" flash on the row / the menu-bar "Copied" state.
                lastRegeneratedID = record.id
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if lastRegeneratedID == record.id { lastRegeneratedID = nil }
            } catch {
                announce(String(localized: "Couldn't regenerate. \(Self.message(for: error))"))
            }
        }
    }

    /// Regenerate the most recent dictation (menu bar / command) - through an AI mode even if it was
    /// dictated raw.
    func regenerateLast() {
        guard let last = history.records.first else { return }
        regenerate(last)
    }

    /// Swap the text the last dictation left on screen for `replacement`: bring the target app
    /// back, backspace the old insert, type the new one. False when there's nothing recent to
    /// replace (caller falls back to the clipboard).
    private func replaceLastInsert(with replacement: String) async -> Bool {
        guard let last = lastInsert, !last.text.isEmpty, last.text.count <= 600,
              Date().timeIntervalSince(last.date) < 300, AXIsProcessTrusted() else { return false }
        if let pid = last.pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            app.activate(options: [.activateIgnoringOtherApps])
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        let newText = replacement + (last.text.hasSuffix(" ") ? " " : "")
        TextInserter.deleteBackward(count: last.text.count)
        TextInserter.typeLive(newText)
        lastInsert = (text: newText, date: Date(), pid: last.pid)
        return true
    }

    /// Undo what the last dictation put on screen: bring the target app back,
    /// backspace the insert. True when something was removed. Same plumbing as
    /// the voice "scratch that", driven here by the delivered banner's Undo.
    func undoLastInsert() async -> Bool {
        guard let last = lastInsert, !last.text.isEmpty, last.text.count <= 600,
              Date().timeIntervalSince(last.date) < 300, AXIsProcessTrusted() else { return false }
        if let pid = last.pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            app.activate(options: [.activateIgnoringOtherApps])
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        TextInserter.deleteBackward(count: last.text.count)
        lastInsert = nil
        return true
    }

    /// The redo shortcut: erase what the last dictation inserted, re-run it through its AI
    /// pipeline, and insert the fresh result in its place. One key, whole loop.
    func redoLastInsertion() {
        guard canRegenerateLast else {
            announce(String(localized: "Nothing recent to redo"))
            return
        }
        regenerateLast()
    }

    var canRegenerateLast: Bool {
        guard let last = history.records.first else { return false }
        return regenerationMode(for: last) != nil
    }

    // MARK: Preview (mode Test Bench)

    /// Stage of a Utility file transcription. The caller shows it in-card.
    enum FileStage {
        case transcribing, polishing
    }

    /// One preview run: the output text, plus the reason when an AI mode
    /// fell back to the raw transcript. The cards show the reason. A raw
    /// passthrough must never pose as a cleaned result. Nil reason means
    /// cleanup applied, or the mode does not use AI. Raw-by-mode is not a
    /// fallback, so it carries no reason.
    struct PreviewOutcome {
        let text: String
        let rawFallbackReason: String?
    }

    /// Run a mode against sample text exactly as a real dictation would: vocabulary
    /// substitutions, then the AI transform when the mode uses AI and a cleanup
    /// engine is available. Lets the mode editor show what a mode produces before
    /// you use it.
    func preview(_ text: String, mode: Mode) async throws -> PreviewOutcome {
        var out = vocabulary.apply(to: text, dictionaryIDs: mode.dictionaryIDs)
        out = commands.apply(to: out, only: .punctuation)
        var rawFallbackReason: String?
        if mode.usesAI, !out.isEmpty {
            if cleanupAvailable(for: mode) {
                // A preview is work the user starts by hand. It runs on
                // the interactive budget, not the dictation budget (QA9 L2).
                let cleaned = await runCleanup(out, mode: mode, context: TransformContext(userName: promptUserName(for: mode)), interactive: true)
                if sessionCleanupApplied {
                    if cleaned != out {
                        out = vocabulary.apply(to: cleaned, dictionaryIDs: mode.dictionaryIDs)
                    }
                } else {
                    rawFallbackReason = sessionCleanupFallbackReason
                        ?? String(localized: "cleanup did not apply")
                }
            } else {
                rawFallbackReason = String(localized: "no cleanup model is available")
            }
        }
        out = commands.apply(to: out)
        if mode.trimTrailingNewlines ?? settings.trimTrailingNewlines { out = out.trimmingCharacters(in: .whitespacesAndNewlines) }
        return PreviewOutcome(text: out, rawFallbackReason: rawFallbackReason)
    }

    /// Start Auto classification on the committed prefix, to run beside the tail
    /// decode. Returns nil when Auto is off/suspended, the prefix is under 500
    /// characters (the classifier reads 400; the margin keeps a trailing
    /// directive, stripped later, from pulling different words into them), or
    /// a deterministic stage already settles the prefix.
    private func startEarlyVerdict(engine: WhisperEngine) -> Task<AutoContext.Verdict, Never>? {
        guard settings.aiCleanupEnabled, settings.autoContextMode, !sessionAutoSuspended,
              !sessionAppBindingWins else { return nil }
        let prefix = engine.committedTextSnapshot
        guard prefix.count >= 500, AutoContext.screen(prefix) == nil,
              AutoContext.destinationBias(bundleID: sessionBundleID) == nil else { return nil }
        yapdiag("auto: early classify started on \(prefix.count) committed chars")
        return Task { await classifyForAutoMode(prefix) }
    }

    /// One-word AI classification for Auto mode's ambiguous cases. Any failure or absence of an
    /// engine degrades safely to Clean Up.
    private func classifyForAutoMode(_ text: String) async -> AutoContext.Verdict {
        let probe = Mode(name: "Classifier", usesAI: true, instructions: AutoContext.aiPrompt)
        guard let transformer = cleanupTransformer(for: probe) else { return .cleanup }
        // Fast path while wedged (QA13): never queue behind the parked
        // decode. The snapshot never blocks the main actor.
        if let reason = LlamaEngine.healthSnapshotNonBlocking().wedgedReason {
            yapdiag("auto: classify skipped; engine wedged (\(reason))")
            return .cleanup
        }
        let sample = String(text.prefix(400))
        let progressCounter = ProgressCounter()
        // BOUNDED (QA13): this verdict gates the stop path, directly and
        // through the early-verdict task. An unbounded await here parked
        // the finishing task behind a generation that never answered, so
        // stop, toggle, and the Quick Edit sink never resolved. The
        // budget cancels the work at the deadline; token progress
        // extends it to the interactive hard cap.
        switch await Self.budgetedOutcome(seconds: Self.classifyBudgetSeconds,
                                          hardCapSeconds: Self.interactiveHardCapSeconds,
                                          progress: { progressCounter.value },
                                          work: {
            try await transformer.transform(sample, mode: probe, context: TransformContext(),
                                            onProgress: { progressCounter.record($0) })
        }) {
        case .value(let reply):
            return AutoContext.verdict(fromAI: reply)
        case .timedOut, .cancelled:
            yapdiag("auto: classify did not answer in budget; defaulting to Clean Up")
            return .cleanup
        case .failed(let error):
            if let llamaError = error as? LlamaEngine.LlamaError, case .wedged(let reason) = llamaError {
                yapdiag("auto: classify skipped; engine wedged (\(reason))")
            } else {
                yapdiag("auto: classify failed (\(error.localizedDescription)); defaulting to Clean Up")
            }
            return .cleanup
        }
    }

    // MARK: Cleanup engine routing

    /// The cleanup transformer to use: a downloaded GGUF (per-mode override, else the global
    /// selection) when its file is on disk; otherwise Apple's Foundation model; nil if neither
    /// is usable (caller inserts the raw transcript).
    /// The user's name is AMMUNITION for signing - small local models sign with any name
    /// they're given regardless of instructions (the recurring "- R" on plain cleanups).
    /// So the prompt only ever CONTAINS the name when the mode's job includes a sign-off:
    /// the Email mode, or custom instructions that mention signing. Everywhere else the
    /// no-name prompt branch applies, which explicitly forbids invented signatures.
    /// The name as it should be written: a name typed all in lowercase ("ryleigh") is
    /// capitalized; anything with its own casing ("McKay", "deVries") is kept exactly.
    nonisolated static func displayName(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name == name.lowercased() else { return name }
        return name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Consonant skeleton for "sounds like the user's name": vowels, h, y, and a silent gh
    /// dropped, doubles collapsed. Riley, Rylee, Reilly, and Ryleigh all become "rl".
    static func nameSkeleton(_ word: String) -> String {
        var s = word.lowercased().replacingOccurrences(of: "gh", with: "")
        s.removeAll { "aeiouyh".contains($0) || !$0.isLetter }
        var out = ""
        for c in s where out.last != c { out.append(c) }
        return out
    }

    /// A sign-off the recognizer misspelled ("Thank you, Riley.") becomes the name the user
    /// gave the app. Only the final word counts, only when it sits in sign-off position (after
    /// a comma or on its own line), only when it is capitalized like a name, and only when it
    /// sounds like the configured name. "Thanks, really." stays as spoken.
    static func fixSignOffName(in text: String, userName: String) -> String {
        let name = displayName(userName)
        guard name.count >= 3, !name.contains(" ") else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let re = try? NSRegularExpression(pattern: #"(?:,[ \t]*|\n[ \t]*)([A-Z][a-z]+)([.!]?)\s*$"#),
              let m = re.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let wordRange = Range(m.range(at: 1), in: trimmed) else { return text }
        let word = String(trimmed[wordRange])
        guard word != name, word.lowercased() != name.lowercased(),
              nameSkeleton(word) == nameSkeleton(name), !nameSkeleton(word).isEmpty else { return text }
        yapdiag("finish: sign-off \(word) -> \(name)")
        let lead = text.prefix(while: { $0.isWhitespace })
        let trail = String(text.reversed().prefix(while: { $0.isWhitespace }).reversed())
        return lead + trimmed.replacingCharacters(in: wordRange, with: name) + trail
    }

    private func promptUserName(for mode: Mode) -> String? {
        Self.signingName(for: mode, configuredName: settings.userName)
    }

    /// The name a cleanup prompt may carry, or nil. Nil (not "") when no name is
    /// configured: an empty string is non-nil, so it used to skip the no-name
    /// prompt branch's signature ban and disable the unauthorized-signoff strip,
    /// letting the model invent a signer ("John") with nothing to stop it (QA4 M4).
    nonisolated static func signingName(for mode: Mode, configuredName: String) -> String? {
        // Match explicit signing LANGUAGE only. Loose words backfire: Clean Up's instructions
        // mention "email addresses", and matching on "email" handed the name to Phi, which
        // promptly signed a plain cleanup with it.
        let signingWords = ["sign-off", "signoff", "signature", "sign as", "sign the", "sign it"]
        let wantsSignature = mode.id == BuiltInModes.email.id
            || signingWords.contains { mode.instructions.localizedCaseInsensitiveContains($0) }
        guard wantsSignature else { return nil }
        let name = displayName(configuredName)
        return name.isEmpty ? nil : name
    }

    private func cleanupTransformer(for mode: Mode) -> (any TextTransformer)? {
        // GGUF cleanup is BACK ON: the old segfault was never a llama/ggml version mismatch - the
        // package simply never defined GGML_USE_CPU, so ggml's backend registry had no CPU device
        // and llama's loader null-dereffed in make_cpu_buft_list. Fixed in Vendor Package.swift.
        let modelID = resolvedLanguageModelID(for: mode)
        if modelID != "apple", let model = models.model(id: modelID), model.runtime == .llamaCpp,
           let url = models.downloads.localURL(for: model) {
            return LlamaTransformer(modelURL: url)
        }
        if FoundationModelsTransformer.isAvailable { return aiTransformer }
        // Apple Intelligence unavailable or switched off: fall back to the bundled GGUF (Phi-3.5
        // ships inside the app) so AI cleanup works on EVERY Mac with zero Apple dependency.
        if let fallback = models.languageModels.first(where: { $0.runtime == .llamaCpp && models.downloads.localURL(for: $0) != nil }),
           let url = models.downloads.localURL(for: fallback) {
            return LlamaTransformer(modelURL: url)
        }
        return nil
    }

    /// Whether ANY cleanup engine can run for this mode right now.
    func cleanupAvailable(for mode: Mode) -> Bool { cleanupTransformer(for: mode) != nil }

    /// The cleanup pick order as a pure function. Order: the mode's own
    /// downloaded GGUF, then Apple Intelligence when it is available, then
    /// any downloaded GGUF. Nil means no engine can run. Every view that
    /// names the cleanup model must use this order. A second copy drifts.
    nonisolated static func effectiveCleanupModelName(modeLanguageModelID: String?,
                                                      resolvedID: String,
                                                      appleAvailable: Bool,
                                                      ggufName: (String) -> String?,
                                                      fallbackGGUFName: String?) -> String? {
        let id = modeLanguageModelID ?? resolvedID
        if id != "apple", let name = ggufName(id) { return name }
        if appleAvailable { return String(localized: "Apple Intelligence") }
        return fallbackGGUFName
    }

    /// The engine cleanupTransformer(for:) would pick for this mode, by
    /// name. Nil when no engine can run. The mode editors show this name.
    /// The history record stores this name. One derivation serves both.
    func effectiveCleanupName(for mode: Mode) -> String? {
        Self.effectiveCleanupModelName(
            modeLanguageModelID: mode.languageModelID,
            resolvedID: resolvedLanguageModelID(for: mode),
            appleAvailable: FoundationModelsTransformer.isAvailable,
            ggufName: { id in
                guard let model = models.model(id: id), model.runtime == .llamaCpp,
                      models.downloads.localURL(for: model) != nil else { return nil }
                return model.displayName
            },
            fallbackGGUFName: models.languageModels.first(where: {
                $0.runtime == .llamaCpp && models.downloads.localURL(for: $0) != nil
            })?.displayName)
    }

    /// The warning the mode editor shows when no cleanup engine can run.
    /// The note names the model the mode asked for. Nil when an engine can
    /// run. A downloaded GGUF that can run means no warning, even when
    /// Apple Intelligence is off.
    func cleanupModeNote(for mode: Mode) -> String? {
        guard mode.usesAI, effectiveCleanupName(for: mode) == nil else { return nil }
        let resolvedID = resolvedLanguageModelID(for: mode)
        let requested: String
        if let model = models.model(id: resolvedID), model.runtime == .llamaCpp {
            requested = model.displayName
        } else {
            requested = String(localized: "Apple Intelligence")
        }
        return Self.cleanupUnavailableNote(requestedName: requested)
    }

    /// The no-engine warning text for one requested model name.
    nonisolated static func cleanupUnavailableNote(requestedName: String) -> String {
        String(localized: "\(requestedName) is not available, so this mode inserts the raw transcript. Download a cleanup model in AI Models, or enable Apple Intelligence in System Settings.")
    }

    /// Energy settings: after the configured idle time, drop the cached Whisper context and
    /// Phi model so the app goes back to a tiny footprint. Any new session cancels the timer.
    /// 0 seconds = unload immediately after each dictation; -1 = keep loaded until quit.
    private func scheduleModelCooldown() {
        modelCooldownTask?.cancel()
        let seconds = settings.modelCooldownSeconds
        guard seconds >= 0 else { return }
        modelCooldownTask = Task { @MainActor [weak self] in
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            // Eviction runs off the main actor and never waits on an
            // inference lock. While the controller is busy or any generation
            // is in flight (dictation cleanup, transcription, or a warm-up
            // completion), wait briefly and retry. start() cancels this
            // task, so the retry never outlives the idle window.
            while !Task.isCancelled {
                let generationBusy = LlamaEngine.isGenerationInFlight
                    || WhisperEngine.isGenerationInFlight
                if !self.isBusy, !generationBusy {
                    let evicted = await Task.detached(priority: .utility) {
                        WhisperEngine.evictCachedContext() && LlamaEngine.evictCachedModel()
                    }.value
                    if evicted {
                        yapdiag("energy: models unloaded after \(seconds)s idle")
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// One cleanup call, whichever engine is selected. Falls back to the input on empty/failed.
    /// True when the model ECHOED reference material (the selected text or clipboard fed in as
    /// context) instead of writing the user's words: nearly all of the output's words come from
    /// the reference. Reference is context, never content - an echo must never be pasted.
    private static func echoesReference(_ output: String, _ reference: String?) -> Bool {
        guard let ref = reference, ref.count > 80 else { return false }
        let outWords = output.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard outWords.count > 15 else { return false }
        let refSet = Set(ref.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }))
        let overlap = outWords.filter { refSet.contains($0) }.count
        return Double(overlap) / Double(outWords.count) > 0.85
    }

    /// Human-readable name of the engine cleanupTransformer(for:) would pick - recorded into
    /// history so a bad output can be blamed on the right model. Delegates to
    /// effectiveCleanupName(for:) so the record and the editor cannot drift.
    private func cleanupEngineName(for mode: Mode) -> String? {
        effectiveCleanupName(for: mode)
    }

    /// Backstop for the recurring phantom "- R": when no signature was authorized for this
    /// pass (context.userName is nil), a trailing line that is JUST the user's name (with an
    /// optional dash) was invented by the model - drop it. Only fires when the raw dictation
    /// didn't itself end with the name.
    private func stripUnauthorizedSignoff(_ cleaned: String, raw: String) -> String {
        let stripped = Self.stripUnauthorizedSignoff(cleaned, raw: raw,
                                                     configuredName: settings.userName)
        if stripped != cleaned {
            yapdiag("cleanup: stripped unauthorized sign-off")
        }
        return stripped
    }

    /// Pure form of the sign-off backstop. A trailing line that is ONLY a name
    /// (optional dash) is invented when the raw dictation did not end with that
    /// name. With a configured name it must be that name; with NO name configured
    /// any standalone capitalized name line goes (QA4 M4: the model signed
    /// "John" and the old guard no-oped on the empty name). A bare closing line
    /// ("Best,") above a stripped name goes with it. Never empties the text.
    nonisolated static func stripUnauthorizedSignoff(_ cleaned: String, raw: String, configuredName: String) -> String {
        let configured = configuredName.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let tail = lines.last, tail.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last?.trimmingCharacters(in: .whitespaces), !last.isEmpty else { return cleaned }
        let core = last.drop(while: { "-\u{2013}\u{2014} ".contains($0) })
        let namePattern = "^[A-Z][A-Za-z'-]{1,29}$"
        guard core.range(of: namePattern, options: .regularExpression) != nil else { return cleaned }
        if !configured.isEmpty, core.caseInsensitiveCompare(configured) != .orderedSame { return cleaned }
        let rawTail = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !rawTail.hasSuffix(core.lowercased()) else { return cleaned }
        var cut = lines.count - 1
        // A bare closing line above the invented name is part of the same signature.
        if cut >= 2 {
            let above = lines[cut - 1].trimmingCharacters(in: .whitespaces).lowercased()
            let closings: Set<String> = ["best,", "best", "best regards,", "best regards", "regards,",
                                         "regards", "thanks,", "thanks", "thank you,", "thank you",
                                         "cheers,", "cheers", "sincerely,", "sincerely", "warmly,", "warmly"]
            if closings.contains(above) { cut -= 1 }
        }
        var kept = Array(lines[..<cut])
        while let tail = kept.last, tail.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        guard !kept.isEmpty else { return cleaned }
        return kept.joined(separator: "\n")
    }

#if DEBUG
    /// Test-harness entry to the REAL cleanup path (model call plus every guard), so the
    /// bench measures what a live dictation would insert, not the bare model output.
    func debugRunCleanup(_ text: String, mode: Mode) async -> String {
        await runCleanup(text, mode: mode, context: TransformContext())
    }
#endif

    /// Fillers a cleanup is allowed to remove. Anything else the user said is content and comes
    /// back if the model dropped it.
    nonisolated static let cleanupFillers: Set<String> = [
        "um", "uh", "uhm", "umm", "er", "ah", "hmm", "mm", "mhm", "oh", "like", "basically",
        "actually", "literally", "okay", "ok", "well", "yeah", "anyway", "so", "right",
    ]
    nonisolated static let cleanupFillerPhrases: Set<String> = [
        "you know", "i mean", "sort of", "kind of", "or whatever", "and stuff", "you know what i mean",
    ]

    /// Put back the words a cleanup DROPPED. Clean Up is allowed to remove fillers, false starts
    /// and stutters and to correct recognition errors; it is not allowed to lose anything else,
    /// and the small model does: "for example" gone from a 36-word dictation, a whole sentence
    /// gone from a 49-word one, "fucking" removed twice (all 2026-09-16, all under the 25%
    /// sentence-loss threshold). The raw and cleaned texts are aligned word by word; every
    /// deleted run that is not filler or a stutter, and every replacement that shrinks the
    /// run by two or more words, is spliced back from the raw transcript's own tokens, so the
    /// punctuation the user got around those words is theirs. A run whose words the model
    /// moved elsewhere is not a deletion and is left alone. Returns the text and what it put
    /// back, for the log.
    nonisolated static func restoreDroppedWords(in cleaned: String, from raw: String) -> (text: String, restored: [String]) {
        let rawTok = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        let outTok = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        func norm(_ t: String) -> String {
            String(t.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
        }
        let a = rawTok.map(norm), b = outTok.map(norm)
        guard !a.isEmpty, !b.isEmpty, a.count <= 3000, b.count <= 3000 else { return (cleaned, []) }
        // LCS table for the alignment.
        var dp = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                dp[i][j] = (a[i] == b[j] && !a[i].isEmpty) ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        // Walk it into ops: (deleted raw range, inserted out range) at each divergence.
        var ops: [(del: Range<Int>, ins: Range<Int>)] = []
        var i = 0, j = 0, di = 0, dj = 0
        func flush() { if di < i || dj < j { ops.append((di..<i, dj..<j)) }; di = i; dj = j }
        while i < a.count, j < b.count {
            if a[i] == b[j], !a[i].isEmpty { flush(); i += 1; j += 1; di = i; dj = j }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        i = a.count; j = b.count; flush()
        let insertedWords = Set(ops.flatMap { b[$0.ins] }.filter { !$0.isEmpty })
        func isAllowedDrop(_ run: Range<Int>) -> Bool {
            let words = a[run].filter { !$0.isEmpty }
            if words.isEmpty { return true }
            if cleanupFillerPhrases.contains(words.joined(separator: " ")) { return true }
            if words.allSatisfy({ cleanupFillers.contains($0) }) { return true }
            // A stutter or false start: the run repeats what immediately follows or precedes it
            // (the alignment may keep either twin).
            let after = Array(a[run.upperBound..<min(a.count, run.upperBound + words.count)]).filter { !$0.isEmpty }
            if !after.isEmpty, Array(words.suffix(after.count)) == after { return true }
            let before = Array(a[max(0, run.lowerBound - words.count)..<run.lowerBound]).filter { !$0.isEmpty }
            if !before.isEmpty, Array(words.prefix(before.count)) == before { return true }
            // The words were moved, not lost.
            if words.allSatisfy({ insertedWords.contains($0) }) { return true }
            return false
        }
        var restored: [String] = []
        var result = outTok
        // Apply from the end so earlier indices stay valid.
        for op in ops.reversed() {
            let deleted = a[op.del].filter { !$0.isEmpty }
            let inserted = b[op.ins].filter { !$0.isEmpty }
            if inserted.isEmpty {
                if isAllowedDrop(op.del) { continue }
                let back = Array(rawTok[op.del])
                result.replaceSubrange(op.ins.lowerBound..<op.ins.lowerBound, with: back)
                restored.append(back.joined(separator: " "))
            } else if deleted.count - inserted.count >= 2, !isAllowedDrop(op.del) {
                // A "correction" that swallowed two or more words is a deletion in disguise.
                let back = Array(rawTok[op.del])
                result.replaceSubrange(op.ins, with: back)
                restored.append(back.joined(separator: " "))
            }
        }
        guard !restored.isEmpty else { return (cleaned, []) }
        return (result.joined(separator: " "), restored.reversed())
    }

    static func restoreCensoredWords(in cleaned: String, from raw: String) -> String {
        guard cleaned.contains("*"), !raw.contains("*") else { return cleaned }
        let rawWords = raw.split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard let re = try? NSRegularExpression(pattern: #"\b([A-Za-z])\*+([A-Za-z]*)\b"#) else { return cleaned }
        // A bleeped word may also have been re-inflected ("fucking" -> "f**kings"), so the
        // match is by first letter, a length within two, and the visible ending compared
        // with common inflections peeled off both sides. The word the user SAID wins.
        func stem(_ w: String) -> String {
            for suffix in ["ing", "ed", "es", "s"] where w.count > suffix.count + 2 && w.hasSuffix(suffix) {
                return String(w.dropLast(suffix.count))
            }
            return w
        }
        let ns = cleaned as NSString
        var out = cleaned
        for m in re.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)).reversed() {
            let token = ns.substring(with: m.range)
            let first = ns.substring(with: m.range(at: 1)).lowercased()
            let tail = ns.substring(with: m.range(at: 2)).lowercased()
            let candidates = rawWords.filter { w in
                let lw = w.lowercased()
                guard lw.hasPrefix(first), abs(lw.count - token.count) <= 2 else { return false }
                if tail.isEmpty { return true }
                return lw.hasSuffix(tail) || stem(lw).hasSuffix(stem(tail)) || stem(lw).hasSuffix(tail) || lw.hasSuffix(stem(tail))
            }
            if let word = candidates.min(by: { abs($0.count - token.count) < abs($1.count - token.count) }) {
                yapdiag("cleanup: restored censored word \(token) -> \(word)")
                out = (out as NSString).replacingCharacters(in: m.range, with: word)
            }
        }
        return out
    }

    /// Total cleanup budget across every chunk. Legit single-chunk runs
    /// finish in seconds (worst seen: ~14s cold); 30s only ever fires on a
    /// hang or a dictation long enough to chunk for over half a minute.
    /// Dictation cleanup keeps this fixed bound. Interactive work the
    /// user starts by hand uses the interactive budget below (QA9 L2).
    static let cleanupBudgetSeconds: Double = 30

    /// Soft window for the Auto one-word classification. The verdict
    /// gates the stop path, so it must never wait unbounded behind a
    /// parked generation (QA13). Token progress extends the window to
    /// the interactive hard cap, as for other interactive runs.
    static let classifyBudgetSeconds: Double = 30

    /// Bound for the delivery-time wait on the surround pre-read. The
    /// read budgets itself in seconds; this cap only stops a wedged
    /// read from holding delivery open (QA13).
    static let surroundPreReadBudgetSeconds: Double = 8

    /// The wedged-engine status copy, shared by every main-actor entry
    /// that must answer while a generation is parked (QA13). One
    /// wording: the reason, plus the restart route. Mirrors the
    /// `LlamaError.wedged` copy cleanup failures already carry.
    nonisolated static func wedgedStatusText(reason: String) -> String {
        LlamaEngine.LlamaError.wedged(reason: reason).errorDescription
            ?? String(localized: "The cleanup model is not responding. Restart Habla to recover; your text is kept raw.")
    }

    /// Soft window for user-started interactive runs (AI actions, the
    /// Utility Transform preview). A run with no token progress for one
    /// full window stops here. The Apple path reports no tokens, so this
    /// window is its whole bound.
    static let interactiveBudgetSeconds: Double = 60

    /// Hard cap for interactive runs. Token progress extends the soft
    /// window one window at a time, never past this cap. The bound is
    /// stated in the busy UI and in the timeout reason.
    static let interactiveHardCapSeconds: Double = 300

    /// Floor for the dictation transcription budget. A short press on
    /// slow hardware still pays model load and fixed decode costs, so
    /// the bound never drops under two minutes of wall time.
    static let dictationTranscriptionFloorSeconds: Double = 120

    /// Multiple of clip length in the dictation transcription budget.
    /// Healthy transcription runs far inside real time even with the
    /// rescue passes; five times the clip leaves generous room for a
    /// long dictation on slow hardware (QA12).
    static let dictationTranscriptionMultiple: Double = 5

    /// The dictation transcription budget for one clip: the floor, or
    /// five times the clip length when that is larger. It scales with
    /// the audio, so no fixed cap can trip on a legitimately long
    /// dictation. Pure, so tests pin the scaling.
    nonisolated static func dictationTranscriptionBudgetSeconds(clipSeconds: Double) -> Double {
        max(dictationTranscriptionFloorSeconds, clipSeconds * dictationTranscriptionMultiple)
    }

    /// The visible message for an empty transcript. An abandoned run
    /// names its timeout; a silent run keeps the no-voice copy. Pure,
    /// so tests pin both.
    nonisolated static func emptyTranscriptMessage(transcriptionAbandoned: Bool) -> String {
        transcriptionAbandoned
            ? String(localized: "Transcription timed out. Nothing was transcribed or pasted.")
            : String(localized: "Didn't catch that. Nothing was transcribed.")
    }

    /// Whether a passed soft deadline extends again. Extension needs a
    /// progress source, progress since the last check, and room under
    /// the hard cap. Pure, so tests pin the decision table.
    nonisolated static func shouldExtendBudget(elapsed: Double, softSeconds: Double,
                                               hardCapSeconds: Double, hasProgressSource: Bool,
                                               progressAdvanced: Bool) -> Bool {
        guard hasProgressSource, progressAdvanced else { return false }
        return elapsed < hardCapSeconds
    }

    /// Monotonic token counter for one interactive run. Engines report a
    /// per-call count (a fresh chunk restarts near zero). The counter
    /// folds reports into one rising total: a restart resyncs the base,
    /// equal or lower reports add nothing.
    final class ProgressCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var totalStorage = 0
        private var lastReportedStorage = 0

        func record(_ reported: Int) {
            lock.lock(); defer { lock.unlock() }
            if reported < lastReportedStorage { lastReportedStorage = reported }
            if reported > lastReportedStorage {
                totalStorage += reported - lastReportedStorage
                lastReportedStorage = reported
            }
        }

        var value: Int {
            lock.lock(); defer { lock.unlock() }
            return totalStorage
        }
    }

    /// How a budgeted attempt ended. The preview cards name the
    /// failure. Live delivery only needs value-or-raw.
    enum BudgetOutcome<T> {
        case value(T)
        case timedOut
        case cancelled
        case failed(Error)
    }

    /// Race work against a deadline. First finisher wins. At the deadline
    /// the work task is cancelled, so the generation stops. Cancellation
    /// must reach the engine:
    /// - The llama path bridges task cancellation to a token. The token
    ///   stops the decode loop. The ggml abort callback stops compute.
    /// - The Apple path throws CancellationError from respond(to:). The
    ///   chunk loops also check for cancellation between chunks.
    /// A late result can still arrive after the deadline. The gate drops
    /// it. The caller already holds the raw transcript by then.
    ///
    /// Interactive runs pass a hard cap and a token-progress probe. The
    /// watchdog then extends the soft deadline one window at a time
    /// while the probe value rises, never past the cap. With no probe
    /// the deadline is fixed, as before. Cancelling the caller's task
    /// ends the race as `.cancelled` at once and cancels the work.
    nonisolated static func budgetedOutcome<T: Sendable>(seconds: Double,
                                                         hardCapSeconds: Double? = nil,
                                                         progress: (@Sendable () -> Int)? = nil,
                                                         work: @escaping @Sendable () async throws -> T) async -> BudgetOutcome<T> {
        let gate = ResumeGate<BudgetOutcome<T>>()
        let callerCancelled = LlamaEngine.CompletionFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let workTask = Task.detached {
                    do {
                        gate.resume(continuation, with: .value(try await work()))
                    } catch {
                        gate.resume(continuation, with: .failed(error))
                    }
                }
                if Task.isCancelled {
                    gate.resume(continuation, with: .cancelled)
                    workTask.cancel()
                    return
                }
                let hardCap = hardCapSeconds ?? seconds
                let start = Date()
                var deadline = start.addingTimeInterval(seconds)
                var lastProgress = progress?() ?? 0
                Task.detached {
                    while !gate.isResumed {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        if gate.isResumed { return }
                        if callerCancelled.isDone {
                            gate.resume(continuation, with: .cancelled)
                            workTask.cancel()
                            yapdiag("budget: caller cancelled; work task cancelled")
                            return
                        }
                        let now = Date()
                        guard now >= deadline else { continue }
                        let current = progress?() ?? lastProgress
                        let advanced = current > lastProgress
                        lastProgress = current
                        let elapsed = now.timeIntervalSince(start)
                        if Self.shouldExtendBudget(elapsed: elapsed, softSeconds: seconds,
                                                   hardCapSeconds: hardCap,
                                                   hasProgressSource: progress != nil,
                                                   progressAdvanced: advanced) {
                            deadline = min(now.addingTimeInterval(seconds),
                                           start.addingTimeInterval(hardCap))
                            yapdiag("budget: extending deadline; progress=\(current) elapsed=\(Int(elapsed))s")
                            continue
                        }
                        // Claim the timeout first. A fast cancellation
                        // failure in the work must not win the gate and
                        // pose as a model error.
                        gate.resume(continuation, with: .timedOut)
                        workTask.cancel()
                        yapdiag("budget: deadline reached at \(Int(elapsed))s (progress=\(current)); work task cancelled")
                        return
                    }
                }
            }
        } onCancel: {
            callerCancelled.markDone()
        }
    }

    /// Race work against a deadline. A timeout or a throw returns nil.
    /// The work task is cancelled at the deadline. See budgetedOutcome.
    nonisolated static func budgeted<T: Sendable>(seconds: Double,
                                                  work: @escaping @Sendable () async throws -> T) async -> T? {
        switch await budgetedOutcome(seconds: seconds, work: work) {
        case .value(let value): return value
        case .timedOut, .cancelled, .failed: return nil
        }
    }

    /// Budget for the Utility decode stage. A healthy decode of a short
    /// speech file takes under a second (QA8 sample). Long files decode
    /// far faster than real time. 120s only ever fires on a hang, such as
    /// a thread parked inside AVAssetReader (QA8). Whisper gets no budget:
    /// a long file transcribes for minutes by design. Cancel still stops
    /// a Utility job at any stage.
    static let utilityDecodeBudgetSeconds: Double = 120

    /// How a raced Utility file stage ended.
    enum FileLoadOutcome<T> {
        case value(T)
        case timedOut
        case cancelled
        case failed(Error)
    }

    /// Why a Utility file job stopped without a result. The card shows
    /// the description as its error. A cancel promises no save. A decode
    /// timeout names the file and the budget.
    enum UtilityFileJobError: LocalizedError {
        case cancelled
        case decodeTimedOut(String)

        var errorDescription: String? {
            switch self {
            case .cancelled:
                String(localized: "Transcription cancelled — nothing saved.")
            case .decodeTimedOut(let name):
                String(localized: "Couldn't read \(name). Decoding timed out after \(Int(DictationController.utilityDecodeBudgetSeconds)) seconds; nothing was saved. The file may be damaged, or in a format Habla cannot read.")
            }
        }
    }

    /// Race one Utility file stage against a deadline and the job gate.
    /// First finisher wins. The gate watcher polls `isLive`. A dead job
    /// resolves as cancelled at once. The deadline resolves as timedOut
    /// when the caller sets one. The loser task is cancelled. That stop
    /// is cooperative only. A decode parked inside a synchronous
    /// AVAssetReader call may keep running on its thread. Its late
    /// result still loses: the gate drops every resume after the first.
    /// The caller then throws. No transcript, clipboard, or History
    /// write can come from the abandoned stage (QA8).
    nonisolated static func fileLoadOutcome<T: Sendable>(deadlineSeconds: Double?,
                                                         isLive: @escaping @Sendable () -> Bool,
                                                         work: @escaping @Sendable () async throws -> T) async -> FileLoadOutcome<T> {
        let gate = ResumeGate<FileLoadOutcome<T>>()
        return await withCheckedContinuation { continuation in
            let workTask = Task.detached {
                do {
                    gate.resume(continuation, with: .value(try await work()))
                } catch {
                    gate.resume(continuation, with: .failed(error))
                }
            }
            if let deadlineSeconds {
                Task.detached {
                    try? await Task.sleep(nanoseconds: UInt64(deadlineSeconds * 1_000_000_000))
                    if gate.resume(continuation, with: .timedOut) {
                        workTask.cancel()
                        yapdiag("utilityFile: stage timed out after \(Int(deadlineSeconds))s; work task cancelled, late result quarantined")
                    }
                }
            }
            Task.detached {
                while !gate.isResumed {
                    if !isLive() {
                        if gate.resume(continuation, with: .cancelled) {
                            workTask.cancel()
                        }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
            }
        }
    }

    /// The usedAI flag a history record carries: true only when an AI mode's
    /// cleanup actually produced the final text. Either engine counts (Apple
    /// Intelligence or the bundled/downloaded GGUF); a mode that merely could
    /// have cleaned up, or a cleanup whose output a guard discarded, does not.
    nonisolated static func recordedUsedAI(modeUsesAI: Bool, cleanupModel: String?, cleanupApplied: Bool) -> Bool {
        modeUsesAI && cleanupModel != nil && cleanupApplied
    }

    /// `interactive` runs (the Utility Transform preview, QA9 L2) use
    /// the progress-aware interactive budget. Dictation and file polish
    /// keep the fixed cleanup budget.
    private func runCleanup(_ text: String, mode: Mode, context: TransformContext,
                            interactive: Bool = false) async -> String {
        guard let transformer = cleanupTransformer(for: mode) else {
            sessionCleanupFallbackReason = String(localized: "no cleanup model is available")
            return text
        }
        // THE choke point for the name: whatever context a caller built (the live-session one
        // includes the name unconditionally), the prompt only carries it if this mode signs.
        var context = context
        context.userName = promptUserName(for: mode)
        sessionCleanupModel = cleanupEngineName(for: mode)
        sessionCleanupApplied = false
        sessionCleanupFallbackReason = nil
        let stageClock = Date()
        defer {
            sessionCleanupSeconds = Date().timeIntervalSince(stageClock)
            yapdiag(String(format: "stage: cleanup %.2fs (\(sessionCleanupModel ?? "?"))", Date().timeIntervalSince(stageClock)))
        }
        // Cleanup has a hard budget. A generation that hangs (or runs chunk
        // after chunk on a long dictation) must never pin the phase at
        // Cleaning while the words wait: past the budget the raw transcript
        // is the delivery. The budget cancels the work task at the deadline.
        // The llama token and the ggml abort callback stop the generation.
        // CPU burn stops with it. See budgetedOutcome. Interactive
        // previews extend only while tokens flow, to the hard cap (QA9 L2).
        let progressCounter = interactive ? ProgressCounter() : nil
        let modelOutput: String
        switch await Self.budgetedOutcome(seconds: interactive ? Self.interactiveBudgetSeconds : Self.cleanupBudgetSeconds,
                                          hardCapSeconds: interactive ? Self.interactiveHardCapSeconds : nil,
                                          progress: progressCounter.map { counter in { counter.value } },
                                          work: {
            try await transformer.transform(text, mode: mode, context: context,
                                            onProgress: progressCounter.map { counter in { counter.record($0) } })
        }) {
        case .value(let value):
            modelOutput = value
        case .timedOut:
            let elapsed = Date().timeIntervalSince(stageClock)
            yapdiag("cleanup: exceeded budget at \(Int(elapsed))s, generation cancelled, using raw transcript")
            sessionCleanupFallbackReason = interactive
                ? Self.aiActionTimeoutReason(seconds: elapsed)
                : String(localized: "timed out after \(Int(Self.cleanupBudgetSeconds))s; generation stopped")
            return text
        case .cancelled:
            yapdiag("cleanup: cancelled by caller, generation stopped, using raw transcript")
            sessionCleanupFallbackReason = String(localized: "cancelled; generation stopped")
            return text
        case .failed(let error):
            yapdiag("cleanup: generation failed (\(error.localizedDescription)), using raw transcript")
            sessionCleanupFallbackReason = String(localized: "the cleanup model failed: \(error.localizedDescription)")
            return text
        }
        guard !modelOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            sessionCleanupFallbackReason = String(localized: "the model returned no text")
            return text
        }
        // CENSOR guard (every mode): a model that bleeps a word the speaker said ("f**ked")
        // gets the spoken word back. Only tokens with asterisks that the raw transcript does
        // not contain are touched, matched by first letter, length, and visible ending.
        let cleaned = Self.restoreCensoredWords(in: modelOutput, from: text)
        // If the model answered/refused instead of cleaning, DISCARD it and keep the raw words -
        // never insert an assistant reply into the user's document.
        if FoundationModelsTransformer.looksLikeAssistantResponse(cleaned) {
            yapdiag("cleanup: discarded assistant-style output, using raw transcript")
            sessionCleanupFallbackReason = String(localized: "the model replied instead of cleaning up")
            return text
        }
        // Runaway-hallucination guard: cleanup fixes and reformats, it never MASSIVELY expands.
        // If the output balloons far past the input (e.g. a 15-word note became a 250-word "guide")
        // the model fabricated content - keep the raw transcript instead.
        let inWords = text.split(whereSeparator: \.isWhitespace).count
        let outWords = cleaned.split(whereSeparator: \.isWhitespace).count
        if inWords > 0, outWords > max(inWords * 3, inWords + 40) {
            yapdiag("cleanup: discarded over-expanded output (\(inWords)->\(outWords) words)")
            sessionCleanupFallbackReason = String(localized: "the model output was discarded (far longer than the transcript)")
            return text
        }
        // Reference-echo guard: output that is essentially the SELECTION or CLIPBOARD came from
        // the context, not the dictation - keep the user's own words instead.
        if Self.echoesReference(cleaned, context.selectedText) || Self.echoesReference(cleaned, context.clipboard) {
            yapdiag("cleanup: discarded reference-echo output, using raw transcript")
            sessionCleanupFallbackReason = String(localized: "the model echoed reference text instead of cleaning up")
            return text
        }
        // ELLIPSIS guard (every mode): an ellipsis the speaker never said is the small
        // model marking where it DELETED something ("I tried... It often adds an ellipsis"
        // from a 22-word transcript with a whole sentence gone - caught live, and the user
        // reported it happens often). Whisper writes "..." itself when speech trails off,
        // so only an ellipsis absent from the raw transcript counts.
        let rawHasEllipsis = text.contains("...") || text.contains("\u{2026}")
        if !rawHasEllipsis, cleaned.contains("...") || cleaned.contains("\u{2026}") {
            yapdiag("cleanup: discarded output that invented an ellipsis, using raw transcript")
            sessionCleanupFallbackReason = String(localized: "the model output was discarded (it invented an ellipsis)")
            return text
        }
        // SENTENCE-LOSS guard (preserve-style cleanup only: Clean Up, and Auto's
        // conservative repair). Those modes remove fillers and fix errors; they never
        // shorten. Losing more than a quarter of the words means content was dropped.
        let preserving = mode.id == BuiltInModes.clean.id
            || mode.instructions.contains("repairing a speech-to-text transcript")
        if preserving, inWords >= 8, Double(outWords) < Double(inWords) * 0.75 {
            yapdiag("cleanup: discarded output that dropped content (\(inWords)->\(outWords) words), using raw transcript")
            sessionCleanupFallbackReason = String(localized: "the model output was discarded (it dropped content)")
            return text
        }
        // LOOP guards (preserving modes): a looping transcript made the model copy the loop
        // forty times over, garble the end, and stop mid-sentence at its token limit (Oct 3
        // 2026, 465 words in, 1,132 out). Growth past 1.3x plus 20 words, any sentence
        // repeated more than the raw text repeats it, or a long output that ends mid-sentence
        // when the raw text did not, all mean the raw transcript is the better text.
        if preserving {
            if CleanupGuards.growsTooMuch(inWords: inWords, outWords: outWords) {
                yapdiag("cleanup: discarded output that grew too much (\(inWords)->\(outWords) words), using raw transcript")
                sessionCleanupFallbackReason = String(localized: "the model output was discarded (it grew too much)")
                return text
            }
            if CleanupGuards.repeatsMoreThanInput(raw: text, output: cleaned) {
                yapdiag("cleanup: discarded output that repeats a sentence more than the dictation did, using raw transcript")
                sessionCleanupFallbackReason = String(localized: "the model output was discarded (it repeated content)")
                return text
            }
            if CleanupGuards.endsMidSentence(raw: text, output: cleaned) {
                yapdiag("cleanup: discarded output that stopped mid-sentence, using raw transcript")
                sessionCleanupFallbackReason = String(localized: "the model output was discarded (it stopped mid-sentence)")
                return text
            }
            if CleanupGuards.dropsTail(raw: text, output: cleaned) {
                yapdiag("cleanup: discarded output that left the end of the dictation out, using raw transcript")
                sessionCleanupFallbackReason = String(localized: "the model output was discarded (it left out the end)")
                return text
            }
        }
        // PARAPHRASE-DRIFT guard (Clean Up only - other modes rewrite by design): cleanup
        // must PRESERVE the user's wording, but a small model on a long input slides into
        // formalizing paraphrase ("make sure to" -> "ensure that", invented connectives).
        // If too few of the raw content words survived, the model rewrote rather than
        // cleaned - keep the user's own words. (Caught live: a 100s dictation came back
        // restyled with fabricated phrasing.)
        if mode.id == BuiltInModes.clean.id {
            let rawWords = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init).filter { $0.count >= 4 }
            if rawWords.count >= 25 {
                let cleanSet = Set(cleaned.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                let kept = rawWords.filter { cleanSet.contains($0) }.count
                let retention = Double(kept) / Double(rawWords.count)
                if retention < 0.72 {
                    yapdiag("cleanup: discarded paraphrase-drift output (retention \(String(format: "%.2f", retention))), using raw transcript")
                    sessionCleanupFallbackReason = String(localized: "the model output was discarded (it rewrote your words)")
                    return text
                }
            }
        }
        var kept = cleaned
        if preserving {
            let (patched, restored) = Self.restoreDroppedWords(in: cleaned, from: text)
            if !restored.isEmpty {
                yapdiag("cleanup: restored \(restored.count) dropped run(s): \(restored.map { $0.debugDescription }.joined(separator: ", "))")
                kept = patched
            }
        }
        sessionCleanupApplied = true
        if context.userName == nil {
            return stripUnauthorizedSignoff(kept, raw: text)
        }
        return kept
    }

    // MARK: Transcribe a file

#if DEBUG
    /// Test-harness transcription: the full real pipeline (media decode -> speech
    /// enhancer -> whisper, same engine selection as a live session) with ZERO side
    /// effects - no clipboard, no insertion, no history, no UI phases.
    func debugTranscribeQuiet(_ url: URL) async throws -> String {
        let mode = activeMode
        let engine = makeEngine(for: mode, livePreview: false)
        // The batch harness respects cancel() like a file job (QA13 lane
        // proof): pass loops stop between passes on the picker gate.
        let pickerJob = pickerFileJobGate.begin()
        engine.setDecodeLiveCheck { [pickerFileJobGate] in pickerFileJobGate.isLive(pickerJob) }
        try await engine.beginSession(localeIdentifier: mode.localeIdentifier ?? settings.localeIdentifier) { _ in }
        try await MediaAudioDecoder.decode(url: url) { buffer in engine.append(buffer) }
        return try await engine.endSession()
    }
#endif

    /// Transcribe an existing audio file with the active mode, exactly like superwhisper's
    /// "Transcribe file". Result goes to the clipboard and History (not typed, since there's no
    /// live cursor context). Runs off any live dictation.
    func transcribeFile(_ url: URL, insertInto target: NSRunningApplication? = nil) {
        guard phase == .idle || isErrorPhase else {
            flashStatus(String(localized: "Finish the current dictation before transcribing a file."))
            return
        }
        lastError = nil
        errorResetTask?.cancel()
        // Own a session id for the job. Cancel bumps the id, and the
        // job checks it before it delivers or records (QA7 L-c). The
        // flag also keeps the panel on the mini pill for the job (L-b).
        sessionID += 1
        let fileSession = sessionID
        isFileTranscription = true
        let mode = activeMode
        let locale = mode.localeIdentifier ?? settings.localeIdentifier
        setPhase(.transcribing)
        // Show progress and the result where the user is looking. Without the
        // panel, a file transcription ran invisibly: its error appeared only
        // in the main-window strip for four seconds, then vanished.
        if settings.showRecordingPanel { onPresentPanel?() }
        // Arm Escape for the job now that its panel is up. The app's
        // save/open panel stand-down still wins while a modal panel
        // is key (QA7 L-a); Escape then runs the same cancel() the
        // pill X runs (QA8 L3).
        if Self.escapeArmsForFileJob(isFileTranscription: isFileTranscription,
                                     panelIsPresented: panelIsPresented, isBusy: isBusy) {
            onFileJobDidStart?()
        }
        Task {
            do {
                let engine = makeEngine(for: mode, livePreview: false)   // no UI wants partials here
                let pickerJob = pickerFileJobGate.begin()
                engine.setDecodeLiveCheck { [pickerFileJobGate] in pickerFileJobGate.isLive(pickerJob) }
                try await engine.beginSession(localeIdentifier: locale) { _ in }
                guard Self.fileJobStillLive(fileSession: fileSession, currentSession: sessionID) else {
                    yapdiag("transcribeFile: cancelled before decode; nothing saved")
                    Task { await engine.cancel() }
                    return
                }
                // Decode the audio track of ANY media file - audio or video, any extension - so
                // an .mp4, a .mov, or a renamed clip all work, not just AVAudioFile's formats.
                try await MediaAudioDecoder.decode(url: url) { buffer in engine.append(buffer) }
                let raw = try await engine.endSession()
                guard Self.fileJobStillLive(fileSession: fileSession, currentSession: sessionID) else {
                    yapdiag("transcribeFile: cancelled after decode; nothing saved")
                    return
                }
                guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    isFileTranscription = false
                    setError(String(localized: "No speech found in \(url.lastPathComponent)."))
                    schedulePanelDismissAfterError()
                    return
                }
                setPhase(.transforming)
                sessionCleanupModel = nil
                sessionCleanupApplied = false
                sessionCleanupFallbackReason = nil
                let text = await polishOutcome(raw, mode: mode, context: TransformContext(userName: promptUserName(for: mode))).text
                guard Self.fileJobStillLive(fileSession: fileSession, currentSession: sessionID) else {
                    yapdiag("transcribeFile: cancelled during polish; nothing saved")
                    return
                }
                isFileTranscription = false
                // If we know which app was active when the file was picked, type it in
                // at the cursor, just like a live dictation. Otherwise keep it on the
                // clipboard as a reliable fallback. The clipboard write must NOT come
                // first: the paste path snapshots the clipboard to restore it later,
                // and a transcript already sitting there made the "restore" put the
                // transcript back - the user's copied content was lost on a good paste.
                var inserted = false
                var delivered: TextInserter.DeliveryOutcome?
                if settings.autoInsert, let target, !text.isEmpty,
                   target.bundleIdentifier != Bundle.main.bundleIdentifier, !target.isTerminated {
                    if await activate(target) {
                        delivered = await TextInserter.deliver(text, target: .insertAtCursor,
                                             method: mode.insertionMethod ?? settings.insertionMethod,
                                             restoreClipboard: settings.restoreClipboard,
                                             expectedFrontmostPID: target.processIdentifier)
                        inserted = delivered == .inserted
                    }
                }
                // deliver() already put the text on the clipboard when there was
                // nowhere to paste; only a delivery that never ran still needs it.
                if delivered == nil { TextInserter.setClipboard(text) }
                if settings.saveHistory {
                    history.add(DictationRecord(date: Date(), rawText: raw, finalText: text,
                        modeName: mode.name, modeID: mode.id, durationSeconds: 0,
                        appName: url.lastPathComponent, appBundleID: nil, localeIdentifier: locale,
                        usedAI: Self.recordedUsedAI(modeUsesAI: mode.usesAI, cleanupModel: sessionCleanupModel, cleanupApplied: sessionCleanupApplied), audioFileName: nil))
                }
                announce(inserted ? String(localized: "Transcribed \(url.lastPathComponent). Inserted.")
                                  : String(localized: "Transcribed \(url.lastPathComponent). Copied to clipboard."))
                setPhase(.idle)
                onDismissPanel?()
            } catch {
                guard Self.fileJobStillLive(fileSession: fileSession, currentSession: sessionID) else {
                    yapdiag("transcribeFile: cancelled; error discarded, nothing saved")
                    return
                }
                isFileTranscription = false
                setError(String(localized: "Couldn't transcribe \(url.lastPathComponent). \(Self.message(for: error))"))
                schedulePanelDismissAfterError()
            }
        }
    }

    /// Dismiss the panel once setError's auto-clear has run, so a file
    /// transcription error stays readable instead of vanishing with the phase.
    private func schedulePanelDismissAfterError() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard let self, self.phase == .idle else { return }
            self.onDismissPanel?()
        }
    }

    /// The shared text pipeline: dictionaries, then AI cleanup (falling back to the transcript
    /// if it fails), then commands, then trimming. Used by file transcription. Returns the
    /// fallback reason for AI fallbacks, so a raw passthrough never poses as a cleaned
    /// result. Cleanup runs through the budgeted runCleanup path (#104).
    private func polishOutcome(_ raw: String, mode: Mode, context: TransformContext,
                               onStage: ((FileStage) -> Void)? = nil) async -> PreviewOutcome {
        var text = vocabulary.apply(to: raw, dictionaryIDs: mode.dictionaryIDs)
        var rawFallbackReason: String?
        if mode.usesAI, !text.isEmpty {
            if cleanupAvailable(for: mode) {
                onStage?(.polishing)
                let cleaned = await runCleanup(text, mode: mode, context: context)
                if sessionCleanupApplied {
                    if cleaned != text {
                        text = vocabulary.apply(to: cleaned, dictionaryIDs: mode.dictionaryIDs)
                    }
                } else {
                    rawFallbackReason = sessionCleanupFallbackReason
                        ?? String(localized: "cleanup did not apply")
                }
            } else {
                rawFallbackReason = String(localized: "no cleanup model is available")
            }
        }
        text = commands.apply(to: text)
        if mode.trimTrailingNewlines ?? settings.trimTrailingNewlines {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return PreviewOutcome(text: text, rawFallbackReason: rawFallbackReason)
    }

    // MARK: AI actions (on selected text)

    /// Run a one-shot AI action's instructions over arbitrary text (e.g. the current selection).
    enum AIActionError: Error {
        case notAnEdit, declined, timedOut(seconds: Double), cancelled
    }

    /// Why a model-backed AI action fell back to the input text after the
    /// budget. Callers show this reason verbatim (Utility card caption,
    /// selection-action status). The seconds are the elapsed run time:
    /// the soft window on a stall, the hard cap on a slow success path.
    nonisolated static func aiActionTimeoutReason(seconds: Double) -> String {
        String(localized: "timed out after \(Int(seconds))s; generation stopped")
    }

    func applyAIAction(instructions: String, to text: String, modelID: String? = nil) async throws -> String {
        var action = Mode(name: "Action", usesAI: true, instructions: instructions)
        action.isEditAction = true
        if let modelID { action.languageModelID = modelID }
        guard let transformer = cleanupTransformer(for: action) else { return text }
        // An AI action is work the user starts by hand. It runs on the
        // interactive budget (QA9 L2): a 60s soft window that extends
        // only while tokens flow, to a 300s hard cap. Past the bound the
        // work task is cancelled, which cancels the llama token (or
        // stops the Apple response). The caller keeps the original text
        // and shows the reason. Cancelling the caller's task stops the
        // run at once as `.cancelled`. A wedged engine fails fast inside
        // the budget and its reason passes through unchanged.
        let userName = promptUserName(for: action)
        let progressCounter = ProgressCounter()
        let startedAt = Date()
        let rawOut: String
        switch await Self.budgetedOutcome(seconds: Self.interactiveBudgetSeconds,
                                          hardCapSeconds: Self.interactiveHardCapSeconds,
                                          progress: { progressCounter.value },
                                          work: {
            try await transformer.transform(text, mode: action,
                                            context: TransformContext(userName: userName),
                                            onProgress: { progressCounter.record($0) })
        }) {
        case .value(let value):
            rawOut = value
        case .timedOut:
            let elapsed = Date().timeIntervalSince(startedAt)
            yapdiag("aiAction: exceeded budget at \(Int(elapsed))s (progress=\(progressCounter.value)), generation cancelled, keeping original text")
            throw AIActionError.timedOut(seconds: elapsed)
        case .cancelled:
            yapdiag("aiAction: cancelled by caller, keeping original text")
            throw AIActionError.cancelled
        case .failed(let error):
            throw error
        }
        let out = FoundationModelsTransformer.stripEditScaffolding(rawOut, selection: text)
        yapdiag("aiAction: instruction=\(instructions.prefix(80).debugDescription) in=\(text.prefix(80).debugDescription) out=\(out.prefix(120).debugDescription)")
        if FoundationModelsTransformer.echoesInstruction(out, instruction: instructions, selection: text) {
            yapdiag("aiAction: output echoes the instruction - not an edit")
            throw AIActionError.notAnEdit
        }
        if FoundationModelsTransformer.looksLikeEditCommentary(out, selection: text) {
            yapdiag("aiAction: output talks about the instruction instead of applying it")
            throw AIActionError.declined
        }
        // Same guards as the dictation pipeline: never deliver an assistant-style reply or a
        // runaway expansion as if it were the transformed text.
        if FoundationModelsTransformer.looksLikeAssistantResponse(out) {
            yapdiag("aiAction: discarded assistant-style output")
            return text
        }
        let inWords = text.split(whereSeparator: \.isWhitespace).count
        let outWords = out.split(whereSeparator: \.isWhitespace).count
        if inWords > 0, outWords > max(inWords * 3, inWords + 60) {
            yapdiag("aiAction: discarded over-expanded output (\(inWords)->\(outWords))")
            return text
        }
        return out
    }

    // MARK: Utility hub

    /// Dictate into the in-app scratchpad: records exactly like a normal dictation (live waveform,
    /// live preview, chosen mode's cleanup) but the finished text is handed to `sink` for the view
    /// to display, instead of being typed into another app. The floating panel is suppressed.
    func startScratchpad(sink: @escaping (String) -> Void) {
        guard phase == .idle || isErrorPhase else { return }
        scratchpadSink = sink
        isScratchpadSession = true
        start()
    }

    /// Abandon the active Utility file job, if any. Return true when a
    /// job died. The card Cancel button calls this. It touches no
    /// dictation state. `cancel()` calls the same helper, then runs the
    /// dictation cancel when a dictation is busy (QA8).
    @discardableResult
    func cancelUtilityFileJob() -> Bool {
        abandonUtilityFileJobIfActive()
    }

    /// Kill the active Utility job at the gate. The stage races see a
    /// dead job and throw cancelled. The card then resolves. A stage
    /// parked in synchronous work may keep running on its thread. Its
    /// late result still loses its race and writes nothing (QA8).
    private func abandonUtilityFileJobIfActive() -> Bool {
        guard utilityFileJobGate.abandonActive() else { return false }
        yapdiag("utilityFile: job abandoned by cancel; a parked stage may keep running, its late result is quarantined")
        return true
    }

    /// Transcribe a media file and RETURN the finished text (dictionaries + AI + commands) rather
    /// than inserting it. Used by the Utility hub, which shows the result in-app. Runs on its own
    /// engine so it doesn't disturb the live-dictation state. Whisper runs without a budget.
    /// The polish stage runs inside the 30s cleanup budget. On timeout the caller gets the raw
    /// transcript plus the reason. `onStage` reports transcribing, then polishing.
    ///
    /// The job registers with the gate at entry. Each stage races the
    /// gate. Cancel resolves the race at once. The decode stage also
    /// races a generous deadline (QA8). A thread parked inside
    /// AVAssetReader cannot be interrupted from here. Honest limit: the
    /// work task is cancelled, but a synchronous decode may run on or
    /// park forever. The race already resolved, so its late result
    /// cannot reach the card, the clipboard, or History. Diag logs each
    /// stage start and done, so a wedge names its last stage.
    func transcribe(fileURL url: URL, mode: Mode, onStage: ((FileStage) -> Void)? = nil) async throws -> PreviewOutcome {
        let job = utilityFileJobGate.begin()
        defer { utilityFileJobGate.finish(job) }
        let gate = utilityFileJobGate
        let isLive: @Sendable () -> Bool = { gate.isLive(job) }
        func ensureLive() throws {
            guard gate.isLive(job) else { throw UtilityFileJobError.cancelled }
        }

        onStage?(.transcribing)
        let locale = mode.localeIdentifier ?? settings.localeIdentifier
        let engine = makeEngine(for: mode, livePreview: false)
        // Pass loops consult gate liveness between passes (QA13). The
        // stage race alone left new passes running after a cancel.
        engine.setDecodeLiveCheck { gate.isLive(job) }
        let name = url.lastPathComponent

        yapdiag("utilityFile: decode start \(name)")
        let decodeClock = Date()
        switch await Self.fileLoadOutcome(deadlineSeconds: Self.utilityDecodeBudgetSeconds, isLive: isLive, work: {
            try await engine.beginSession(localeIdentifier: locale) { _ in }
            // The synchronous AVAssetReader decode can park forever inside
            // copyNextSampleBuffer (QA8). Run it on a GCD thread, never the
            // cooperative pool: blocked cooperative threads starve the
            // watchdog and gate watcher themselves (lane proof: two parked
            // decodes, no timeout fired). If the race already resolved, the
            // late resume here loses at the gate and writes nothing.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try MediaAudioDecoder.decodeBlocking(url: url) { engine.append($0) }
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }) {
        case .value:
            yapdiag(String(format: "utilityFile: decode done in %.2fs", Date().timeIntervalSince(decodeClock)))
        case .timedOut:
            yapdiag("utilityFile: decode timed out after \(Int(Self.utilityDecodeBudgetSeconds))s; job abandoned, late decode result quarantined")
            Task { await engine.cancel() }
            throw UtilityFileJobError.decodeTimedOut(name)
        case .cancelled:
            yapdiag("utilityFile: cancelled during decode; nothing saved")
            Task { await engine.cancel() }
            throw UtilityFileJobError.cancelled
        case .failed(let error):
            throw error
        }
        try ensureLive()

        yapdiag("utilityFile: whisper start \(name)")
        let whisperClock = Date()
        let raw: String
        switch await Self.fileLoadOutcome(deadlineSeconds: nil, isLive: isLive, work: {
            try await engine.endSession()
        }) {
        case .value(let text):
            raw = text
            yapdiag(String(format: "utilityFile: whisper done in %.2fs (raw %d chars)", Date().timeIntervalSince(whisperClock), raw.count))
        case .timedOut:
            // No deadline is set for this stage. The case stays for the
            // shared outcome type. Treat it as a dead job.
            yapdiag("utilityFile: whisper stage ended timedOut with no deadline set; nothing saved")
            throw UtilityFileJobError.cancelled
        case .cancelled:
            yapdiag("utilityFile: cancelled during whisper; nothing saved")
            Task { await engine.cancel() }
            throw UtilityFileJobError.cancelled
        case .failed(let error):
            throw error
        }
        try ensureLive()
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionError.unavailable(String(localized: "No speech was found in \(url.lastPathComponent)."))
        }

        yapdiag("utilityFile: polish start \(name)")
        let polishClock = Date()
        let outcome: PreviewOutcome
        switch await Self.fileLoadOutcome(deadlineSeconds: nil, isLive: isLive, work: {
            await self.polishOutcome(raw, mode: mode, context: TransformContext(userName: self.promptUserName(for: mode)), onStage: onStage)
        }) {
        case .value(let result):
            outcome = result
            yapdiag(String(format: "utilityFile: polish done in %.2fs", Date().timeIntervalSince(polishClock)))
        case .timedOut:
            yapdiag("utilityFile: polish stage ended timedOut with no deadline set; nothing saved")
            throw UtilityFileJobError.cancelled
        case .cancelled:
            // Honest limit: the outer task cancel cannot reach the
            // cleanup generation. It runs to its own 30s budget. The
            // race already resolved, so its output is dropped here.
            yapdiag("utilityFile: cancelled during polish; nothing saved")
            throw UtilityFileJobError.cancelled
        case .failed(let error):
            throw error
        }
        try ensureLive()
        return outcome
    }

    /// Speak a short status to VoiceOver / used to surface selection-editing feedback.
    func announceStatus(_ message: String) { announce(message) }

    /// A user-VISIBLE transient status: shows in the panel and menu bar as a brief error-style
    /// flash (auto-clears), and is spoken to VoiceOver. For paths whose failures used to be
    /// silent to sighted users (selection capture, AI actions).
    func flashStatus(_ message: String) {
        yapdiag("status: \(message)")
        // NEVER route a transient status through the error phase while a session is
        // live. setError() replaces the phase, and .recording is the only state stop()
        // and cancel() will act on - a flash mid-dictation left the mic open with no
        // way to end it, and made double-Esc a no-op (the first Esc's own hint flashed).
        if isRecording || isBusy || startInFlight {
            statusDetail = message
            announce(message)
            statusFlashTask?.cancel()
            statusFlashTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, self.statusDetail == message else { return }
                self.statusDetail = nil
            }
            return
        }
        setError(message)
    }

    /// A benign guard flash: `Nothing to copy`, `Nothing to insert`,
    /// `Nothing to regenerate`. The message shows as the status
    /// detail and clears after a beat. The phase stays as it is, so
    /// Ready stays Ready (QA18 L2). Real failures keep the error
    /// flash path.
    func flashInfoStatus(_ message: String) {
        yapdiag("status-info: \(message)")
        statusDetail = message
        announce(message)
        statusFlashTask?.cancel()
        statusFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, self.statusDetail == message else { return }
            self.statusDetail = nil
        }
    }
    private var statusFlashTask: Task<Void, Never>?

    // MARK: VoiceOver announcements

    /// Speak dictation state to VoiceOver users. The floating panel is purely visual, so
    /// without these the whole capture-transcribe-insert cycle is silent to a blind user.
    /// Posted from the controller so they fire even when no app window is focused.
    /// No-ops when VoiceOver is off.
    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    /// Drive the menu bar icon's live state with a single low-rate timer (so the icon costs almost
    /// nothing): a red pulse while recording, a spinner while processing, and nothing when idle.
    private func updateMenuAnimation(for phase: Phase) {
        menuPulseTimer?.cancel()
        menuPulseTimer = nil
        menuPulseLevel = 0
        switch phase {
        case .recording:
            // Smooth breathing pulse: a continuous level (0..1) on a ~1.9s sine, updated at a
            // modest 12.5fps only while recording - no hard light/dark flash.
            menuPulseTimer = Task { @MainActor [weak self] in
                // ~30fps while recording: smooth enough for the color gradient
                // (plain AppKit image swaps; nothing runs when idle).
                var t = 0.0
                while !Task.isCancelled {
                    guard let self, self.isRecording else { return }
                    self.menuPulseLevel = 0.5 - 0.5 * cos(t * 2 * .pi / 1.9)
                    self.onMenuStateChanged?()
                    try? await Task.sleep(nanoseconds: 33_000_000)
                    t += 0.033
                }
            }
        case .transcribing, .transforming:
            menuSpin = 0
            menuPulseTimer = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 70_000_000)   // ~14 fps, only while processing
                    guard let self else { return }
                    switch self.phase { case .transcribing, .transforming: break; default: return }
                    self.menuSpin += 0.055
                    self.onMenuStateChanged?()
                }
            }
        default:
            menuSpin = 0
        }
        onMenuStateChanged?()
    }

    private func announceTransition(from old: Phase, to new: Phase) {
        guard old != new else { return }
        // Arm the Escape/digit hooks the instant recording begins (see
        // armsRecordingHooks) - before the preview guard, which only speaks
        // to announcements and the menu-bar animation.
        if Self.armsRecordingHooks(phase: new, isPreviewInstance: isPreviewInstance) {
            onRecordingDidStart?()
        }
        guard !isPreviewInstance else { return }
        updateMenuAnimation(for: new)
        if new == .idle { onDidBecomeIdle?() }
        switch new {
        case .recording: announce(String(localized: "Listening"))
        case .transcribing: announce(String(localized: "Transcribing"))
        case .transforming: announce(String(localized: "Cleaning up"))
        case .error(let message): announce(String(localized: "Dictation error. \(message)"))
        case .inserting, .idle:
            break   // completion and cancel are announced with precise wording at the call site
        }
    }

    private func setError(_ message: String, autoClear: Bool = true) {
        lastError = message
        let ud = UserDefaults.standard
        ud.set(ud.integer(forKey: "diag.errorCount") + 1, forKey: "diag.errorCount")
        ud.set(Date().timeIntervalSince1970, forKey: "diag.lastErrorAt")
        isScratchpadSession = false
        // A failed session must not leave its scratchpad sink armed:
        // the next finish() would hand a global dictation to the dead
        // card instead of inserting it (QA6 M2 stale-sink path).
        scratchpadSink = nil
        setPhase(.error(message))
        announce(message)
        if settings.playSounds { Sound.playError() }
        errorResetTask?.cancel()
        errorResetTask = nil
        // Start failures stay visible until the next attempt
        // (autoClear false): clearing them after 4 s presented a
        // failed start as a clean Ready session (QA6 M2).
        guard autoClear else { return }
        errorResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.isErrorPhase else { return }
            self.setPhase(.idle)
        }
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// Resumes a continuation exactly once: the first caller wins, later
/// calls (the losing side of a deadline race) are dropped.
private final class ResumeGate<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    /// True when this call won the race and resumed the continuation.
    /// Losers must stay silent: a deadline that loses to a just-in-time
    /// value must not log a timeout that never fired (QA8 lane diag).
    @discardableResult
    func resume(_ continuation: CheckedContinuation<Value, Never>, with value: Value) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        continuation.resume(returning: value)
        return true
    }

    /// True after the first resume. Race watchers poll it to stop.
    var isResumed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return resumed
    }
}

/// Thread-safe identity of the in-flight Utility file job. `begin()`
/// starts a job. `abandonActive()` kills it. `isLive(_:)` says whether
/// a captured id still owns the job. A stale id never becomes live
/// again. Stage races poll `isLive` from detached tasks. The card
/// Cancel button and `cancel()` both call `abandonActive()` (QA8).
final class UtilityFileJobGate: @unchecked Sendable {
    private let lock = NSLock()
    private var currentID = 0
    private var active = false

    /// True while a job runs.
    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    /// Start a job. Return its id. The caller keeps the id for polls.
    func begin() -> Int {
        lock.lock()
        defer { lock.unlock() }
        currentID += 1
        active = true
        return currentID
    }

    /// Kill the active job, if any. Return true when a job died. The id
    /// bump keeps the dead id dead after the next `begin()`.
    @discardableResult
    func abandonActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return false }
        active = false
        currentID += 1
        return true
    }

    /// Whether `id` is the live job right now.
    func isLive(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active && id == currentID
    }

    /// End a finished job. A stale finish changes nothing. A new job
    /// keeps its live state.
    func finish(_ id: Int) {
        lock.lock()
        defer { lock.unlock() }
        if active, id == currentID { active = false }
    }
}

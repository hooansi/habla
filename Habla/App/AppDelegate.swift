import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    let state = AppState()
    private let hotkey = HotkeyManager()
    /// Carbon can't register a modifier-less letter; bare keys go through this event tap instead.
    private let bareKeyTap = BareKeyTap()
    private let pauseHotkey = HotkeyManager()
    private let cycleHotkey = HotkeyManager()
    private let switcherHotkey = HotkeyManager()
    private let historyHotkey = HotkeyManager()
    /// The primary dictation trigger monitor. Recreated whenever the user picks a different
    /// physical key (the historic name stays; it watched Right Command for most of its life).
    private var rightCommand = ModifierKeyMonitor()
    /// The Fn/Globe key (keyCode 63) as an alternate trigger. Works when macOS's own
    /// "Press Globe key to" action is set to Do Nothing; otherwise both fire.
    private let fnKey = ModifierKeyMonitor(keyCode: 63, flag: .function)
    // Quick Edit: hold Right Option over a selection, speak an instruction, release to apply.
    private var quickEditKey = ModifierKeyMonitor(keyCode: 61, flag: .option)
    private var quickEditKeyHeld = false
    /// Cancel window: true while a released quick-edit command is being applied by the AI.
    /// A DOUBLE TAP of the key during this window aborts the edit before it can paste.
    private var quickEditApplying = false
    private var quickEditCancelled = false
    /// Bumped for every quick-edit apply; stale in-flight tasks compare against it so a
    /// cancelled session's AI result can never paste after a new session reset the flags.
    private var quickEditGeneration = 0
    private var lastQuickEditTapAt: Date?
    /// Number keys 1-9 pick the post-processing mode while dictating (armed only then).
    private let digitTap = DigitKeyTap()
    /// Registered only while dictating (opt-in): a bare Esc that cancels on a quick double tap.
    private let cancelKey = HotkeyManager()
    /// True while Escape stands down for a modal save/open panel (QA7 L-a).
    private var escapeStoodDownForPanel = false
    /// Escape while a push-to-talk trigger is held: Carbon matches modifiers
    /// exactly and never fires then, so this tap owns the held-modifier case.
    private let escapeTap = EscapeKeyTap()
    private var lastEscapeAt: Date?
    private var panel: RecordingPanel?
    /// The last non-Habla app the user was in, so "Transcribe File" and dictations started
    /// from our own window can type the result back into it.
    private(set) var lastActiveOtherApp: NSRunningApplication?
    /// When the mic route was last warmed, so routine foreground transitions (dock click, cmd-tab,
    /// opening Settings) don't re-power the mic hardware every time. Cleared when a dictation runs,
    /// since starting one tears the warm engine down and the route can then genuinely cool.
    private var lastPrewarmAt: Date?
    /// Global activity watcher: any keystroke/click/scroll anywhere means the user is at
    /// the machine and might dictate next - keep the mic route hot (throttled). Requires
    /// Accessibility, which the dictation key already needs.
    private var activityMonitor: Any?
    private var lastActivityWarm = Date.distantPast
    func installActivityPrewarm() {
        guard activityMonitor == nil else { return }
        activityMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel]) { [weak self] _ in
            guard let self else { return }
            guard Date().timeIntervalSince(self.lastActivityWarm) > 8 else { return }
            self.lastActivityWarm = Date()
            guard self.state.permissions.microphoneGranted,
                  !self.state.controller.isRecording, !self.state.controller.isBusy else { return }
            // The user is at the keyboard: make sure the SPEECH MODEL is resident too, so a
            // cooldown eviction never turns into a multi-second stall on the next stop.
            // The MICROPHONE is deliberately not touched here: with keep-warm off (the
            // default) the mic opens when a dictation starts and lets go when it ends.
            self.state.controller.warmSpeechModel()
        }
    }

    private func prewarmMicIfStale() {
        guard state.permissions.microphoneGranted else { return }
        if let last = lastPrewarmAt, Date().timeIntervalSince(last) < 45 { return }
        lastPrewarmAt = Date()
        state.controller.prewarmAudioInput()
    }
    /// Fires on system memory pressure so the cached speech/cleanup models can be dropped.
    private let memoryPressureSource = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    /// ONE COPY AT A TIME. Two Hablas with the same bundle identifier (the App Store copy
    /// in /Applications and a development build, or a stale copy still running after a
    /// reinstall) both answer the dictation key, both open the microphone, and macOS keeps
    /// one Accessibility grant per bundle: the moment the second copy launched, the first
    /// began delivering to the clipboard "because it had no Accessibility permission"
    /// (2026-09-16 16:22). The later launch steps aside and brings the running copy forward,
    /// before it has initialised anything that could take that grant.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The unit-test host is this same bundle launched next to the real app; it must run.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil { return }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let bid = Bundle.main.bundleIdentifier else { return }
        func other() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .first(where: { $0.processIdentifier != me && !$0.isTerminated })
        }
        // A relaunch (build script, App Store update) kills the old copy and opens the new one
        // within a second; the old one can still be listed while it exits. Give it a moment.
        var found = other()
        let deadline = Date().addingTimeInterval(2.0)
        while let o = found, Date() < deadline, o.bundleURL == Bundle.main.bundleURL {
            Thread.sleep(forTimeInterval: 0.1)
            found = other()
        }
        guard let running = found else { return }
        yapdiag("launch: another Habla is already running (pid \(running.processIdentifier), \(running.bundleURL?.path ?? "?")) - quitting this one")
        running.activate(options: [])
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // CRASH BREADCRUMBS for the diagnostics report (the sandbox cannot read macOS's
        // own crash logs, so the app keeps its own count): if the previous run never
        // wrote its clean-exit marker, it died uncleanly - crash, force-quit, or power.
        let ud = UserDefaults.standard
        if ud.object(forKey: "diag.cleanExit") != nil, ud.bool(forKey: "diag.cleanExit") == false {
            ud.set(ud.integer(forKey: "diag.uncleanExits") + 1, forKey: "diag.uncleanExits")
            ud.set(Date().timeIntervalSince1970, forKey: "diag.lastUncleanExit")
        }
        ud.set(false, forKey: "diag.cleanExit")
        AppDelegate.shared = self
        // The app uses separate windows, never window tabs. Automatic tabbing
        // puts "Show Tab Bar" in the View menu; the strip it shows is empty.
        NSWindow.allowsAutomaticWindowTabbing = false
        // MODEL MIGRATION (1.2.1): the bundled speech model changed from the full Turbo
        // to Turbo Q5. Most users never downloaded the full model - it lived only inside
        // the old app bundle - so after this update their selection points at a file that
        // no longer exists anywhere. Detect exactly that case and move them to Q5 (the
        // new bundled model, measured near-identical on real dictations). A user who
        // DOWNLOADED the full model keeps it: the file exists, nothing changes.
        if state.settings.selectedSpeechModelID == "whisper-large-v3-turbo",
           let fp16 = state.models.model(id: "whisper-large-v3-turbo"),
           state.models.downloads.localURL(for: fp16) == nil {
            state.settings.selectedSpeechModelID = "whisper-large-v3-turbo-q5"
            yapdiag("migration: full-turbo selection had no local file; moved to bundled Q5")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.state.controller.flashStatus(String(localized: "Speech model updated to the faster Turbo Q5. The full model is still available on the AI Models page."))
            }
        }
        // DEFAULT CHANGED (1.3): users on another speech model get one clear offer to
        // move to the new default, with a single click. Never repeated, never forced -
        // "Keep" is a full answer, and the AI Models page always has both.
        // Only offer the switch when the Q5 file is actually on disk: the Homebrew build
        // ships no models, and selecting an absent model would silently drop the user
        // onto whatever other Whisper file exists, or nothing at all.
        let q5OnDisk = state.models.model(id: "whisper-large-v3-turbo-q5").flatMap { state.models.downloads.localURL(for: $0) } != nil
        if !state.settings.q5SwitchOfferShown, q5OnDisk,
           state.settings.selectedSpeechModelID != "whisper-large-v3-turbo-q5" {
            state.settings.q5SwitchOfferShown = true
            let current = state.models.model(id: state.settings.selectedSpeechModelID)?.displayName
                ?? String(localized: "your current model")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "A faster default model")
                alert.informativeText = String(localized: "Habla's default speech model is now Whisper Large v3 Turbo Q5: verified on hundreds of real dictations to hear as well as the full model, while loading three times faster and using a third of the memory. You're currently using \(current). Switch anytime on the AI Models page.")
                alert.addButton(withTitle: String(localized: "Switch to Turbo Q5"))
                alert.addButton(withTitle: String(localized: "Keep \(current)"))
                if alert.runModal() == .alertFirstButtonReturn {
                    self.state.settings.selectedSpeechModelID = "whisper-large-v3-turbo-q5"
                    self.state.controller.flashStatus(String(localized: "Speech model switched to Whisper Large v3 Turbo Q5"))
                }
            }
        }
        // Build the Quick Edit popup (hidden) now, so the first key press doesn't pay
        // NSPanel + hosting-view construction on top of the selection grab.
        QuickEditWindow.shared.prewarm(controller: state.controller)
        // Seed with the app the user was in BEFORE launching us, so a dictation started right
        // away from our window has somewhere sensible to paste.
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastActiveOtherApp = front
        }

        panel = RecordingPanel(controller: state.controller, settings: state.settings)
        state.controller.onPresentPanel = { [weak self] in
            self?.panelPreviewTask?.cancel(); self?.panelPreviewTask = nil   // a real session owns the panel now
            self?.panel?.show()
        }
        state.controller.onDismissPanel = { [weak self] in self?.panel?.hide() }
        state.controller.onRecordingDidStart = { [weak self] in
            guard let self else { return }
            self.lastPrewarmAt = nil   // a dictation tears down the warm engine; allow a re-warm next foreground
            self.armCancelKey()
            self.armDigitTap()
        }
        // Arm the digit tap at the start attempt (QA5 M6): the mic await
        // and the synchronous start prologue run before the recording
        // phase, and a digit pressed there must not type into the app.
        state.controller.onStartSession = { [weak self] in
            self?.armDigitTap()
        }
        state.controller.onRecordingDidStop = { [weak self] in
            self?.digitTap.stop()
            // Keep Escape live through transcription/cleanup so a stuck run can always be cancelled.
            // A mic-denied start lands here with no session busy: arm nothing then.
            if self?.state.controller.isBusy == true { self?.armCancelKey(force: true) }
        }
        state.controller.onDidBecomeIdle = { [weak self] in self?.disarmCancelKey() }
        // A picker file job never arms Escape through the recording
        // hooks. Arm it for the job while its panel is up; the modal
        // panel stand-down in armCancelKey still wins (QA8 L3).
        state.controller.onFileJobDidStart = { [weak self] in self?.armCancelKey(force: true) }
        state.controller.onMenuStateChanged = { [weak self] in self?.refreshStatusIcon() }
        TextInserter.adaptToSurroundings = { [weak self] in self?.state.settings.adaptToSurroundings ?? false }
        // Per-app control of the surrounding read (issue #5). nil falls through to the
        // built-in destructive list in InsertionContext.readIsDestructive.
        InsertionContext.adaptOverrideLookup = { [weak self] bundleID in
            self?.state.settings.appAdaptOverrides[bundleID]
        }
        // Key rebinding: while a recorder field is armed, the LIVE triggers stand down so
        // the pressed key reaches the field instead of starting a dictation/quick edit.
        NotificationCenter.default.addObserver(forName: KeyRecorderHub.recordingBegan,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                yapdiag("keyRecorder: triggers standing down for rebind")
                self.rightCommand.stop()
                self.fnKey.stop()
                self.quickEditKey.stop()
                self.primaryCustomTap.stop()
                self.quickEditCustomTap.stop()
                // Carbon shortcuts cannot be swallowed by a local monitor: pressing
                // the dictation combo while a field is armed fired them anyway.
                self.hotkey.unregister()
                self.bareKeyTap.stop()
                self.pauseHotkey.unregister()
                self.cycleHotkey.unregister()
                self.switcherHotkey.unregister()
                self.historyHotkey.unregister()
                self.redoHotkey.unregister()
                self.primaryChordHotkey.unregister()
                self.quickEditChordHotkey.unregister()
                for manager in self.modeHotkeys.values { manager.unregister() }
                self.cancelKey.unregister()
                self.escapeTap.stop()
            }
        }
        NotificationCenter.default.addObserver(forName: KeyRecorderHub.recordingEnded,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                yapdiag("keyRecorder: triggers restored")
                self.reloadRightCommandTrigger()
                self.reloadQuickEditKey()
                self.reloadHotkey()
                self.reloadPauseHotkey()
                self.reloadCycleHotkey()
                self.reloadSwitcherHotkey()
                self.reloadHistoryHotkey()
                self.reloadModeHotkeys()
                if self.state.controller.isRecording || self.state.controller.isBusy {
                    self.armCancelKey(force: true)
                } else {
                    self.disarmCancelKey()
                }
            }
        }
        digitTap.onDigit = { [weak self] digit in
            guard let self else { return }
            // The tap already swallowed the key. Switch only while
            // recording; in the start window the press does nothing
            // rather than type into the document or switch early (QA5 M6).
            guard DictationController.digitSwitchApplies(isRecording: self.state.controller.isRecording) else { return }
            let modes = self.state.controller.switchableModes
            guard digit >= 1, digit <= modes.count else { return }
            self.state.controller.switchMode(modes[digit - 1])
        }
        cancelKey.onKeyDown = { [weak self] in self?.handleCancelKey() }
        escapeTap.onEscape = { [weak self] in self?.handleCancelKey() }
        // A modal save/open panel owns Escape while it is key (QA7 L-a).
        // Stand the cancel key down when the panel takes key status.
        // Arm it again when a plain window takes key status.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                               object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Self.isSavePanelWindow(note.object as? NSWindow) {
                    guard !self.escapeStoodDownForPanel else { return }
                    self.escapeStoodDownForPanel = true
                    self.disarmCancelKey()
                    yapdiag("escKey: stood down while a save/open panel is key")
                } else if self.escapeStoodDownForPanel {
                    self.escapeStoodDownForPanel = false
                    if self.state.controller.isRecording {
                        self.armCancelKey()
                    } else if self.state.controller.isBusy {
                        self.armCancelKey(force: true)
                    }
                    yapdiag("escKey: rearmed after save/open panel")
                }
            }
        }
        NotificationCenter.default.addObserver(forName: .yapTranscribeFile, object: nil, queue: .main) { [weak self] _ in
            self?.transcribeFileFromPicker()
        }
        NotificationCenter.default.addObserver(forName: .yapQuickEditLast, object: nil, queue: .main) { [weak self] _ in
            self?.beginQuickEdit()
        }

        // Keep the muffle tap chain warm whenever an output is present:
        // a cold chain spends ~0.3 s delivering silence while the HAL primes it,
        // which lands as a stop at the keypress. A first run primes at setup
        // finish instead. The system-audio prompt then lands in onboarding.
        SystemMuffle.shared.warmWanted = state.settings.hasCompletedOnboarding

#if DEBUG
        // Self-test hooks (debug builds only): let a shell script drive the real dictation
        // pipeline - start/stop/cancel exactly as the hotkeys would - so the Liquid Glass crash
        // can be reproduced and bisected autonomously instead of by hand.
        let dnc = DistributedNotificationCenter.default()
        // Marketing/diagnostic navigation: jump the main window to any sidebar destination,
        // and open the menu bar popover, from the shell (debug builds only).
        dnc.addObserver(forName: .init("yap.debug.goto"), object: nil, queue: .main) { [weak self] note in
            if let raw = note.object as? String {
                let canonical = AppDestination.allCases.first { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }?.rawValue ?? raw
                // Restore and navigate as the popover Open window path does.
                // A closed main window is destroyed. Only the reopen event
                // in showMainWindow recreates it. Then it posts the destination.
                self?.showMainWindow(destination: .yapShowDestination, object: canonical)
            }
        }
        dnc.addObserver(forName: .init("yap.debug.hidewindow"), object: nil, queue: .main) { [weak self] _ in
            self?.mainWindows.first?.orderOut(nil)
        }
        // Exercise a Quick Edit instruction through the model and log the result; nothing is
        // pasted anywhere. Object: "instruction||text".
        dnc.addObserver(forName: .init("yap.debug.aiaction"), object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.object as? String else { return }
            let parts = raw.components(separatedBy: "||")
            guard parts.count == 2 else { return }
            Task { @MainActor in
                if let cased = CaseEdit.apply(instruction: parts[0], to: parts[1]) {
                    yapdiag("aiaction-test: deterministic -> \(cased.debugDescription)"); return
                }
                do {
                    let out = try await self.state.controller.applyAIAction(instructions: parts[0], to: parts[1])
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> \(Self.trimAddedPeriod(out, selection: parts[1]).debugDescription)")
                } catch DictationController.AIActionError.notAnEdit {
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> NOT AN EDIT")
                } catch DictationController.AIActionError.declined {
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> DECLINED (model commentary)")
                } catch DictationController.AIActionError.timedOut(let seconds) {
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> TIMED OUT after \(Int(seconds))s (budget)")
                } catch DictationController.AIActionError.cancelled {
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> CANCELLED")
                } catch {
                    yapdiag("aiaction-test: \(parts[0].debugDescription) -> error \(error)")
                }
            }
        }
        dnc.addObserver(forName: .init("yap.debug.welcome"), object: nil, queue: .main) { note in
            NotificationCenter.default.post(name: .init("yapDebugShowWelcome"), object: note.object as? String)
            if let raw = note.object as? String, raw != "close" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NotificationCenter.default.post(name: .init("yapDebugWelcomeStep"), object: raw)
                }
            }
        }
        dnc.addObserver(forName: .init("yap.debug.whatsnew"), object: nil, queue: .main) { note in
            let raw = note.object as? String
            NotificationCenter.default.post(name: .init("yapDebugShowWhatsNew"), object: raw)
            if raw == "page2" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NotificationCenter.default.post(name: .init("yapDebugWhatsNewPage"), object: 1)
                }
            }
        }
        dnc.addObserver(forName: .init("yap.debug.vocabdelete"), object: nil, queue: .main) { [weak self] note in
            guard let self, let heard = (note.object as? String)?.lowercased() else { return }
            for dict in self.state.vocabulary.dictionaries {
                for r in dict.replacements where r.from.lowercased() == heard {
                    self.state.vocabulary.deleteReplacement(r, in: dict.id)
                    yapdiag("vocab: deleted \(r.from) -> \(r.to)")
                }
            }
        }
        dnc.addObserver(forName: .init("yap.debug.status"), object: nil, queue: .main) { [weak self] _ in
            self?.logStatusItemPlacement()
        }
        // Marketing staging: the REAL recording panel (real glass chrome) driven by an inert
        // preview controller with synthesized speech and a finished sentence - no microphone,
        // no audio, nothing inserted. Object "expanded|Your sentence." / "compact|..." / "off".
        dnc.addObserver(forName: .init("yap.debug.stagepanel"), object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.object as? String else { return }
            if raw == "off" {
                self.stagingFeed?.cancel(); self.stagingFeed = nil
                self.stagingPanel?.hide()
                return
            }
            let parts = raw.components(separatedBy: "|")
            if let style = PanelStyle(rawValue: parts[0]) { self.state.settings.panelStyle = style }
            let text = parts.count > 1 ? parts[1] : ""
            if self.stagingController == nil {
                let c = DictationController(settings: self.state.settings, modeStore: self.state.modeStore,
                                            vocabulary: self.state.vocabulary, commands: self.state.commands,
                                            history: self.state.history, permissions: self.state.permissions,
                                            models: self.state.models)
                c.configureForPreview(liveText: "")
                self.stagingController = c
            }
            guard let c = self.stagingController else { return }
            if self.stagingPanel == nil { self.stagingPanel = RecordingPanel(controller: c, settings: self.state.settings) }
            c.setPreviewLiveText(text)
            // "style|text|energy|phase|t|Mode name": the named mode is shown as the current chip.
            if parts.count > 5, let mode = self.state.modeStore.allModes.first(where: { $0.name == parts[5] }) {
                c.setPreviewMode(mode)
            }
            // "style|text|energy|phase": phase drives the ring states (transcribing/transforming)
            // so the website can capture the condensed loader, not just the live wave.
            switch parts.count > 3 ? parts[3] : "recording" {
            case "transcribing": c.setPreviewPhase(.transcribing)
            case "transforming": c.setPreviewPhase(.transforming)
            case "inserting":    c.setPreviewPhase(.inserting)
            default:             c.setPreviewPhase(.recording)
            }
            c.resetPreviewElapsed()
            self.stagingPanel?.show()
            self.stagingFeed?.cancel()
            self.stagingFeed = Task { @MainActor in
                var t = 0.0
                let energy = parts.count > 2 ? (Double(parts[2]) ?? 1) : 1   // "style|text|energy"
                // "style|text|energy|phase|t": a fixed t holds ONE frame of the synthetic
                // wave, so a screenshot is the same picture every time instead of whatever
                // frame the capture happened to land on (a tangled one, 2026-09-16).
                let hold = parts.count > 4 ? Double(parts[4]) : nil
                while !Task.isCancelled {
                    PreviewSpeech.fill(c.visualData, t: hold ?? t, energy: energy)
                    try? await Task.sleep(nanoseconds: 33_000_000)
                    t += 0.033
                }
            }
        }
        // Grow the staged panel's live text WITHOUT restarting the wave feed, so a website
        // clip can type a sentence out while the waveform keeps its continuous motion.
        dnc.addObserver(forName: .init("yap.debug.stagetext"), object: nil, queue: .main) { [weak self] note in
            guard let self, let text = note.object as? String else { return }
            self.stagingController?.setPreviewLiveText(text)
        }
        // Quick Edit card held in one stage: "listening|make it formal", "working|...", "done|Done", "off".
        dnc.addObserver(forName: .init("yap.debug.qestage"), object: nil, queue: .main) { note in
            guard let raw = note.object as? String else { return }
            if raw == "off" { QuickEditWindow.shared.endStaging(); return }
            let parts = raw.components(separatedBy: "|")
            let text = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "listening": QuickEditWindow.shared.stage(.listening, command: text)
            case "working": QuickEditWindow.shared.stage(.working(text), command: text)
            case "done": QuickEditWindow.shared.stage(.result(text.isEmpty ? "Done" : text, success: true), command: text)
            case "failed": QuickEditWindow.shared.stage(.result(text.isEmpty ? "Couldn't apply that edit" : text, success: false), command: text)
            default: break
            }
        }
        dnc.addObserver(forName: .init("yap.debug.historyexpand"), object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: .init("yapDebugHistoryExpand"), object: nil)
        }
        // Fake history for end-to-end checks: insert fixed records so
        // the Home and History lists hold rows to act on. Object: the
        // record count as text ("6"). No object, or text that is not a
        // number, inserts six records. The seeder clamps the count to
        // 0...50. History retention "off" drops every insert.
        dnc.addObserver(forName: .init("yap.debug.seedhistory"), object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let inserted = DebugHistorySeeder.seed(
                count: DebugHistorySeeder.count(from: note.object as? String),
                into: self.state.history)
            yapdiag("seedhistory: inserted \(inserted), total \(self.state.history.records.count)")
        }
        // Remove every history record and all saved audio. Use this hook to reset a test run.
        dnc.addObserver(forName: .init("yap.debug.clearhistory"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.state.history.clear()
            yapdiag("clearhistory: history cleared")
        }
        dnc.addObserver(forName: .init("yap.debug.relaunch"), object: nil, queue: .main) { _ in
            AppReset.relaunch()
        }
        dnc.addObserver(forName: .init("yap.debug.dock"), object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.object as? String else { return }
            self.state.settings.showDockIcon = raw == "show"
            self.reloadDockIcon()
        }
        dnc.addObserver(forName: .init("yap.debug.qepreview"), object: nil, queue: .main) { _ in
            QuickEditWindow.shared.preview()
        }
        dnc.addObserver(forName: .init("yap.debug.panelpreview"), object: nil, queue: .main) { [weak self] _ in
            self?.previewRecordingPanel()
        }
        dnc.addObserver(forName: .init("yap.debug.theme"), object: nil, queue: .main) { [weak self] _ in
            self?.showThemeSpecimen()
        }
        // Force the app appearance for VM screenshots: object "dark", "light", or "system".
        dnc.addObserver(forName: .init("yap.debug.appearance"), object: nil, queue: .main) { note in
            switch note.object as? String {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: NSApp.appearance = nil
            }
        }
        dnc.addObserver(forName: .init("yap.debug.switcher"), object: nil, queue: .main) { [weak self] _ in
            self?.showModeSwitcher()
        }
        dnc.addObserver(forName: .init("yap.debug.menupopover"), object: nil, queue: .main) { [weak self] _ in
            self?.toggleMenuPopover(nil)
        }
        dnc.addObserver(forName: .init("yap.debug.dumpBigRaw"), object: nil, queue: .main) { [weak self] _ in
            // Recovery hook: print the longest dictation's RAW transcript to stderr in chunks,
            // so a truncated cleanup can be recovered from outside the TCC-protected container.
            guard let recs = self?.state.history.records,
                  let big = recs.max(by: { $0.durationSeconds < $1.durationSeconds }) else { return }
            yapdiag("BIGRAW dur=\(big.durationSeconds) len=\(big.rawText.count)")
            var rest = Substring(big.rawText)
            var i = 0
            while !rest.isEmpty {
                let chunk = rest.prefix(700)
                yapdiag("BIGRAW[\(i)] \(chunk)")
                rest = rest.dropFirst(700)
                i += 1
            }
        }
        dnc.addObserver(forName: .init("yap.debug.fixTrigger"), object: nil, queue: .main) { [weak self] _ in
            self?.state.settings.rightCommandTrigger = .toggle
            self?.reloadRightCommandTrigger()
            yapdiag("debug: trigger restored to toggle; AX=\(AXIsProcessTrusted())")
        }
        // BATCH TRANSCRIPTION HARNESS: reads /tmp/yap-test-jobs.json ([{"path":...,"ref":...}]),
        // runs each file through the REAL pipeline (decoder -> enhancer -> whisper) with no
        // clipboard, insertion, history, or UI side effects, and writes
        // /tmp/yap-test-results.json ([{"path":...,"ref":...,"text":...,"seconds":...}]).
        dnc.addObserver(forName: .init("yap.debug.cleanupBench"), object: nil, queue: .main) { [weak self] _ in
            guard let self,
                  let phi = self.state.models.languageModels.first(where: { $0.runtime == .llamaCpp }),
                  let modelURL = self.state.models.downloads.localURL(for: phi) else {
                yapdiag("cleanupBench: no local cleanup model"); return
            }
            Task.detached(priority: .userInitiated) {
                struct Res: Codable { var text: String; var plain: String; var spec: String; var guarded: String
                                      var plainSeconds: Double; var specSeconds: Double; var identical: Bool }
                let tmpDir = FileManager.default.temporaryDirectory
                guard let data = try? Data(contentsOf: tmpDir.appendingPathComponent("yap-cleanup-jobs.json")),
                      let texts = try? JSONDecoder().decode([String].self, from: data) else {
                    yapdiag("cleanupBench: no readable jobs file"); return
                }
                let system = FoundationModelsTransformer.systemPrompt()
                var results: [Res] = []
                for text in texts {
                    let user = FoundationModelsTransformer.cleanupUserPrompt(for: text, mode: BuiltInModes.clean, context: TransformContext())
                    var t0 = Date()
                    let plain = (try? LlamaEngine.complete(modelPath: modelURL.path, system: system, user: user, maxTokens: 1400)) ?? "<ERR>"
                    let plainS = Date().timeIntervalSince(t0)
                    t0 = Date()
                    let spec = (try? LlamaEngine.complete(modelPath: modelURL.path, system: system, user: user, draft: text, maxTokens: 1400)) ?? "<ERR>"
                    let specS = Date().timeIntervalSince(t0)
                    // The live path: same model, plus the deterministic guards in runCleanup.
                    let guarded = await self.state.controller.debugRunCleanup(text, mode: BuiltInModes.clean)
                    results.append(Res(text: text, plain: plain, spec: spec, guarded: guarded,
                                       plainSeconds: plainS, specSeconds: specS, identical: plain == spec))
                    if let out = try? JSONEncoder().encode(results) {
                        try? out.write(to: tmpDir.appendingPathComponent("yap-cleanup-results.json"))
                    }
                }
                yapdiag("cleanupBench: DONE - \(results.count) texts")
            }
        }
        dnc.addObserver(forName: .init("yap.debug.transcribeBatch"), object: nil, queue: .main) { [weak self] _ in
            guard let controller = self?.state.controller else { return }
            Task { @MainActor in
                struct Job: Codable { var path: String; var ref: String? }
                struct Res: Codable { var path: String; var ref: String?; var text: String; var seconds: Double }
                let tmpDir = FileManager.default.temporaryDirectory
                guard let data = try? Data(contentsOf: tmpDir.appendingPathComponent("yap-test-jobs.json")),
                      let jobs = try? JSONDecoder().decode([Job].self, from: data) else {
                    yapdiag("testBatch: no readable jobs file at \(tmpDir.path)"); return
                }
                var results: [Res] = []
                for job in jobs {
                    let start = Date()
                    let text = (try? await controller.debugTranscribeQuiet(URL(fileURLWithPath: job.path))) ?? "<ERROR>"
                    results.append(Res(path: job.path, ref: job.ref, text: text,
                                       seconds: Date().timeIntervalSince(start)))
                    if let out = try? JSONEncoder().encode(results) {
                        try? out.write(to: tmpDir.appendingPathComponent("yap-test-results.json"))
                    }
                }
                yapdiag("testBatch: DONE - \(results.count) files")
            }
        }
        dnc.addObserver(forName: .init("yap.debug.denoiseStrength"), object: nil, queue: .main) { note in
            // Harness knob: the low-ratio over-subtraction multiplier (object = "1.25").
            if let v = Float((note.object as? String) ?? "") { WhisperEngine.lowSNRDenoiseStrength = v; yapdiag("denoiseStrength=\(v)") }
        }
        dnc.addObserver(forName: .init("yap.debug.marketing"), object: nil, queue: .main) { [weak self] note in
            // Marketing rig: "on" stages the shared look in memory, "off" restores the user's values.
            // The main window is never touched: shots use the window exactly as the user sized it.
            guard let self else { return }
            self.state.settings.stageMarketingLook((note.object as? String) == "on")
            self.refreshPanelSize()
            self.reloadDockIcon()
            self.reloadStatusItem()
        }
        dnc.addObserver(forName: .init("yap.debug.style"), object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.object as? String,
                  let style = PanelStyle(rawValue: raw) else { return }
            self.state.settings.panelStyle = style
            self.refreshPanelSize()
        }
        dnc.addObserver(forName: .init("yap.debug.toggle"), object: nil, queue: .main) { [weak self] _ in
            self?.state.controller.toggle()
        }
        // Fake microphone: synthesized speech drives the spectrum and level
        // while a real session runs. Object: "on" or "off". See FakeMicFeed.
        dnc.addObserver(forName: .init("yap.debug.fakemic"), object: nil, queue: .main) { [weak self] note in
            self?.state.controller.setFakeMic(active: (note.object as? String) != "off")
        }
        // Feed a canned transcript into the real finish() delivery path.
        // Object: the transcript text. Lane repro assist: guest mics
        // capture silence, so stop() would never reach delivery there.
        dnc.addObserver(forName: .init("yap.debug.fakefinish"), object: nil, queue: .main) { [weak self] note in
            guard let self, let text = note.object as? String, !text.isEmpty else { return }
            Task { @MainActor in await self.state.controller.debugFinishWithCannedText(text) }
        }
        dnc.addObserver(forName: .init("yap.debug.muffletest"), object: nil, queue: .main) { note in
            if (note.object as? String) == "off" {
                SystemMuffle.shared.release()
            } else {
                _ = SystemMuffle.shared.engageIfNeeded()
            }
        }
        dnc.addObserver(forName: .init("yap.debug.probestart"), object: nil, queue: .main) { _ in
            if #available(macOS 14.2, *) { AudioLevelProbe.shared.start() }
        }
        dnc.addObserver(forName: .init("yap.debug.probestop"), object: nil, queue: .main) { _ in
            if #available(macOS 14.2, *) { AudioLevelProbe.shared.stopAndDump() }
        }
        dnc.addObserver(forName: .init("yap.debug.simulateStall"), object: nil, queue: .main) { [weak self] _ in
            self?.state.controller.debugSimulateStall()
        }
        dnc.addObserver(forName: .init("yap.debug.cancel"), object: nil, queue: .main) { [weak self] _ in
            self?.state.controller.cancel()
        }
        dnc.addObserver(forName: .init("yap.debug.freezeMenuIcon"), object: nil, queue: .main) { _ in
            MenuBarIcon.frozenForDiagnostics.toggle()
        }
        dnc.addObserver(forName: .init("yap.debug.freezeTypewriter"), object: nil, queue: .main) { _ in
            TypewriterText.frozenForDiagnostics.toggle()
        }
        dnc.addObserver(forName: .init("yap.debug.togglePanel"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.state.settings.showRecordingPanel.toggle()
            yapdiag("debug: showRecordingPanel=\(self.state.settings.showRecordingPanel)")
        }
        dnc.addObserver(forName: .init("yap.debug.closeWindow"), object: nil, queue: .main) { _ in
            for window in NSApp.windows where window.canBecomeMain { window.close() }
            yapdiag("debug: main windows closed")
        }
        dnc.addObserver(forName: .init("yap.debug.ctxprobe"), object: nil, queue: .main) { _ in
            // Context-insertion diagnosis: read the surroundings of whatever is focused
            // RIGHT NOW and log what adapt would do with a canned transcript.
            // Same read the live pipeline runs at stop (patient pre-read), then adapt a
            // one-word mid-sentence correction - the case that shipped as "Insert.".
            Task { @MainActor in
                let s = await InsertionContext.readSurroundings(patient: true)
                let adapted = InsertionContext.adapt("Insert.", before: s.before, after: s.after)
                yapdiag("ctxprobe: available=\(s.available) before=\(s.before.suffix(30).debugDescription) after=\(s.after.prefix(30).debugDescription) -> \(adapted.debugDescription)")
            }
        }
        dnc.addObserver(forName: .init("yap.debug.panellook"), object: nil, queue: .main) { [weak self] note in
            // Marketing shots: one panel look per layout. Object = "tintStyle|tintHex|strength|waveStyle|waveHex".
            // Only meaningful while yap.debug.marketing is on (writes suspended, restored by "off").
            guard let self, let raw = note.object as? String else { return }
            let p = raw.components(separatedBy: "|")
            guard p.count == 5 else { return }
            let s = self.state.settings
            if let tint = PanelTintStyle(rawValue: p[0]) { s.panelTintStyle = tint }
            s.panelTintHex = p[1].isEmpty ? nil : p[1]
            if let strength = Double(p[2]) { s.panelTintStrength = strength }
            if let wave = WaveColorStyle(rawValue: p[3]) { s.waveColorStyle = wave }
            s.waveColorHex = p[4].isEmpty ? nil : p[4]
        }
        // One deterministic animation frame: fill the synthetic spectrum at time t AND pin the
        // wave's own clock to the same t, so the rendered frame depends only on t. Object is
        // "t|energy", or "off" to hand the clock back to the timeline.
        dnc.addObserver(forName: .init("yap.debug.stageframe"), object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.object as? String, raw != "off" else { return }
            let parts = raw.components(separatedBy: "|")
            guard let t = Double(parts[0]) else { return }
            let energy = parts.count > 1 ? (Double(parts[1]) ?? 1) : 1
            if let c = self.stagingController { PreviewSpeech.fill(c.visualData, t: t, energy: energy) }
        }
        dnc.addObserver(forName: .init("yap.debug.qedemo"), object: nil, queue: .main) { [weak self] _ in
            // Walk the Quick Edit popup through its stages for visual verification.
            guard let controller = self?.state.controller else { return }
            QuickEditWindow.shared.showListening(liveTextSource: controller)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                QuickEditWindow.shared.showWorking("make it sound more formal")
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                QuickEditWindow.shared.showResult(String(localized: "Done"))
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                QuickEditWindow.shared.showListening(liveTextSource: controller)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                QuickEditWindow.shared.showWorking("delete the second paragraph")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                QuickEditWindow.shared.showResult(String(localized: "Couldn't apply that edit"), success: false)
            }
        }
        dnc.addObserver(forName: .init("yap.debug.insertlast"), object: nil, queue: .main) { [weak self] _ in
            guard let self, let record = self.state.history.records.first else { return }
            self.insertIntoLastApp(record.finalText, recordID: record.id)
        }
        dnc.addObserver(forName: .init("yap.debug.regenselect"), object: nil, queue: .main) { [weak self] _ in
            guard let self, let mode = self.state.modeStore.allModes.first(where: { $0.usesAI }) else { return }
            self.regenerateSelection(using: mode)
        }
        dnc.addObserver(forName: .init("yap.debug.regenaction"), object: nil, queue: .main) { [weak self] _ in
            guard let self, let action = self.state.actions.actions.first else { return }
            self.regenerateSelection(applying: action)
        }
        dnc.addObserver(forName: .init("yap.debug.phitest"), object: nil, queue: .main) { [weak self] _ in
            // Headless quality check: run one messy sentence through the bundled Phi and log it.
            guard let self,
                  let phi = self.state.models.languageModels.first(where: { $0.runtime == .llamaCpp }),
                  let url = self.state.models.downloads.localURL(for: phi) else {
                yapdiag("phitest: no bundled GGUF found"); return
            }
            let messy = "um so hey can you uh send me the the quarterly numbers before friday and also we should probably um schedule a meeting about the new design thing thanks"
            Task {
                do {
                    let mode = BuiltInModes.clean
                    let out = try await LlamaTransformer(modelURL: url)
                        .transform(messy, mode: mode, context: TransformContext())
                    yapdiag("phitest IN : \(messy)")
                    yapdiag("phitest OUT: \(out)")
                } catch {
                    yapdiag("phitest FAILED: \(error)")
                }
            }
        }
        // Corpus torment: run /tmp/yap-corpus.json (array of {input, modeHint}) through the REAL
        // Auto pipeline - heuristic classify, live model transform, full sanitize - and write
        // /tmp/yap-corpus-out.json. Drives the shipping model with no rebuild between cases.
        dnc.addObserver(forName: .init("yap.debug.corpus"), object: nil, queue: .main) { [weak self] _ in
            guard let self,
                  let phi = self.state.models.languageModels.first(where: { $0.runtime == .llamaCpp }),
                  let url = self.state.models.downloads.localURL(for: phi),
                  let data = FileManager.default.contents(atPath: NSHomeDirectory() + "/corpus-in.json"),
                  let cases = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
                yapdiag("corpus: missing model or \(NSHomeDirectory())/corpus-in.json"); return
            }
            Task {
                let transformer = LlamaTransformer(modelURL: url)
                var results: [[String: String]] = []
                for c in cases {
                    let input = c["input"] ?? ""
                    // Mirror DictationController's Auto routing: strip a trailing directive, run the
                    // instant heuristic screen; Clean Up is the conservative default when ambiguous.
                    let directive = AutoContext.extractDirective(input)
                    let base = directive?.text ?? input
                    let verdict = AutoContext.screen(base)
                    let mode: Mode
                    switch verdict {
                    case .some(.email): mode = BuiltInModes.email
                    case .some(.note): mode = BuiltInModes.note
                    case .some(.message): mode = BuiltInModes.raw
                    case .some(.code): mode = BuiltInModes.code
                    default: mode = BuiltInModes.clean
                    }
                    var out = ""
                    do { out = try await transformer.transform(base, mode: mode, context: TransformContext()) }
                    catch { out = "ERROR: \(error)" }
                    results.append(["input": input,
                                    "screen": verdict.map { "\($0)" } ?? "ai-would-decide",
                                    "mode": mode.name,
                                    "output": out])
                    yapdiag("corpus[\(results.count)/\(cases.count)] \(mode.name): \(out.prefix(80))")
                }
                if let outData = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                    try? outData.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/corpus-out.json"))
                    yapdiag("corpus: wrote \(results.count) results")
                }
            }
        }
#endif

        reloadHotkey()
        reloadPauseHotkey()
        reloadCycleHotkey()
        reloadSwitcherHotkey()
        reloadHistoryHotkey()
        reloadRightCommandTrigger()
        reloadModeHotkeys()
        installDockIconWindowWatch()
        reloadDockIcon()
        reloadStatusItem()
        state.permissions.refresh()
        state.controller.refreshActiveMode()
        // Warm the mic route so the FIRST dictation after launch doesn't record silence while
        // CoreAudio initializes the input. Only when mic permission is already granted - never
        // trigger the permission prompt before the user does anything.
        if state.permissions.microphoneGranted {
            lastPrewarmAt = Date()
            state.controller.prewarmAudioInput()
        }
        // Preload BOTH on-device models a few seconds after launch (off the startup path), so
        // even the FIRST dictation transcribes AND cleans up instantly - no cold model load or
        // Metal shader compile at stop time. Staggered so they don't fight for GPU/disk at once:
        // speech first (needed earlier in the pipeline), then the cleanup model.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.state.controller.warmSpeechModel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.state.controller.warmLanguageModel()
        }

        // Re-check permissions whenever the app returns to the foreground, so a grant made in
        // System Settings (e.g. Accessibility) is detected immediately without a relaunch.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.state.permissions.refresh()
            InputLevelMonitor.shared.resume()
            // Coming to the foreground often precedes a dictation - re-warm the mic route so the
            // first words are never swallowed by cold input hardware. Debounced so repeated
            // foreground transitions don't re-power the mic when nothing changed.
            self?.prewarmMicIfStale()
            // Re-arm the Accessibility-dependent input readers. The Right Command monitor and the
            // digit/space tap only come alive once Accessibility is granted; if the user grants it
            // AFTER launch (or it wasn't ready at launch), the global monitor installed with no
            // permission is dead. Re-installing it here makes the trigger work without a relaunch.
            self?.reloadRightCommandTrigger()
            self?.installActivityPrewarm()
        }
        // Persist edited commands/actions whenever we leave the foreground, not just on quit.
        NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.state.commands.flush()
            self?.state.actions.flush()
            // Drop the meter's mic tap when we're not frontmost, so no audio thread runs idle.
            InputLevelMonitor.shared.suspend()
        }

        // Track the last non-self app so file transcription can return the text to it.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  app.activationPolicy == .regular else { return }   // never a menu bar utility or a launcher
            self?.lastActiveOtherApp = app
        }

        if state.settings.launchAtLogin, let error = LaunchAtLogin.set(true) {
            yapdiag("launchAtLogin: persisted-on registration failed at launch: \(error.localizedDescription)")
        }
        yapdiag("launch: AXIsProcessTrusted=\(AXIsProcessTrusted()) rightCmd=\(state.settings.rightCommandTrigger.rawValue) hotkeyBehavior=\(state.settings.hotkeyBehavior.rawValue) engine=\(state.controller.resolvedSpeechEngineDescription) speech=\(state.settings.selectedSpeechModelID) aiCleanup=\(state.settings.aiCleanupEnabled)")
        state.history.pruneOlderThan(days: state.settings.autoDeleteDays)
        // If the last session died mid-dictation, rescue whatever audio made it to disk.
        state.controller.recoverCrashedSessionIfNeeded()
        // Orphaned recordings (no history record points at them) are swept a beat after
        // launch - after crash recovery has had the chance to claim its file.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self else { return }
            let referenced = Set(self.state.history.records.compactMap { $0.audioFileName })
            AudioStore.sweepOrphans(referenced: referenced)
        }
        // If the user's active mode already uses AI cleanup, warm the GGUF now so their FIRST
        // dictation doesn't sit in a long cold load (which read as "not pasting" and got
        // cancelled). Raw-mode users skip this and keep the tiny idle footprint.
        // Launch-time GGUF prewarm removed: the recording-start prewarm already overlaps
        // the load with the user speaking, so parking ~2.3GB from launch bought nothing
        // for users who don't dictate right away. (Perf audit, 1.1)


        // Under system memory pressure, drop the cached multi-GB model handles (whisper context +
        // GGUF). They lazy-reload on next use; eviction is inference-safe (guarded by the same
        // locks the engines run under).
        memoryPressureSource.setEventHandler { [weak self] in
            // This handler runs on the main queue. Eviction must never wait
            // on an inference lock here: it runs detached, and each evict
            // skips while a generation is in flight (try-acquire only).
            Task.detached(priority: .utility) {
                WhisperEngine.evictCachedContext()
                LlamaEngine.evictCachedModel()
            }
            // Don't let the very next keystroke reload gigabytes while the system is
            // still starved - the activity re-warm stands down for a few minutes.
            Task { @MainActor in self?.state.controller.suppressModelWarmUntil = Date().addingTimeInterval(300) }
            yapdiag("memory pressure: evicted cached models")
        }
        memoryPressureSource.resume()
    }

    /// Re-show the main window when the user clicks the Dock icon after closing it.
    /// Returning true with no main window lets SwiftUI recreate the closed
    /// WindowGroup window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in mainWindows {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    /// habla:// links. The one link form today adds a dictionary entry
    /// (see DictionaryDeepLink and the bundled AGENTS.md). The result is
    /// flashed on screen so an external add is never silent.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch DictionaryDeepLink.handle(url, vocabulary: state.vocabulary) {
            case .added(let heard, let written):
                state.controller.flashStatus(String(localized: "Added \u{201C}\(heard)\u{201D} -> \u{201C}\(written)\u{201D} to your dictionary"))
                yapdiag("deeplink: added '\(heard)' -> '\(written)' to dictionary")
            case .duplicate(let heard):
                state.controller.flashStatus(String(localized: "\u{201C}\(heard)\u{201D} is already in your dictionary"))
            case .invalid:
                state.controller.flashStatus(String(localized: "That habla:// link does not carry a usable word pair"))
            case .ignored:
                break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
#if DEBUG
        // Quit while staged: run the staging restore first. A
        // finish() during staging must keep its completion.
        if state.settings.isMarketingStaged { state.settings.stageMarketingLook(false) }
#endif
        UserDefaults.standard.set(true, forKey: "diag.cleanExit")
        // Exit path only: put cached preferences on disk before the
        // process goes away (QA15 L1/L2).
        state.settings.flushToDisk()
        AppLanguage.launchReplacement()   // Restart Now: the new copy starts as this one quits
        // Stop any in-flight dictation cleanly (releases the recorder/engine, restores the
        // clipboard, hides the panel) before we clear anything.
        state.controller.cancel()
        state.commands.flush()
        state.actions.flush()
        if state.settings.clearHistoryOnQuit {
            state.history.clear()
        }
    }

    // MARK: Hotkeys

    /// The modifier flags a push-to-talk trigger holds down while dictating, so the digit
    /// tap can still see bare number keys pressed mid-sentence.
    private func pushToTalkHeldModifiers() -> CGEventFlags {
        var flags: CGEventFlags = []
        if state.settings.hotkeyBehavior == .pushToTalk {
            let carbon = state.settings.hotkey.modifiers
            if carbon & KeyCombo.cmd != 0 { flags.insert(.maskCommand) }
            if carbon & KeyCombo.shift != 0 { flags.insert(.maskShift) }
            if carbon & KeyCombo.option != 0 { flags.insert(.maskAlternate) }
            if carbon & KeyCombo.control != 0 { flags.insert(.maskControl) }
            if state.settings.hotkey.includesFn { flags.insert(.maskSecondaryFn) }
        }
        if state.settings.rightCommandTrigger == .pushToTalk {
            flags.insert(state.settings.primaryTriggerKey.cgFlag)
        }
        if state.settings.fnKeyTrigger == .pushToTalk {
            flags.insert(.maskSecondaryFn)
        }
        return flags
    }

    /// SHOOT MODE (debug builds only, set by the video rig via HABLA_SHOOT=1): this is a
    /// SECOND copy of the app running beside the user's own. It must never take a global
    /// hotkey, or both copies would fight over Right Command and break their dictation, and
    /// it must not add a second menu bar item or Dock tile to their screen.
    static let isShootInstance: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["HABLA_SHOOT"] == "1"
        #else
        return false
        #endif
    }()

    func reloadHotkey() {
        if AppDelegate.isShootInstance { return }
        let down: () -> Void
        let up: (() -> Void)?
        switch state.settings.hotkeyBehavior {
        case .toggle:
            down = { [weak self] in self?.state.controller.toggle() }
            up = nil
        case .pushToTalk:
            down = { [weak self] in
                guard let c = self?.state.controller else { return }
                if c.isProcessing { return }   // transcription in flight: don't discard it on a stray press
                if c.isBusy && !c.isRecording { c.cancel() } else { c.start() }
            }
            up = { [weak self] in self?.state.controller.stop() }
        }
        let combo = state.settings.hotkey
        bareKeyTap.stop()
        hotkey.unregister()
        if combo.modifiers == 0 && !HotkeyRecorderField.isStandaloneKey(combo.keyCode) {
            // A bare letter/key: Carbon ignores these, so listen via the event tap.
            // start() returns false without Accessibility - surfaced as an inactive hotkey.
            bareKeyTap.onKeyDown = down
            bareKeyTap.onKeyUp = up
            state.mainHotkeyActive = bareKeyTap.start(keyCode: combo.keyCode)
        } else {
            hotkey.onKeyDown = down
            hotkey.onKeyUp = up
            state.mainHotkeyActive = hotkey.register(combo)
        }
    }

    func reloadPauseHotkey() {
        if AppDelegate.isShootInstance { return }
        pauseHotkey.unregister()
        guard let combo = state.settings.pauseHotkey else { return }
        pauseHotkey.onKeyDown = { [weak self] in self?.state.controller.togglePause() }
        pauseHotkey.register(combo)
    }

    func reloadCycleHotkey() {
        if AppDelegate.isShootInstance { return }
        cycleHotkey.unregister()
        guard let combo = state.settings.cycleModeHotkey else { return }
        cycleHotkey.onKeyDown = { [weak self] in self?.state.controller.cycleMode() }
        cycleHotkey.register(combo)
    }

    func reloadSwitcherHotkey() {
        if AppDelegate.isShootInstance { return }
        switcherHotkey.unregister()
        guard let combo = state.settings.switcherHotkey else { return }
        switcherHotkey.onKeyDown = { [weak self] in self?.showModeSwitcher() }
        switcherHotkey.register(combo)
    }

    func reloadHistoryHotkey() {
        if AppDelegate.isShootInstance { return }
        historyHotkey.unregister()
        if let combo = state.settings.historyPaletteHotkey {
            historyHotkey.onKeyDown = { [weak self] in self?.showHistoryPalette() }
            historyHotkey.register(combo)
        }
        reloadRedoHotkey()
    }

    private let redoHotkey = HotkeyManager()
    func reloadRedoHotkey() {
        if AppDelegate.isShootInstance { return }
        redoHotkey.unregister()
        guard let combo = state.settings.redoLastHotkey else { return }
        redoHotkey.onKeyDown = { [weak self] in self?.state.controller.redoLastInsertion() }
        redoHotkey.register(combo)
    }

    /// A palette of your most recent dictations; picking one types it at the cursor.
    func showHistoryPalette() {
        let records = Array(state.history.records.prefix(9))
        guard !records.isEmpty else {
            state.controller.announceStatus(String(localized: "No dictations yet"))
            return
        }
        let target = NSWorkspace.shared.frontmostApplication
        let items = records.map { record in
            QuickPanelItem(title: String(record.finalText.prefix(70)).replacingOccurrences(of: "\n", with: " "),
                           subtitle: "\(record.modeName), \(record.date.formatted(date: .omitted, time: .shortened))",
                           icon: "clock.arrow.circlepath")
        }
        QuickPanel.shared.present(title: String(localized: "Insert Recent Dictation"), items: items) { [weak self] index in
            Task { await self?.paste(records[index].finalText, into: target, recordID: records[index].id) }
        }
    }

    /// Re-activate `target`, wait until it is actually frontmost, then deliver the text.
    /// Shared by AI actions and the history palette so a paste can't land in the wrong app.
    /// `recordID` names the History record this text belongs to, when it
    /// has one: its outcome then follows THIS delivery (QA6 M1), so a
    /// paste that lands stops reading as copied, and a copy never reads
    /// as pasted. AI-action text has no record and passes nil.
    private func paste(_ text: String, into target: NSRunningApplication?, recordID: UUID? = nil) async {
        // Empty text inserts nothing and stamps nothing (QA16 M1). The
        // history palette reaches this path directly, past the
        // insertIntoLastApp guard.
        guard DictationController.hasInsertableText(text) else {
            state.controller.announceStatus(String(localized: "Nothing to insert"))
            return
        }
        guard let target, target.bundleIdentifier != Bundle.main.bundleIdentifier else {
            state.controller.flashStatus(String(localized: "Lost the target app - select text and try again"))
            return
        }
        // Robust activation (up to ~1s, with a second nudge and a settle beat) - the old 500ms
        // loop lost the race returning from another app, which surfaced as "Couldn't return".
        await waitUntilFrontmost(target)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
            state.controller.flashStatus(String(localized: "Couldn't return to the app to paste"))
            return
        }
        let method = state.settings.insertionMethod
        let outcome = await TextInserter.deliver(text, target: .insertAtCursor,
                             method: method,
                             restoreClipboard: state.settings.restoreClipboard,
                             expectedFrontmostPID: target.processIdentifier)
        // A cancelled record keeps its session fact; the text still
        // delivered. Only delivered records stamp (QA16 M1, #107).
        if let recordID, let record = state.history.records.first(where: { $0.id == recordID }),
           let stamped = DictationController.reinsertStampedRecord(
               record, delivery: outcome, method: method, now: Date()) {
            state.history.update(stamped)
        }
        if outcome == .copiedNeedsAccessibility {
            state.controller.announceStatus(String(localized: "Copied — needs Accessibility to paste"))
        } else if outcome == .copiedNoPasteTarget {
            state.controller.flashStatus(String(localized: "Copied — no editable target."))
        } else if outcome == .copied {
            // Clipboard-only method: say copied, not inserted.
            state.controller.announceStatus(String(localized: "Copied to clipboard"))
        } else {
            state.controller.announceStatus(String(localized: "Inserted"))
        }
    }

    /// Type `text` into the app the user was last in (the Utility hub's Insert buttons). Falls back
    /// to the clipboard if there's no other app to return to.
    /// The app the user was in before ours - the natural paste target. Falls back to the
    /// TOPMOST on-screen window that isn't ours when nothing has been tracked yet (fresh launch
    /// with Habla frontmost was leaving this nil, so first dictations went clipboard-only).
    func previousApp() -> NSRunningApplication? {
        if let last = lastActiveOtherApp, !last.isTerminated { return last }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in info {   // front-to-back order
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }
            return app
        }
        return nil
    }

    func insertIntoLastApp(_ text: String, recordID: UUID? = nil) {
        // Empty text inserts nothing and stamps nothing (QA16 M1) -
        // but say so. The popover has no row notice; the status flash
        // shows in its header and in the shell bar (QA17 L1). This
        // also covers the debug insertlast hook and the Utility
        // Insert buttons on whitespace-only text.
        guard DictationController.hasInsertableText(text) else {
            state.controller.flashInfoStatus(String(localized: "Nothing to insert"))
            return
        }
        // "Put it WHERE I AM": the app the user was working in right before opening the
        // popover. The old behavior (the app the dictation originally belonged to) was
        // technically correct and practically invisible - the text kept landing in an app
        // the user wasn't looking at, which read as the button doing nothing.
        let target: NSRunningApplication? = {
            if let app = lastActiveOtherApp, !app.isTerminated { return app }
            // Fallback: nothing tracked yet (fresh launch straight into the popover) -
            // the dictation's own origin app is the best remaining guess.
            if let bid = state.history.records.first?.appBundleID,
               let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first(where: { !$0.isTerminated }) {
                return app
            }
            return nil
        }()
        yapdiag("insertLast: target=\(target?.localizedName ?? "nil") (lastActive=\(lastActiveOtherApp?.localizedName ?? "nil"), historyApp=\(state.history.records.first?.appName ?? "nil"))")
        // INSTANT response: spinner on now, popover out of the way now - the activation
        // handoff and paste then happen without a transient popover fighting focus.
        state.controller.insertLastBusy = true
        closeMenuPopover()
        Task {
            await paste(text, into: target, recordID: recordID)
            state.controller.insertLastBusy = false
        }
    }

    /// CUSTOM (non-modifier) trigger keys ride dedicated swallowing event taps - the
    /// pressed key stops typing anywhere and becomes the trigger, full stop.
    private let primaryCustomTap = BareKeyTap()
    private let quickEditCustomTap = BareKeyTap()
    /// Chords (Option-Space and longer). Carbon, so they do not need Accessibility.
    private let primaryChordHotkey = HotkeyManager()
    private let quickEditChordHotkey = HotkeyManager()

    func reloadRightCommandTrigger() {
        // Rebuild the monitor around whichever key the user picked as the trigger.
        rightCommand.stop()
        primaryCustomTap.stop()
        primaryChordHotkey.unregister()
        let key = state.settings.primaryTriggerKey
        let trigger = state.settings.rightCommandTrigger
        if key.hotkeyCombo != nil {
            if trigger != .off {
                let ptt = trigger == .pushToTalk
                let down: () -> Void = { [weak self] in
                    guard let self else { return }
                    if ptt {
                        if !self.state.controller.isRecording { self.state.controller.start() }
                    } else {
                        self.state.controller.toggle()
                    }
                }
                let up: () -> Void = { [weak self] in
                    guard let self, ptt else { return }
                    // Unconditional: a release during the arm window (phase not yet
                    // .recording) must still end the session - stop() defers itself via
                    // stopRequested, and no-ops when idle.
                    self.state.controller.stop()
                }
                if case .custom = key {
                    primaryCustomTap.onKeyDown = down
                    primaryCustomTap.onKeyUp = up
                    primaryCustomTap.start(keyCode: UInt32(key.keyCode))
                    state.primaryTriggerActive = true
                } else if let combo = key.hotkeyCombo {
                    primaryChordHotkey.onKeyDown = down
                    primaryChordHotkey.onKeyUp = ptt ? up : nil
                    state.primaryTriggerActive = primaryChordHotkey.register(combo)
                }
            } else {
                state.primaryTriggerActive = true
            }
            NotificationCenter.default.post(name: KeyRecorderHub.changed, object: nil)
            reloadFnKeyTrigger()
            return
        }
        state.primaryTriggerActive = true
        rightCommand = ModifierKeyMonitor(keyCode: key.keyCode, flag: key.flag)
        // Caps Lock is a toggle at the hardware level (no held state exists), so
        // push-to-talk degrades gracefully to tap-to-start/stop on it.
        let mode: ModifierTrigger = (key == .capsLock && trigger == .pushToTalk)
            ? .toggle : trigger
        configureModifierTrigger(rightCommand, mode: mode)
        reloadFnKeyTrigger()
    }

    func reloadFnKeyTrigger() {
        configureModifierTrigger(fnKey, mode: state.settings.fnKeyTrigger)
        reloadQuickEditKey()
    }

    /// One Carbon hotkey per mode that has a dedicated activation shortcut: press it anywhere
    /// and dictation starts in that mode; press again to stop. Rebuilt whenever modes change.
    private var modeHotkeys: [UUID: HotkeyManager] = [:]

    func reloadModeHotkeys() {
        if AppDelegate.isShootInstance { return }
        for (_, manager) in modeHotkeys { manager.unregister() }
        modeHotkeys.removeAll()
        for mode in state.modeStore.allModes {
            guard let combo = mode.activationHotkey else { continue }
            let manager = HotkeyManager()
            let modeID = mode.id
            manager.onKeyDown = { [weak self] in
                guard let self else { return }
                let c = self.state.controller
                if c.isRecording { c.stop(); return }
                if c.isBusy { return }
                if let m = self.state.modeStore.allModes.first(where: { $0.id == modeID }) {
                    c.selectMode(m)
                    c.start()
                }
            }
            if manager.register(combo) { modeHotkeys[modeID] = manager }
            else { yapdiag("mode hotkey: couldn't register \(combo.displayString) for \(mode.name)") }
        }
    }

    func reloadQuickEditKey() {
        quickEditKey.stop()
        quickEditCustomTap.stop()
        quickEditChordHotkey.unregister()
        let trigger = state.settings.quickEditTrigger
        state.settings.quickEditKeyEnabled = trigger != .off   // legacy flag stays in sync
        guard trigger != .off else {
            state.quickEditTriggerActive = true
            return
        }
        // Rebuild around whichever key the user bound (Right Option by default).
        let key = state.settings.quickEditTriggerKey
        // Caps Lock is a hardware toggle (no held state), so hold-to-talk degrades to
        // tap-to-start/stop on it - same rule as the dictation key.
        let ptt = trigger == .pushToTalk && key != .capsLock

        // THE CONTRACT, no exceptions:
        //  toggle: press turns it on; press turns it off. A press while listening ends
        //          the session and applies; a press over ANY other card (select-text
        //          info, applying, result) shuts the whole surface down.
        //  hold:   press turns it on; release turns it off. Release while listening (or
        //          still arming) ends and applies; release over anything else dismisses.
        // Turn the Quick Edit surface OFF no matter what it is doing.
        let shutDown: () -> Void = { [weak self] in
            guard let self else { return }
            self.disarmQuickEditSelectionRetry()
            if self.quickEditApplying {
                self.quickEditCancelled = true
                self.quickEditApplying = false
                yapdiag("quickEdit: key press cancelled the apply")
            }
            if self.state.controller.isScratchpadSession {
                self.state.controller.cancel()
            }
            QuickEditWindow.shared.dismiss()
        }
        let down: () -> Void = { [weak self] in
            guard let self else { return }
            if ptt {
                self.quickEditKeyHeld = true
                if self.quickEditApplying || QuickEditWindow.shared.isShowing {
                    // A press over a leftover card starts FRESH: off, then on.
                    shutDown()
                }
                if !self.state.controller.isRecording, !self.state.controller.isBusy {
                    self.beginQuickEdit()
                }
            } else {
                if self.state.controller.isScratchpadSession {
                    // A second press within a second of the first cannot be "stop and apply":
                    // nobody has finished a request yet. It is a slow tap, a hold-to-talk
                    // habit, or a nervous re-press (caught live: a 0.7 s session whose only
                    // word was the first syllable of "Capitalize"). Keep listening.
                    if let started = self.quickEditSessionStartedAt, Date().timeIntervalSince(started) < 1.0 {
                        yapdiag("quickEdit: press \(Int(Date().timeIntervalSince(started) * 1000)) ms after start - too soon to stop; still listening")
                        return
                    }
                    self.state.controller.stop()          // press #2 while listening: end + apply
                    QuickEditWindow.shared.showHeard()
                } else if self.quickEditApplying || QuickEditWindow.shared.isShowing {
                    shutDown()                            // press over any other card: off
                } else if !self.state.controller.isBusy {
                    self.beginQuickEdit()                 // press while off: on
                }
            }
        }
        let up: () -> Void = { [weak self] in
            guard let self, ptt else { return }
            self.quickEditKeyHeld = false
            if self.state.controller.isScratchpadSession {
                // Ends the session in EVERY phase: stop() defers itself while the start
                // is still arming (stopRequested) and stops a live recording outright.
                self.state.controller.stop()
                // Acknowledge the release IMMEDIATELY - never sit on "Listening…"
                // through a slow transcription.
                QuickEditWindow.shared.showHeard()
            } else if QuickEditWindow.shared.isShowing {
                // No session behind the card (select-text info, a stale listening shell):
                // release means off. Working/result cards ride out their own dismissal.
                switch QuickEditWindow.shared.currentStage {
                case .listening, .info: QuickEditWindow.shared.dismiss()
                default: break
                }
            }
        }

        if case .custom = key {
            quickEditCustomTap.onKeyDown = down
            quickEditCustomTap.onKeyUp = up
            quickEditCustomTap.start(keyCode: UInt32(key.keyCode))
            state.quickEditTriggerActive = true
        } else if let combo = key.hotkeyCombo {
            quickEditChordHotkey.onKeyDown = down
            quickEditChordHotkey.onKeyUp = ptt ? up : nil
            state.quickEditTriggerActive = quickEditChordHotkey.register(combo)
        } else {
            state.quickEditTriggerActive = true
            quickEditKey = ModifierKeyMonitor(keyCode: key.keyCode, flag: key.flag)
            quickEditKey.onDown = down
            quickEditKey.onUp = { _ in up() }
            quickEditKey.start()
        }
        NotificationCenter.default.post(name: KeyRecorderHub.changed, object: nil)
    }

    /// When the current Quick Edit session began listening (toggle mode's too-soon guard).
    private var quickEditSessionStartedAt: Date?

    /// An utterance made only of filler is not an instruction: running the model on "Okay."
    /// rewrote a sentence nobody asked to change.
    static func isFillerOnly(_ utterance: String) -> Bool {
        let words = utterance.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard !words.isEmpty, words.count <= 3 else { return false }
        let filler: Set<String> = ["okay", "ok", "yes", "no", "yep", "yeah", "um", "uh", "hmm", "hm", "mm",
                                   "alright", "right", "thanks", "thank", "you", "hello", "hi", "hey", "so", "oh"]
        return words.allSatisfy { filler.contains($0) }
    }

    /// True when a Quick Edit instruction is a dictionary request rather than a text edit.
    /// Whole-utterance match only, with the natural phrasings people actually say.
    static func isAddToDictionary(_ utterance: String) -> Bool {
        var t = utterance.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".,!?".contains(last) { t.removeLast() }
        // Forgiving on purpose: recognizers drop articles and add fillers around this exact
        // phrase constantly. Requires the verbs and "dictionary", tolerates the middle.
        let pattern = "^(please |okay |ok )?(can you |could you )?(add|put|save) (this|this word|this phrase|that|it)?( word| phrase| name)? ?(to|into|in) ?(the |my |your )?dictionary,?( please)?\\.?$"
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    /// Add the selected text to the first dictionary as heard-lowercase -> exact-casing, so the
    /// recognizer's flat output is corrected to this spelling from now on.
    private func addSelectionToDictionary(_ selection: String) {
        let word = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word.count <= 80 else {
            state.controller.flashStatus(String(localized: "Select a word or short phrase to add it to the dictionary"))
            return
        }
        // Already covered? Don't stack duplicates.
        let heard = word.lowercased()
        let exists = state.vocabulary.dictionaries.contains { dict in
            dict.replacements.contains { $0.from.lowercased() == heard }
        }
        guard !exists else {
            state.controller.flashStatus(String(localized: "\u{201C}\(word)\u{201D} is already in your dictionary"))
            return
        }
        state.vocabulary.addReplacement(Replacement(from: heard, to: word))
        state.controller.flashStatus(String(localized: "Added \u{201C}\(word)\u{201D} to your dictionary"))
        yapdiag("quickEdit: added '\(word)' to dictionary")
        // Sound-alike expansion: the case-fix alone only helps when the recognizer heard the
        // word LETTER-PERFECT. For a name like "Ryleigh" it usually hears "Riley" - so ask the
        // AI for the common spellings a recognizer would produce, and map those too.
        expandSoundAlikes(for: word)
    }

    /// Ask the on-device AI for the likely mishearings of a freshly-added dictionary word and
    /// add each as a substitution toward the correct spelling. Strictly filtered and capped, so
    /// a hallucinated answer can never pollute the dictionary; failure is silent (the exact-match
    /// entry is already in place).
    /// The ways a recognizer splits a compound word into the words it actually hears:
    /// "YouTube" -> "you tube", "AirPods" -> "air pods". Split at
    /// every lowercase-to-uppercase and letter-to-digit seam; nothing here guesses letters.
    static func splitVariants(of word: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var previous: Character?
        for ch in word {
            if let p = previous, !current.isEmpty,
               (p.isLowercase && ch.isUppercase) || (p.isLetter && ch.isNumber) || (p.isNumber && ch.isLetter) {
                parts.append(current); current = ""
            }
            current.append(ch); previous = ch
        }
        if !current.isEmpty { parts.append(current) }
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return [] }
        let spaced = parts.map { $0.lowercased() }.joined(separator: " ")
        return spaced == word.lowercased() ? [] : [spaced]
    }

    /// The model's list, filtered hard. A small on-device model offers junk alongside the
    /// real sound-alikes ("alpha's", "alp", "alp-ha" for Alpha), and a junk entry silently
    /// rewrites ordinary text forever. Kept only when it is: not the word itself or an
    /// inflection of it (possessives and plurals must survive), not a truncation or a
    /// hyphenated split of it, not an everyday English word, close to the word in consonant
    /// skeleton, and starting with the same letter.
    static func soundAlikeCandidates(in reply: String, for word: String, existing: Set<String>) -> [String] {
        let target = word.lowercased()
        let targetSkeleton = DictationController.nameSkeleton(target)
        func inflected(_ c: String) -> Bool {
            var c = c.replacingOccurrences(of: "'", with: "")
            for suffix in ["ing", "ed", "es", "s"] where c.count > suffix.count && c.hasSuffix(suffix) {
                c = String(c.dropLast(suffix.count)); break
            }
            return c == target || c == target.replacingOccurrences(of: "'", with: "")
        }
        func skeletonClose(_ c: String) -> Bool {
            let a = DictationController.nameSkeleton(c), b = targetSkeleton
            if a == b { return true }
            guard abs(a.count - b.count) <= 1 else { return false }
            // One substitution, insertion, or deletion apart.
            let (short, long) = a.count <= b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
            if short.count == long.count { return zip(short, long).filter { $0 != $1 }.count <= 1 }
            var i = 0, j = 0, skipped = false
            while i < short.count && j < long.count {
                if short[i] == long[j] { i += 1; j += 1 } else if skipped { return false } else { skipped = true; j += 1 }
            }
            return true
        }
        return reply.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters) }
            .filter { candidate in
                let words = candidate.split(separator: " ")
                let squeezed = candidate.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
                return candidate.count >= 3 && candidate.count <= 24
                    && candidate != target
                    && words.count <= 3
                    && candidate.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" || $0 == " " }
                    && !existing.contains(candidate)
                    && candidate.first == target.first
                    && !inflected(candidate)
                    && !(squeezed == target)                                   // "alp-ha", "you tu be"
                    && !(target.hasPrefix(candidate) && candidate.count < target.count)   // "alp"
                    && !EnglishWords.isCommon(candidate, targetIsName: word.first?.isUppercase == true)
                    && skeletonClose(candidate)
            }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .prefix(4).map { $0 }
    }

    func expandSoundAlikes(for word: String) {
        // Single words only: phrases don't have phonetic twins in a useful way.
        guard !word.contains(" "), word.count >= 3 else { return }
        var existing = Set(state.vocabulary.dictionaries.flatMap { $0.replacements.map { $0.from.lowercased() } })
        // 1. Deterministic: the compound split into separately heard words.
        var added: [String] = []
        for split in Self.splitVariants(of: word) where !existing.contains(split) {
            state.vocabulary.addReplacement(Replacement(from: split, to: word))
            existing.insert(split); added.append(split)
        }
        // 2. Sound-alikes from the on-device model, strictly filtered and capped: a
        //    hallucinated answer can never pollute the dictionary; failure is silent.
        Task { [weak self] in
            guard let self else { return }
            let prompt = "The word or name is: \(word)\nList up to 5 DIFFERENT spellings that a speech recognizer would likely produce when someone says this word aloud: common homophones, phonetic spellings, and the word broken into the separate everyday words a listener would hear (for YouTube: you tube). Rules: output ONLY the spellings, comma-separated, all lowercase, at most three words each, no numbering, no explanations, and do not include \(word) itself."
            guard let reply = try? await self.state.controller.applyAIAction(
                instructions: "You list likely speech-recognition spellings of a word. Output only a comma-separated list.",
                to: prompt) else { return }
            let variants = Self.soundAlikeCandidates(in: reply, for: word, existing: existing)
            for variant in variants {
                self.state.vocabulary.addReplacement(Replacement(from: variant, to: word))
                added.append(variant)
            }
            guard !added.isEmpty else { return }
            yapdiag("quickEdit: sound-alikes for '\(word)': \(added.joined(separator: ", "))")
            self.state.controller.flashStatus(added.count == 1
                ? String(localized: "Also mapped 1 sound-alike to \u{201C}\(word)\u{201D}")
                : String(localized: "Also mapped \(added.count) sound-alikes to \u{201C}\(word)\u{201D}"))
        }
    }

    /// Quick Edit session: grab the selection from the frontmost app, then dictate an
    /// instruction into a scratchpad sink; the transcript runs as a one-shot AI action on
    /// the selection and replaces it in place.
    private func beginQuickEdit() {
        disarmQuickEditSelectionRetry()   // a live entry supersedes any pending retry
        let c = state.controller
        guard !c.isBusy, !c.isProcessing else {
            yapdiag("quickEdit: beginQuickEdit BLOCKED (isBusy=\(c.isBusy) isProcessing=\(c.isProcessing))")
            // Name a wedged cleanup engine in the card itself (QA13): the
            // blocked press must answer, not silently do nothing.
            if let reason = LlamaEngine.healthSnapshotNonBlocking().wedgedReason {
                QuickEditWindow.shared.showInfo(DictationController.wedgedStatusText(reason: reason),
                                                String(localized: "Your selection is safe. Restart Habla, then try again."))
            }
            return
        }
        let target = NSWorkspace.shared.frontmostApplication
        yapdiag("quickEdit: beginQuickEdit front=\(target?.localizedName ?? "?") trigger=\(state.settings.quickEditTrigger) key=\(state.settings.quickEditTriggerKey)")
        // Window FIRST, selection second: the popup used to wait behind captureSelection's
        // Cmd-C + up-to-400ms clipboard poll, which read as "the popup opens slowly". Showing
        // it the instant the key goes down makes the feature feel wired to the key.
        QuickEditWindow.shared.showListening(liveTextSource: state.controller)
        Task { [weak self] in
            guard let self else { return }
            let selection = await SelectionEditor.captureSelection()
            yapdiag("quickEdit: captureSelection -> \(selection == nil ? "nil (nothing copied)" : "\(selection!.count) chars") secureInput=\(TextInserter.isSecureInputActive)")
            guard let text = selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // Nothing selected: teach in the moment, in the feature's own popup - a status
                // flash elsewhere is invisible when someone is looking at their document.
                if TextInserter.isSecureInputActive {
                    QuickEditWindow.shared.showInfo(String(localized: "Can't read the selection"),
                        String(localized: "Secure Input is on (usually a password field). Click into normal text and try again."))
                } else if self.state.settings.quickEditTrigger == .toggle {
                    // TOGGLE mode: the tap already meant "I want to edit". Keep the card up,
                    // watch for the selection being made, and enter listening BY ITSELF the
                    // moment text is highlighted - no second tap, and no card vanishing
                    // right as the user clicks into their document.
                    QuickEditWindow.shared.showInfo(String(localized: "Select some text first"),
                        String(localized: "Highlight the words to change - the edit starts by itself."), seconds: 12)
                    self.armQuickEditSelectionRetry()
                } else {
                    QuickEditWindow.shared.showInfo(String(localized: "Select some text first"),
                        String(localized: "Highlight the words you want to change, then hold \(self.state.settings.quickEditTriggerKey.label) and say the edit - like \u{201C}capitalize this\u{201D}."))
                }
                return
            }
            // The key may already be up if the press was just a tap; don't start a session
            // that nothing will ever stop - and take the already-showing popup down with it.
            // Only push-to-talk requires the key to still be held (release = stop). In
            // TOGGLE mode nothing holds - this guard silently killed every toggle-mode
            // session right after "Listening…" appeared.
            guard self.state.settings.quickEditTrigger != .pushToTalk || self.quickEditKeyHeld else {
                QuickEditWindow.shared.dismiss(); return
            }
            self.quickEditSessionStartedAt = Date()
            self.state.controller.startScratchpad { [weak self] instruction in
                guard let self else { return }
                let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                // Nothing, or a filler ("Okay.", "um"): no request was made, so no model run
                // and nothing touches the document.
                guard !trimmed.isEmpty, !Self.isFillerOnly(trimmed) else {
                    QuickEditWindow.shared.showResult(String(localized: "Didn't catch an instruction"), success: false)
                    return
                }
                // Dictionary command: "add this to my dictionary" makes the SELECTED text a
                // permanent substitution (lowercase-heard -> exact selected casing), so the
                // recognizer spells and capitalizes it this way forever. Handled locally -
                // no AI round trip for a bookkeeping request.
                yapdiag("quickEdit: instruction='\(trimmed)' dictionaryCommand=\(Self.isAddToDictionary(trimmed))")
                if Self.isAddToDictionary(trimmed) {
                    self.addSelectionToDictionary(text)
                    QuickEditWindow.shared.showResult(String(localized: "Added \u{201C}\(text.prefix(30))\u{201D} to your dictionary"))
                    return
                }
                // A literal swap never needs the model either: "change this to named" is "named".
                if let literal = ReplaceEdit.apply(instruction: trimmed, to: text) {
                    yapdiag("quickEdit: deterministic replacement -> \(literal.prefix(60).debugDescription)")
                    QuickEditWindow.shared.showWorking(trimmed)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if literal == text {
                            QuickEditWindow.shared.showResult(String(localized: "Already like that"), success: false)
                        } else {
                            await self.paste(literal, into: target)
                            QuickEditWindow.shared.showResult(String(localized: "Done"))
                        }
                    }
                    return
                }
                // Plain case changes never need the model: instant, exact, and immune to a
                // small model deciding the text is "already capitalized".
                if let cased = CaseEdit.apply(instruction: trimmed, to: text) {
                    yapdiag("quickEdit: deterministic case edit -> \(cased.prefix(60).debugDescription)")
                    QuickEditWindow.shared.showWorking(trimmed)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if cased == text {
                            QuickEditWindow.shared.showResult(String(localized: "Already like that"), success: false)
                        } else {
                            await self.paste(cased, into: target)
                            QuickEditWindow.shared.showResult(String(localized: "Done"))
                        }
                    }
                    return
                }
                QuickEditWindow.shared.showWorking(trimmed)
                self.quickEditApplying = true
                self.quickEditCancelled = false
                self.armCancelKey(force: true)   // Esc stays live through the whole apply
                self.quickEditGeneration += 1
                let gen = self.quickEditGeneration
                self.runAIAction(AIAction(name: "Quick Edit", iconSystemName: "pencil.line",
                                          instructions: trimmed), on: text, target: target,
                                 isCancelled: { [weak self] in
                                     guard let self else { return true }
                                     return self.quickEditCancelled || self.quickEditGeneration != gen
                                 }) { [weak self] outcome in
                    guard let self, self.quickEditGeneration == gen else { return }   // stale session
                    self.quickEditApplying = false
                    self.disarmCancelKey()
                    guard !self.quickEditCancelled else { return }   // window already says "Cancelled"
                    switch outcome {
                    case .applied: QuickEditWindow.shared.showResult(String(localized: "Done"))
                    case .unchanged: QuickEditWindow.shared.showResult(String(localized: "Nothing changed"), success: false)
                    case .notAnEdit: QuickEditWindow.shared.showResult(String(localized: "That didn't sound like an edit"), success: false)
                    case .failed: QuickEditWindow.shared.showResult(String(localized: "Couldn't apply that edit"), success: false)
                    }
                }
            }
        }
    }

    /// Toggle-mode "select first" helper: after the nudge, one global mouse-up watcher
    /// waits for the user to finish highlighting; when a selection exists, the quick edit
    /// re-enters on its own. Auto-disarms after 12s or the moment a session starts.
    private var quickEditRetryMonitor: Any?
    private func disarmQuickEditSelectionRetry() {
        if let m = quickEditRetryMonitor { NSEvent.removeMonitor(m); quickEditRetryMonitor = nil }
    }
    private func armQuickEditSelectionRetry() {
        disarmQuickEditSelectionRetry()
        let deadline = Date().addingTimeInterval(12)
        quickEditRetryMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            guard let self else { return }
            if Date() > deadline { self.disarmQuickEditSelectionRetry(); return }
            guard !self.state.controller.isRecording, !self.state.controller.isBusy else {
                self.disarmQuickEditSelectionRetry(); return
            }
            Task { @MainActor [weak self] in
                guard let self, self.quickEditRetryMonitor != nil else { return }
                try? await Task.sleep(nanoseconds: 250_000_000)   // let the drag settle
                guard self.quickEditRetryMonitor != nil else { return }
                let selection = await SelectionEditor.captureSelection()
                guard let text = selection,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.disarmQuickEditSelectionRetry()
                yapdiag("quickEdit: selection appeared after nudge - re-entering")
                self.beginQuickEdit()
            }
        }
        // Hard stop with the card's own timeout so the monitor can't outlive the nudge.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12.5) { [weak self] in
            self?.disarmQuickEditSelectionRetry()
        }
    }

    /// Shared wiring for a bare-modifier dictation trigger (Right Command, Fn/Globe).
    private func configureModifierTrigger(_ monitor: ModifierKeyMonitor, mode: ModifierTrigger) {
        monitor.stop()
        guard mode != .off else { return }

        switch mode {
        case .toggle:
            monitor.onDown = nil
            monitor.onUp = { [weak self] clean in
                guard clean else { return }   // part of a chord like Cmd-C: ignore
                self?.state.controller.toggle()
            }
        case .pushToTalk:
            monitor.onDown = { [weak self] in
                guard let c = self?.state.controller else { return }
                // A press while a previous dictation is still transcribing/cleaning up must NOT
                // discard it (the reported spam-the-key bug). Ignore it; it finishes and lands.
                if c.isProcessing { return }
                if c.isBusy && !c.isRecording { c.cancel() } else { c.start() }
            }
            monitor.onUp = { [weak self] _ in self?.state.controller.stop() }
        case .off:
            monitor.onDown = nil
            monitor.onUp = nil
        }

        monitor.start()
    }

    // MARK: Quick panels (mode switcher + AI actions)

    func showModeSwitcher() {
        // The controller's canonical switch list: Auto occupies slot 1 whenever it's enabled.
        let modes = state.controller.switchableModes
        guard !modes.isEmpty else { return }
        let items = modes.map {
            QuickPanelItem(title: $0.name, subtitle: $0.usesAI ? String(localized: "AI cleanup") : String(localized: "Verbatim"), icon: $0.iconSystemName)
        }
        let current = modes.firstIndex { $0.id == state.settings.activeModeID } ?? 0
        QuickPanel.shared.present(title: String(localized: "Switch Mode"), items: items, preselect: current) { [weak self] index in
            self?.state.controller.selectMode(modes[index])
        }
    }

    func showAIActions() {
        // Grab the selection while the target app is still frontmost, before our panel takes focus.
        let target = NSWorkspace.shared.frontmostApplication
        Task { [weak self] in
            guard let self else { return }
            let selection = await SelectionEditor.captureSelection()
            guard let text = selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.state.controller.announceStatus(TextInserter.isSecureInputActive
                    ? String(localized: "Secure Input is on, so the selection can't be read")
                    : String(localized: "Select some text first"))
                return
            }
            guard FoundationModelsTransformer.isAvailable else {
                self.state.controller.announceStatus(String(localized: "Apple Intelligence isn't available"))
                return
            }
            let actions = self.state.actions.actions
            guard !actions.isEmpty else { return }
            let items = actions.map { QuickPanelItem(title: $0.name, icon: $0.iconSystemName) }
            QuickPanel.shared.present(title: String(localized: "AI Action on Selection"), items: items) { [weak self] index in
                self?.runAIAction(actions[index], on: text, target: target)
            }
        }
    }

    /// Menu-bar path: rewrite whatever text is selected in the PREVIOUS app through a mode's
    /// full pipeline, then paste the result back over the selection. Replaces the old
    /// shortcut-plus-quick-panel flow with one obvious menu action.
    func regenerateSelection(using mode: Mode) {
        let target = lastActiveOtherApp
        Task { [weak self] in
            guard let self else { return }
            // The selection lives in the previous app; bring it forward so AX can read it.
            yapdiag("regenSelection(mode=\(mode.name)): target=\(target?.localizedName ?? "nil") front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
            await self.waitUntilFrontmost(target)
            let selection = await SelectionEditor.captureSelection()
            yapdiag("regenSelection: captured len=\(selection?.count ?? -1)")
            guard let text = selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.state.controller.flashStatus(TextInserter.isSecureInputActive
                    ? String(localized: "Secure Input is on, so the selection can't be read")
                    : String(localized: "Select some text first"))
                return
            }
            do {
                let outcome = try await self.state.controller.preview(text, mode: mode)
                let result = outcome.text
                if let reason = outcome.rawFallbackReason {
                    yapdiag("regenSelection: cleanup fell back to raw (\(reason))")
                    self.state.controller.flashStatus(String(localized: "Cleanup didn't apply: \(reason)"))
                    return
                }
                yapdiag("regenSelection: result len=\(result.count)")
                guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.state.controller.flashStatus(String(localized: "No changes made"))
                    return
                }
                await self.paste(result, into: target)
            } catch {
                yapdiag("regenSelection FAILED: \(error)")
                self.state.controller.flashStatus(String(localized: "Couldn't regenerate the selection"))
            }
        }
    }

    /// Menu-bar path: run an AI Action (translate, summarize, custom) on whatever text is
    /// selected in the previous app, then paste the result back over the selection.
    func regenerateSelection(applying action: AIAction) {
        let target = lastActiveOtherApp
        Task { [weak self] in
            guard let self else { return }
            await self.waitUntilFrontmost(target)
            let selection = await SelectionEditor.captureSelection()
            yapdiag("regenAction(\(action.name)): target=\(target?.localizedName ?? "nil") captured len=\(selection?.count ?? -1)")
            guard let text = selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.state.controller.flashStatus(TextInserter.isSecureInputActive
                    ? String(localized: "Secure Input is on, so the selection can't be read")
                    : String(localized: "Select some text first"))
                return
            }
            self.runAIAction(action, on: text, target: target)
        }
    }

    /// Bring `app` forward and wait until it truly is (up to ~1s), plus a settle beat so its key
    /// window accepts the synthetic Cmd+C. A fixed 180ms lost the race on slower app switches,
    /// which made selection capture come back empty.
    private func waitUntilFrontmost(_ app: NSRunningApplication?) async {
        guard let app else { return }
        // COOPERATIVE ACTIVATION (macOS 14+): when WE are the active app - which is
        // exactly the state after clicking the menu bar popover - activating another app
        // is silently refused unless the active app YIELDS first. Skipping the yield is
        // why "Insert again" only sometimes returned to the target ("not working").
        func nudge() {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: app) }
            app.activate(options: [.activateIgnoringOtherApps])
        }
        // Only nudge a target that is not already frontmost: yielding to an
        // already-frontmost app resigns its key window asynchronously (QA9
        // classic2 lane), and keys posted during that transition are lost.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            nudge()
        }
        for i in 0..<48 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
            if i == 16 || i == 32 { nudge() }   // re-nudge
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        yapdiag("waitFrontmost: want=\(app.localizedName ?? "?") pid=\(app.processIdentifier) got=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)")
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    enum AIActionOutcome { case applied, unchanged, notAnEdit, failed }

    /// The selection's neighbours own its punctuation: a model that adds a full stop to a
    /// selection that had none produces "works.." once the original period follows. A "?" or
    /// "!" is kept, since it carries meaning the surrounding text cannot supply.
    /// The selection's own edge spacing survives the edit: a selection that ended in a space
    /// ("...next sentence. ") must not come back without it, or the next dictation lands
    /// glued to the last word ("matey.Is").
    static func preserveEdgeWhitespace(_ result: String, selection: String) -> String {
        let ws: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\n" }
        let lead = String(selection.prefix(while: ws))
        let trail = String(selection.reversed().prefix(while: ws).reversed())
        var out = result
        if !lead.isEmpty, !out.hasPrefix(lead) { out = lead + out.drop(while: ws) }
        if !trail.isEmpty, !out.hasSuffix(trail) {
            out = String(out.reversed().drop(while: ws).reversed()) + trail
        }
        return out
    }

    static func trimAddedPeriod(_ result: String, selection: String) -> String {
        let sel = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = sel.last, !".!?…:;,".contains(last), result.hasSuffix(".") else { return result }
        return String(result.dropLast())
    }

    private func runAIAction(_ action: AIAction, on text: String, target: NSRunningApplication?,
                             isCancelled: (() -> Bool)? = nil,
                             onFinish: ((AIActionOutcome) -> Void)? = nil) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.state.controller.applyAIAction(
                    instructions: action.instructions, to: text,
                    modelID: action.name == "Quick Edit" ? self.state.settings.quickEditModelID : nil)
                // The LAST safe moment to bail: a quick-edit double-tap cancel must land
                // BEFORE anything touches the user's document.
                if isCancelled?() == true {
                    yapdiag("runAIAction: cancelled before paste; discarding result")
                    return
                }
                let trimmedResult = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedResult.isEmpty else {
                    self.state.controller.announceStatus(String(localized: "No changes made"))
                    onFinish?(.failed)
                    return
                }
                // Same text back: say so instead of pasting a copy over the selection and
                // calling it done (the paste is invisible, the "Done" is a lie).
                guard trimmedResult != text.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    yapdiag("runAIAction: model returned the text unchanged")
                    self.state.controller.announceStatus(String(localized: "Nothing changed"))
                    onFinish?(.unchanged)
                    return
                }
                await self.paste(Self.preserveEdgeWhitespace(Self.trimAddedPeriod(result, selection: text), selection: text), into: target)
                onFinish?(.applied)
            } catch DictationController.AIActionError.notAnEdit {
                if isCancelled?() != true { self.state.controller.announceStatus(String(localized: "That didn't sound like an edit")) }
                onFinish?(.notAnEdit)
            } catch DictationController.AIActionError.declined {
                if isCancelled?() != true { self.state.controller.announceStatus(String(localized: "Couldn't apply that edit")) }
                onFinish?(.failed)
            } catch DictationController.AIActionError.timedOut(let seconds) {
                yapdiag("runAIAction: timed out after \(Int(seconds))s; generation stopped, original text kept")
                if isCancelled?() != true { self.state.controller.flashStatus(String(localized: "AI action \(DictationController.aiActionTimeoutReason(seconds: seconds))")) }
                onFinish?(.failed)
            } catch DictationController.AIActionError.cancelled {
                yapdiag("runAIAction: cancelled; generation stopped, original text kept")
                onFinish?(.failed)
            } catch {
                yapdiag("runAIAction FAILED: \(error)")
                if isCancelled?() != true {
                    // A wedged engine names its reason and the restart route.
                    // Show it instead of a bare failure line.
                    if let llamaError = error as? LlamaEngine.LlamaError,
                       case .wedged(_) = llamaError, let reason = llamaError.errorDescription {
                        self.state.controller.flashStatus(reason)
                    } else {
                        self.state.controller.flashStatus(String(localized: "AI action failed"))
                    }
                }
                onFinish?(.failed)
            }
        }
    }

    /// Pick an audio file and transcribe it with the active mode. The result is typed into the app
    /// you were in when you started (falling back to the clipboard), plus saved to History.
    func transcribeFileFromPicker() {
        // Capture the target BEFORE our window/the picker take focus: prefer the current frontmost
        // app, but if that's already us, use the last other app we saw.
        let front = NSWorkspace.shared.frontmostApplication
        let target = (front?.bundleIdentifier == Bundle.main.bundleIdentifier) ? lastActiveOtherApp : front
        // Do NOT bring our glass main window forward here. On macOS 26.5, animating a window that
        // hosts .glassEffect content forward (via NSAnimationContext) can segfault Apple's
        // DesignLibrary glass renderer - a crash seen right after hitting Transcribe. The file
        // picker is modal and presents itself, and the result is delivered to `target`, so the main
        // window never needs to animate in for this flow.
        let panel = NSOpenPanel()
        panel.title = String(localized: "Transcribe a File")
        panel.message = String(localized: "Choose any audio or video file. Habla transcribes its audio track.")
        // No content-type filter: accept any file regardless of extension. We decode the audio
        // track ourselves, so video files and unusual containers work too.
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        state.controller.transcribeFile(url, insertInto: target)
    }

    // MARK: Double-Escape cancel

    /// Arm the digit mode-switch tap. Idempotent: `start()` ignores a
    /// live tap, so the start attempt and the recording phase can both call.
    private func armDigitTap() {
        digitTap.heldModifiers = pushToTalkHeldModifiers()
        // Digit switching is optional: off means number keys type normally mid-dictation
        // (some people dictate numbers by keyboard), so the tap stays off with the feature.
        if state.settings.digitModeSwitching, !digitTap.start() {
            yapdiag("digitTap: tap not created (Accessibility not trusted); digit keys will type instead of switching modes")
        }
    }

    /// Escape is grabbed globally only while a dictation is in progress, so it does not
    /// interfere with Escape in other apps the rest of the time. A press cancels the
    /// dictation (and saves it to History when "Keep canceled dictations" is on).
    /// `force` arms Escape even when the cancel-on-Escape setting is off - used during processing
    /// so a stuck transcription/cleanup can always be cancelled with the keyboard.
    private func armCancelKey(force: Bool = false) {
        guard force || state.settings.cancelOnDoubleEscape else { return }
        // Never arm under a modal save/open panel. The key window
        // observer rearms when a plain window takes key status (QA7 L-a).
        guard !Self.isSavePanelWindow(NSApp.keyWindow) else {
            escapeStoodDownForPanel = true
            yapdiag("escKey: not armed, a save/open panel is key")
            return
        }
        lastEscapeAt = nil
        let ok = cancelKey.register(KeyCombo(keyCode: 53, modifiers: 0))   // Esc, no modifiers
        yapdiag("escKey: armed=\(ok)")
        // Hold-mode Escape: Carbon cannot fire with trigger modifiers down.
        escapeTap.heldModifiers = pushToTalkHeldModifiers()
        if !escapeTap.start() {
            yapdiag("escKey: hold-mode tap not created (Accessibility not trusted); Esc with the trigger held will not cancel")
        }
    }

    private func disarmCancelKey() {
        cancelKey.unregister()
        escapeTap.stop()
        lastEscapeAt = nil
    }

    /// Called when the setting is toggled so a change takes effect during an in-progress
    /// dictation instead of leaving Esc grabbed (or ungrabbed) until the next one.
    func reloadCancelKey() {
        guard state.controller.isRecording else { return }
        if state.settings.cancelOnDoubleEscape { armCancelKey() } else { disarmCancelKey() }
    }

    /// Hide the panel immediately when its setting is switched off (it used to linger until the
    /// next session because every hide was gated on the same setting).
    func reloadPanelVisibility() {
        if !state.settings.showRecordingPanel { panel?.hide() }
    }

    /// Re-apply the panel size to a panel that is already on screen (Size changed mid-dictation).
    func refreshPanelSize() { panel?.applySizeIfVisible() }
    /// Show the idle panel for a few seconds. Only the `yap.debug.panelpreview` hook calls this.
    private var themeSpecimenWindow: NSWindow?
    // Show the flat-theme specimen sheet. Debug builds only call this path.
    func showThemeSpecimen() {
        if let themeSpecimenWindow {
            themeSpecimenWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Nothing Theme Specimen"
        window.contentViewController = NSHostingController(rootView: NothingSpecimenView())
        window.center()
        window.isReleasedWhenClosed = false
        themeSpecimenWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    private var panelPreviewTask: Task<Void, Never>?
    private var stagingPanel: RecordingPanel?
    private var stagingController: DictationController?
    private var stagingFeed: Task<Void, Never>?
    func previewRecordingPanel() {
        guard let panel, !state.controller.isRecording, !state.controller.isBusy else { return }
        panelPreviewTask?.cancel()
        panel.show()
        panelPreviewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self,
                  !self.state.controller.isRecording, !self.state.controller.isBusy else { return }
            self.state.controller.closeIsCancel = true   // leave the way a cancel does
            self.panel?.hide()
        }
    }

    /// The Dock tile rule: show the tile only while a main window is open and the
    /// Dock icon setting is on. Close the last main window and the tile leaves.
    /// The app keeps the menu bar icon and the dictation keys. Turn the setting
    /// off and the tile stays away even with a window open.
    static func dockPolicy(showDockIcon: Bool, hasOpenMainWindow: Bool) -> NSApplication.ActivationPolicy {
        showDockIcon && hasOpenMainWindow ? .regular : .accessory
    }

    /// True when a window is a modal save or open panel. An open panel
    /// subclasses a save panel, so one check covers both. Escape
    /// belongs to that panel while it is up (QA7 L-a).
    nonisolated static func isSavePanelWindow(_ window: NSWindow?) -> Bool {
        window is NSSavePanel
    }

    /// Identifier of the Help window. The help window is an AppKit window,
    /// so nothing tags it but its creator (HelpWindowController).
    static let helpWindowID = "habla.help"

    /// True when a window counts as the SwiftUI main window. SwiftUI tags
    /// scene windows with the scene identifier ("main", "welcome"); the help
    /// window carries `helpWindowID`. Panels and non-main windows never
    /// count. An untagged window keeps the old rule until its content is
    /// tagged, so a window still being created counts for the Dock tile.
    static func classifyMainWindow(identifier: String?, canBecomeMain: Bool, isPanel: Bool) -> Bool {
        guard !isPanel, canBecomeMain else { return false }
        guard let identifier else { return true }
        return identifier != helpWindowID && identifier != HablaWindow.welcome
    }

    private func isMainWindow(_ window: NSWindow) -> Bool {
        Self.classifyMainWindow(identifier: window.identifier?.rawValue,
                                canBecomeMain: window.canBecomeMain,
                                isPanel: window is NSPanel)
    }

    /// Every main window, open or hidden. Empty after the last one closes:
    /// SwiftUI destroys a closed WindowGroup window.
    private var mainWindows: [NSWindow] {
        NSApp.windows.filter { isMainWindow($0) }
    }

    /// True while a main window is on screen.
    private var hasOpenMainWindow: Bool {
        mainWindows.contains { $0.isVisible }
    }

    /// Set the Dock tile from the setting and the windows now open. Do nothing
    /// when the policy already matches, so a focus change costs nothing.
    private func syncDockIcon() {
        guard !AppDelegate.isShootInstance else { return }
        let target = Self.dockPolicy(showDockIcon: state.settings.showDockIcon,
                                     hasOpenMainWindow: hasOpenMainWindow)
        if NSApp.activationPolicy() != target { NSApp.setActivationPolicy(target) }
    }

    /// Watch main windows come and go, so the Dock tile can follow them. The tile
    /// drops when the last main window closes. The tile returns when a main window
    /// becomes key or main again (menu bar Open, a relaunch, a Dock click). A hide
    /// with `orderOut` (the menu bar popover, the debug hide hook) is not a close
    /// and never drops the tile.
    private func installDockIconWindowWatch() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow,
                  let self, isMainWindow(window) else { return }
            // The window is still on screen in this notification. Check again after it is gone.
            DispatchQueue.main.async { self.syncDockIcon() }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow,
                      let self, isMainWindow(window) else { return }
                syncDockIcon()
            }
        }
    }

    /// Show or hide the Dock icon. `.accessory` drops the Dock tile (and the app menu); reach the
    /// window again from the menu bar icon or the dictation shortcut. `.regular` restores it.
    func reloadDockIcon() {
        if AppDelegate.isShootInstance { NSApp.setActivationPolicy(.accessory); return }
        // Dropping to .accessory deactivates the app and takes its windows off screen with
        // it, so the window the user was just looking at vanished along with the tile.
        // Re-activate and put the main window back once the policy change has settled.
        let visibleWindows = mainWindows.filter { $0.isVisible }
        NSApp.setActivationPolicy(Self.dockPolicy(showDockIcon: state.settings.showDockIcon,
                                                  hasOpenMainWindow: hasOpenMainWindow))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.activate(ignoringOtherApps: true)
            for window in visibleWindows { window.makeKeyAndOrderFront(nil) }
        }
    }

    // MARK: Menu bar item (manual NSStatusItem - never SwiftUI)

    /// The menu bar mark is a plain AppKit status item. Its image is redrawn by direct
    /// `button.image` assignment (driven by the controller's onMenuStateChanged callback), which
    /// creates ZERO SwiftUI render transactions - a MenuBarExtra label re-rendering inside the
    /// system's glass menu bar was a macOS 26.5 DesignLibrary crash surface during every dictation
    /// (pulse ~1.6Hz while recording, spinner ~14fps while processing).
    private var statusItem: NSStatusItem?
    private var menuPopover: NSPopover?

    /// The status item remembers its slot in the menu bar under this name; macOS decides the
    /// slot and the user moves it with Cmd-drag, as with any app. The one intervention: a new
    /// item lands at the far LEFT of the status area, which on a notched, crowded menu bar is
    /// where macOS hides items that no longer fit. If the item comes up with no window at all,
    /// it is re-created once in the leftmost slot that is actually visible, right of the notch.
    static let statusAutosaveName = "Habla.menuBarIcon"
    static var statusPositionKey: String { "NSStatusItem Preferred Position \(statusAutosaveName)" }
    private var statusRescueTried = false

    func reloadStatusItem() {
        if AppDelegate.isShootInstance { return }
        if state.settings.showMenuBarIcon {
            guard statusItem == nil else { return }
            // variableLength: the mark is slightly wider than tall (content-fitted art), and a
            // square item would clip its sides.
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = Self.statusAutosaveName
            item.button?.target = self
            item.button?.action = #selector(toggleMenuPopover(_:))
            statusItem = item
            refreshStatusIcon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.rescueHiddenStatusItemIfNeeded() }
        } else if let item = statusItem {
            dotWaveSettleTask?.cancel()
            dotWaveSettleTask = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// No window one second after creation means the menu bar had no room where macOS put
    /// the item. Once, seed the leftmost visible slot (just right of the notch) and rebuild it.
    private func rescueHiddenStatusItemIfNeeded() {
        logStatusItemPlacement()
        guard let item = statusItem, item.button?.window == nil, !statusRescueTried,
              let screen = NSScreen.main else { return }
        statusRescueTried = true
        let fromRight: CGFloat
        if let notchRight = screen.auxiliaryTopRightArea?.minX {
            fromRight = screen.frame.width - notchRight - 8
        } else {
            fromRight = screen.frame.width * 0.45
        }
        yapdiag("status: hidden with no window - rescuing to \(Int(fromRight)) pt from the right edge")
        UserDefaults.standard.set(Double(fromRight), forKey: Self.statusPositionKey)
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
        reloadStatusItem()
    }

    /// Where the status item ended up, for the log: a menu bar with no room hides it entirely.
    private func logStatusItemPlacement() {
        guard let item = statusItem else { yapdiag("status: no item"); return }
        let frame = item.button?.window?.frame
        let notch = NSScreen.main?.auxiliaryTopLeftArea.map { "\(Int($0.maxX))-\(Int((NSScreen.main?.auxiliaryTopRightArea?.minX) ?? 0))" } ?? "none"
        // Engine health rides along (QA13): the snapshot never blocks, so
        // this hook answers even while a generation is parked.
        let health = LlamaEngine.healthSnapshotNonBlocking()
        let engineState = health.wedgedReason.map { "wedged(\($0))" }
            ?? (health.generationInFlight ? "busy" : "idle")
        yapdiag("status: visible=\(item.isVisible) windowFrame=\(frame.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "nil") notchGap=\(notch) screenW=\(Int(NSScreen.main?.frame.width ?? 0)) llama=\(engineState)")
    }

    /// Eased dot waveform state. A settle loop keeps refreshes coming
    /// after stop until amplitudes reach flat.
    private var dotWaveAmps: [Float] = []
    private var dotWaveLastRefresh = Date.distantPast
    private var dotWaveSettleTask: Task<Void, Never>?
    private var dotWaveSettled: Bool { dotWaveAmps.allSatisfy { $0 == 0 } }

    func refreshStatusIcon() {
        guard let button = statusItem?.button else { return }
        var levels: [Float] = []
        if state.settings.menuBarIconStyle == .waveform {
            let controller = state.controller
            let recording = controller.isRecording && !controller.isPaused
            let target = MenuBarIcon.dotWaveTargets(spectrum: controller.visualData.bands.raw,
                                                    level: controller.visualData.level, recording: recording)
            let now = Date()
            let elapsed = now.timeIntervalSince(dotWaveLastRefresh)
            dotWaveLastRefresh = now
            dotWaveAmps = MenuBarIcon.easedDotWaveLevels(current: dotWaveAmps, target: target, elapsed: elapsed)
            levels = dotWaveAmps
            // Settle loop: refresh at 30 fps until flat. No loop while
            // recording (the pulse loop drives refreshes).
            if !recording, dotWaveSettleTask == nil, !dotWaveSettled {
                dotWaveSettleTask = Task { @MainActor [weak self] in
                    while let self, !Task.isCancelled, !self.dotWaveSettled,
                          !(self.state.controller.isRecording && !self.state.controller.isPaused) {
                        try? await Task.sleep(nanoseconds: 33_000_000)
                        self.refreshStatusIcon()
                    }
                    self?.dotWaveSettleTask = nil
                }
            }
        } else {
            dotWaveAmps = []
            dotWaveLastRefresh = .distantPast
            dotWaveSettleTask?.cancel()
            dotWaveSettleTask = nil
        }
        button.image = MenuBarIcon.image(phase: state.controller.phase,
                                         pulse: state.controller.menuPulseLevel,
                                         spin: state.controller.menuSpin,
                                         style: state.settings.menuBarIconStyle,
                                         colored: state.settings.menuBarColoredStatus,
                                         levels: levels)
    }

    func closeMenuPopover() { menuPopover?.performClose(nil) }

    /// Bring the main window forward and navigate in it. The menu bar
    /// popover and the Help window call this: both live outside the SwiftUI
    /// scene graph, so `openWindow` is not available to them.
    ///
    /// A closed main window does not exist: SwiftUI destroys it, and a
    /// posted notification reaches nobody. That was the dead "Open window"
    /// and "Settings" popover buttons. Send the system reopen event (the
    /// Dock-click event) to recreate the window, then front it and post
    /// the destination once it exists.
    func showMainWindow(destination: Notification.Name, object: Any? = nil) {
        // Close the popover without its restore step: ordering the hidden
        // windows back would bury the window this call fronts.
        popoverHiddenWindows = []
        closeMenuPopover()
        NSApp.activate(ignoringOtherApps: true)
        if frontMainWindows() {
            NotificationCenter.default.post(name: destination, object: object)
            return
        }
        sendReopenEvent()
        pollForMainWindow(destination: destination, object: object, attemptsLeft: 12)
    }

    /// Front every main window, un-minimizing first. False when none exist.
    private func frontMainWindows() -> Bool {
        let windows = mainWindows
        guard !windows.isEmpty else { return false }
        for window in windows {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// The Dock-click event (`aevt`/`reop`), sent to this process. SwiftUI
    /// answers it by recreating the closed WindowGroup window. The delegate
    /// handler above never sends it, so there is no loop.
    private func sendReopenEvent() {
        let target = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                           eventID: kAEReopenApplication,
                                           targetDescriptor: target,
                                           returnID: AEReturnID(-1),
                                           transactionID: AETransactionID(kAnyTransactionID))
        _ = try? event.sendEvent(options: .noReply, timeout: -1)
    }

    /// Wait for the recreated window, front it, then post the destination.
    /// The post waits a beat: a just-created window may not have subscribed
    /// to notifications yet. One more reopen event goes out halfway.
    private func pollForMainWindow(destination: Notification.Name, object: Any?, attemptsLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if frontMainWindows() {
                let name = destination
                let payload = object
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    NotificationCenter.default.post(name: name, object: payload)
                }
                return
            }
            if attemptsLeft == 6 { sendReopenEvent() }
            if attemptsLeft > 1 {
                pollForMainWindow(destination: destination, object: object, attemptsLeft: attemptsLeft - 1)
            } else {
                yapdiag("showMainWindow: no main window after reopen events")
                NotificationCenter.default.post(name: destination, object: object)
            }
        }
    }
    /// Main windows taken off screen while the menu bar popover is up (see toggleMenuPopover).
    private var popoverHiddenWindows: [NSWindow] = []

    @objc private func toggleMenuPopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if let popover = menuPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuBarView().environment(state))
        menuPopover = popover
        // A click inside the popover ACTIVATES Habla, and activation raises every open
        // window of ours over the app the user was working in: the Home window flashed up
        // before Insert last handed focus back (2026-10-21). Take the main windows off
        // screen while the popover is up, and put them back BEHIND everything when it closes.
        popoverHiddenWindows = mainWindows.filter { $0.isVisible }
        for window in popoverHiddenWindows { window.orderOut(nil) }
        NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { [weak self] _ in
            guard let self else { return }
            for window in self.popoverHiddenWindows { window.orderBack(nil) }
            self.popoverHiddenWindows = []
        }
        // Make the POPOVER window key so its controls get first-click - but do NOT activate the
        // whole app: NSApp.activate raised the main Habla window over whatever the user was
        // working in every time they opened the menu bar (visible as a flash of the app before
        // regenerate switched back). Keying just the popover window is enough for its plain
        // buttons since the Regenerate flow no longer uses nested menus.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func handleCancelKey() {
        // Belt and braces: a queued tap callback can land after the
        // panel took key status. The panel must receive Escape itself.
        if Self.isSavePanelWindow(NSApp.keyWindow) {
            yapdiag("escKey: stood down, a save/open panel is key")
            return
        }
        yapdiag("escKey: FIRED phase=\(state.controller.phase.userFacingLabel)")
        // A Quick Edit mid-APPLY is cancelled here too (its session already ended, so
        // controller.cancel() alone wouldn't reach it) - this replaced the old
        // double-tap-the-key cancel: Esc is the one cancel gesture everywhere.
        if quickEditApplying {
            quickEditCancelled = true
            quickEditApplying = false
            QuickEditWindow.shared.showResult(String(localized: "Canceled, nothing was changed"), success: false)
            yapdiag("quickEdit: cancelled by Esc")
            return
        }
        // A Quick Edit still LISTENING: cancel the recording and take its card down with it,
        // otherwise the card sits on "Listening" with no session behind it.
        if state.controller.isScratchpadSession, QuickEditWindow.shared.isShowing {
            disarmQuickEditSelectionRetry()
            state.controller.cancel()
            QuickEditWindow.shared.dismiss()
            yapdiag("quickEdit: listening cancelled by Esc")
            return
        }
        // Default: ONE Escape cancels immediately. The double-press confirmation is an
        // opt-in (Settings > Keys) for people who hit Esc reflexively.
        guard state.settings.doubleEscapeToCancel else {
            state.controller.cancel()
            return
        }
        let now = Date()
        if let last = lastEscapeAt, now.timeIntervalSince(last) < 0.6 {
            lastEscapeAt = nil
            state.controller.cancel()
        } else {
            lastEscapeAt = now
            state.controller.flashStatus(String(localized: "Press Esc again to cancel"))
        }
    }

    // Setup lives inline on the Home screen; there is deliberately no setup popup window.

}

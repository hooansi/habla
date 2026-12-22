import SwiftUI
import AppKit

/// Root of the dedicated welcome window (the `welcome` scene in HablaApp). Owns the
/// presented binding WelcomeView flips when setup finishes: finishing brings the main
/// window forward (creating it on first run, where ContentView dismissed it) and closes
/// this window. A debug close (yap.debug.welcome close, used by marketing captures) does
/// the same window swap without running finish(), so staged settings stay untouched.
struct WelcomeWindowRoot: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var presented = true
    private let debugSignal = NotificationCenter.default.publisher(for: .init("yapDebugShowWelcome"))

    var body: some View {
        WelcomeView(isPresented: $presented)
            .onAppear {
                // Second gate, at the window itself: a launch-time appearance
                // (restoration or scene presentation) must not replay setup
                // for a completed install. Deliberate replays (debug hook)
                // set welcomeOpenedIntentionally first and stay open.
                let completed = state.settings.hasCompletedOnboarding
                let intentional = state.welcomeOpenedIntentionally
                let autoClose = Self.shouldAutoCloseOnAppear(
                    hasCompletedOnboarding: completed, intentionallyOpened: intentional)
                yapdiag("onboarding-welcome-root blob=\(state.settings.onboardingLoadBlobCompleted) "
                    + "marker=\(state.settings.onboardingLoadMarkerPresent) "
                    + "merged=\(completed) intentional=\(intentional) autoClose=\(autoClose)")
                if autoClose { swapToMainWindow() }
            }
            .frame(minWidth: 560, minHeight: 440).toolbar(.hidden, for: .windowToolbar).tint(NothingColor.accent)
            .onChange(of: presented) { _, isPresented in
                if !isPresented { swapToMainWindow() }
            }
            .onReceive(debugSignal) { note in
                if (note.object as? String) == "close" { swapToMainWindow() }
            }
    }

    /// Launch-time welcome appearances yield to completed setup. A
    /// deliberate replay this launch (debug hook) stays open.
    static func shouldAutoCloseOnAppear(hasCompletedOnboarding: Bool, intentionallyOpened: Bool) -> Bool {
        hasCompletedOnboarding && !intentionallyOpened
    }

    private func swapToMainWindow() {
        // Reuse an existing main window when one is open (a replay from About): asking
        // SwiftUI to open the WindowGroup scene again would create a second main window.
        let existing = NSApp.windows.first {
            !($0 is NSPanel) && $0.canBecomeMain && $0.identifier?.rawValue != HablaWindow.welcome
        }
        if let existing {
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: HablaWindow.main)
        }
        dismissWindow(id: HablaWindow.welcome)
    }
}

/// First-run welcome: an animated, interactive setup shown once (gated by
/// `settings.hasCompletedOnboarding`, replayable from About). Flat throughout. The
/// centerpiece is a LIVE demo - a working replica of the dictation panel that plays the whole
/// pipeline so a new user sees it run before ever pressing the key themselves.
struct WelcomeView: View {
    @Environment(AppState.self) private var state
    @Binding var isPresented: Bool

    enum Step: Int, CaseIterable, Identifiable {
        case welcome, permissions, controls, demo, quickEdit, appearance, privacy, ready
        var id: Int { rawValue }
        /// Right-hand tag on the primary strip button.
        var tag: String {
            switch self {
            case .welcome: return String(localized: "Welcome")
            case .permissions: return String(localized: "Permissions")
            case .controls: return String(localized: "Controls")
            case .demo: return String(localized: "Demo")
            case .quickEdit: return String(localized: "Quick Edit")
            case .appearance: return String(localized: "Appearance")
            case .privacy: return String(localized: "Privacy")
            case .ready: return String(localized: "Ready")
            }
        }
        /// Caption word in the STEP line.
        var captionName: String { tag }
    }

    @State private var step: Step = .welcome
    /// Debug-only: jump to a step by name (yap.debug.welcome <step>) for screenshots.
    private let debugStep = NotificationCenter.default.publisher(for: .init("yapDebugWelcomeStep"))
    @State private var forward = true

    // Choices made during setup.
    @State private var pushToTalk = false
    @State private var useCustomDictation = false
    @State private var customDictation: KeyCombo?
    @State private var escCancel = true

    var body: some View {
        bodyContent
            .onReceive(debugStep) { note in
                if let raw = note.object as? String,
                   let target = Step.allCases.first(where: { String(describing: $0) == raw }) { step = target }
            }
    }

    private var bodyContent: some View {
        // Content centers when it fits and scrolls when it does not. The bottom
        // chrome sits below the scroll view, not over it. Content never draws
        // under the Continue button. It clips at the scroll edge instead.
        GeometryReader { geo in
            let compact = geo.size.height < 560        // welcome hero shrink
            let shortWindow = geo.size.height < 700 // tall steps compact; default window is 640
            VStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: true) {
                    stepContent(compact: compact, shortWindow: shortWindow)
                        .frame(maxWidth: 720)
                        // 200 = bottom chrome 130 + content pads 70.
                        .frame(maxWidth: .infinity, minHeight: max(0, geo.size.height - 200), alignment: .center)
                        // Opacity crossfade only. A slide triggers _layoutSubtreeWithOldSize relayout.
                        .transition(.opacity).id(step)
                        .padding(.horizontal, 44).padding(.top, shortWindow ? 34 : 46).padding(.bottom, 24)
                }
                VStack(spacing: 12) { permissionsWarningRow; primaryButton; pageDots; footerBar }
            }
        }
        .overlay(alignment: .topTrailing) {
            // Step counter in the title bar, in the dot font.
            Text(String(format: "%02d / %02d", step.rawValue + 1, Step.allCases.count))
                .font(NothingFont.dot(14))
                .foregroundStyle(NothingColor.soft)
                .padding(.top, 8)
                .padding(.trailing, 16)
        }
        .overlay(alignment: .top) {
            // Progress hairline under the title bar: a soft track, accent fill.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(NothingColor.lineSoft).frame(height: 2)
                    Rectangle().fill(NothingColor.accent)
                        .frame(width: proxy.size.width * CGFloat(step.rawValue + 1) / CGFloat(Step.allCases.count), height: 2)
                }
                .frame(height: 2)
                .padding(.top, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppWindowBackground())
        .onAppear {
            state.permissions.refresh()
            restoreOnboardingProgress()
        }
        // Persist progress on every change, so a quit mid-setup resumes
        // on the same step. Writes stay suspended in marketing mode.
        .onChange(of: step) { _, newStep in state.settings.onboardingStepRawValue = newStep.rawValue }
        .onChange(of: pushToTalk) { _, newValue in state.settings.onboardingPushToTalk = newValue }
        .onChange(of: useCustomDictation) { _, newValue in state.settings.onboardingUseCustomDictation = newValue }
        .onChange(of: customDictation) { _, newValue in state.settings.onboardingCustomDictation = newValue }
        .onChange(of: escCancel) { _, newValue in state.settings.onboardingEscCancel = newValue }
    }

    /// Resume a saved setup: same step, same choices. A fresh install and
    /// a finished setup both hold the defaults, so replay starts at step 01.
    private func restoreOnboardingProgress() {
        let saved = state.settings
        step = Self.restoredStep(rawValue: saved.onboardingStepRawValue)
        pushToTalk = saved.onboardingPushToTalk
        useCustomDictation = saved.onboardingUseCustomDictation
        customDictation = saved.onboardingCustomDictation
        escCancel = saved.onboardingEscCancel
    }

    /// Bottom bar: Back at the left, the first-run mark centered, Skip at the right.
    private var footerBar: some View {
        VStack(spacing: 0) {
            FlatHairline()
            HStack(spacing: 0) {
                Group {
                    if step != .welcome {
                        Button { goBack() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.left").font(.system(size: 9, weight: .semibold))
                                Text(String(localized: "Back").uppercased())
                            }
                            .font(NothingFont.mono(11, weight: .medium)).tracking(1.2)
                            .foregroundStyle(NothingColor.ink)
                        }
                        .buttonStyle(.plain)
                        .clickableHover()
                        .help(String(localized: "Back"))
                    }
                }
                .frame(width: 160, alignment: .leading)
                Spacer()
                Text("HABLA · FIRST RUN")
                    .font(NothingFont.mono(10, weight: .medium)).tracking(1.6)
                    .foregroundStyle(NothingColor.soft)
                Spacer()
                Group {
                    if step != .ready {
                        Button { finish() } label: {
                            Text(String(localized: "Skip setup").uppercased())
                                .font(NothingFont.mono(11, weight: .medium)).tracking(1.2)
                                .foregroundStyle(NothingColor.ink)
                        }
                        .buttonStyle(.plain)
                        .clickableHover()
                        .help(String(localized: "Skip setup"))
                    }
                }
                .frame(width: 160, alignment: .trailing)
            }
            .padding(.horizontal, 28)
            .frame(height: 44)
            .background(NothingColor.panelAlt)
        }
    }

    // MARK: Bottom chrome

    /// The primary action: a wide flat strip like the dictate strip.
    /// Hollow square, dot-font label, then the step tag past a divider.
    private var primaryButton: some View {
        Button { advance() } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .strokeBorder(NothingColor.accentText, lineWidth: 1.5)
                    .frame(width: 9, height: 9)
                Text(continueTitle.uppercased())
                    .font(NothingFont.dot(17))
                    .tracking(2)
                    .foregroundStyle(NothingColor.accentText)
                Spacer(minLength: 8)
                Text(step.tag.uppercased())
                    .font(NothingFont.mono(10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(NothingColor.soft)
                    .padding(.leading, 12)
                    .overlay(Rectangle().fill(NothingColor.line).frame(width: 1).padding(.vertical, 2), alignment: .leading)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .frame(width: 460)
            .background(RoundedRectangle(cornerRadius: NothingRadius.strip, style: .continuous).fill(NothingColor.accentSoft))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.strip, style: .continuous)
                .strokeBorder(NothingColor.accentText.opacity(0.85), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.strip, style: .continuous))
        }
        .buttonStyle(.plain)
        .clickableHover()
        .keyboardShortcut(.defaultAction)
    }

    /// Warning above the button on the permissions step. It sits in the
    /// chrome, outside the scroll view, so it stays visible at any window
    /// height: the user reads it before the button can advance setup.
    @ViewBuilder private var permissionsWarningRow: some View {
        if step == .permissions,
           let warning = Self.permissionsWarningText(microphoneGranted: state.permissions.microphoneGranted,
                                                     accessibilityGranted: state.permissions.accessibilityGranted) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NothingColor.alert)
                    .padding(.top, 1)
                Text(warning)
                    .font(NothingFont.ui(12.5))
                    .foregroundStyle(NothingColor.soft)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 460)
            .accessibilityLabel(warning)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases) { page in
                Capsule()
                    .fill(page == step ? AnyShapeStyle(NothingColor.accent) : AnyShapeStyle(NothingColor.soft.opacity(0.35)))
                    .frame(width: page == step ? 22 : 7, height: 7)
                    .animation(.spring(duration: 0.35), value: step)
            }
        }
        .accessibilityHidden(true)
    }

    private var continueTitle: String {
        switch step {
        case .welcome: return String(localized: "Get Started")
        case .permissions:
            return Self.permissionsButtonTitle(microphoneGranted: state.permissions.microphoneGranted,
                                               accessibilityGranted: state.permissions.accessibilityGranted)
        case .ready:
            // Dictation cannot start without the microphone. Say so on
            // the button the user presses to finish.
            return state.permissions.microphoneGranted
                ? String(localized: "Start Dictating")
                : String(localized: "Continue anyway")
        default: return String(localized: "Continue")
        }
    }

    // MARK: Steps

    @ViewBuilder private func stepContent(compact: Bool, shortWindow: Bool) -> some View {
        switch step {
        case .welcome: welcomeStep(compact: compact)
        case .permissions: permissionsStep(compact: shortWindow)
        case .demo: demoStep
        case .quickEdit: quickEditStep
        case .appearance: appearanceStep(compact: shortWindow)
        case .controls: controlsStep(compact: shortWindow)
        case .privacy: privacyStep
        case .ready: readyStep(compact: shortWindow)
        }
    }

    // Page 1 - just the alive mark (no disc), the name, and the pitch.
    private func welcomeStep(compact: Bool) -> some View {
        VStack(spacing: compact ? 14 : 22) {
            AnimatedMark(size: compact ? 88 : 132, tint: NothingColor.ink)
            VStack(spacing: 14) {
                Text("Welcome to Habla")
                    .font(NothingFont.display(compact ? 40 : 52))
                    .foregroundStyle(NothingColor.ink)
                    .multilineTextAlignment(.center)
                Text("A free, open-source dictation tool for your Mac. Talk anywhere. "
                     + "Your words appear right where your cursor is, in whatever app you\u{2019}re using. "
                     + "Everything runs fully on device.")
                    .font(NothingFont.ui(15))
                    .foregroundStyle(NothingColor.soft)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560)
            }
            HStack(spacing: 8) {
                ForEach(["Free · Open Source", "Talk Anywhere", "Fully on Device"], id: \.self) { chip in
                    Text(chip.uppercased())
                        .font(NothingFont.mono(10, weight: .medium)).tracking(1)
                        .foregroundStyle(NothingColor.soft)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .overlay(Capsule().stroke(NothingColor.line, lineWidth: 1))
                }
            }
            .accessibilityHidden(true)
        }
    }

    // Page 2 - permissions. Compact at short windows: one-line title, tighter
    // stack. The denied strip must stay legible at rest, above the chrome.
    private func permissionsStep(compact: Bool) -> some View {
        stepScaffold(step: .permissions,
                     title: serifTitle(compact ? "Two permissions, then you\u{2019}re " : "Two permissions,\nthen you\u{2019}re ",
                                       italic: "set.", size: compact ? 30 : 34),
                     subtitle: String(localized: "Habla needs to hear you, and it needs permission to put text where your cursor is. Nothing else.")) {
            VStack(spacing: compact ? 10 : 12) {
                permissionCard(.microphone, granted: state.permissions.microphoneGranted) {
                    // Already denied: the prompt never shows again, so this
                    // explicit tap opens the pane. A fresh denial stays in
                    // setup; the strip below names the fix in place.
                    if Self.microphoneGrantOpensSettings(microphoneDenied: state.permissions.microphoneDenied) {
                        state.permissions.openMicrophoneSettings()
                    } else {
                        Task { _ = await state.permissions.requestMicrophone() }
                    }
                }
                permissionCard(.accessibility, granted: state.permissions.accessibilityGranted) {
                    state.permissions.promptAccessibility()
                }
                // Re-read the live grant state and re-arm the key readers, so flipping a switch in
                // System Settings updates here (and starts working) without relaunching the app.
                HStack {
                    Button {
                        // Live probe, not the cached status: an external TCC
                        // reset must show here, not only after a relaunch.
                        Task {
                            await state.permissions.refreshWithLiveProbe()
                            AppDelegate.shared?.reloadRightCommandTrigger()
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                            Text(String(localized: "Recheck permissions"))
                        }
                        .font(NothingFont.ui(13, weight: .medium))
                        .foregroundStyle(NothingColor.ink)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .hoverWell(radius: NothingRadius.button)
                        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .clickableHover()
                    .help(String(localized: "Recheck permissions"))
                    Spacer()
                }
                .padding(.top, 2)
                microphoneRecheckNoteRow
                // A hard denial closed the prompt path. Name the fix in
                // place, with the pane one click away.
                if state.permissions.microphoneDenied {
                    HStack(spacing: 8) {
                        Text(PermissionsManager.microphoneDeniedMessage)
                            .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.soft)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(String(localized: "Open System Settings")) {
                            state.permissions.openMicrophoneSettings()
                        }
                        .buttonStyle(FlatSmallButtonStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Relaunch honesty under Recheck. A mic grant made in System Settings
    /// registers only on the next launch, so after a denial Recheck alone
    /// can keep reporting the old state. Say what to do instead.
    @ViewBuilder private var microphoneRecheckNoteRow: some View {
        if let note = Self.microphoneRecheckNote(microphoneGranted: state.permissions.microphoneGranted,
                                                 microphoneDenied: state.permissions.microphoneDenied) {
            Text(note)
                .font(NothingFont.ui(12.5))
                .foregroundStyle(NothingColor.soft)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // Page 3 - the live demo, in one cohesive glass card.
    private var demoStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepCaption(.demo)
            VStack(alignment: .leading, spacing: 10) {
                serifTitle("Watch it ", italic: "work.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("This is the real pipeline, live: listen, transcribe, clean up, insert. Try a mode mid-demo, the result changes.")
                    .font(NothingFont.ui(14.5))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
            }
            PipelineDemoView().frame(maxWidth: .infinity)
                .opacity(state.settings.aiCleanupEnabled ? 1 : 0.4)
            analysisChoiceRow.frame(maxWidth: .infinity)
            autoModeRow.frame(maxWidth: .infinity)
                .opacity(state.settings.aiCleanupEnabled ? 1 : 0.4)
                .disabled(!state.settings.aiCleanupEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The master choice, presented right as modes are introduced: keep the analysis stage on
    /// (modes, formatting, cleanup) or turn it off for the fastest raw transcription. Default ON.
    /// Turning it off here dims the mode demo and Auto row below, so the effect is visible.
    private var analysisChoiceRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Post-transcription analysis").font(NothingFont.ui(13, weight: .medium)).foregroundStyle(NothingColor.ink)
                Text("Runs the mode system after each dictation - formatting, cleanup, and Auto. Leave it on to use modes; turn it off any time for the fastest raw transcription.")
                    .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("Post-transcription analysis", isOn: Binding(get: { state.settings.aiCleanupEnabled },
                                     set: { state.settings.aiCleanupEnabled = $0 }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(13)
        .flatCardSurface()
    }

    /// Auto mode opt-in, right where modes are introduced: let the app pick the recipe itself.
    /// When it's on and no name is set yet, ask for the name HERE - Auto mode signs emails, and
    /// without a name the model has nothing truthful to sign with.
    private var autoModeRow: some View {
        VStack(spacing: 10) {
            autoModeToggleLine
            if state.settings.autoContextMode,
               state.settings.userName.trimmingCharacters(in: .whitespaces).isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Sign emails as:").font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                    NameCaptureField()   // draft-commit field: typing can't dismiss its own row
                }
            }
        }
        .padding(13)
        .flatCardSurface()
    }

    private var autoModeToggleLine: some View {
        HStack(spacing: 12) {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(NothingColor.ink)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Auto mode").font(NothingFont.ui(13, weight: .medium)).foregroundStyle(NothingColor.ink)
                Text("Let the app read each dictation and pick the right format by itself.")
                    .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("Auto mode", isOn: Binding(get: { state.settings.autoContextMode },
                                     set: { state.settings.autoContextMode = $0 }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    // Page 3 - controls. The two options sit at the top, joined into one unit with a live demo of
    // the SELECTED option letterboxed directly underneath, so picking one instantly shows how it
    // behaves. The editable rows (Esc, custom shortcut) follow below.
    private func controlsStep(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            stepCaption(.controls)
            VStack(alignment: .leading, spacing: compact ? 8 : 10) {
                serifTitle(compact ? "Pick your dictation " : "Pick your\ndictation ", italic: "key.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("One key starts and stops dictation, from any app. Pick how it behaves, you can change it later in Settings.")
                    .font(NothingFont.ui(14.5))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
            }
            dictationKeyCard(compact: compact)

            HStack(alignment: .top, spacing: 10) {
                escRow
                    .frame(maxWidth: .infinity)
                customShortcut(isOn: $useCustomDictation, combo: $customDictation, label: String(localized: "Use a custom shortcut instead of the dictation key"))
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// One unit: the real dictation-key row (the same control the Dictation page uses)
    /// with the live demo letterboxed beneath it.
    private func dictationKeyCard(compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 12) {
            AdaptiveRow {
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill").font(.caption).foregroundStyle(NothingColor.soft).frame(width: 16)
                    Text("Dictation key").font(NothingFont.ui(13, weight: .medium)).foregroundStyle(NothingColor.ink)
                    Picker("Dictation key", selection: Binding(
                        get: { pushToTalk ? ModifierTrigger.pushToTalk : .toggle },
                        set: { pushToTalk = $0 == .pushToTalk; useCustomDictation = false })) {
                        ForEach(ModifierTrigger.allCases.filter { $0 != .off }) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .disabled(useCustomDictation)
                }
            } trailing: {
                ModifierKeyRecorderField(key: Binding(
                    get: { state.settings.primaryTriggerKey },
                    set: { state.settings.primaryTriggerKey = $0 }), onTurnOff: {})
                    .frame(width: 156, height: 24)
                    .disabled(useCustomDictation)
            }
            Text(useCustomDictation
                 ? "Your custom shortcut below starts and stops each dictation."
                 : pushToTalk
                 ? "Hold \(state.settings.primaryTriggerKey.label) while you speak; release to stop."
                 : "Tap \(state.settings.primaryTriggerKey.label) to start, tap again to stop.")
                .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.soft)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The demo scales to this box. The clip guards the box edge.
            // Compact is shorter so the Esc row below stays reachable at rest.
            ControlsPopupDemo(pushToTalk: pushToTalk, height: compact ? 150 : 298)
                .frame(maxWidth: .infinity).frame(height: compact ? 150 : 298).clipped()
                .background(NothingColor.cardAlt,
                            in: RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous)
                    .stroke(NothingColor.line, lineWidth: 1))
        }
        .padding(compact ? 10 : 12)
        .flatCardSurface()
        .frame(maxWidth: .infinity)
    }

    /// The Esc control, with a real "esc" keycap (the SF "escape" glyph reads as a random symbol).
    private var escRow: some View {
        HStack(spacing: 12) {
            FlatKeycap(text: "esc")
            VStack(alignment: .leading, spacing: 1) {
                Text("Esc cancels dictation").font(NothingFont.ui(13, weight: .medium)).foregroundStyle(NothingColor.ink)
                Text(state.settings.recordCancelledDictations
                     ? "Stops it and saves it to History as cancelled. Nothing is inserted."
                     : "Stops and discards it. Nothing is inserted or saved.")
                    .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("Esc cancels dictation", isOn: $escCancel).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(13)
        .flatCardSurface()
    }

    // Privacy / architecture: everything runs and stays on this Mac.
    private var quickEditStep: some View {
        stepScaffold(step: .quickEdit,
                     title: serifTitle(String(localized: "The Quick Edit key")),
                     subtitle: String(localized: "Fix text after it lands, by talking instead of typing.")) {
            QuickEditTutorial()
                .frame(maxWidth: .infinity)
        }
    }

    private func appearanceStep(compact: Bool) -> some View {
        stepScaffold(step: .appearance,
                     title: serifTitle(String(localized: "Pop-up layout"), size: compact ? 30 : 34),
                     subtitle: String(localized: "The dictation pop-up and the Quick Edit card, live. Pick layout and position. The theme is fixed: black pop-ups, grey wave.")) {
            AppearanceQuickPicker(compact: compact)
                .frame(maxWidth: .infinity)
        }
    }

    private var privacyStep: some View {
        stepScaffold(step: .privacy,
                     title: serifTitle("Everything stays\non your ", italic: "Mac."),
                     subtitle: String(localized: "Not a promise in small print. It\u{2019}s how the app is built.")) {
            VStack(spacing: 0) {
                privacyRow(String(localized: "On-device AI"),
                           String(localized: "Transcription and cleanup run locally."),
                           String(localized: " Your voice never leaves this Mac to be turned into text."))
                FlatHairline()
                privacyRow(String(localized: "Your data"),
                           String(localized: "Transcripts, history and audio live only on this Mac,"),
                           String(localized: " and you can delete any of it, any time."))
                FlatHairline()
                privacyRow(String(localized: "Offline"),
                           String(localized: "Works offline."),
                           String(localized: " Planes, trains, bad wifi, dictation keeps working."))
                FlatHairline()
                privacyRow(String(localized: "Nothing else"),
                           String(localized: "No account. No cloud. No tracking."),
                           String(localized: " There is nothing to sign up for and nothing phoning home."))
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func privacyRow(_ label: String, _ lead: String, _ rest: String) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Text(label.uppercased())
                .font(NothingFont.mono(11, weight: .medium)).tracking(1)
                .foregroundStyle(NothingColor.accentText)
                .frame(width: 130, alignment: .leading)
                .padding(.top, 2)
            (Text(lead).font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                + Text(rest).font(NothingFont.ui(14)).foregroundStyle(NothingColor.soft))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
    }

    /// The final heading. It claims success only when both grants hold.
    static func readyHeading(microphoneGranted: Bool, accessibilityGranted: Bool) -> String {
        (microphoneGranted && accessibilityGranted)
            ? String(localized: "You're all set")
            : String(localized: "Almost there")
    }

    /// Missing grants, as stable keys the view branches on.
    static func missingGrants(microphoneGranted: Bool, accessibilityGranted: Bool) -> [String] {
        var missing: [String] = []
        if !microphoneGranted { missing.append("microphone") }
        if !accessibilityGranted { missing.append("accessibility") }
        return missing
    }

    /// Missing grants for the final page.
    static func readyMissing(microphoneGranted: Bool, accessibilityGranted: Bool) -> [String] {
        missingGrants(microphoneGranted: microphoneGranted, accessibilityGranted: accessibilityGranted)
    }

    /// Title of the permissions-step primary button. A missing grant keeps
    /// the step passable (a grant made in System Settings can need a
    /// relaunch to register), but the button must say so before it moves.
    static func permissionsButtonTitle(microphoneGranted: Bool, accessibilityGranted: Bool) -> String {
        (microphoneGranted && accessibilityGranted)
            ? String(localized: "Continue")
            : String(localized: "Continue anyway")
    }

    /// Consequence line above the permissions-step button. Nil when both
    /// grants hold, so a complete setup shows no warning.
    static func permissionsWarningText(microphoneGranted: Bool, accessibilityGranted: Bool) -> String? {
        switch (microphoneGranted, accessibilityGranted) {
        case (true, true): return nil
        case (false, true): return String(localized: "Microphone is off. Habla needs it to hear you.")
        case (true, false): return String(localized: "Accessibility is off. Habla needs it to paste text.")
        case (false, false): return String(localized: "Microphone and Accessibility are off. Habla needs both to work.")
        }
    }

    /// Honest recheck copy after a mic denial. macOS applies a grant made
    /// in System Settings only on the next launch of this process, so a
    /// plain re-read keeps reporting the old denial. Name the relaunch.
    static func microphoneRecheckNote(microphoneGranted: Bool, microphoneDenied: Bool) -> String? {
        guard !microphoneGranted, microphoneDenied else { return nil }
        return String(localized: "Turned Microphone on in System Settings? Quit Habla and reopen it, then press Recheck permissions.")
    }

    /// True only when the prompt path is already closed. An explicit tap
    /// on the mic card then opens the pane. A fresh prompt denial never
    /// opens it; setup stays in front with its guidance strip.
    static func microphoneGrantOpensSettings(microphoneDenied: Bool) -> Bool {
        microphoneDenied
    }

    /// Saved step for a relaunch mid-setup. An unknown value (a future
    /// build saved it) restarts setup from the welcome page.
    static func restoredStep(rawValue: Int) -> Step {
        Step(rawValue: rawValue) ?? .welcome
    }

    // Final page: the honest verdict, the one gesture to remember, and a clearly-labeled name prompt.
    // Compact at short windows: smaller mark and heading, tighter stack, and
    // both warnings side by side. Bullets and the name field stay legible at
    // rest, above the chrome.
    private func readyStep(compact: Bool) -> some View {
        let missing = Self.readyMissing(microphoneGranted: state.permissions.microphoneGranted,
                                        accessibilityGranted: state.permissions.accessibilityGranted)
        return VStack(spacing: compact ? 6 : 22) {
            AnimatedMark(size: compact ? 20 : 56, tint: NothingColor.ink)
            VStack(spacing: compact ? 8 : 12) {
                Text(Self.readyHeading(microphoneGranted: state.permissions.microphoneGranted,
                                       accessibilityGranted: state.permissions.accessibilityGranted))
                    .font(NothingFont.display(compact ? 38 : 52))
                    .foregroundStyle(NothingColor.ink)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Text(readyVerb)
                        .font(NothingFont.ui(16)).foregroundStyle(NothingColor.soft)
                    FlatKeycap(text: readyKeyName)
                    Text(readySuffix)
                        .font(NothingFont.ui(16)).foregroundStyle(NothingColor.soft)
                }
                .multilineTextAlignment(.center)
            }
            // A missing grant must not hide behind the success heading.
            // Name each gap and put its fix one click away. Two gaps at a
            // short window sit side by side, or the bullets fall below fold.
            if !missing.isEmpty {
                if compact, missing.count > 1 {
                    HStack(alignment: .top, spacing: 10) {
                        microphoneReadyWarning(compact: compact)
                        accessibilityReadyWarning(compact: compact)
                    }
                    .frame(maxWidth: 720)
                } else {
                    VStack(alignment: .leading, spacing: compact ? 8 : 10) {
                        if missing.contains("microphone") {
                            microphoneReadyWarning(compact: compact)
                        }
                        if missing.contains("accessibility") {
                            accessibilityReadyWarning(compact: compact)
                        }
                    }
                    .frame(maxWidth: 440)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                readyBullet(lead: String(localized: "Everything here can be changed later in Settings"),
                            rest: String(localized: ": key, modes, layout, all of it."), compact: compact)
                FlatHairline()
                readyBullet(lead: String(localized: "Don\u{2019}t let the panels overwhelm you"),
                            rest: String(localized: ", dictate from day one, and learn the rest as you go."), compact: compact)
            }
            .frame(maxWidth: compact ? 720 : 440)
            HStack(spacing: 14) {
                Text("What should we call you?")
                    .font(NothingFont.ui(14, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                nameField(compact: compact)
                    .frame(width: 300)
            }
            .accessibilityLabel("What should we call you? Optional: signs your emails")
        }
        // Grants flip in System Settings without a push. Re-read on entry
        // so the verdict matches the panes the user just left.
        .onAppear { state.permissions.refresh() }
    }

    private func microphoneReadyWarning(compact: Bool) -> some View {
        readyWarning(title: String(localized: "Microphone is off"),
                     detail: String(localized: "Dictation needs the microphone. Turn it on to start talking."),
                     action: String(localized: "Open System Settings"), compact: compact) {
            state.permissions.openMicrophoneSettings()
        }
    }

    private func accessibilityReadyWarning(compact: Bool) -> some View {
        readyWarning(title: String(localized: "Accessibility is off"),
                     detail: String(localized: "Habla copies text to the clipboard instead of pasting it. Turn Accessibility on to paste automatically."),
                     action: String(localized: "Open System Settings"), compact: compact) {
            state.permissions.promptAccessibility()
        }
    }

    private func readyWarning(title: String, detail: String, action: String, compact: Bool,
                              perform: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NothingColor.alert)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                Text(title)
                    .font(NothingFont.ui(14, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                Text(detail)
                    .font(NothingFont.ui(13))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action) { perform() }
                    .buttonStyle(FlatSmallButtonStyle())
                    .padding(.top, compact ? 0 : 2)
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 9 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatCardSurface()
    }

    private func readyBullet(lead: String, rest: String, compact: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\u{2192}")
                .font(NothingFont.ui(14)).foregroundStyle(NothingColor.soft)
                .accessibilityHidden(true)
            (Text(lead).font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                + Text(rest).font(NothingFont.ui(14)).foregroundStyle(NothingColor.soft))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, compact ? 6 : 12)
    }

    // MARK: Building blocks

    /// Serif display title with an optional italic tail, as in the mock headlines.
    private func serifTitle(_ plain: String, italic: String? = nil, size: CGFloat = 34) -> Text {
        let text = Text(plain).font(NothingFont.display(size)).foregroundStyle(NothingColor.ink)
        guard let italic else { return text }
        return text + Text(italic).font(NothingFont.display(size, italic: true)).foregroundStyle(NothingColor.ink)
    }

    /// The STEP caption line, with the small mark at the right edge.
    private func stepCaption(_ step: Step) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("STEP \(String(format: "%02d", step.rawValue + 1)) · \(step.captionName.uppercased())")
                .font(NothingFont.mono(11, weight: .medium)).tracking(1.6)
                .foregroundStyle(NothingColor.soft)
            Spacer()
            AnimatedMark(size: 18, tint: NothingColor.soft)
                .accessibilityHidden(true)
        }
    }

    /// Left-aligned step layout: STEP caption, serif title, soft subtitle, then content.
    private func stepScaffold<C: View>(step: Step, title: Text, subtitle: String,
                                       @ViewBuilder body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            stepCaption(step)
            VStack(alignment: .leading, spacing: 10) {
                title
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(NothingFont.ui(14.5))
                    .foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
            }
            body().padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One permission: what it is, why Habla needs it, required or recommended.
    private enum Permission {
        case microphone, accessibility

        var icon: String {
            switch self {
            case .microphone: return "mic.fill"
            case .accessibility: return "accessibility"
            }
        }
        var title: String {
            switch self {
            case .microphone: return String(localized: "Microphone")
            case .accessibility: return String(localized: "Accessibility")
            }
        }
        var required: Bool { true }
        var detail: String {
            switch self {
            case .microphone:
                return String(localized: "So Habla can hear you. No microphone, no dictation.")
                        + " " + String(localized: "The audio is processed on this Mac and never uploaded.")
            case .accessibility:
                return String(localized: "Required to paste into other apps and for the global shortcuts.")
                        + " " + String(localized: "Without it, Habla can\u{2019}t insert text. Your words are copied to the clipboard instead, and you paste them yourself.")
            }
        }
    }

    private func permissionCard(_ permission: Permission, granted: Bool,
                                grant: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: permission.icon)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(NothingColor.soft)
                    .frame(width: 40, height: 40)
                    .innerWell(radius: 9)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(permission.title)
                            .font(NothingFont.ui(14.5, weight: .semibold))
                            .foregroundStyle(NothingColor.ink)
                        Text((permission.required ? "Required" : "Recommended").uppercased())
                            .font(NothingFont.mono(9.5, weight: .medium)).tracking(0.8)
                            .foregroundStyle(permission.required ? NothingColor.accentText : NothingColor.soft)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .overlay(Capsule().stroke(permission.required ? NothingColor.accentText : NothingColor.line, lineWidth: 1))
                    }
                    Text(permission.detail)
                        .font(NothingFont.ui(13))
                        .foregroundStyle(NothingColor.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                permissionState(granted: granted, grant: grant)
            }
        }
        .padding(11)
        .flatCardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(permission.title): \(granted ? String(localized: "Granted") : String(localized: "Not granted"))")
    }

    @ViewBuilder
    private func permissionState(granted: Bool, grant: @escaping () -> Void) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            if granted {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle").font(.system(size: 13, weight: .semibold))
                    Text(String(localized: "Granted").uppercased())
                }
                .font(NothingFont.mono(10.5, weight: .medium)).tracking(1)
                .foregroundStyle(NothingColor.accentText)
            } else {
                Text(String(localized: "Not granted").uppercased())
                    .font(NothingFont.mono(10.5, weight: .medium)).tracking(1)
                    .foregroundStyle(NothingColor.soft)
                Button { grant() } label: {
                    Text(String(localized: "Grant access\u{2026}"))
                        .font(NothingFont.ui(13, weight: .medium))
                        .foregroundStyle(NothingColor.ink)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .hoverWell(radius: NothingRadius.button)
                        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous))
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help(String(localized: "Grant access"))
            }
        }
    }

    /// A selectable glass option card (radio-style) for the start-dictation behavior. Stretches to
    /// the tallest sibling (maxHeight: .infinity) so the two options are always equal height even
    /// when their detail text wraps to different line counts.
    /// Optional name captured up front so AI modes (like Email) can sign off with it instead of a
    /// "[Your Name]" placeholder.
    private func nameField(compact: Bool) -> some View {
        // A visibly recessed text box so it clearly reads as "type here", not a label.
        TextField(String(localized: "Optional: signs your emails"), text: Binding(
            get: { state.settings.userName },
            set: { state.settings.userName = $0 }))
            .textFieldStyle(.plain)
            .font(NothingFont.ui(14))
            .foregroundStyle(NothingColor.ink)
            .padding(.horizontal, 12)
            .frame(height: compact ? 32 : 38)
            .innerWell(radius: NothingRadius.button)
            .accessibilityLabel(String(localized: "Your name, optional"))
    }

    private func customShortcut(isOn: Binding<Bool>, combo: Binding<KeyCombo?>, label: String) -> some View {
        VStack(spacing: 10) {
            Toggle(label, isOn: isOn).toggleStyle(.switch).controlSize(.small)
                .font(NothingFont.ui(13, weight: .medium)).foregroundStyle(NothingColor.ink)
            if isOn.wrappedValue {
                VStack(spacing: 6) {
                    HStack {
                        Text("Press your keys now:").font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft)
                        Spacer()
                        HotkeyRecorderField(combo: combo, allowsEmpty: true, autoStart: true)
                            .frame(width: 156, height: 24)
                    }
                    Text(captionFor(combo.wrappedValue))
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(13)
        .flatCardSurface()
        .animation(.easeInOut(duration: 0.2), value: isOn.wrappedValue)
    }

    /// Live caption for the shortcut recorder: what state it is in, and an honest warning when
    /// a modifier-less key is chosen (it will trigger dictation every time it is pressed, anywhere).
    private func captionFor(_ combo: KeyCombo?) -> String {
        guard let combo else {
            return String(localized: "The box is listening. Press any key or combo, like \u{2325}\u{2318}D or F13. If nothing registers, click the box once and try again.")
        }
        if combo.modifiers == 0 {
            return String(localized: "Saved. Heads up: a bare key starts dictation every time you press it, in every app. A combo with \u{2318} or \u{2325} avoids surprises.")
        }
        return String(localized: "Saved. Click the box to change it.")
    }

    // MARK: Flow

    private func advance() {
        // Leaving permissions: re-read the grants first, so the verdict
        // on the final page matches what the user just decided here.
        if step == .permissions { state.permissions.refresh() }
        guard let next = Step(rawValue: step.rawValue + 1) else { finish(); return }
        forward = true
        withAnimation(.easeInOut(duration: 0.3)) { step = next }
        if next == .permissions || next == .ready { state.permissions.refresh() }
    }

    private func goBack() {
        guard let prev = Step(rawValue: step.rawValue - 1) else { return }
        forward = false
        withAnimation(.easeInOut(duration: 0.3)) { step = prev }
    }

    /// The gesture the last page tells the user to remember. It names the shortcut they set.
    private var readyVerb: String {
        if useCustomDictation, customDictation != nil { return String(localized: "Press") }
        return pushToTalk ? String(localized: "Hold") : String(localized: "Tap")
    }

    private var readyKeyName: String {
        if useCustomDictation, let combo = customDictation { return combo.displayString }
        return state.settings.primaryTriggerKey.label
    }

    private var readySuffix: String {
        pushToTalk && !useCustomDictation
            ? String(localized: "anywhere while you talk. That\u{2019}s the whole app.")
            : String(localized: "anywhere and talk. That\u{2019}s the whole app.")
    }

    private func finish() {
        let settings = state.settings
        if useCustomDictation, let combo = customDictation {
            settings.hotkey = combo
            settings.rightCommandTrigger = .off
        } else {
            settings.rightCommandTrigger = pushToTalk ? .pushToTalk : .toggle
        }
        settings.cancelOnDoubleEscape = escCancel
        settings.rightCommandSpaceSwitcher = false
        settings.switcherHotkey = nil
        // Fresh installs just saw everything, including Quick Edit - never show them the
        // What's New sheet for this version. Stamp first: the completion write below
        // carries the stamp into the marker, so a finish whose blob write is lost
        // still heals with the stamp spent (QA20 L1).
        settings.lastSeenWhatsNewVersion = Changelog.whatsNewKey
        settings.hasCompletedOnboarding = true
        // Setup is done. Clear the saved place so a replay starts at step 01.
        settings.onboardingStepRawValue = 0
        settings.onboardingPushToTalk = false
        settings.onboardingUseCustomDictation = false
        settings.onboardingCustomDictation = nil
        settings.onboardingEscCancel = true
        // Setup is done. Put the values on disk now, so a quit right
        // after finish cannot replay setup on the next launch
        // (QA15 L1/L2).
        settings.flushToDisk()

        AppDelegate.shared?.reloadHotkey()
        AppDelegate.shared?.reloadRightCommandTrigger()
        AppDelegate.shared?.reloadSwitcherHotkey()
        // Setup is the calm moment to spend the system-audio (muffle) prompt:
        // prime the tap chain now, never under the first recording panel.
        SystemMuffle.shared.primeIfNeeded()
        withAnimation(.easeInOut(duration: 0.45)) { isPresented = false }
    }
}

// MARK: - Controls page animation (press the key -> the panel pops up)

/// The core gesture, end to end, using the REAL panel components. It plays back the SELECTED
/// trigger style: in Tap-to-toggle it taps once to start and once to stop; in Hold-to-talk the key
/// presses and STAYS held for the whole listening phase, then releases to stop. Loops. Key on top,
/// arrow down, panel underneath.
private struct ControlsPopupDemo: View {
    @Environment(AppState.self) private var state
    let pushToTalk: Bool
    /// Total height the caller grants. Keycap + arrow + 240 pt preview = 298 pt at scale 1.
    var height: CGFloat = 298
    @State private var phase: DictationPopupPreview.DemoPhase = .idle
    @State private var keyPressed = false

    private static let designHeight: CGFloat = 298

    var body: some View {
        VStack(spacing: 6) {
            keycap
            Image(systemName: "arrow.down").font(.caption2).foregroundStyle(NothingColor.soft).opacity(0.7)
            // THE panel, not a stand-in: the genuine recording pop-up in the user's layout and
            // colors, walked through listening and transcribing by the key above.
            // Preview box 240 pt, not the real window's 320 pt. The card needs about 190 pt plus margin.
            DictationPopupPreview(settings: state.settings, demoPhase: phase, boxHeight: 240)
        }
        .frame(maxWidth: 420)
        // Scale to the granted height, fix layout to it, clip at the box edge.
        .scaleEffect(height / Self.designHeight)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .clipped()
        // Restart the playback whenever the chosen style changes, so the animation always matches.
        .task(id: pushToTalk) { await runLoop() }
        .accessibilityHidden(true)
    }

    private var keycap: some View {
        Text(state.settings.primaryTriggerKey.label)
            .font(NothingFont.ui(13, weight: .semibold))
            .foregroundStyle(NothingColor.ink)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(keyPressed ? NothingColor.chrome : NothingColor.cardAlt,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(NothingColor.line, lineWidth: 1))
            .scaleEffect(keyPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.12), value: keyPressed)
    }

    @MainActor
    private func runLoop() async {
        func nap(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        while !Task.isCancelled {
            phase = .idle
            keyPressed = false
            await nap(0.7)
            if pushToTalk {
                keyPressed = true                                       // press and HOLD
                await nap(0.28)
                phase = .listening
                await nap(3.2)                                          // stays held while listening
                keyPressed = false                                      // release -> stop
            } else {
                keyPressed = true; await nap(0.16); keyPressed = false  // tap 1 -> start
                phase = .listening
                await nap(3.2)
                keyPressed = true; await nap(0.16); keyPressed = false  // tap 2 -> stop
            }
            phase = .processing
            await nap(1.6)
            phase = .closing                                            // the real farewell
            await nap(0.55)
            phase = .idle
            await nap(0.5)
        }
    }
}

// MARK: - The live pipeline demo

/// A working replica of the dictation panel that plays the whole pipeline on a loop, in ONE
/// cohesive flat card: simulated speech animates the real SpectrumDotWave and types the raw
/// transcript, a number key visibly picks the post-processor, then the formatted result types out.
private struct PipelineDemoView: View {
    @Environment(AppState.self) private var state
    enum Phase { case listening, picking, processing, result }

    private struct Processor { let name: String; let output: String }

    private static let spoken = String(localized: "hey um can you send over the q3 numbers before friday thanks")
    private static let processors: [Processor] = [
        Processor(name: String(localized: "Raw"), output: String(localized: "hey um can you send over the q3 numbers before friday thanks")),
        Processor(name: String(localized: "Email"), output: String(localized: "Hi,\n\nCould you send over the Q3 numbers before Friday?\n\nThanks!")),
        Processor(name: String(localized: "Note"), output: String(localized: "- Ask for Q3 numbers\n- Deadline: Friday"))
    ]

    @State private var phase: Phase = .listening
    @State private var selected = 1
    @State private var typedTarget = ""
    @State private var outputTarget = ""
    @State private var cycle = 0
    @State private var demoData = AudioVisualData(bands: 26)
    @State private var pressedKey: Int?

    /// Demo phase on the shared wave: listening records, picking/processing load, result settles.
    private var dotPhase: DictationController.Phase { phase == .listening ? .recording : phase == .result ? .inserting : .transcribing }

    var body: some View {
        VStack(spacing: 0) {
            // Top: the mini recording panel.
            VStack(alignment: .leading, spacing: 8) {
                SpectrumDotWave(data: demoData, phase: dotPhase, tint: NothingColor.ink, spinFromClock: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: SpectrumDotWave.height)
                Group {
                    if typedTarget.isEmpty {
                        Text("Listening\u{2026}").foregroundStyle(NothingColor.soft)
                    } else {
                        TypewriterText(target: typedTarget, fontSize: 13).id("in-\(cycle)")
                    }
                }
                .font(NothingFont.ui(13))
                .frame(height: 34, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                chips
            }
            .padding(14)

            FlatHairline()

            // Middle: what's happening.
            HStack(spacing: 6) {
                switch phase {
                case .listening: Label("You talk and the raw words stream in", systemImage: "mic.fill")
                case .picking: Label("Press \(selected + 1) to choose \(Self.processors[selected].name)", systemImage: "hand.tap.fill")
                case .processing: Label("The on-device AI reformats your words\u{2026}", systemImage: "sparkles")
                case .result: Label("Inserted where your cursor was, as \(Self.processors[selected].name)", systemImage: "text.cursor")
                }
                Spacer(minLength: 0)
            }
            .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .animation(.easeInOut(duration: 0.25), value: phase)

            FlatHairline()

            // Bottom: the formatted result.
            Group {
                if outputTarget.isEmpty {
                    Text("Your formatted text lands here.").font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft)
                } else {
                    TypewriterText(target: outputTarget, fontSize: 13).id("out-\(cycle)")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
            .padding(14)
        }
        .flatCardSurface()
        .animation(.easeInOut(duration: 0.3), value: phase)
        .task(id: selected) { await runLoop() }
        .focusable()
        .focusEffectDisabled()   // keyboard focus for the number keys, without the blue ring
        .onKeyPress(characters: CharacterSet(charactersIn: "123")) { press in
            if let digit = Int(String(press.characters.first ?? " ")), digit >= 1, digit <= 3 { selected = digit - 1 }
            return .handled
        }
    }

    private var chips: some View {
        HStack(spacing: 5) {
            ForEach(Array(Self.processors.enumerated()), id: \.offset) { index, proc in
                let isCurrent = index == selected
                let isPressed = pressedKey == index
                Button { selected = index } label: {
                    HStack(spacing: 4) {
                        Text("\(index + 1)")
                            .font(NothingFont.ui(9, weight: .semibold))
                            .foregroundStyle(isCurrent ? Color.black : NothingColor.soft)
                            .frame(width: 14, height: 14)
                            .background(isCurrent ? AnyShapeStyle(Color.black.opacity(0.16)) : AnyShapeStyle(NothingColor.chrome), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        Text(proc.name).font(NothingFont.ui(11, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.black : NothingColor.soft)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(isCurrent ? AnyShapeStyle(NothingColor.accent) : AnyShapeStyle(NothingColor.cardAlt), in: Capsule())
                    .overlay(Capsule().stroke(isCurrent ? Color.clear : NothingColor.line, lineWidth: 1))
                    .scaleEffect(isPressed ? 0.86 : 1)
                    .animation(.spring(duration: 0.25), value: isPressed)
                }
                .buttonStyle(.plain)
                .clickableHover()
            }
            Spacer()
        }
    }

    // MARK: Demo script

    @MainActor
    private func runLoop() async {
        while !Task.isCancelled {
            cycle += 1
            typedTarget = ""
            outputTarget = ""
            pressedKey = nil
            phase = .listening

            let words = Self.spoken.split(separator: " ")
            var spokenSoFar = ""
            for (index, word) in words.enumerated() {
                guard !Task.isCancelled else { return }
                spokenSoFar += (spokenSoFar.isEmpty ? "" : " ") + word
                typedTarget = spokenSoFar
                await animateSpeech(frames: 4, wordSeed: index)
            }
            await settleWave(frames: 6)
            guard !Task.isCancelled else { return }

            phase = .picking
            try? await Task.sleep(nanoseconds: 500_000_000)
            pressedKey = selected
            try? await Task.sleep(nanoseconds: 350_000_000)
            pressedKey = nil
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }

            phase = .processing
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }

            phase = .result
            outputTarget = Self.processors[selected].output
            try? await Task.sleep(nanoseconds: 4_600_000_000)
        }
    }

    @MainActor
    private func animateSpeech(frames: Int, wordSeed: Int) async {
        for frame in 0..<frames {
            guard !Task.isCancelled else { return }
            let time = Double(wordSeed) * 0.9 + Double(frame) * 0.2
            let bands = (0..<26).map { band in
                let unit = Double(band) / 25.0
                let hump1 = exp(-pow((unit - (0.25 + 0.15 * sin(time))) * 4.5, 2))
                let hump2 = 0.6 * exp(-pow((unit - (0.65 + 0.12 * cos(time * 1.3))) * 5.0, 2))
                let energy = 0.5 + 0.35 * sin(time * 2.1 + Double(wordSeed))
                return Float(max(0, (hump1 + hump2) * energy))
            }
            (demoData.bands.whitened, demoData.bands.raw) = (bands, bands)
            demoData.level = Float(0.55 + 0.35 * abs(sin(time * 2.4 + Double(wordSeed) * 0.7)))
            try? await Task.sleep(nanoseconds: 90_000_000)
        }
    }

    @MainActor
    private func settleWave(frames: Int) async {
        for _ in 0..<frames {
            guard !Task.isCancelled else { return }
            (demoData.bands.whitened, demoData.bands.raw) = (demoData.bands.whitened.map { $0 * 0.6 }, demoData.bands.raw.map { $0 * 0.6 })
            demoData.level *= 0.6
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        (demoData.bands.whitened, demoData.bands.raw) = (Array(repeating: 0, count: 26), Array(repeating: 0, count: 26))
        demoData.level = 0
    }
}

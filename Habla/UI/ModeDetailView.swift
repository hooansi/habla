import SwiftUI

/// The editor for one mode, laid out as the flow you set it up in: what it is (name, icon,
/// description), the transcription model, the AI cleanup, its dictionaries, and where the text
/// goes. Every field auto-saves. Built-in modes offer "Reset to default"; custom modes "Delete".
struct ModeDetailView: View {
    @Environment(AppState.self) private var state
    let mode: Mode
    var onSelect: (UUID) -> Void

    @State private var draft: Mode
    @FocusState private var nameFieldFocused: Bool
    /// Set when an empty rename is reverted on commit, so the revert is
    /// visible instead of silent. Clears on the next non-empty edit.
    @State private var emptyNameHint = false
    /// The last non-empty name typed or loaded. Draft edits stream into
    /// the store per keystroke, so by commit time the stored name may
    /// already be empty; this keeps the name worth reverting to.
    @State private var lastGoodName: String
    /// True while `commitName` writes the reverted name back, so the
    /// draft-name observer does not treat that write as a fresh edit
    /// and clear the hint it just set.
    @State private var revertingName = false
    @State private var sampleText = ""
    @State private var previewOutput: String?
    /// Why the last preview fell back to the raw transcript. Nil for a
    /// cleaned result, and for a mode with no AI cleanup at all.
    @State private var previewRawReason: String?
    @State private var previewError: String?
    @State private var isPreviewing = false
    @State private var confirmDeleteMode = false
    @State private var confirmResetDefault = false

    init(mode: Mode, onSelect: @escaping (UUID) -> Void) {
        self.mode = mode
        self.onSelect = onSelect
        _draft = State(initialValue: mode)
        _lastGoodName = State(initialValue: mode.name)
    }

    private let icons = ["wand.and.stars", "sparkles", "waveform", "text.bubble", "note.text", "envelope",
                         "bubble.left.and.bubble.right", "chevron.left.forwardslash.chevron.right",
                         "list.bullet", "checklist", "doc.text", "globe"]

    private var isActive: Bool {
        BuiltInModes.effectiveModeID(activeID: state.settings.activeModeID,
                                     autoContextMode: state.settings.autoContextMode) == mode.id
    }
    private var isBuiltIn: Bool { BuiltInModes.isBuiltIn(mode.id) }
    private var defaultSpeechName: String {
        state.models.model(id: state.settings.selectedSpeechModelID)?.displayName ?? "Whisper"
    }

    var body: some View {
        SettingsPage {
            header
            basics
            assignedApps
            transcription
            recording
            cleanup
            dictionaries
            output
            testBench
            aiActionsSection
            voiceCommandsSection
            footerActions
        }
        // Hide the system back button and the window toolbar. The
        // status bar in the shell carries the back button. The system
        // toolbar changed height on each push and moved the sidebar.
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .windowToolbar)
        .onChange(of: draft) {
            state.modeStore.update(draft)
            if state.settings.activeModeID == mode.id { state.controller.refreshActiveMode() }
        }
        // If the store mutates this mode elsewhere (Reset to Default / Restore), pull the fresh
        // value into the draft, and drop any preview computed against the now-stale instructions.
        .onChange(of: mode) {
            draft = mode
            previewOutput = nil
            previewRawReason = nil
            previewError = nil
        }
        .confirmationDialog("Delete this mode?", isPresented: $confirmDeleteMode, titleVisibility: .visible) {
            Button("Delete Mode", role: .destructive) { deleteConfirmed() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\u{201C}\(draft.name)\u{201D}, its prompt, and its settings will be deleted.")
        }
        .confirmationDialog("Reset this mode to the default?", isPresented: $confirmResetDefault, titleVisibility: .visible) {
            Button("Reset to Default", role: .destructive) {
                if let def = BuiltInModes.all.first(where: { $0.id == mode.id }) { draft = def }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every prompt and setting in \u{201C}\(draft.name)\u{201D} goes back to the shipped default. The mode stays in your list.")
        }
    }

    /// Delete this mode and land on a live one: the fallback sibling takes its place in the
    /// navigation path, so the editor never keeps showing a mode that is gone.
    private func deleteConfirmed() {
        let fallback = state.modeStore.fallbackModeID(afterDeleting: mode.id)
        state.modeStore.delete(mode)
        state.settings.perAppModeOverrides = state.settings.perAppModeOverrides.filter { $0.value != mode.id }
        if state.settings.activeModeID == mode.id, let fallback {
            state.settings.activeModeID = fallback
        }
        if let fallback {
            onSelect(fallback)
        } else {
            NotificationCenter.default.post(name: .yapShowHome, object: nil)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconBadge(symbol: draft.iconSystemName, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(draft.name.isEmpty ? String(localized: "Untitled Mode") : draft.name)
                            .font(NothingFont.ui(20, weight: .semibold))
                            .foregroundStyle(NothingColor.ink)
                            .lineLimit(1)
                        if isActive { StatusPill(text: String(localized: "Current"), tint: NothingColor.ready) }
                    }
                    Text(draft.usesAI ? "Cleans up your words with AI before typing them"
                                      : "Types exactly what you say, word for word")
                        .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.soft)
                }
                Spacer()
                Button(isActive ? "Current Mode" : "Use This Mode") { state.controller.selectMode(mode) }
                    .buttonStyle(FlatSmallButtonStyle())
                    .disabled(isActive)
            }
            // At-a-glance pipeline: what happens to your voice, start to finish, in this mode.
            pipelineSummary
        }
    }

    /// A compact "voice -> text -> where it lands" flow so the whole mode reads at a glance.
    private var pipelineSummary: some View {
        HStack(spacing: 6) {
            stepChip("waveform", String(localized: "Listen"))
            stepArrow
            if draft.usesAI {
                stepChip("sparkles", String(localized: "AI cleanup"))
                stepArrow
            }
            stepChip(outputIcon, outputShort)
            Spacer(minLength: 0)
        }
    }

    private func stepChip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(NothingColor.faint)
            Text(text).font(NothingFont.ui(11.5)).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
            .fill(NothingColor.cardAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
            .strokeBorder(NothingColor.lineSoft, lineWidth: 1))
        .foregroundStyle(NothingColor.soft)
    }

    private var stepArrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(NothingColor.faint)
    }

    private var outputShort: String {
        switch draft.outputTarget {
        case .insertAtCursor: return String(localized: "Type at cursor")
        case .clipboardOnly: return String(localized: "Copy")
        case .sendAndSubmit: return String(localized: "Type + Return")
        }
    }

    private var outputIcon: String {
        switch draft.outputTarget {
        case .insertAtCursor: return "text.cursor"
        case .clipboardOnly: return "doc.on.clipboard"
        case .sendAndSubmit: return "return"
        }
    }

    // MARK: 1. Basics

    private var basics: some View {
        CardSection("Basics", subtitle: "Name this mode and how it appears.") {
            LabeledContent("Name") {
                TextField("", text: $draft.name).labelsHidden().accessibilityLabel("Name")
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .innerWell(radius: 7)
                    .frame(maxWidth: 260)
                    .focused($nameFieldFocused)
                    .onSubmit { commitName() }
                    .onChange(of: nameFieldFocused) { _, focused in
                        if !focused {
                            // Focus changes land during the view update; a
                            // draft write there is dropped. Commit next tick.
                            DispatchQueue.main.async { commitName() }
                        }
                    }
                    .onChange(of: draft.name) {
                        if revertingName {
                            revertingName = false
                            return
                        }
                        if !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            lastGoodName = draft.name
                            emptyNameHint = false
                        }
                    }
            }
            .onDisappear { commitName() }
            if emptyNameHint {
                Text("Name can't be empty. Kept \u{201C}\(draft.name)\u{201D}.")
                    .font(NothingFont.ui(12)).foregroundStyle(NothingColor.alert)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Name can't be empty. Kept \(draft.name).")
            }
            if state.modeStore.nameConflict(draft.name, excludingID: draft.id) {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(NothingColor.alert)
                    Text("A mode with this name already exists. Pick a different name.")
                        .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent("Icon") {
                Picker("Icon", selection: $draft.iconSystemName) {
                    ForEach(icons, id: \.self) { Image(systemName: $0).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 90)
            }
            LabeledContent("Description") {
                TextField("What this mode is for", text: $draft.summary).labelsHidden()
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .innerWell(radius: 7)
                    .frame(maxWidth: 260)
            }
            Toggle(isOn: engagedBinding) {
                Text("Show in the quick switcher")
            }
            .toggleStyle(.switch).controlSize(.small)
            LabeledContent("Activation shortcut") {
                HotkeyRecorderField(combo: $draft.activationHotkey, allowsEmpty: true,
                                    placeholder: String(localized: "Not set"))
                    .frame(width: 156, height: 24)
            }
            Caption("Press this shortcut anywhere and dictation starts in this mode; press it again to stop. Delete clears it.")
                .onChange(of: draft.activationHotkey) {
                    // Next runloop turn: the root onChange saves the draft into the store first,
                    // so the re-registration sees the new combo.
                    DispatchQueue.main.async { AppDelegate.shared?.reloadModeHotkeys() }
                }
        }
    }

    // MARK: Apps that use this mode

    /// The same per-app assignments as Settings > Advanced, seen from the mode's side: which apps
    /// automatically switch to THIS mode. Both views edit the one `perAppModeOverrides` map, so
    /// they can never disagree.
    private var assignedApps: some View {
        CardSection("Apps that use this mode",
                    subtitle: "Dictation switches to this mode automatically whenever one of these apps is in front.") {
            let assigned = state.settings.perAppModeOverrides
                .filter { $0.value == mode.id }
                .keys.sorted { AppCatalog.name(for: $0).localizedCaseInsensitiveCompare(AppCatalog.name(for: $1)) == .orderedAscending }
            if assigned.isEmpty {
                Caption("No apps yet. Everywhere uses whatever mode is currently selected.")
            } else {
                ForEach(assigned, id: \.self) { bundleID in
                    HStack(spacing: 10) {
                        AppIconView(bundleID: bundleID)
                        Text(AppCatalog.name(for: bundleID)).lineLimit(1)
                        Spacer(minLength: 8)
                        Button {
                            state.settings.perAppModeOverrides.removeValue(forKey: bundleID)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(NothingColor.faint)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Stop using this mode in \(AppCatalog.name(for: bundleID))").accessibilityLabel("Stop using this mode in \(AppCatalog.name(for: bundleID))")
                    }
                    .transition(.opacity)
                }
                .animatedListChanges(value: assigned)
            }
            HStack {
                Menu {
                    let running = AppCatalog.runningApps().filter { state.settings.perAppModeOverrides[$0.bundleID] != mode.id }
                    if running.isEmpty {
                        Text("No other apps running")
                    } else {
                        ForEach(running, id: \.bundleID) { app in
                            Button(app.name) { state.settings.perAppModeOverrides[app.bundleID] = mode.id }
                        }
                    }
                    Divider()
                    Button("Choose App\u{2026}") { assignAppFromPanel() }
                } label: {
                    Label("Add app", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
            }
        }
    }

    private func assignAppFromPanel() {
        guard let id = AppCatalog.chooseInstalledAppBundleID() else { return }
        state.settings.perAppModeOverrides[id] = mode.id   // reassigning from another mode is fine
    }

    // MARK: 2. Transcription model

    private var transcription: some View {
        CardSection("Speech model",
                    subtitle: "Which model turns your voice into words.") {
            Picker("Model", selection: $draft.speechModelID) {
                Text("Default (\(defaultSpeechName))").tag(String?.none)
                ForEach(state.models.speechModels.filter { state.models.isSelectable($0) }) { model in
                    Text(model.displayName).tag(Optional(model.id))
                }
            }
            // The per-mode half of the energy system: this mode's lighter on-battery model.
            Picker("On battery", selection: $draft.speechModelIDBattery) {
                Text("Same as plugged in").tag(String?.none)
                ForEach(state.models.speechModels.filter { state.models.isSelectable($0) }) { model in
                    Text(model.displayName).tag(Optional(model.id))
                }
            }
            Caption("Unplugged, this mode uses the lighter model; on mains it uses the one above.")
        }
    }

    // MARK: 2b. Recording (per-mode preferences)

    static let supportedLocales = [
        "en_US", "en_GB", "en_AU", "es_ES", "es_MX", "fr_FR", "de_DE",
        "it_IT", "pt_BR", "nl_NL", "pl_PL", "uk_UA", "cs_CZ", "da_DK",
        "fi_FI", "el_GR", "he_IL", "hu_HU", "id_ID", "nb_NO", "ro_RO",
        "sk_SK", "sv_SE", "th_TH", "tr_TR", "vi_VN", "ja_JP", "zh_CN",
        "ko_KR", "ru_RU", "hi_IN", "ar_SA"
    ]

    private var recording: some View {
        CardSection("Recording & language",
                    subtitle: "The spoken language and when recording stops.") {
            Picker("Language", selection: $draft.localeIdentifier) {
                Text("Default (system language)").tag(String?.none)
                Text("Auto-detect language").tag(Optional("auto"))
                ForEach(Self.supportedLocales.sorted {
                    (Locale.current.localizedString(forIdentifier: $0) ?? $0)
                        .localizedCaseInsensitiveCompare(Locale.current.localizedString(forIdentifier: $1) ?? $1) == .orderedAscending
                }, id: \.self) { id in
                    Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(Optional(id))
                }
            }
            Toggle(isOn: usesGlobalRecording) {
                Text("Use the app-wide recording settings")
            }
            .toggleStyle(.switch).controlSize(.small)
            SubOptions {
                if draft.silenceTimeout == nil && draft.maxRecordingSeconds == nil {
                    Caption("Auto-stop and maximum length follow Settings \u{203A} Recording.")
                } else {
                    modeSlider("Auto-stop after silence",
                               value: overrideBinding(\.silenceTimeout, default: state.settings.silenceTimeout),
                               range: 0...5, step: 0.5,
                               display: (draft.silenceTimeout ?? 0) == 0 ? String(localized: "Off") : String(format: String(localized: "%.1fs"), draft.silenceTimeout ?? 0))
                    modeSlider("Maximum length",
                               value: overrideBinding(\.maxRecordingSeconds, default: state.settings.maxRecordingSeconds),
                               range: 0...300, step: 15,
                               display: (draft.maxRecordingSeconds ?? 0) == 0 ? String(localized: "Off") : String(localized: "\(Int(draft.maxRecordingSeconds ?? 0))s"))
                }
            }
        }
    }

    private var usesGlobalRecording: Binding<Bool> {
        Binding(
            get: { draft.silenceTimeout == nil && draft.maxRecordingSeconds == nil },
            set: { useGlobal in
                if useGlobal {
                    draft.silenceTimeout = nil
                    draft.maxRecordingSeconds = nil
                } else {
                    draft.silenceTimeout = state.settings.silenceTimeout
                    draft.maxRecordingSeconds = state.settings.maxRecordingSeconds
                }
            })
    }

    private func overrideBinding(_ keyPath: WritableKeyPath<Mode, Double?>, default def: Double) -> Binding<Double> {
        Binding(get: { draft[keyPath: keyPath] ?? def },
                set: { draft[keyPath: keyPath] = $0 })
    }

    private func modeSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                            step: Double, display: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(display).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(display)
        }
    }

    // MARK: 3. Cleanup (AI)

    private static let templates: [(String, String)] = [
        (String(localized: "Clean Up"), BuiltInModes.clean.instructions),
        (String(localized: "Note"), BuiltInModes.note.instructions),
        (String(localized: "Email"), BuiltInModes.email.instructions),
        (String(localized: "Message"), BuiltInModes.message.instructions),
        (String(localized: "Code"), BuiltInModes.code.instructions),
    ]

    /// What "App default" resolves to for this mode right now. The
    /// controller owns the pick order. This view only reads the result.
    /// A downloaded Phi-3.5 under an off Apple Intelligence must read as
    /// Phi here, not as Apple Intelligence.
    private var defaultCleanupName: String {
        var asDefault = draft
        asDefault.languageModelID = nil
        return state.controller.effectiveCleanupName(for: asDefault)
            ?? String(localized: "no cleanup model available")
    }

    /// The picker rows: every selectable local model, plus the model this
    /// mode resolves to when the download state hides it. The resolved
    /// model must stay visible. Otherwise the user cannot tell which
    /// model actually runs.
    private var pickerModels: [ModelInfo] {
        var listed = state.models.languageModels.filter { state.models.isSelectable($0) && !$0.isBuiltIn }
        let resolvedID = draft.languageModelID ?? state.controller.resolvedLanguageModelID(for: draft)
        if let resolved = state.models.model(id: resolvedID), resolved.runtime == .llamaCpp,
           !listed.contains(where: { $0.id == resolved.id }) {
            listed.insert(resolved, at: 0)
        }
        return listed
    }

    private var cleanup: some View {
        CardSection("AI cleanup",
                    subtitle: draft.usesAI ? "Your words are rewritten before they're typed."
                                           : "Off. Your words are typed exactly as spoken.") {
            Toggle("Rewrite the transcript with AI", isOn: $draft.usesAI).toggleStyle(.switch).controlSize(.small)
                .analysisGated(state)
            if draft.usesAI {
                SubOptions {
                    Picker("Cleanup model", selection: $draft.languageModelID) {
                        // nil means "the app's default cleanup model" - NOT Apple
                        // Intelligence. Labeling it that way told users their words went
                        // through Apple's model when the bundled Phi was actually running.
                        Text("App default (\(defaultCleanupName))").tag(String?.none)
                        ForEach(pickerModels) { model in
                            Text(model.displayName).tag(Optional(model.id))
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Instructions").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                        TextEditor(text: $draft.instructions)
                            .font(NothingFont.ui(13.5))
                            .foregroundStyle(NothingColor.ink)
                            .editorBox(minHeight: 120)
                    }
                    HStack(spacing: 6) {
                        Text("Start from:").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                        ForEach(Self.templates, id: \.0) { name, instructions in
                            Button(name) { draft.instructions = instructions }
                                .buttonStyle(FlatSmallButtonStyle())
                        }
                    }
                    Caption("Templates replace the instructions above, so tweak from there.")
                    Text("Context the AI can see").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                        .padding(.top, 2)
                    Toggle("The app you're dictating into", isOn: $draft.includeAppContext).toggleStyle(.switch).controlSize(.small)
                    Toggle("Text you have selected", isOn: $draft.includeSelectedText).toggleStyle(.switch).controlSize(.small)
                    Toggle("Your clipboard", isOn: $draft.includeClipboard).toggleStyle(.switch).controlSize(.small)
                    // Warn only when no engine can run. The note names the
                    // requested model. An available Phi-3.5 means no warning,
                    // even with Apple Intelligence off.
                    if let note = state.controller.cleanupModeNote(for: draft) {
                        Caption(verbatim: note)
                    }
                }
            } else {
                Caption("This mode types your words exactly, with no AI cleanup.")
            }
        }
    }

    // MARK: 4. Dictionaries

    private var dictionaries: some View {
        CardSection("Dictionaries",
                    subtitle: "Fix names and spellings automatically.") {
            Toggle("Use every dictionary that's turned on", isOn: useAllDictionariesBinding).toggleStyle(.switch).controlSize(.small)
            SubOptions {
                if draft.dictionaryIDs != nil {
                    if state.vocabulary.dictionaries.isEmpty {
                        Caption("No dictionaries yet. Create them in the Words place.")
                    } else {
                        ForEach(state.vocabulary.dictionaries) { dict in
                            Toggle(dict.name, isOn: dictionaryBinding(dict.id)).toggleStyle(.switch).controlSize(.small)
                        }
                    }
                } else {
                    Caption("This mode applies whichever dictionaries are enabled in the Words place.")
                }
            }
        }
    }

    // MARK: 5. Output

    private var output: some View {
        CardSection("Where the text goes",
                    subtitle: "How the finished text is delivered.") {
            Picker("Deliver as", selection: $draft.outputTarget) {
                ForEach(OutputTarget.allCases) { Text($0.label).tag($0) }
            }
            SubOptions {
                Caption(verbatim: outputDescription(draft.outputTarget))
                if draft.outputTarget != .clipboardOnly {
                    Picker("Method", selection: $draft.insertionMethod) {
                        Text("Default (\((state.settings.insertionMethod).label))").tag(InsertionMethod?.none)
                        ForEach(InsertionMethod.allCases.filter { $0 != .clipboardOnly }) { Text($0.label).tag(Optional($0)) }
                    }
                }
                Picker("Trim trailing whitespace", selection: $draft.trimTrailingNewlines) {
                    Text("Default (\(state.settings.trimTrailingNewlines ? String(localized: "on") : String(localized: "off")))").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
                }
            }
        }
    }

    private func outputDescription(_ target: OutputTarget) -> String {
        switch target {
        case .insertAtCursor: return String(localized: "Types the text into whatever field your cursor is in.")
        case .clipboardOnly: return String(localized: "Copies the text to the clipboard; nothing is typed.")
        case .sendAndSubmit: return String(localized: "Types the text, then presses Return. Handy for chat apps.")
        }
    }

    // MARK: Test bench

    private var testBench: some View {
        CardSection("Try it out",
                    subtitle: "Preview what this mode does to a sample, without dictating.") {
            TextEditor(text: $sampleText)
                .font(NothingFont.ui(13.5))
                .foregroundStyle(NothingColor.ink)
                .editorBox(minHeight: 60)
            HStack {
                Button {
                    runPreview()
                } label: {
                    if isPreviewing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(draft.usesAI ? "Preview with AI" : "Preview")
                    }
                }
                .buttonStyle(FlatSmallButtonStyle())
                .disabled(isPreviewing || sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }
            if let previewOutput {
                VStack(alignment: .leading, spacing: 4) {
                    // A raw passthrough must say so in the card. "Result"
                    // alone would present the spoken words as cleaned text.
                    Text(previewRawReason.map { String(localized: "Raw transcript — cleanup unavailable: \($0)") } ?? String(localized: "Result"))
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                    Text(previewOutput.isEmpty ? String(localized: "(empty)") : previewOutput)
                        .font(NothingFont.ui(13))
                        .foregroundStyle(NothingColor.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .innerWell(radius: 6)
                }
            }
            if let previewError {
                Caption(verbatim: previewError)
            }
        }
    }

    private func runPreview() {
        isPreviewing = true
        previewError = nil
        previewOutput = nil
        previewRawReason = nil
        let input = sampleText
        let mode = draft
        Task {
            do {
                let outcome = try await state.controller.preview(input, mode: mode)
                previewOutput = outcome.text
                previewRawReason = outcome.rawFallbackReason
            } catch {
                previewError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isPreviewing = false
        }
    }

    // MARK: AI Actions and voice commands

    /// AI Actions and voice commands have no rail place (five places only).
    /// They live here, next to the modes whose cleanup model runs them, and
    /// in Settings. The buttons open the full editors.
    private var aiActionsSection: some View {
        CardSection("AI Actions", subtitle: "One-shot rewrites for text you select in any app.") {
            HStack {
                Text(state.actions.actions.count == 1 ? String(localized: "1 action") : "\(state.actions.actions.count) actions")
                    .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                Spacer()
                Button("Open AI Actions") { openDestination(.actions) }
                    .buttonStyle(FlatSmallButtonStyle())
            }
        }
    }

    private var voiceCommandsSection: some View {
        CardSection("Voice commands", subtitle: "Say a trigger phrase and Habla inserts your text, punctuation, or emoji.") {
            HStack {
                Text(state.commands.commands.count == 1 ? String(localized: "1 command") : "\(state.commands.commands.count) commands")
                    .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                Spacer()
                Button("Open Voice Commands") { openDestination(.commands) }
                    .buttonStyle(FlatSmallButtonStyle())
            }
        }
    }

    private func openDestination(_ destination: AppDestination) {
        NotificationCenter.default.post(name: .yapShowDestination, object: destination.rawValue)
    }

    // MARK: Footer

    private var footerActions: some View {
        HStack {
            if isBuiltIn {
                Button("Reset to Default") { confirmResetDefault = true }
                .buttonStyle(FlatSmallButtonStyle())
            } else {
                Button("Delete Mode", role: .destructive) { confirmDeleteMode = true }
                .buttonStyle(FlatSmallButtonStyle(destructive: true))
            }
            Spacer()
            Button("Duplicate") {
                let copy = state.modeStore.duplicate(draft)
                onSelect(copy.id)
            }
            .buttonStyle(FlatSmallButtonStyle())
        }
    }

    /// Revert an empty or whitespace-only name on commit (submit or focus
    /// loss) and say so. A non-empty name passes through untouched.
    static func committedName(_ draft: String, fallback: String) -> (name: String, reverted: Bool) {
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (draft, false)
        }
        let kept = fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "Untitled Mode") : fallback
        return (kept, true)
    }

    private func commitName() {
        let result = Self.committedName(draft.name, fallback: lastGoodName)
        guard result.reverted else { return }
        revertingName = true
        draft.name = result.name
        lastGoodName = result.name
        emptyNameHint = true
    }

    // MARK: Bindings for optional fields

    private var engagedBinding: Binding<Bool> {
        Binding(get: { draft.isEngaged }, set: { draft.isEnabled = $0 })
    }

    private var useAllDictionariesBinding: Binding<Bool> {
        Binding(
            get: { draft.dictionaryIDs == nil },
            set: { useAll in
                if useAll {
                    draft.dictionaryIDs = nil
                } else {
                    draft.dictionaryIDs = state.vocabulary.dictionaries.filter(\.enabled).map(\.id)
                }
            })
    }

    private func dictionaryBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { draft.dictionaryIDs?.contains(id) ?? false },
            set: { on in
                var ids = draft.dictionaryIDs ?? []
                if on {
                    if !ids.contains(id) { ids.append(id) }
                } else {
                    ids.removeAll { $0 == id }
                }
                draft.dictionaryIDs = ids
            })
    }
}

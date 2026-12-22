import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Utility hub: every Habla capability usable right inside the app window, no global
/// hotkey required. Four glass tools - dictate into a scratchpad, transform text through any mode,
/// transcribe a file, and run an AI action on text - each with copy/insert.
struct UtilityView: View {
    @Environment(AppState.self) private var state
    private var controller: DictationController { state.controller }

    // The pipeline state lives in the store that AppState owns. A page
    // switch destroys this view, so view-local state would lose the loaded
    // file and every output. The store keeps them for the app session.
    @Bindable var utility: UtilityStore

    @State private var dropTargeted = false
    // Transient "Copied" feedback, keyed by card.
    @State private var copiedTag: String?
    // "Send below" pipeline: which card is briefly highlighted, and the scroll target.
    @State private var flashCard: String?
    @State private var scrollTarget: String?
    /// Card ids whose INTO-connector is currently pulsing (the animated pipeline path).
    @State private var pulsePath: Set<String> = []

    private var aiModes: [Mode] { controller.switchableModes.filter(\.usesAI) }

    /// A step the "Send below" button routes text into, further down the workbench.
    private enum SendTarget {
        case transform, action
        var cardID: String { self == .transform ? "transform" : "action" }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    intro
                    flow("dictate") { dictateCard }
                    PipelineConnector(active: pulsePath.contains("transcribe"))
                    flow("transcribe") { transcribeCard }
                    PipelineConnector(active: pulsePath.contains("transform"))
                    flow("transform") { transformCard }
                    PipelineConnector(active: pulsePath.contains("action"))
                    flow("action") { actionCard }
                }
                .padding(20)
                .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
                        .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(target, anchor: .center) }
            }
        }
        .onAppear {
            if utility.transformModeID == nil { utility.transformModeID = aiModes.first?.id }
            if utility.fileModeID == nil { utility.fileModeID = (aiModes.first ?? controller.switchableModes.first)?.id }
            if utility.actionID == nil { utility.actionID = state.actions.actions.first?.id }
        }
    }

    /// Wraps a card with an id (for scrolling) and an accent glow that flashes when text is sent to it.
    private func flow<V: View>(_ id: String, @ViewBuilder _ card: () -> V) -> some View {
        card()
            .id(id)
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.sectionRadius, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2.5)
                    .opacity(flashCard == id ? 1 : 0)
                    .shadow(color: Color.accentColor.opacity(flashCard == id ? 0.5 : 0), radius: 8)
                    .allowsHitTesting(false)
            )
            .animation(.easeInOut(duration: 0.4), value: flashCard)
    }

    /// Drop `text` into the next tool's input, scroll to it, flash it, and pulse the pipeline
    /// connectors along the way so the hand-off visibly flows down the page.
    private func sendBelow(_ text: String, from source: String, to target: SendTarget) {
        switch target {
        case .transform: utility.transformInput = text
        case .action: utility.actionInput = text
        }
        let order = ["dictate", "transcribe", "transform", "action"]
        if let s = order.firstIndex(of: source), let t = order.firstIndex(of: target.cardID), s < t {
            pulsePath = Set(order[(s + 1)...t])
        } else {
            pulsePath = [target.cardID]
        }
        flashCard = target.cardID
        scrollTarget = target.cardID
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if flashCard == target.cardID { flashCard = nil }
            pulsePath = []
            scrollTarget = nil
        }
    }

    /// A quiet pipeline link between two boxes: a grayed line and chevron that, when the path is
    /// active, tint accent and run a small dot down the line - the hand-off made visible. The
    /// animation is one-shot and user-initiated (glass-safe in the main window).
    private struct PipelineConnector: View {
        let active: Bool
        @State private var dotDown = false

        var body: some View {
            // A clean line, nothing else: the boxes and the flow speak for themselves.
            ZStack(alignment: .top) {
                Capsule()
                    .fill(active ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.18))
                    .frame(width: 2, height: 26)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .offset(x: 0, y: dotDown ? 20 : 0)
                    .opacity(active ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.25), value: active)
            .onChange(of: active) {
                guard active else { dotDown = false; return }
                dotDown = false
                withAnimation(.easeInOut(duration: 0.6)) { dotDown = true }
            }
            .accessibilityHidden(true)
        }
    }

    private var intro: some View {
        HStack(spacing: Space.m + 2) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This is a showcase of everything Habla can do, chained into one easy-to-follow pipeline. Dictate into the scratchpad (or transcribe any audio or video file), send the result down to be rewritten by an AI mode - your dictionaries and voice commands apply just like a real dictation - then finish it with a one-shot AI action like translate or summarize. Every card has Copy and Insert, and \u{201C}Send below\u{201D} passes text to the next step. It's the whole app, laid out on one workbench.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
    }

    // MARK: Dictate

    private var dictateCard: some View {
        CardSection("Dictate", subtitle: "Speak straight into a scratchpad, then copy it or send it to your last app.") {
            HStack(spacing: Space.m) {
                dictateModeMenu
                Spacer(minLength: Space.s)
                dictateButton
            }

            // A failed scratchpad start used to vanish here: the phase
            // cleared in seconds and this card never rendered the error,
            // so Dictate looked cleanly Ready with nothing captured
            // (QA6 M2). Keep it until the next attempt; the Dictate
            // button above is the retry.
            if let scratchpadError = controller.scratchpadError {
                Label(scratchpadError, systemImage: "exclamationmark.triangle")
                    .font(.caption).iconTint(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Only this card's OWN scratchpad session drives the inline waveform/preview - a global
            // dictation happening in the background must never light this up.
            if controller.isScratchpadSession {
                if controller.isRecording || isProcessing {
                    // The shared spectrum wave, mounted through the stop:
                    // voice rows give way to the heartbeat pulse while busy.
                    SpectrumDotWave(controller: controller, tint: NothingColor.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: SpectrumDotWave.height)
                        .transition(.opacity)
                }
                if controller.isRecording, !controller.liveText.isEmpty {
                    Text(controller.liveText)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
                } else if isProcessing {
                    Text(controller.statusText).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            TextEditor(text: $utility.dictateText)
                .font(.body).editorBox(minHeight: 96)
                .overlay(alignment: .topLeading) {
                    if utility.dictateText.isEmpty && !(controller.isScratchpadSession && controller.isRecording) {
                        Text("Your dictation will appear here.")
                            .font(.body).foregroundStyle(.tertiary)
                            .padding(.horizontal, 11).padding(.vertical, 12).allowsHitTesting(false)
                    }
                }

            resultActions(text: utility.dictateText, tag: "dictate", sendTo: .transform, onClear: { utility.dictateText = "" })
        }
    }

    private var dictateModeMenu: some View {
        Menu {
            ForEach(controller.switchableModes) { mode in
                Button { controller.selectMode(mode) } label: {
                    Label(mode.name, systemImage: mode.id == controller.activeMode.id ? "checkmark" : mode.iconSystemName)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: controller.activeMode.iconSystemName)
                // Mode names are user text: cap the label so a long one
                // truncates instead of pushing the Dictate button out.
                Text(controller.activeMode.name).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .pointerCursor()
        .help("Mode used for dictation")
    }

    @ViewBuilder
    private var dictateButton: some View {
        if controller.isScratchpadSession && controller.isRecording {
            Button(role: .destructive) { controller.stop() } label: {
                Label("Stop", systemImage: "stop.fill").frame(minWidth: 96)
            }
            .buttonStyle(SolidButton(tint: .yapRecord))
        } else {
            Button {
                controller.startScratchpad { [utility] result in
                    let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    utility.dictateText += (utility.dictateText.isEmpty ? "" : "\n\n") + trimmed
                }
            } label: {
                Label("Dictate", systemImage: "mic.fill").frame(minWidth: 96)
            }
            .buttonStyle(.solid)
            // Disabled while ANY dictation is active elsewhere (global or this card's own
            // processing), so it only starts when the page is genuinely idle.
            .disabled(controller.isBusy || controller.isRecording)
        }
    }

    private var isProcessing: Bool {
        switch controller.phase {
        case .transcribing, .transforming, .inserting: return true
        default: return false
        }
    }

    // MARK: Transform text

    private var transformCard: some View {
        CardSection("Transform text", subtitle: "Paste rough text and reformat it through an AI mode, like turning notes into an email. Raw Transcription has no AI step, so it is not listed here.") {
            TextEditor(text: $utility.transformInput)
                .font(.body).editorBox(minHeight: 80)
                .overlay(alignment: .topLeading) {
                    if utility.transformInput.isEmpty {
                        Text("Paste or type text to reformat.")
                            .font(.body).foregroundStyle(.tertiary)
                            .padding(.horizontal, 11).padding(.vertical, 12).allowsHitTesting(false)
                    }
                }
            HStack(spacing: Space.m) {
                Text(String(localized: "AI mode")).font(.caption).foregroundStyle(.secondary)
                aiModePicker(selection: $utility.transformModeID, label: String(localized: "AI mode"))
                Spacer(minLength: Space.s)
                Button {
                    runTransform()
                } label: {
                    if utility.transformBusy { ProgressView().controlSize(.small).frame(minWidth: 96) }
                    else { Label("Transform", systemImage: "wand.and.stars").frame(minWidth: 96) }
                }
                .buttonStyle(.solid)
                .disabled(utility.transformBusy || utility.transformInput.trimmingCharacters(in: .whitespaces).isEmpty || aiModes.isEmpty)
                if utility.transformBusy {
                    Button(role: .destructive) { cancelTransformRun() } label: {
                        Label("Cancel", systemImage: "xmark").frame(minWidth: 96)
                    }
                    .buttonStyle(.solidSecondary)
                }
            }
            if utility.transformBusy { busyRunCaption(startedAt: utility.transformStartedAt) }
            if aiModes.isEmpty {
                Caption("No AI modes are engaged. Turn one on in Modes to use this.")
            }
            if let fallback = utility.transformFallback {
                Caption(verbatim: String(localized: "Raw transcript — cleanup unavailable: \(fallback)"))
            }
            if !utility.transformOutput.isEmpty { outputBox(utility.transformOutput) }
            resultActions(text: utility.transformOutput, tag: "transform", sendTo: .action, onClear: { utility.transformOutput = "" })
        }
    }

    // MARK: Transcribe a file

    private var transcribeCard: some View {
        CardSection("Transcribe a file", subtitle: "Drop or choose any audio or video file, including Voice Memos, and get the text.") {
            dropZone
            HStack(spacing: Space.m) {
                aiModePicker(selection: $utility.fileModeID, includeRaw: true)
                Spacer(minLength: Space.s)
                // Cancel stays enabled while the load runs. Choose File
                // stays disabled. A wedged decode must not trap the card
                // with no way out (QA8).
                if utility.fileBusy {
                    Button(role: .destructive) { cancelFileLoad() } label: {
                        Label("Cancel", systemImage: "xmark").frame(minWidth: 96)
                    }
                    .buttonStyle(.solidSecondary)
                }
                Button { chooseFile() } label: {
                    Label("Choose File\u{2026}", systemImage: "folder").frame(minWidth: 96)
                }
                .buttonStyle(.solidSecondary).disabled(utility.fileBusy)
            }
            if let fileError = utility.fileError {
                Label(fileError, systemImage: "exclamationmark.triangle").font(.caption).iconTint(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let fileFallbackCaption = utility.fileFallbackCaption {
                Caption(verbatim: fileFallbackCaption)
            }
            if !utility.fileOutput.isEmpty { outputBox(utility.fileOutput) }
            resultActions(text: utility.fileOutput, tag: "file", sendTo: .transform, onClear: { utility.fileOutput = ""; utility.fileName = nil; utility.fileFallback = nil; utility.fileStage = .idle })
        }
    }

    /// The drop zone's resting label: the loaded file's name after a successful
    /// load, the drop prompt otherwise (including after any failure).
    private var loadedLabel: String {
        guard let fileName = utility.fileName, utility.fileError == nil else { return String(localized: "Drop an audio or video file here") }
        return String(localized: "Loaded \(fileName)")
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
            .fill(Color.secondary.opacity(dropTargeted ? 0.16 : 0.06))
            .overlay(RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.4)))
            .frame(height: 74)
            // File names are unbounded: both labels stay on one middle-
            // truncated line so the extension stays visible in this fixed box.
            .overlay {
                VStack(spacing: 4) {
                    if utility.fileBusy {
                        ProgressView().controlSize(.small)
                        Text(utility.fileBusyLabel).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Image(systemName: "arrow.down.doc").font(.title3).foregroundStyle(.secondary)
                        // "Loaded" only when the load actually succeeded: after a
                        // rejection or decode failure the error text below the
                        // picker carries the story, not a success word.
                        Text(loadedLabel).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.horizontal, 12)
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in transcribe(url) } }
                }
                return true
            }
    }

    // MARK: AI action on text

    private var actionCard: some View {
        CardSection("AI action on text", subtitle: "Run one of your saved AI actions on any text.") {
            if state.actions.actions.isEmpty {
                Caption("No AI actions yet. Create some in the AI Actions tab.")
            } else {
                TextEditor(text: $utility.actionInput)
                    .font(.body).editorBox(minHeight: 70)
                    .overlay(alignment: .topLeading) {
                        if utility.actionInput.isEmpty {
                            Text("Paste text to run an action on.")
                                .font(.body).foregroundStyle(.tertiary)
                                .padding(.horizontal, 11).padding(.vertical, 12).allowsHitTesting(false)
                        }
                    }
                HStack(spacing: Space.m) {
                    Picker("Action", selection: $utility.actionID) {
                        ForEach(state.actions.actions) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                    Spacer(minLength: Space.s)
                    Button { runAction() } label: {
                        if utility.actionBusy { ProgressView().controlSize(.small).frame(minWidth: 96) }
                        else { Label("Run", systemImage: "sparkles").frame(minWidth: 96) }
                    }
                    .buttonStyle(.solid)
                    .disabled(utility.actionBusy || utility.actionInput.trimmingCharacters(in: .whitespaces).isEmpty || utility.actionID == nil)
                    if utility.actionBusy {
                        Button(role: .destructive) { cancelActionRun() } label: {
                            Label("Cancel", systemImage: "xmark").frame(minWidth: 96)
                        }
                        .buttonStyle(.solidSecondary)
                    }
                }
                if utility.actionBusy { busyRunCaption(startedAt: utility.actionStartedAt) }
                if let actionFallbackCaption = utility.actionFallbackCaption {
                    Caption(verbatim: actionFallbackCaption)
                }
                if !utility.actionOutput.isEmpty { outputBox(utility.actionOutput) }
                resultActions(text: utility.actionOutput, tag: "action", onClear: { utility.actionOutput = "" })
            }
        }
    }

    // MARK: Shared pieces

    /// Picker contents by card. Transform is AI-only by design: its
    /// job is the AI rewrite, and Raw has no AI step to run on pasted
    /// text. The file picker opts Raw in because transcription alone
    /// is a complete result there. The recording chips list every
    /// switchable mode, Raw included, so only these two pickers carry
    /// the AI-only rule (QA8 L2).
    static func pickerModes(switchable: [Mode], includeRaw: Bool) -> [Mode] {
        includeRaw ? switchable : switchable.filter(\.usesAI)
    }

    private func aiModePicker(selection: Binding<UUID?>, includeRaw: Bool = false,
                              label: String = "Mode") -> some View {
        let modes = Self.pickerModes(switchable: controller.switchableModes, includeRaw: includeRaw)
        return Picker(label, selection: selection) {
            ForEach(modes) { Text($0.name).tag(Optional($0.id)) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
        .accessibilityLabel(label)
        .help(includeRaw
              ? String(localized: "Mode used for the finished text")
              : String(localized: "AI modes only. Raw Transcription has no AI step; use it for dictation or file transcription."))
    }

    private func outputBox(_ text: String) -> some View {
        ScrollView {
            Text(text).font(.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44, maxHeight: 180)
        .padding(8).innerWell(radius: Metrics.innerRadius)
    }

    @ViewBuilder
    private func resultActions(text: String, tag: String, sendTo: SendTarget? = nil,
                              onClear: @escaping () -> Void) -> some View {
        // ALWAYS visible: the buttons are part of each card's anatomy, grayed out until
        // there's text to act on - so the pipeline's affordances never pop in and out.
        let usable = !text.isEmpty
        return Group {
            HStack(spacing: Space.s) {
                Button { copy(text, tag: tag) } label: {
                    Label(copiedTag == tag ? "Copied" : "Copy",
                          systemImage: copiedTag == tag ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.solidSecondary)
                .disabled(!usable)
                Button { AppDelegate.shared?.insertIntoLastApp(text) } label: {
                    Label("Insert", systemImage: "text.cursor")
                }
                .buttonStyle(.solidSecondary)
                .disabled(!usable)
                .help("Type this into the app you were last using")
                Spacer(minLength: 0)
                Button(role: .destructive, action: onClear) { Label("Clear", systemImage: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .pointerCursor()
                    .disabled(!usable)
            }
            .font(.callout)
            .opacity(usable ? 1 : 0.5)
            // Send below stands ALONE, centered on the pipeline's axis: it is the hand-off.
            if let sendTo {
                HStack {
                    Spacer()
                    Button { sendBelow(text, from: tag, to: sendTo) } label: {
                        Label("Send below", systemImage: "arrow.down")
                    }
                    .buttonStyle(.solid)
                    .disabled(!usable)
                    .help("Send this text down to the next tool")
                    Spacer()
                }
                .font(.callout)
                .opacity(usable ? 1 : 0.5)
                .padding(.top, 2)
            }
        }
    }

    // MARK: Actions

    /// Why a picked or dropped file cannot be transcribed, or nil when it may proceed.
    /// A file whose declared type is known and is neither audio nor video (text, image,
    /// PDF, archive…) is rejected here, at load, with the file named in the error -
    /// it never reaches the decoder. An unknown or missing extension passes instead:
    /// MediaAudioDecoder sniffs the real container from the magic bytes, and its
    /// decode error is shown when the content turns out not to be audio either.
    static func mediaRejectionMessage(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty,
              let type = UTType(filenameExtension: ext),
              !type.conforms(to: .audio),
              !type.conforms(to: .movie),
              !type.identifier.hasPrefix("dyn.") else { return nil }
        return String(localized: "\(url.lastPathComponent) isn't an audio or video file. Choose an audio or video file to transcribe.")
    }

    private func mode(for id: UUID?, fallback: Mode) -> Mode {
        controller.switchableModes.first { $0.id == id } ?? fallback
    }

    private func runTransform() {
        let text = utility.transformInput
        let selected = mode(for: utility.transformModeID, fallback: aiModes.first ?? BuiltInModes.clean)
        utility.transformBusy = true
        utility.transformStartedAt = Date()
        utility.transformOutput = ""
        utility.transformFallback = nil
        utility.transformTask = Task {
            let outcome = try? await controller.preview(text, mode: selected)
            utility.transformOutput = outcome?.text ?? ""
            utility.transformFallback = outcome?.rawFallbackReason
            utility.transformBusy = false
            utility.transformStartedAt = nil
            utility.transformTask = nil
        }
    }

    /// Cancel the busy Transform run from the card. The preview budget
    /// race sees the cancelled task and stops the generation. The tail
    /// then keeps the raw input and names the cancel (QA9 L2).
    private func cancelTransformRun() {
        utility.transformTask?.cancel()
        yapdiag("utilityTransform: cancelled from card")
    }

    /// Elapsed-time line for a busy interactive run (QA9 L2). It states
    /// the soft window and the hard cap, so the bound stays visible
    /// while the run goes.
    @ViewBuilder
    private func busyRunCaption(startedAt: Date?) -> some View {
        if let startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Caption(verbatim: String(localized: "Running — \(Int(Date().timeIntervalSince(startedAt)))s elapsed. Stops after \(Int(DictationController.interactiveBudgetSeconds))s with no progress (\(Int(DictationController.interactiveHardCapSeconds))s max)."))
            }
        }
    }

    /// Picker gate for the file chooser. `allowedContentTypes` alone did
    /// not keep a plain-text file from being selected with Open enabled
    /// (QA5 M1, shot 51), so the delegate disables every non-media file
    /// itself. Directories stay enabled for navigation. A file that still
    /// reaches `transcribe` (path entry, drop) meets the rejection check
    /// there, which now preserves the current result.
    private final class MediaOpenPanelDelegate: NSObject, NSOpenSavePanelDelegate {
        func panel(_ sender: Any, shouldEnableFile url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
            if isDirectory.boolValue { return true }
            guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
            return type.conforms(to: .audio) || type.conforms(to: .movie)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Transcribe a File")
        panel.message = String(localized: "Choose any audio or video file.")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie]
        let delegate = MediaOpenPanelDelegate()
        panel.delegate = delegate
        if panel.runModalInFront() == .OK, let url = panel.url { transcribe(url) }
    }

    private func transcribe(_ url: URL) {
        guard !utility.fileBusy else { return }
        // Validate before anything is cleared. A rejected file type stops
        // here with the named error showing in this card, and the previous
        // transcript and downstream outputs stay intact (QA5 M1: the old
        // order invalidated first, so a wrong-type pick silently erased a
        // finished transcription). Only an accepted load starts a new
        // pipeline run and clears downstream state (#94).
        guard utility.prepareLoad(rejectionMessage: Self.mediaRejectionMessage(for: url)) else { return }
        let selected = mode(for: utility.fileModeID, fallback: aiModes.first ?? controller.activeMode)
        utility.fileName = url.lastPathComponent
        utility.fileError = nil
        utility.fileStage = .transcribing
        utility.fileBusy = true
        let loadID = utility.fileLoadID
        Task {
            do {
                let outcome = try await controller.transcribe(fileURL: url, mode: selected) { stage in
                    guard utility.fileLoadStillCurrent(loadID) else { return }
                    utility.noteFileStage(stage)
                }
                // A cancel bumps the load id. A late completion from the
                // abandoned load must write nothing (QA8).
                guard utility.fileLoadStillCurrent(loadID) else {
                    yapdiag("utilityFile: late completion dropped after cancel; nothing written")
                    return
                }
                utility.fileOutput = outcome.text
                utility.fileFallback = outcome.rawFallbackReason
                utility.fileStage = .idle
                utility.fileBusy = false
            } catch {
                guard utility.fileLoadStillCurrent(loadID) else {
                    yapdiag("utilityFile: late failure dropped after cancel; nothing written")
                    return
                }
                utility.fileError = (error as? LocalizedError)?.errorDescription ?? String(localized: "Couldn't transcribe that file.")
                utility.fileStage = .idle
                utility.fileBusy = false
            }
        }
    }

    /// Cancel the busy file load from the card. The controller gate
    /// abandon makes the stage race throw cancelled. The store bump
    /// makes the pending tail inert. The card resolves at once. Nothing
    /// saves. The clipboard stays untouched (QA8).
    private func cancelFileLoad() {
        controller.cancelUtilityFileJob()
        utility.cancelFileLoad()
        yapdiag("utilityFile: cancelled from card; nothing saved")
    }

    private func runAction() {
        guard let action = state.actions.actions.first(where: { $0.id == utility.actionID }) else { return }
        let text = utility.actionInput
        utility.actionBusy = true
        utility.actionStartedAt = Date()
        utility.actionOutput = ""
        utility.actionFallback = nil
        utility.actionTask = Task {
            do {
                utility.actionOutput = try await controller.applyAIAction(instructions: action.instructions, to: text)
            } catch DictationController.AIActionError.timedOut(let seconds) {
                utility.actionOutput = text
                utility.actionFallback = DictationController.aiActionTimeoutReason(seconds: seconds)
            } catch DictationController.AIActionError.cancelled {
                utility.actionOutput = text
                utility.actionFallback = String(localized: "cancelled; original text kept")
            } catch DictationController.AIActionError.notAnEdit {
                utility.actionOutput = text
                utility.actionFallback = String(localized: "the model did not return an edit")
            } catch DictationController.AIActionError.declined {
                utility.actionOutput = text
                utility.actionFallback = String(localized: "the model declined the edit")
            } catch {
                utility.actionOutput = text
                utility.actionFallback = (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "the AI action failed")
            }
            utility.actionBusy = false
            utility.actionStartedAt = nil
            utility.actionTask = nil
        }
    }

    /// Cancel the busy AI action run from the card. The budget race
    /// sees the cancelled task and stops the generation. The tail then
    /// keeps the input text and names the cancel (QA9 L2).
    private func cancelActionRun() {
        utility.actionTask?.cancel()
        yapdiag("utilityAction: cancelled from card")
    }

    private func copy(_ text: String, tag: String) {
        // The buttons disable on empty text, not on whitespace; guard
        // the action itself so whitespace copies nothing (QA17 M1).
        guard DictationController.hasCopyableText(text) else {
            controller.flashInfoStatus(String(localized: "Nothing to copy"))
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedTag = tag
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if copiedTag == tag { copiedTag = nil }
        }
    }
}

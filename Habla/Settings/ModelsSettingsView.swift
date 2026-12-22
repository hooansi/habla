import SwiftUI
import AppKit

struct ModelsSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var ratingsShown: Set<String> = []
    @State private var addModelError: String?
    /// The model awaiting remove confirmation, with its name in the dialog.
    @State private var pendingRemove: ModelInfo?

    /// Pick a .gguf / .bin from disk; format is validated by magic bytes and the kind inferred.
    private func addUserModel() {
        addModelError = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.data]
        panel.message = String(localized: "Choose a whisper.cpp speech model (.bin) or a llama.cpp cleanup model (.gguf)")
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try state.models.addUserModel(from: url)
            } catch {
                addModelError = error.localizedDescription
            }
        }
        // A sheet dies with its window. A floating modal panel outlived a closed
        // main window and could not be cancelled (QA). Fall back to the modal
        // panel only when no window is on screen to attach to.
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window) { finish($0) }
        } else {
            finish(panel.runModalInFront())
        }
    }

    var body: some View {
        @Bindable var settings = state.settings
        SettingsPage {
            // Why this page exists, in plain words.
            HStack(spacing: Space.m + 2) {
                IconBadge(symbol: "cpu", tint: NothingColor.soft, size: 34)
                Text("AI Models").font(NothingFont.ui(18, weight: .semibold)).foregroundStyle(NothingColor.ink)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 2)

            // The models actually doing the work today, pinned first, each under a plain
            // label saying what job it does - the two roles are the whole mental model.
            CardSection("Your defaults") {
                roleLabel(String(localized: "Dictation model"), String(localized: "Turns your voice into words"))
                ForEach(state.models.speechModels.filter { state.models.downloads.isBundled($0) }) { modelRow($0).transition(.opacity) }
                    .animatedListChanges(value: state.models.speechModels.filter { state.models.downloads.isBundled($0) }.map(\.id))
                // The language belongs WITH the dictation model: it is not an Apple-only
                // setting, it is the language hint every speech model receives.
                Picker("Language", selection: $settings.localeIdentifier) {
                    ForEach(localeOptions, id: \.0) { Text($0.1).tag($0.0) }
                }
                .padding(.leading, 24)
                .padding(.top, 2)

                FlatHairline().padding(.vertical, 4)

                roleLabel(String(localized: "Cleanup model"), String(localized: "Turns those words into finished text"))
                ForEach(state.models.languageModels.filter { state.models.downloads.isBundled($0) }) { modelRow($0).transition(.opacity) }
                    .animatedListChanges(value: state.models.languageModels.filter { state.models.downloads.isBundled($0) }.map(\.id))
            }

            CardSection("Dictation Model Library",
                        subtitle: "Bigger models hear better; smaller ones are lighter on battery and memory.") {
                let librarySpeech = state.models.librarySpeechModels
                ForEach(librarySpeech) { modelRow($0).transition(.opacity) }
                    .animatedListChanges(value: librarySpeech.map(\.id))
            }

            CardSection("Cleanup Model Library",
                        subtitle: "Alternatives to the bundled processing model above.") {
                let libraryLanguage = state.models.libraryLanguageModels
                ForEach(libraryLanguage) { modelRow($0).transition(.opacity) }
                    .animatedListChanges(value: libraryLanguage.map(\.id))
            }

            CardSection("Your own models",
                        subtitle: "Bring any whisper.cpp speech model (.bin) or llama.cpp cleanup model (.gguf).") {
                ForEach(state.models.userModels) { model in
                    HStack(spacing: 8) {
                        modelRow(model)
                        // Labeled, not icon-only: the old bare trash glyph was easy
                        // to miss at the row's far edge, and it deleted at once.
                        Button(role: .destructive) { pendingRemove = model } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .buttonStyle(FlatSmallButtonStyle())
                        .help("Remove this model and its file")
                        .accessibilityLabel("Remove \(model.displayName) from your models")
                    }
                    .transition(.opacity)
                }
                .animatedListChanges(value: state.models.userModels.map(\.id))
                HStack {
                    Button {
                        addUserModel()
                    } label: {
                        Label("Add Model\u{2026}", systemImage: "plus")
                    }
                    .buttonStyle(FlatSmallButtonStyle())
                    Spacer()
                }
                if let message = addModelError {
                    Caption(verbatim: message).foregroundStyle(NothingColor.alert)
                }
                Caption("A model that isn't a supported architecture is automatically rejected.")
            }

            CardSection("Storage") {
                HStack(spacing: Space.m) {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(NothingColor.soft)
                        .frame(width: 22, alignment: .center)
                    Text("Models are stored locally on your Mac.")
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.m)
                    Button("Reveal in Finder") { state.models.downloads.revealInFinder() }
                        .buttonStyle(FlatSmallButtonStyle())
                }
            }
        }
        .confirmationDialog("Remove this model?", isPresented: Binding(
            get: { pendingRemove != nil },
            set: { if !$0 { pendingRemove = nil } }),
            titleVisibility: .visible, presenting: pendingRemove) { model in
            Button("Remove \(model.displayName)", role: .destructive) { removeModel(model) }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text(removeMessage(for: model))
        }
    }

    /// The confirmation copy for a pending removal. A catalog model that is
    /// selected names the model that takes its place, or says that no model
    /// remains. A catalog model that is not selected says that the download
    /// can be fetched again.
    private func removeMessage(for model: ModelInfo) -> String {
        if state.models.isUserModel(model) {
            return "\u{201C}\(model.displayName)\u{201D} and its file will be deleted from this Mac. If it is the selected model, the default takes its place. You can add the same file again any time."
        }
        guard isSelected(model) else {
            return "\u{201C}\(model.displayName)\u{201D} and its download will be deleted from this Mac. You can download it again any time."
        }
        let replacementID = state.models.replacementID(afterRemoving: model)
        if let replacement = state.models.model(id: replacementID) {
            return "\u{201C}\(model.displayName)\u{201D} and its download will be deleted from this Mac. It is the selected model, so \u{201C}\(replacement.displayName)\u{201D} will take its place. You can download it again any time."
        }
        return "\u{201C}\(model.displayName)\u{201D} and its download will be deleted from this Mac. It is the selected model, and no other model is installed, so no model will be selected. You can download it again any time."
    }

    /// Delete a model after confirmation. A selected model hands its role
    /// to the replacement first, so dictation and cleanup never point at a
    /// file that no longer exists. An imported model loses its entry and
    /// its file. A catalog model loses only its download.
    private func removeModel(_ model: ModelInfo) {
        let after = state.models.selectionAfterRemoving(
            model,
            speechID: state.settings.selectedSpeechModelID,
            languageID: state.settings.selectedLanguageModelID)
        if after.speechID != state.settings.selectedSpeechModelID {
            state.settings.selectedSpeechModelID = after.speechID
        }
        if after.languageID != state.settings.selectedLanguageModelID {
            state.settings.selectedLanguageModelID = after.languageID
        }
        if state.models.isUserModel(model) {
            state.models.removeUserModel(model)
        } else {
            state.models.removeCatalogDownload(model)
        }
    }

    private func modelRow(_ model: ModelInfo) -> some View {
        let selected = isSelected(model)
        return HStack(alignment: .top, spacing: 10) {
            Button {
                if state.models.isSelectable(model) { select(model) }
            } label: {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? NothingColor.ink : NothingColor.soft)
            }
            .buttonStyle(.plain)
            .clickableHover()
            .disabled(!state.models.isSelectable(model))
            .accessibilityLabel(model.displayName)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    // User models are named after their files: one line with
                    // an ellipsis, so a long name never wraps under the stars.
                    Text(model.displayName).font(NothingFont.ui(13.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                        .lineLimit(1)
                    // The stars ARE the control: tapping them reveals this model's plain
                    // ratings, so the page isn't littered with pills by default.
                    Button {
                        if ratingsShown.contains(model.id) { ratingsShown.remove(model.id) }
                        else { ratingsShown.insert(model.id) }
                    } label: {
                        stars(model.quality, lit: ratingsShown.contains(model.id))
                    }
                    .buttonStyle(.plain)
                    .clickableHover()
                    .help("Show how this model rates")
                    .accessibilityLabel("\(model.quality) out of 5. Show ratings.")
                }
                Text(model.summary).font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                    .fixedSize(horizontal: false, vertical: true)
                if ratingsShown.contains(model.id) { ratingLine(model) }
                HStack(spacing: 8) {
                    Text(verbatim: "\(model.provider), \(model.languages), \(model.sizeDescription)")
                }
                .font(NothingFont.mono(10)).foregroundStyle(NothingColor.soft)
                // Apple Intelligence is the one model whose availability is out of the
                // app's hands, so its readiness rides on its own row instead of in a
                // separate section about engines the user may never select.
                if model.id == "apple-foundation" {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(FoundationModelsTransformer.isAvailable ? NothingColor.ready : NothingColor.soft)
                            .frame(width: 6, height: 6)
                        Text(FoundationModelsTransformer.statusDescription)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(NothingFont.ui(11)).foregroundStyle(NothingColor.soft)
                }
            }
            Spacer()
            stateControl(model)
        }
        // The window root enables text selection, so row text is
        // selectable by default: a right-click on the name then
        // selects it and shows the system text menu, never this
        // row's menu (QA21 L1). Opt the whole row out, and put the
        // context menu on the row itself so every part of it,
        // name included, offers the model's actions.
        .textSelection(.disabled)
        .contextMenu { modelActions(model) }
    }

    /// The one action list behind both the row context menu and
    /// the Included/Installed pill menus, so a right-click on the
    /// row and a click on the pill always offer the same items.
    /// Removals only set pendingRemove; the confirmation dialog
    /// and the selection reset stay the single removal path.
    @ViewBuilder
    private func modelActions(_ model: ModelInfo) -> some View {
        if state.models.isSelectable(model), !isSelected(model) {
            Button("Select") { select(model) }
        }
        if model.isBuiltIn {
            if isSelected(model) {
                Button("Built-in") {}.disabled(true)
            }
        } else if state.models.downloads.isBundled(model) {
            Button("Show in Finder") { revealModel(model) }
        } else {
            switch state.models.state(for: model) {
            case .installed:
                Button("Show in Finder") { revealModel(model) }
                if state.models.isUserModel(model) {
                    // An imported model is removed whole (entry + file) after
                    // confirmation; deleting only its file would strand the
                    // row until relaunch.
                    Button("Remove Model…", role: .destructive) { pendingRemove = model }
                } else {
                    // A catalog model loses only its download, after the
                    // same confirmation. A selected model hands its role
                    // to the replacement in that same step (QA14 M2).
                    Button("Remove download…", role: .destructive) { pendingRemove = model }
                }
            case .downloading:
                Button("Cancel Download") { state.models.downloads.cancel(model) }
            case .failed:
                Button("Retry") { state.models.downloads.download(model) }
            case .notInstalled:
                Button("Download…") { state.models.downloads.download(model) }
            }
        }
    }

    /// One quiet line instead of a row of pills: how well it hears, how fast it runs, and
    /// whether it is the pick for most people. Full-strength token tints (ready for
    /// strong, alert for a tradeoff) so the line keeps contrast at 10pt.
    private func ratingLine(_ model: ModelInfo) -> some View {
        func tint(_ r: ModelInfo.Rating) -> Color {
            switch r { case .high: NothingColor.ready; case .balanced: NothingColor.soft; case .low: NothingColor.alert }
        }
        return HStack(spacing: 6) {
            Text(model.accuracyRating.accuracyLabel)
                .foregroundStyle(tint(model.accuracyRating))
            Text(",").foregroundStyle(NothingColor.soft)
            Text(model.speedRating.speedLabel)
                .foregroundStyle(tint(model.speedRating))
            if model.recommended {
                Text(",").foregroundStyle(NothingColor.soft)
                Text("Recommended").foregroundStyle(NothingColor.ink)
            }
        }
        .font(NothingFont.mono(10))
        .padding(.top, 1)
    }

    @ViewBuilder
    private func stateControl(_ model: ModelInfo) -> some View {
        if model.isBuiltIn {
            Text("Built-in").font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
        } else if state.models.downloads.isBundled(model) {
            Menu {
                modelActions(model)
            } label: {
                HStack(spacing: 4) {
                    StatusPill(text: String(localized: "Included"), tint: NothingColor.ink)
                    Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(NothingColor.soft)
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .pointerCursor()
        } else {
            switch state.models.state(for: model) {
            case .installed:
                Menu {
                    modelActions(model)
                } label: {
                    HStack(spacing: 4) {
                        StatusPill(text: String(localized: "Installed"), tint: NothingColor.ready)
                        Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(NothingColor.soft)
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .pointerCursor()
            case .downloading(let progress):
                HStack(spacing: 6) {
                    ProgressView(value: progress).frame(width: 70)
                    Button { state.models.downloads.cancel(model) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(NothingColor.soft)
                        .pointerCursor()
                }
            case .failed(let message):
                VStack(alignment: .trailing, spacing: 2) {
                    Button("Retry") { state.models.downloads.download(model) }.buttonStyle(FlatSmallButtonStyle())
                    Text(message).font(NothingFont.mono(10)).foregroundStyle(NothingColor.alert).lineLimit(1)
                }
            case .notInstalled:
                // Icon only: the size already lives in the row's meta line on the left, so the
                // button carries no text at all - every row's control is identical.
                Button {
                    state.models.downloads.download(model)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .buttonStyle(FlatSmallButtonStyle())
                .help("Download \(model.displayName) (\(model.sizeDescription))").accessibilityLabel("Download \(model.displayName) (\(model.sizeDescription))")
            }
        }
    }

    private func revealModel(_ model: ModelInfo) {
        if let url = state.models.downloads.localURL(for: model) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func isSelected(_ model: ModelInfo) -> Bool {
        model.kind == .speech
            ? state.settings.selectedSpeechModelID == model.id
            : state.settings.selectedLanguageModelID == model.id
    }

    private func select(_ model: ModelInfo) {
        if model.kind == .speech {
            state.settings.selectedSpeechModelID = model.id
        } else {
            state.settings.selectedLanguageModelID = model.id
        }
    }

    /// A small heading inside "Your defaults" naming what a model is FOR, so someone who
    /// has never heard of Whisper still knows which row does what.
    private func roleLabel(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(NothingFont.ui(12.5, weight: .semibold)).foregroundStyle(NothingColor.ink)
            Text(subtitle).font(NothingFont.ui(11)).foregroundStyle(NothingColor.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stars(_ count: Int, lit: Bool = false) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { i in
                Image(systemName: i < count ? "star.fill" : "star")
                    .font(.system(size: 7))
                    .foregroundStyle(lit ? NothingColor.ink : NothingColor.soft)
            }
        }
        .contentShape(Rectangle())
    }

    private var localeOptions: [(String, String)] {
        let current = Locale.current
        var options: [(String, String)] = [("auto", String(localized: "Auto-detect language"))]

        var seenIDs = Set<String>()
        var allIDs: [String] = []
        for locID in ModeDetailView.supportedLocales {
            let id = Locale(identifier: locID).identifier(.bcp47)
            if seenIDs.insert(id).inserted { allIDs.append(id) }
        }

        let mapped = allIDs.map { id -> (String, String) in
            let name = current.localizedString(forIdentifier: id) ?? id
            return (id, name)
        }
        .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }

        options.append(contentsOf: mapped)

        let stored = state.settings.localeIdentifier
        if options.contains(where: { $0.0 == stored }) { return options }
        // The stored value is the system form ("en_US") while the list uses BCP 47 ("en-US"):
        // the same language twice, once at the bottom. Give the listed row the stored tag
        // instead, so the picker shows one row and selects it.
        let storedBCP = Locale(identifier: stored).identifier(.bcp47)
        if let i = options.firstIndex(where: { $0.0 == storedBCP }) {
            options[i] = (stored, options[i].1)
            return options
        }
        let customName = stored == "auto" ? String(localized: "Auto-detect language") : (current.localizedString(forIdentifier: stored) ?? stored)
        return options + [(stored, customName)]
    }
}

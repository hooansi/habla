import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Return/Space on the list opens the selected mode. Kept apart from the
/// list chain: the compiler times out type-checking it inline.
private struct ModesKeyboardSelection: ViewModifier {
    @Binding var selectedModeID: UUID?
    @Binding var path: [UUID]

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.return, .space]) { _ in
                guard let selectedModeID, path.last != selectedModeID else { return .ignored }
                path.append(selectedModeID)
                self.selectedModeID = nil
                return .handled
            }
            .onChange(of: path) { newPath in
                if !newPath.isEmpty { selectedModeID = nil }
            }
    }
}

/// The Modes pathway: a list of modes in the middle pane; selecting one pushes its editor.
/// New / Import / Restore live in the action bar above the list, not the app-wide sidebar.
struct ModesView: View {
    @Environment(AppState.self) private var state
    @Binding var path: [UUID]
    /// The mode awaiting delete confirmation, with its name in the dialog.
    @State private var modeToDelete: Mode?
    @State private var confirmRestoreBuiltIns = false
    /// Keyboard selection. Without a binding the list ignores arrow keys, and
    /// Return/Space on a selected plain-button row does nothing. Mouse clicks
    /// still go through the row buttons; toggle clicks only move selection.
    @State private var selectedModeID: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            // Above the list, not a List inset: an inset shows a blank bar at first visit.
            VStack(spacing: 0) {
                modesActionBar
            List(selection: $selectedModeID) {
                if let message = state.modeStore.validationMessage {
                    Section {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12)).foregroundStyle(NothingColor.alert)
                            Text(message)
                                .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .flatCardSurface()
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 5, trailing: 12))
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        @Bindable var settings = state.settings
                        Toggle("Post-transcription analysis", isOn: $settings.aiCleanupEnabled)
                            .toggleStyle(.switch).controlSize(.small)
                            .font(NothingFont.ui(13.5, weight: .medium))
                            .foregroundStyle(NothingColor.ink)
                        if settings.aiCleanupEnabled {
                            Text("Modes, Auto, and AI cleanup run after each transcription.")
                                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Off: every dictation is typed exactly as spoken, the fastest path. No AI stage runs.")
                                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .flatCardSurface()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 5, trailing: 12))
                }
                if !state.settings.aiCleanupEnabled {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 7) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 13)).foregroundStyle(NothingColor.alert)
                                Text("Post-transcription analysis is off")
                                    .font(NothingFont.ui(13.5, weight: .semibold))
                                    .foregroundStyle(NothingColor.ink)
                            }
                            Text("Modes don't run right now - every dictation is typed exactly as spoken, the fastest path. You can still edit modes here so they're ready. Turn analysis on to use them.")
                                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Turn On Post-transcription Analysis") {
                                state.settings.aiCleanupEnabled = true
                            }
                            .buttonStyle(FlatSmallButtonStyle())
                        }
                        .padding(12)
                        .flatCardSurface()
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 5, trailing: 12))
                    }
                }
                Section {
                    HStack(spacing: 7) {
                        Image(systemName: "hand.tap.fill").font(.system(size: 11)).foregroundStyle(NothingColor.faint)
                        Text("Click a mode to edit it. Right-click a mode for Move, Duplicate, and more.")
                            .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 4)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
                }
                Section {
                    autoModeRow
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                }
                // ONE flat list, no categories: drag any mode anywhere; the switcher digits
                // renumber automatically because they simply follow this order.
                Section {
                    ForEach(state.modeStore.allModes) { modeRow($0) }
                        .onMove { source, destination in
                            state.modeStore.moveModes(fromOffsets: source, toOffset: destination)
                        }
                }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .animatedListChanges(value: state.modeStore.allModes.map(\.id))
                // Breathing room under the last row; row insets alone left it
                // flush with the window edge.
                .contentMargins(.bottom, 24, for: .scrollContent)
                .modifier(ModesKeyboardSelection(selectedModeID: $selectedModeID, path: $path))
            }
                .navigationDestination(for: UUID.self) { id in
                if let mode = state.modeStore.mode(withID: id) {
                    ModeDetailView(mode: mode, onSelect: { path = [$0] })
                } else if id == BuiltInModes.auto.id {
                    // Auto isn't stored until first edited; hand the editor the built-in
                    // definition (ModeStore.update adopts it on the first change).
                    ModeDetailView(mode: BuiltInModes.auto, onSelect: { path = [$0] })
                } else {
                    // The path points at a mode that no longer exists (deleted elsewhere, or
                    // an undo removed it). Drop the dead entry and land back on the mode list;
                    // never leave the user on this placeholder.
                    ContentUnavailableView("Mode not found", systemImage: "questionmark.circle")
                        .task { path.removeAll { $0 == id } }
                }
            }
        }
        .confirmationDialog("Delete this mode?", isPresented: Binding(
            get: { modeToDelete != nil },
            set: { if !$0 { modeToDelete = nil } }),
            titleVisibility: .visible, presenting: modeToDelete) { mode in
            Button("Delete Mode", role: .destructive) { delete(mode) }
            Button("Cancel", role: .cancel) {}
        } message: { mode in
            Text("\u{201C}\(mode.name)\u{201D}, its prompt, and its settings will be deleted. Undo brings it back until you make another mode change.")
        }
        .confirmationDialog("Restore built-in modes to defaults?", isPresented: $confirmRestoreBuiltIns, titleVisibility: .visible) {
            Button("Restore Built-in Modes", role: .destructive) { state.modeStore.restoreBuiltIns() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every built-in mode goes back to its shipped prompt and settings. Custom modes stay as they are.")
        }
    }

    /// Undo and New / Import / Restore, pinned above the list. In-content on
    /// purpose: window-toolbar items do not render reliably in this shell
    /// (items in the nested stack never arrive; root items vanish on windows
    /// recreated by the welcome swap), so the pane carries its own actions.
    private var modesActionBar: some View {
        HStack(spacing: 8) {
            Spacer()
            Button {
                state.modeStore.undoLastChange()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableHover()
            .foregroundStyle(NothingColor.soft)
            .disabled(!state.modeStore.canUndo)
            .help("Undo the last mode change (rename, prompt edit, reorder, delete)")
            .accessibilityLabel("Undo the last mode change (rename, prompt edit, reorder, delete)")
            Menu {
                Button("New Mode") { newMode() }
                Button("Import Mode…") { importMode() }
                Divider()
                Button("Restore Built-in Modes") { confirmRestoreBuiltIns = true }
            } label: {
                Image(systemName: "plus")
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .pointerCursor()
            .foregroundStyle(NothingColor.soft)
            .help("Add or restore modes")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(NothingColor.ground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
        }
    }

    /// Auto mode lives at the top of the mode list, whether it's on or off. Turning it on gives
    /// it slot 1 in every switcher; turning it off removes it from switchers but never from here.
    private var autoModeRow: some View {
        @Bindable var settings = state.settings
        // A plain button like every other mode row: Auto opens in the editor too. The toggle
        // still flips it on/off without navigating. (Not NavigationLink: in this
        // shell its tap never fires - the row only selects. The stack path is the
        // one reliable route, and the action-bar New Mode push uses it too.)
        return Button { path.append(BuiltInModes.auto.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.sparkles")
                    .font(.system(size: 15)).foregroundStyle(NothingColor.soft).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto")
                        .font(NothingFont.ui(13.5, weight: .semibold))
                        .foregroundStyle(NothingColor.ink)
                    Text(settings.autoContextMode
                         ? "On. It's slot 1 in the mode switcher; press 1 mid-dictation to use it, 2-9 to override once."
                         : "Off. Turn it on to let the app read each dictation and pick the right mode by itself.")
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Auto mode", isOn: $settings.autoContextMode)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .analysisGated(state)
                    .onChange(of: settings.autoContextMode) { state.controller.refreshActiveMode() }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(NothingColor.faint)
            }
            .padding(10)
            .flatCardSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableHover()
        .tag(BuiltInModes.auto.id)
    }

    private func modeRow(_ mode: Mode) -> some View {
        let isActive = mode.id == BuiltInModes.effectiveModeID(
            activeID: state.settings.activeModeID, autoContextMode: state.settings.autoContextMode)
        // The digit this mode answers to while dictating (press 1-9 mid-sentence) - shown
        // right on the row so the numbering is never a mystery.
        let digit = state.settings.digitModeSwitching
            ? state.controller.switchableModes.prefix(9).firstIndex(where: { $0.id == mode.id }).map { $0 + 1 }
            : nil
        return Button { path.append(mode.id) } label: {
            HStack(spacing: 10) {
                IconBadge(symbol: mode.iconSystemName,
                          tint: isActive ? NothingColor.ready : NothingColor.soft, size: 26)
                // The dictation digit sits right after the icon, before the name.
                if let digit {
                    Text("\(digit)")
                        .font(NothingFont.mono(10, weight: .semibold))
                        .foregroundStyle(NothingColor.soft)
                        .frame(width: 18, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(NothingColor.cardAlt))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(NothingColor.lineSoft, lineWidth: 1))
                        .help("Press \(digit) while dictating to switch to this mode")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.name)
                        .font(NothingFont.ui(13.5, weight: .medium))
                        .foregroundStyle(NothingColor.ink)
                        .lineLimit(1)
                    Text(mode.usesAI ? "AI cleanup" : "Verbatim")
                        .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                }
                Spacer(minLength: 6)
                if isActive {
                    StatusPill(text: String(localized: "Current"), tint: NothingColor.ready)
                        .accessibilityLabel("Current mode")
                }
                // AI cleanup, right on the row: one click to make any mode verbatim and
                // back - no digging into the editor to get the raw transcript.
                Toggle("", isOn: Binding(
                    get: { mode.usesAI },
                    set: { on in
                        var updated = mode
                        updated.usesAI = on
                        state.modeStore.update(updated)
                    }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .analysisGated(state)
                    .help(mode.usesAI ? "AI cleanup is on. Switch off to type your words exactly as spoken."
                                      : "Verbatim. Switch on to clean up the transcript with AI.")
                    .accessibilityLabel("AI cleanup for \(mode.name)")
                // Obvious "editable" affordance.
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(NothingColor.faint)
            }
            .padding(10)
            .flatCardSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clickableHover()
        .tag(mode.id)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
        .contextMenu {
            if !isActive {
                Button("Use This Mode") { state.controller.selectMode(mode) }
            }
            Button("Move Up") { state.modeStore.move(mode, up: true) }
            Button("Move Down") { state.modeStore.move(mode, up: false) }
            Divider()
            Button("Duplicate") { let copy = state.modeStore.duplicate(mode); path = [copy.id] }
            Button("Export Mode…") { export(mode) }
            Divider()
            if BuiltInModes.isBuiltIn(mode.id) {
                Button("Reset to Default") { state.modeStore.resetToDefault(mode) }
            } else {
                Button("Delete", role: .destructive) { modeToDelete = mode }
            }
        }
    }

    // MARK: Actions

    private func newMode() {
        let mode = Mode(name: String(localized: "New Mode"), iconSystemName: "wand.and.stars",
                        summary: "", usesAI: true, instructions: "", isBuiltIn: false)
        state.modeStore.addCustomMode(mode)
        path = [mode.id]
    }

    private func delete(_ mode: Mode) {
        // Resolve the landing spot before the store changes: the fallback sibling replaces the
        // deleted entry in the path, so the editor never points at a mode that is gone.
        let newPath = state.modeStore.pathAfterDeleting(mode.id, in: path)
        let fallback = state.modeStore.fallbackModeID(afterDeleting: mode.id)
        state.modeStore.delete(mode)
        state.settings.perAppModeOverrides = state.settings.perAppModeOverrides.filter { $0.value != mode.id }
        if state.settings.activeModeID == mode.id, let fallback {
            state.settings.activeModeID = fallback
        }
        path = newPath
    }

    private func export(_ mode: Mode) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(mode.name).hablamode.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModalInFront() == .OK, let url = panel.url,
              let data = try? JSONEncoder().encode(mode) else { return }
        try? data.write(to: url)
    }

    private func importMode() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModalInFront() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              var mode = try? JSONDecoder().decode(Mode.self, from: data) else { return }
        mode.id = UUID()
        mode.isBuiltIn = false
        state.modeStore.addCustomMode(mode)
        path = [mode.id]
    }
}

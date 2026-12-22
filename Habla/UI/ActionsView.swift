import SwiftUI

/// Editor for AI Actions - the one-shot rewrites you run on selected text in any app. Ships a
/// set of defaults; each is editable and you can add your own. Triggered by the AI Actions
/// shortcut set in Settings.
struct ActionsView: View {
    @Environment(AppState.self) private var state
    /// The action awaiting delete confirmation, with its name in the dialog.
    @State private var pendingDelete: AIAction?
    @State private var confirmRestore = false
    /// Actions whose Instructions editor is open. The DisclosureGroup label
    /// only toggled from the chevron, so the header is a plain Button that
    /// owns the whole row instead.
    @State private var expandedActions: Set<UUID> = []

    private let icons = ["wand.and.stars", "sparkles", "checkmark.circle", "scissors", "briefcase",
                         "face.smiling", "list.bullet", "globe", "text.line.first.and.arrowtriangle.forward",
                         "bubble.left.and.bubble.right", "doc.text", "pencil"]

    var body: some View {
        SettingsPage {
            Text("AI Actions rewrite whatever text you've selected in any app: improve it, fix grammar, make it shorter, summarize, translate - all entirely on device. Run them from any app: select your text, open the menu bar, and hit Regenerate; you'll see these actions there. They also work on the Utility page.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft).fixedSize(horizontal: false, vertical: true)

            if let message = state.actions.validationMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(NothingColor.alert)
                    Text(message)
                        .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CardSection("Where to run them") {
                Caption("Run these on any text from the Utility page. To rewrite SELECTED text in another app, use the menu bar's Regenerate menu and pick a mode.")
            }

            ForEach(state.actions.actions) { action in
                card(action).transition(.opacity)
            }
            .animatedListChanges(value: state.actions.actions.map(\.id))

            HStack {
                Button { _ = state.actions.add() } label: { Label("New Action", systemImage: "plus") }
                    .buttonStyle(FlatSmallButtonStyle())
                Spacer()
                Button("Restore Defaults") { confirmRestore = true }
                    .buttonStyle(FlatSmallButtonStyle())
            }
        }
        .confirmationDialog("Delete this AI action?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible, presenting: pendingDelete) { action in
            Button("Delete \(action.name)", role: .destructive) { state.actions.delete(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text("\u{201C}\(action.name)\u{201D} and its instructions will be deleted. You can add a new action with the same prompt any time.")
        }
        .confirmationDialog("Restore the default AI actions?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) { state.actions.restoreDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every custom action will be deleted and the list will go back to the shipped defaults. Edits to default actions reset too.")
        }
    }

    private func card(_ action: AIAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Icon", selection: iconBinding(action)) {
                    ForEach(icons, id: \.self) { Image(systemName: $0).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 70)
                TextField("Name", text: nameBinding(action))
                    .textFieldStyle(.plain).font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                Spacer()
                Button { pendingDelete = action } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(NothingColor.faint).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help("Delete action")
                .accessibilityLabel("Delete \(action.name)")
            }
            Caption(verbatim: (current(action) ?? action).cardSubtitle)
            Button {
                if expandedActions.contains(action.id) { expandedActions.remove(action.id) }
                else { expandedActions.insert(action.id) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expandedActions.contains(action.id) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Instructions")
                    Spacer()
                }
                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableHover()
            .accessibilityLabel(expandedActions.contains(action.id)
                                ? "Hide instructions for \(action.name)"
                                : "Show instructions for \(action.name)")
            if expandedActions.contains(action.id) {
                TextEditor(text: instructionsBinding(action))
                    .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                    .editorBox(minHeight: 90)
                    .padding(.top, 4)
            }
        }
        .padding(Metrics.cardPad)
        .flatCardSurface()
    }

    // MARK: Bindings

    private func current(_ action: AIAction) -> AIAction? { state.actions.action(withID: action.id) }

    private func nameBinding(_ action: AIAction) -> Binding<String> {
        Binding(get: { current(action)?.name ?? action.name },
                set: { var a = current(action) ?? action; a.name = $0; state.actions.update(a) })
    }
    private func iconBinding(_ action: AIAction) -> Binding<String> {
        Binding(get: { current(action)?.iconSystemName ?? action.iconSystemName },
                set: { var a = current(action) ?? action; a.iconSystemName = $0; state.actions.update(a) })
    }
    private func instructionsBinding(_ action: AIAction) -> Binding<String> {
        Binding(get: { current(action)?.instructions ?? action.instructions },
                set: { var a = current(action) ?? action; a.instructions = $0; state.actions.update(a) })
    }
}

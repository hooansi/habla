import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension UTType {
    /// The commands export format: JSON content under its own extension,
    /// so the save panel promise and the written file agree.
    static let hablaCommands = UTType(filenameExtension: "hablacommands", conformingTo: .json) ?? .json
}

/// Editor for spoken insert commands: three categories (Snippets, Punctuation, Emoji) of trigger -> output
/// substitutions that run as you dictate. Same idea as the dictionary system, but purpose-built
/// for dropping in symbols. Everything is editable and there's a master on/off switch.
struct CommandsView: View {
    @Environment(AppState.self) private var state
    @State private var category: CommandCategory = .snippet
    @State private var emojiTarget: UUID?
    @State private var searchText = ""
    /// The command awaiting delete confirmation, with its trigger in the dialog.
    @State private var pendingDelete: SpokenCommand?
    @State private var confirmRestore = false

    var body: some View {
        SettingsPage {
            Text("Voice commands turn specific spoken inputs into a customizable replacement. Say a trigger phrase and it becomes punctuation or a custom input. Edit any trigger to whatever feels natural, like shortening \"exclamation point\" to just \"exclamation\".")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft).fixedSize(horizontal: false, vertical: true)

            Toggle("Enable voice commands", isOn: commandsEnabled).toggleStyle(.switch).controlSize(.small)
                .font(NothingFont.ui(13.5, weight: .medium)).foregroundStyle(NothingColor.ink)
            Toggle("Require the word \u{201C}insert\u{201D} before a command", isOn: requirePrefix)
                .toggleStyle(.switch).controlSize(.small)
                .font(NothingFont.ui(13.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                .disabled(!state.commands.isEnabled)
            if state.commands.requireInsertPrefix {
                SubOptions {
                    Caption("Say \u{201C}insert period\u{201D} instead of just \u{201C}period\u{201D}, so commands never replace normal speech by accident.")
                }
            }

            HStack(spacing: 8) {
                ForEach(CommandCategory.allCases) { cat in
                    FlatChip(label: cat.label, selected: category == cat, icon: cat.icon) { category = cat; searchText = "" }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Any category change clears the search (chips, suggestion taps),
            // so a query never hides the rows of the new category.
            .onChange(of: category) { searchText = "" }

            SearchField(text: $searchText, prompt: String(localized: "Search \(category.label.lowercased()) commands"))

            if let message = state.commands.validationMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(NothingColor.alert)
                    Text(message)
                        .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            commandList
                .opacity(state.commands.isEnabled ? 1 : 0.45)
                .disabled(!state.commands.isEnabled)

            HStack {
                Button { _ = state.commands.add(category: category) } label: {
                    Label("Add \(category.label)", systemImage: "plus")
                }
                .buttonStyle(FlatSmallButtonStyle())
                Spacer()
                Button("Export All…") { exportCommands() }.buttonStyle(FlatSmallButtonStyle())
                Button("Import…") { importCommands() }.buttonStyle(FlatSmallButtonStyle())
                Button("Restore Defaults") { confirmRestore = true }
                    .buttonStyle(FlatSmallButtonStyle())
            }
            .disabled(!state.commands.isEnabled)

            personalSuggestions   // suggestions live at the BOTTOM now
        }
        .confirmationDialog("Delete this voice command?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible, presenting: pendingDelete) { command in
            Button("Delete", role: .destructive) { state.commands.delete(command) }
            Button("Cancel", role: .cancel) {}
        } message: { command in
            Text("\u{201C}\(commandName(command))\u{201D} will be deleted. It will no longer expand while you dictate.")
        }
        .confirmationDialog("Restore the default \(category.label.lowercased()) commands?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) { state.commands.restoreDefaults(for: category) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every \(category.label.lowercased()) command you changed or added will be deleted and replaced with the shipped defaults. Other categories stay as they are.")
        }
    }

    /// The name a delete dialog shows for one command: its first trigger, else its output.
    private func commandName(_ command: SpokenCommand) -> String {
        let trigger = command.triggers.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        if let trigger { return trigger }
        return command.output.isEmpty ? String(localized: "This command") : command.output
    }

    /// Whether one command matches the search query, by any trigger or by
    /// its output. An empty or whitespace-only query matches every row.
    /// Kept as a pure predicate so the live filter is unit-testable (QA5 M2).
    static func commandMatches(_ command: SpokenCommand, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        return command.triggers.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
            || command.output.localizedCaseInsensitiveContains(trimmed)
    }

    /// The rows the search leaves visible, in store order.
    static func filteredCommands(_ all: [SpokenCommand], query: String) -> [SpokenCommand] {
        all.filter { commandMatches($0, query: query) }
    }

    private var commandList: some View {
        let all = state.commands.commands(in: category)
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let items = Self.filteredCommands(all, query: query)
        return LazyVStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                Caption(query.isEmpty
                        ? "No \(category.label.lowercased()) commands yet. Add one below."
                        : "No \(category.label.lowercased()) commands match \u{201C}\(query)\u{201D}.")
            } else {
                HStack(spacing: 8) {
                    Text("Say this (separate alternatives with commas)").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Inserts").frame(width: 80)
                    Text("On").frame(width: 40)
                    Spacer().frame(width: 22)
                }
                .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                ForEach(items) { command in row(command).transition(.opacity) }
                Caption(verbatim: footnote(for: category))
            }
        }
        .animatedListChanges(value: items.map(\.id))
    }

    private func footnote(for category: CommandCategory) -> String {
        switch category {
        case .punctuation:
            return String(localized: "Give one command several phrases, like \u{201C}exclamation point, exclamation, bang\u{201D}. Type \\n in the Inserts box for a line break.")
        case .emoji:
            return String(localized: "Give one emoji several phrases, like \u{201C}fire emoji, flame emoji, lit emoji\u{201D}.")
        case .snippet:
            return String(localized: "Snippets paste whole blocks of text: addresses, sign-offs, links. Live tokens work in the Inserts box: {date}, {time}, and {clipboard}.")
        }
    }

    // MARK: Personal snippet suggestions

    /// One-tap starters for things people dictate constantly: say "insert phone number"
    /// and the real number is typed. Each disappears once a command with that trigger exists.
    private struct Snippet {
        var label: String
        var icon: String
        var trigger: String
        var output: String
    }
    private static let personalSnippets: [Snippet] = [
        Snippet(label: String(localized: "Phone number"), icon: "phone", trigger: "phone number", output: String(localized: "(your number)")),
        Snippet(label: String(localized: "Work email"), icon: "briefcase", trigger: "work email", output: String(localized: "(your work email)")),
        Snippet(label: String(localized: "Personal email"), icon: "envelope", trigger: "personal email", output: String(localized: "(your personal email)")),
        Snippet(label: String(localized: "Home address"), icon: "house", trigger: "home address", output: String(localized: "(your address)")),
        Snippet(label: String(localized: "Website"), icon: "globe", trigger: "website", output: String(localized: "(your website)"))
    ]

    @ViewBuilder
    private var personalSuggestions: some View {
        let existing = Set(state.commands.commands.flatMap { $0.triggers.map { $0.lowercased() } })
        let pending = Self.personalSnippets.filter { !existing.contains($0.trigger) }
        if !pending.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.max").foregroundStyle(NothingColor.soft)
                    Text("Suggestions").font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                }
                Text("Tap one, fill in your real value, and then saying \u{201C}insert phone number\u{201D} types the actual number.")
                    .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
                FlowChips(items: pending.map { snip in
                    ChipItem(id: snip.trigger, label: snip.label, icon: snip.icon) {
                        var command = state.commands.add(category: .snippet)
                        command.triggers = [snip.trigger]
                        command.output = snip.output
                        state.commands.update(command)
                        // Show where it went: switch to the Snippets tab so the new row is visible
                        // instead of the chip just vanishing.
                        category = .snippet
                    }
                })
            }
            .padding(Metrics.cardPad)
            .flatCardSurface()
        }
    }

    private func row(_ command: SpokenCommand) -> some View {
        HStack(spacing: 8) {
            TextField(command.category.triggerPlaceholder, text: triggerBinding(command))
                .textFieldStyle(.plain)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .innerWell(radius: 7)
                .frame(maxWidth: .infinity)
            Image(systemName: "arrow.right").foregroundStyle(NothingColor.faint).font(.system(size: 10))
            TextField("", text: outputBinding(command))
                .textFieldStyle(.plain).accessibilityLabel("Output")
                .padding(.horizontal, 8).padding(.vertical, 4)
                .innerWell(radius: 7)
                .multilineTextAlignment(command.category == .snippet ? .leading : .center)
                // Flexible range, not a fixed width: a narrow page shrinks this field
                // first instead of squeezing the trigger field to nothing.
                .frame(minWidth: 60, idealWidth: command.category == .snippet ? 210 : 74,
                       maxWidth: command.category == .snippet ? 210 : 90)
            if command.category == .emoji {
                Button { emojiTarget = command.id } label: {
                    // Show the command's own emoji. The fixed face hid which emoji a row held.
                    Text(emojiGlyph(command)).font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help("Pick an emoji")
                .popover(isPresented: Binding(get: { emojiTarget == command.id },
                                              set: { if !$0 { emojiTarget = nil } })) {
                    EmojiPickerView { emoji in
                        var updated = current(command) ?? command
                        updated.output = emoji
                        state.commands.update(updated)
                        emojiTarget = nil
                    }
                }
            }
            Toggle("Enabled", isOn: enabledBinding(command))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().frame(width: 40)
            Button { pendingDelete = command } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(NothingColor.faint).frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableHover()
            .frame(width: 22)
            .help("Delete")
            .accessibilityLabel("Delete command")
        }
    }

    // MARK: Export / import the whole command set (user preset for commands)

    /// What the export panel promises and what lands on disk.
    static let exportFileName = "Habla Commands.hablacommands"

    private func exportCommands() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.exportFileName
        panel.allowedContentTypes = [.hablaCommands]
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        let snapshot = CommandStore.Snapshot(isEnabled: state.commands.isEnabled,
                                             requireInsertPrefix: state.commands.requireInsertPrefix,
                                             commands: state.commands.commands)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url) }
    }

    private func importCommands() {
        let panel = NSOpenPanel()
        // Legacy exports carry a plain .json extension; keep accepting them.
        panel.allowedContentTypes = [.hablaCommands, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModalInFront() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(CommandStore.Snapshot.self, from: data) else { return }
        state.commands.replaceAll(with: snapshot)
    }

    // MARK: Bindings

    private var commandsEnabled: Binding<Bool> {
        Binding(get: { state.commands.isEnabled }, set: { state.commands.isEnabled = $0 })
    }

    private var requirePrefix: Binding<Bool> {
        Binding(get: { state.commands.requireInsertPrefix }, set: { state.commands.requireInsertPrefix = $0 })
    }

    private func current(_ command: SpokenCommand) -> SpokenCommand? {
        state.commands.commands.first { $0.id == command.id }
    }

    private func emojiGlyph(_ command: SpokenCommand) -> String {
        let output = current(command)?.output ?? command.output
        return output.isEmpty ? "\u{1F600}" : output
    }

    private func triggerBinding(_ command: SpokenCommand) -> Binding<String> {
        Binding(get: { (current(command)?.triggers ?? command.triggers).joined(separator: ", ") },
                set: { value in
                    var updated = current(command) ?? command
                    updated.triggers = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    state.commands.update(updated)
                })
    }

    private func outputBinding(_ command: SpokenCommand) -> Binding<String> {
        Binding(get: { escape(current(command)?.output ?? command.output) },
                set: { var updated = current(command) ?? command; updated.output = unescape($0); state.commands.update(updated) })
    }

    private func enabledBinding(_ command: SpokenCommand) -> Binding<Bool> {
        Binding(get: { current(command)?.enabled ?? command.enabled },
                set: { state.commands.setEnabled(command, $0) })
    }

    // Show newlines as a typeable "\n" token so they can be edited in a single-line field.
    private func escape(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "\\n") }
    private func unescape(_ text: String) -> String { text.replacingOccurrences(of: "\\n", with: "\n") }
}

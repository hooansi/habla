import SwiftUI
import AppKit

struct VocabularySettingsView: View {
    /// Which target-word folders are open, per dictionary.
    @State private var expandedGroups: Set<String> = []
    @Environment(AppState.self) private var state
    @State private var suggestions: [SmartDictionary.Suggestion] = []
    /// Per-dictionary search: which cards have the field open, and each card's query.
    @State private var searchOpen: Set<UUID> = []
    @State private var dictSearch: [UUID: String] = [:]
    /// Deletes awaiting confirmation. Each dialog names its item before anything goes.
    @State private var dictionaryToDelete: VocabDictionary?
    @State private var replacementToDelete: PendingReplacementDelete?
    @State private var groupToDelete: PendingGroupDelete?

    var body: some View {
        SettingsPage {
            Text("Dictionaries substitute words and phrases detected in transcripts. Use them to fix the spelling of names, casing, and homophones - like turning \"swift ui\" into \"SwiftUI\". Turn a dictionary off to pause it without deleting it.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft).fixedSize(horizontal: false, vertical: true)

            if let message = state.vocabulary.validationMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(NothingColor.alert)
                    Text(message)
                        .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            @Bindable var settings = state.settings
            Toggle("Suggest fixes from my dictations", isOn: $settings.smartDictionary)
                .toggleStyle(.switch).controlSize(.small)
                .font(NothingFont.ui(13.5, weight: .medium)).foregroundStyle(NothingColor.ink)
                .onChange(of: settings.smartDictionary) { refreshSuggestions() }
            Text("Habla notices corrections that keep recurring in your history - a name it always has to re-capitalize, a brand it re-spells - and offers them here as one-click substitutions. This runs entirely on your Mac.")
                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint).fixedSize(horizontal: false, vertical: true)

            if state.settings.smartDictionary, !suggestions.isEmpty {
                suggestionsCard
            }

            ForEach(state.vocabulary.dictionaries) { dict in
                dictionaryCard(dict).transition(.opacity)
            }
            .animatedListChanges(value: state.vocabulary.dictionaries.map(\.id))

            Button {
                _ = state.vocabulary.addDictionary(name: String(localized: "New Dictionary"))
            } label: {
                Label("New Dictionary", systemImage: "plus")
            }
            .buttonStyle(FlatSmallButtonStyle())
        }
        .onAppear { refreshSuggestions() }
        .confirmationDialog("Delete this dictionary?", isPresented: Binding(
            get: { dictionaryToDelete != nil },
            set: { if !$0 { dictionaryToDelete = nil } }),
            titleVisibility: .visible, presenting: dictionaryToDelete) { dict in
            Button("Delete Dictionary", role: .destructive) { deleteDictionaryConfirmed(dict) }
            Button("Cancel", role: .cancel) {}
        } message: { dict in
            Text("Every substitution in \u{201C}\(dict.name)\u{201D} will be deleted. Turn a dictionary off to pause it and keep it.")
        }
        .confirmationDialog("Delete this substitution?", isPresented: Binding(
            get: { replacementToDelete != nil },
            set: { if !$0 { replacementToDelete = nil } }),
            titleVisibility: .visible, presenting: replacementToDelete) { pending in
            Button("Delete", role: .destructive) {
                state.vocabulary.deleteReplacement(pending.replacement, in: pending.dictID)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("\u{201C}\(pending.replacement.from)\u{201D} \u{2192} \u{201C}\(pending.replacement.to)\u{201D} will be deleted from this dictionary.")
        }
        .confirmationDialog("Delete every spelling?", isPresented: Binding(
            get: { groupToDelete != nil },
            set: { if !$0 { groupToDelete = nil } }),
            titleVisibility: .visible, presenting: groupToDelete) { pending in
            Button("Delete \(pending.items.count) Spellings", role: .destructive) {
                for r in pending.items { state.vocabulary.deleteReplacement(r, in: pending.dictID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("All \(pending.items.count) substitutions that lead to \u{201C}\(pending.target)\u{201D} will be deleted from this dictionary.")
        }
    }

    private func deleteDictionaryConfirmed(_ dict: VocabDictionary) {
        state.vocabulary.deleteDictionary(dict)
        // Drop the dictionary from every mode that pinned it, so no mode keeps a dead reference.
        for mode in state.modeStore.modes where mode.dictionaryIDs?.contains(dict.id) == true {
            var updated = mode
            updated.dictionaryIDs?.removeAll { $0 == dict.id }
            state.modeStore.update(updated)
        }
    }

    /// Fixes the app keeps making for you, offered once each as a permanent substitution.
    private var suggestionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(NothingColor.soft)
                Text("Suggested for you").font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                Spacer()
            }
            Text("Corrections that keep happening in your dictations. Add one and it's applied instantly from then on.")
                .font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint).fixedSize(horizontal: false, vertical: true)
            FlatHairline()
            ForEach(suggestions) { s in
                // Suggestion phrases come from transcripts: one line each with
                // an ellipsis, so a long phrase never stretches the row tall.
                HStack(spacing: 8) {
                    Text(s.from).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
                    Image(systemName: "arrow.right").foregroundStyle(NothingColor.faint).font(.system(size: 10))
                    Text(s.to).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
                    Text("\u{00D7}\(s.count)").font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                        .help("Seen \(s.count) times in your history")
                    Button {
                        // Keep the suggestion on screen when the store refuses a duplicate.
                        if state.vocabulary.addReplacement(Replacement(from: s.from, to: s.to)) {
                            SmartDictionary.dismiss(s)
                            suggestions.removeAll { $0.id == s.id }
                        }
                    } label: { Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(NothingColor.ink).frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Add to your first dictionary").accessibilityLabel("Add to your first dictionary")
                        .clickableHover()
                    Button {
                        SmartDictionary.dismiss(s)
                        suggestions.removeAll { $0.id == s.id }
                    } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(NothingColor.faint).frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Don't suggest this again").accessibilityLabel("Don't suggest this again")
                        .clickableHover()
                }
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .transition(.opacity)
            }
        }
        .padding(Metrics.cardPad)
        .flatCardSurface()
        .animatedListChanges(value: suggestions.map(\.id))
    }

    private func refreshSuggestions() {
        guard state.settings.smartDictionary else { suggestions = []; return }
        suggestions = SmartDictionary.suggestions(history: state.history.records,
                                                  vocabulary: state.vocabulary)
    }

    private func dictionaryCard(_ dict: VocabDictionary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "character.book.closed.fill").foregroundStyle(NothingColor.soft)
                TextField("Name", text: nameBinding(dict))
                    .textFieldStyle(.plain).font(NothingFont.ui(14, weight: .semibold)).foregroundStyle(NothingColor.ink)
                Spacer()
                Button {
                    if searchOpen.contains(dict.id) {
                        searchOpen.remove(dict.id)
                        dictSearch[dict.id] = ""
                    } else {
                        searchOpen.insert(dict.id)
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(searchOpen.contains(dict.id) ? NothingColor.ink : NothingColor.faint)
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help("Search this dictionary")
                Toggle("Enabled", isOn: enabledBinding(dict))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().help("Enable this dictionary")
                Menu {
                    Button("Export Dictionary…") { exportDictionary(dict) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Persistence.url("vocabulary.json")])
                    }
                    Divider()
                    Button("Delete Dictionary", role: .destructive) { dictionaryToDelete = dict }
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 13)).foregroundStyle(NothingColor.soft) }
                    .menuStyle(.borderlessButton).fixedSize()
                    .pointerCursor()
            }
            FlatHairline()
            if searchOpen.contains(dict.id) {
                SearchField(text: Binding(get: { dictSearch[dict.id] ?? "" },
                                          set: { dictSearch[dict.id] = $0 }),
                            prompt: String(localized: "Search \(dict.name)"))
            }
            let query = (dictSearch[dict.id] ?? "").trimmingCharacters(in: .whitespaces)
            let visible = query.isEmpty ? dict.replacements : dict.replacements.filter {
                $0.from.localizedCaseInsensitiveContains(query)
                    || $0.to.localizedCaseInsensitiveContains(query)
            }
            if dict.replacements.isEmpty {
                Text("No substitutions yet.").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
            } else if visible.isEmpty {
                Text("No substitutions match \u{201C}\(query)\u{201D}.").font(NothingFont.ui(12)).foregroundStyle(NothingColor.faint)
            } else {
                // Entries that correct to the same word fold into one group ("Habla, 11
                // spellings") so a well-covered name takes one row, not a page. Singletons
                // keep the full editable row.
                ForEach(rows(for: visible), id: \.id) { row in
                    switch row {
                    case .single(let r): singleRow(r, in: dict)
                    case .group(let target, let items): groupRows(target: target, items: items, in: dict)
                    }
                }
                .animatedListChanges(value: visible.map(\.id))
            }
            AddReplacementRow { r in state.vocabulary.addReplacement(r, to: dict.id) }
        }
        .padding(Metrics.cardPad)
        .flatCardSurface()
    }


    /// One list row: either a lone substitution or a folder of spellings for one target.
    private enum ListRow {
        case single(Replacement)
        case group(target: String, items: [Replacement])
        var id: String {
            switch self {
            case .single(let r): return r.id.uuidString
            case .group(let target, _): return "group:" + target.lowercased()
            }
        }
    }

    private func rows(for visible: [Replacement]) -> [ListRow] {
        var byTarget: [String: [Replacement]] = [:]
        for r in visible {
            let key = r.to.trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty else { continue }
            byTarget[key, default: []].append(r)
        }
        var rows: [ListRow] = []
        var emitted = Set<String>()
        for r in visible {
            let key = r.to.trimmingCharacters(in: .whitespaces).lowercased()
            if let items = byTarget[key], items.count >= 2 {
                if emitted.insert(key).inserted { rows.append(.group(target: items[0].to, items: items)) }
            } else {
                rows.append(.single(r))
            }
        }
        return rows
    }

    private func singleRow(_ r: Replacement, in dict: VocabDictionary) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10)).foregroundStyle(NothingColor.faint)
                .help("Drag to reorder - substitutions run top to bottom")
                .draggable(r.id.uuidString)
            TextField("Heard", text: replacementBinding(r, in: dict.id, \.from))
                .textFieldStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(NothingColor.faint).font(.system(size: 10))
            TextField("Replace with", text: replacementBinding(r, in: dict.id, \.to))
                .textFieldStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
            if r.wholeWord { tag(String(localized: "word")) }
            if r.caseSensitive { tag(String(localized: "Aa")) }
            // Sound-alikes: for a name like "Ryleigh", map the common mishearings
            // ("rylee", "reilly"...) to this spelling in one click.
            Button("Generate variations") { AppDelegate.shared?.expandSoundAlikes(for: r.to) }
                .buttonStyle(FlatSmallButtonStyle())
                .help("Ask the on-device model for likely mishearings of \u{201C}\(r.to)\u{201D} and map them to this spelling")
            Button { state.vocabulary.duplicateReplacement(r, in: dict.id) } label: {
                Image(systemName: "plus.square.on.square").foregroundStyle(NothingColor.soft)
            }
            .buttonStyle(.plain)
            .clickableHover()
            .help("Duplicate this substitution").accessibilityLabel("Duplicate this substitution")
            Button { replacementToDelete = PendingReplacementDelete(replacement: r, dictID: dict.id) } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.red).frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickableHover()
            .help("Delete substitution \(r.from) to \(r.to)")
            .accessibilityLabel("Delete substitution \(r.from) to \(r.to)")
        }
        .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
        .contentShape(Rectangle())
        .transition(.opacity)
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first, let draggedID = UUID(uuidString: dragged) else { return false }
            state.vocabulary.moveReplacement(id: draggedID, before: r.id, in: dict.id)
            return true
        }
    }

    /// A folder for one target word: the header carries the word and how many spellings
    /// lead to it; open it to see, edit, add, or remove the spellings one by one.
    private func groupRows(target: String, items: [Replacement], in dict: VocabDictionary) -> some View {
        let key = dict.id.uuidString + "|" + target.lowercased()
        let open = expandedGroups.contains(key)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if open { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(NothingColor.faint)
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Image(systemName: open ? "folder.fill" : "folder").foregroundStyle(NothingColor.soft).font(.system(size: 12))
                        Text(target).font(NothingFont.ui(13, weight: .semibold)).foregroundStyle(NothingColor.ink)
                            .lineLimit(1)
                        Text("\(items.count) spellings").font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help(open ? "Hide the spellings" : "Show the spellings")
                Spacer()
                Button("Generate variations") { AppDelegate.shared?.expandSoundAlikes(for: target) }
                    .buttonStyle(FlatSmallButtonStyle())
                    .help("Ask the on-device model for likely mishearings of \u{201C}\(target)\u{201D} and map them here")
                Button {
                    groupToDelete = PendingGroupDelete(target: target, items: items, dictID: dict.id)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.red).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help("Delete every spelling that leads to \u{201C}\(target)\u{201D}").accessibilityLabel("Delete every spelling that leads to \u{201C}\(target)\u{201D}")
            }
            .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { r in
                        HStack(spacing: 8) {
                            TextField("Heard", text: replacementBinding(r, in: dict.id, \.from))
                                .textFieldStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
                            if r.wholeWord { tag(String(localized: "word")) }
                            if r.caseSensitive { tag(String(localized: "Aa")) }
                            Button { replacementToDelete = PendingReplacementDelete(replacement: r, dictID: dict.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.red).frame(width: 22, height: 22).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .clickableHover()
                            .help("Delete spelling \(r.from) for \(target)")
                            .accessibilityLabel("Delete spelling \(r.from) for \(target)")
                        }
                        .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                        .transition(.opacity)
                    }
                    AddSpellingRow(target: target) { heard in
                        state.vocabulary.addReplacement(Replacement(from: heard, to: target), to: dict.id)
                    }
                }
                .padding(.leading, 22)
                .padding(.top, 2)
                .transition(.opacity)
                .animatedListChanges(value: items.map(\.id))
            }
        }
        .transition(.opacity)
        .animatedListChanges(value: open)
    }

    private func tag(_ t: String) -> some View {
        Text(t).font(NothingFont.mono(10)).foregroundStyle(NothingColor.soft)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(NothingColor.lineSoft, lineWidth: 1))
    }

    private func exportDictionary(_ dict: VocabDictionary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(dict.name).yapdictionary.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModalInFront() == .OK, let url = panel.url,
              let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: url)
    }

    /// Live-edit binding for a substitution's text, keyed by the replacement's stable UUID
    /// (never its position or content), so edits always land on the right entry.
    private func replacementBinding(_ r: Replacement, in dictID: UUID, _ key: WritableKeyPath<Replacement, String>) -> Binding<String> {
        Binding(
            get: {
                state.vocabulary.dictionaries.first { $0.id == dictID }?
                    .replacements.first { $0.id == r.id }?[keyPath: key] ?? r[keyPath: key]
            },
            set: { value in
                guard var cur = state.vocabulary.dictionaries.first(where: { $0.id == dictID })?
                    .replacements.first(where: { $0.id == r.id }) else { return }
                cur[keyPath: key] = value
                state.vocabulary.updateReplacement(cur, in: dictID)
            })
    }

    private func nameBinding(_ dict: VocabDictionary) -> Binding<String> {
        Binding(get: { state.vocabulary.dictionaries.first { $0.id == dict.id }?.name ?? dict.name },
                set: { state.vocabulary.rename(dict, to: $0) })
    }
    private func enabledBinding(_ dict: VocabDictionary) -> Binding<Bool> {
        Binding(get: { state.vocabulary.dictionaries.first { $0.id == dict.id }?.enabled ?? dict.enabled },
                set: { state.vocabulary.setEnabled(dict, $0) })
    }
}

/// One substitution awaiting delete confirmation, with the dictionary that holds it.
private struct PendingReplacementDelete {
    var replacement: Replacement
    var dictID: UUID
}

/// Every spelling for one target word, awaiting delete confirmation as a group.
private struct PendingGroupDelete {
    var target: String
    var items: [Replacement]
    var dictID: UUID
}

struct AddReplacementRow: View {
    /// True when the store took the entry. The fields clear only then.
    let onAdd: (Replacement) -> Bool
    @State private var from = ""
    @State private var to = ""
    @State private var wholeWord = true
    @State private var caseSensitive = false
    @State private var invalid: DraftField?
    @State private var focusField: DraftField?
    @State private var focusSeq = 0

    /// True when the committed Heard text holds a non-space word.
    /// The Add button and the add action read this one predicate.
    static func canAdd(heard: String) -> Bool {
        !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum DraftField: Equatable { case heard, replacement }

    enum DraftSubmit: Equatable {
        case add(heard: String, replacement: String)
        case missing(DraftField)
    }

    static func draftSubmit(heard: String, replacement: String) -> DraftSubmit {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        if !canAdd(heard: heard) { return .missing(.heard) }
        if replacement.isEmpty { return .missing(.replacement) }
        return .add(heard: heard, replacement: replacement)
    }

    var body: some View {
        HStack(spacing: 8) {
            CommittingField(text: $from, prompt: String(localized: "Heard"),
                            onSubmit: submit, focusID: focusField == .heard ? focusSeq : 0)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .innerWell(radius: 7)
                .overlay(invalidStroke(.heard))
            Image(systemName: "arrow.right").foregroundStyle(NothingColor.faint).font(.system(size: 10))
            CommittingField(text: $to, prompt: String(localized: "Replace with"),
                            onSubmit: submit, focusID: focusField == .replacement ? focusSeq : 0)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .innerWell(radius: 7)
                .overlay(invalidStroke(.replacement))
            Toggle("Whole word", isOn: $wholeWord).toggleStyle(.checkbox).controlSize(.small)
            Toggle("Case", isOn: $caseSensitive).toggleStyle(.checkbox).controlSize(.small)
            Button("Add", action: submit)
                .buttonStyle(FlatSmallButtonStyle())
                .disabled(!Self.canAdd(heard: from))
        }
        .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
        .onChange(of: from) { _, _ in invalid = nil }
        .onChange(of: to) { _, _ in invalid = nil }
    }

    private func invalidStroke(_ field: DraftField) -> some View {
        let marked = invalid == field
        return RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(marked ? NothingColor.alert : Color.clear, lineWidth: marked ? 1.5 : 0)
    }

    private func submit() {
        switch Self.draftSubmit(heard: from, replacement: to) {
        case .missing(let field):
            NSSound.beep()
            invalid = field
            focusField = field; focusSeq += 1
        case .add(let heard, let replacement):
            if onAdd(Replacement(from: heard, to: replacement, caseSensitive: caseSensitive, wholeWord: wholeWord)) {
                from = ""; to = ""; invalid = nil
                focusField = .heard; focusSeq += 1
            }
        }
    }
}

/// A draft field that commits each text value to its binding. Typing
/// commits through the text-change delegate. An accessibility set
/// commits through the field value override. Both paths write the
/// same binding, so enablement sees each committed value at once.
struct CommittingField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var onSubmit: (() -> Void)?
    var focusID: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CommittingTextField {
        let field = CommittingTextField()
        let coordinator = context.coordinator
        field.stringValue = text
        field.placeholderString = prompt
        field.font = NSFont(name: "Geist-Regular", size: 13) ?? .systemFont(ofSize: 13)
        field.textColor = NSColor(NothingColor.ink)
        field.isBordered = false
        field.drawsBackground = false
        field.setAccessibilityLabel(prompt)
        field.delegate = coordinator
        field.onCommit = { [weak coordinator] value in coordinator?.commit(value) }
        if onSubmit != nil {
            field.target = coordinator
            field.action = #selector(Coordinator.submit(_:))
        }
        return field
    }

    func updateNSView(_ nsView: CommittingTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text { nsView.stringValue = text }
        nsView.placeholderString = prompt
        if onSubmit != nil {
            nsView.target = context.coordinator
            nsView.action = #selector(Coordinator.submit(_:))
        }
        if focusID != context.coordinator.lastFocusID {
            context.coordinator.lastFocusID = focusID
            if focusID > 0 {
                DispatchQueue.main.async {
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommittingField
        var lastFocusID = 0

        init(_ parent: CommittingField) { self.parent = parent }

        func commit(_ value: String) {
            if parent.text != value { parent.text = value }
        }

        func controlTextDidChange(_ notification: Notification) {
            let value = (notification.object as? NSTextField)?.stringValue
                ?? (notification.object as? NSTextView)?.string
            if let value { commit(value) }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            let value = (notification.object as? NSTextField)?.stringValue
                ?? (notification.object as? NSTextView)?.string
            if let value { commit(value) }
        }

        @objc func submit(_ sender: Any?) { parent.onSubmit?() }
    }
}

/// The field behind CommittingField. The accessibility bridge writes
/// a field value through the accessibility value setter. It sends no
/// text-change notification for an unfocused field. This hook commits
/// that same text to the binding through onCommit. A non-text value
/// never commits.
final class CommittingTextField: NSTextField {
    var onCommit: ((String) -> Void)?

    @objc(setAccessibilityValue:) func commitAccessibilityValue(_ value: Any?) {
        if let text = value as? String { onCommit?(text) }
    }
}


/// Inside an open folder: one field to add another heard spelling for the same target.
private struct AddSpellingRow: View {
    let target: String
    /// True when the store took the spelling. The field clears only then.
    let onAdd: (String) -> Bool
    @State private var heard = ""

    var body: some View {
        HStack(spacing: 8) {
            CommittingField(text: $heard, prompt: String(localized: "Add another spelling of \u{201C}\(target)\u{201D}"), onSubmit: add)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .innerWell(radius: 7)
            Button("Add", action: add)
                .buttonStyle(FlatSmallButtonStyle())
                .disabled(heard.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
    }

    private func add() {
        let h = heard.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if onAdd(h) { heard = "" }
    }
}

// MARK: - Suggestion chips

struct ChipItem: Identifiable {
    let id: String
    let label: String
    let icon: String
    let action: () -> Void
}

/// A simple wrapping row of add-chips.
struct FlowChips: View {
    let items: [ChipItem]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)],
                  alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                Button(action: item.action) {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon).font(.system(size: 11)).foregroundStyle(NothingColor.soft)
                        Text(item.label).font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(NothingColor.soft)
                    }
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                        .fill(NothingColor.cardAlt))
                    .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                        .strokeBorder(NothingColor.line, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous))
                }
                .buttonStyle(.plain)
                .clickableHover()
                .help("Add \"\(item.id)\" as a substitution")
            }
        }
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// History: every dictation on the same shared row as Home, with search and
/// filters kept, and Delete with Undo. The row's audio file stays on disk
/// until the undo window closes.
struct HistorySettingsView: View {
    @Environment(AppState.self) private var state
    /// Focus request from the rail search control or Cmd-K. History
    /// clears the flag after use, so a plain visit does not focus
    /// the search field.
    @Binding var focusSearchRequested: Bool
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var dateFilter: DateFilter = .all
    @State private var modeFilter: String?
    @State private var aiOnly = false
    @State private var showStats = false
    /// The record awaiting delete confirmation, with its text in the dialog.
    @State private var recordToDelete: DictationRecord?
    @State private var confirmClearAll = false
    /// Why Export cannot run right now, shown as an alert on click. The button
    /// stays enabled so the click explains instead of doing nothing.
    @State private var emptyExportMessage: String?
    /// The record deleted most recently, held for Undo.
    @State private var pendingDelete: DictationRecord?
    @State private var deleteTask: Task<Void, Never>?
    /// Set by Undo: the list scrolls this record back into view.
    @State private var restoreTargetID: UUID?
    /// Debug-only: the row whose Details open on appear (marketing captures).
    @State private var expandTargetID: UUID?

    enum DateFilter: String, CaseIterable, Identifiable {
        case all = "All", today = "Today", week = "7 days", month = "30 days"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return String(localized: "All")
            case .today: return String(localized: "Today")
            case .week: return String(localized: "7 days")
            case .month: return String(localized: "30 days")
            }
        }
        var cutoff: Date? {
            let cal = Calendar.current
            switch self {
            case .all: return nil
            case .today: return cal.startOfDay(for: Date())
            case .week: return cal.date(byAdding: .day, value: -7, to: Date())
            case .month: return cal.date(byAdding: .day, value: -30, to: Date())
            }
        }
    }

    var body: some View {
        // ONE search+filter pass per render: `results` used to be a computed property read by the
        // filter bar, the list, and the action bar, so the full history scan ran 3-4x per update.
        let results = computeResults()
        return VStack(spacing: 0) {
            filterBar(results: results)
            FlatHairline()
            content(results: results)
            deleteBanner
            FlatHairline()
            actionBar(results: results)
        }
        .animation(.easeOut(duration: 0.18), value: pendingDelete?.id)
        .onAppear { useFocusSearchRequestIfNew() }
        .onChange(of: focusSearchRequested) { _, _ in useFocusSearchRequestIfNew() }
        .onReceive(NotificationCenter.default.publisher(for: .init("yapDebugHistoryExpand"))) { _ in
            expandTargetID = results.first?.id
        }
        // Leaving the page settles a pending delete: the banner goes away
        // with this view, so Undo must not outlive it (and Clear All must
        // never resurrect a record through it).
        .onDisappear { commitPending() }
        .sheet(isPresented: $showStats) { StatsView().environment(state) }
        .confirmationDialog("Delete this dictation?", isPresented: Binding(
            get: { recordToDelete != nil },
            set: { if !$0 { recordToDelete = nil } }),
            titleVisibility: .visible, presenting: recordToDelete) { record in
            Button("Delete", role: .destructive) { delete(record) }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text(Self.deleteConfirmationMessage(preview: previewText(record)))
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { clearAllConfirmed() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All \(state.history.records.count) dictations and their saved audio will be deleted. This cannot be undone.")
        }
        .alert("Nothing to export yet",
               isPresented: Binding(get: { emptyExportMessage != nil },
                                    set: { if !$0 { emptyExportMessage = nil } })) {
            Button("OK") { emptyExportMessage = nil }
        } message: {
            Text(emptyExportMessage ?? "")
        }
    }

    /// Use a new focus request. Clear the request first. Set
    /// focus on the next run loop turn, after the field exists.
    private func useFocusSearchRequestIfNew() {
        guard focusSearchRequested else { return }
        DispatchQueue.main.async {
            focusSearchRequested = false
            searchFocused = true
        }
    }

    /// The delete dialog's outcome line. Future tense: the record
    /// still exists while the dialog shows, and Undo opens only
    /// after the destructive button runs (QA8 L4).
    static func deleteConfirmationMessage(preview: String) -> String {
        String(localized: "\u{201C}\(preview)\u{201D} will be deleted. You can undo for a few seconds after you confirm.")
    }

    /// Short preview of one record for the delete dialog, capped at 80 characters.
    private func previewText(_ record: DictationRecord) -> String {
        let text = record.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 80 else { return text }
        return String(text.prefix(80)) + "\u{2026}"
    }

    private func clearAllConfirmed() {
        // Settle any pending delete first, or its Undo would resurrect one record right after the clear.
        commitPending()
        state.history.clear()
    }

    // MARK: Filter bar

    private func filterBar(results: [DictationRecord]) -> some View {
        VStack(spacing: 10) {
            searchRow(resultCount: results.count)
            HStack(spacing: 8) {
                ForEach(DateFilter.allCases) { filter in
                    FlatChip(label: filter.label, selected: dateFilter == filter) { dateFilter = filter }
                }

                Menu {
                    Button("All modes") { modeFilter = nil }
                    Divider()
                    ForEach(distinctModes, id: \.self) { name in
                        Button { modeFilter = name } label: {
                            Label(name, systemImage: modeFilter == name ? "checkmark" : "")
                        }
                    }
                } label: {
                    FlatChip(label: modeFilter ?? String(localized: "All modes"),
                             selected: modeFilter != nil)
                }
                // The label is a user mode name: cap it so a long one
                // truncates instead of pushing the other chips out.
                .menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 200)
                .accessibilityLabel(String(localized: "Filter by mode"))
                .accessibilityValue(modeFilter ?? String(localized: "All modes"))

                FlatChip(label: String(localized: "AI only"), selected: aiOnly) { aiOnly.toggle() }

                Spacer()

                if hasActiveFilters {
                    Button("Clear filters") { clearFilters() }
                        .buttonStyle(.plain)
                        .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func searchRow(resultCount: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(NothingColor.soft)
                TextField("Search text, mode, or app", text: $query)
                    .focused($searchFocused)
                    .textFieldStyle(.plain)
                    .font(NothingFont.ui(13))
                    .foregroundStyle(NothingColor.ink)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark").foregroundStyle(NothingColor.soft)
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }.accessibilityLabel("Clear search")
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button).fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button)
                .strokeBorder(NothingColor.line, lineWidth: 1))
            Spacer()
            Text("\(resultCount) of \(state.history.records.count)")
                .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.soft).monospacedDigit()
            Button { showStats = true } label: {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 12))
            }
            .buttonStyle(FlatSmallButtonStyle())
            .help("Statistics and insights").accessibilityLabel("Statistics and insights")
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(results: [DictationRecord]) -> some View {
        if results.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: state.history.records.isEmpty ? "clock" : "magnifyingglass")
                    .font(.largeTitle).foregroundStyle(NothingColor.faint)
                Text(state.history.records.isEmpty ? "Your dictations will appear here." : "No matches for these filters.")
                    .font(NothingFont.ui(13.5)).foregroundStyle(NothingColor.soft)
                if !state.history.records.isEmpty && hasActiveFilters {
                    Button("Clear filters") { clearFilters() }
                        .buttonStyle(FlatSmallButtonStyle()).controlSize(.small)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(results) { record in
                        DictationRow(record: record,
                                     context: .history(onDelete: { recordToDelete = record },
                                                       expanded: record.id == expandTargetID))
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .animatedListChanges(value: results.map(\.id))
                // Undo reinserts the row above the viewport when the deleted
                // row had scrolled the list; bring it back into view.
                .onChange(of: restoreTargetID) { _, target in
                    guard let target else { return }
                    // Defer one runloop: the restored row must be in the
                    // laid-out list before scrollTo can find it. Unanimated,
                    // with one retry: animated scrollTo in a List is
                    // unreliable on macOS.
                    DispatchQueue.main.async {
                        proxy.scrollTo(target, anchor: .top)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    // MARK: Delete with Undo

    @ViewBuilder
    private var deleteBanner: some View {
        if pendingDelete != nil {
            HStack(spacing: 10) {
                Text(String(localized: "Dictation deleted"))
                    .font(NothingFont.ui(12.5)).foregroundStyle(NothingColor.soft)
                Spacer()
                Button(String(localized: "Undo")) { undoDelete() }
                    .buttonStyle(FlatSmallButtonStyle())
                Button { commitPending() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(NothingColor.faint)
                .accessibilityLabel(String(localized: "Dismiss"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(NothingColor.cardAlt)
            .transition(.opacity)
        }
    }

    private func delete(_ record: DictationRecord) {
        // A second delete settles the first: only the newest waits for Undo.
        commitPending()
        if HistoryAudioPlayer.shared.playingID == record.id {
            HistoryAudioPlayer.shared.stop()
        }
        guard let removed = state.history.removeKeepingAudio(record) else { return }
        pendingDelete = removed
        deleteTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            commitPending()
        }
    }

    private func undoDelete() {
        deleteTask?.cancel(); deleteTask = nil
        if let pending = pendingDelete {
            state.history.restore(pending)
            restoreTargetID = pending.id
        }
        pendingDelete = nil
    }

    private func commitPending() {
        deleteTask?.cancel(); deleteTask = nil
        if let pending = pendingDelete { state.history.commitDelete(pending) }
        pendingDelete = nil
    }

    // MARK: Action bar

    private func actionBar(results: [DictationRecord]) -> some View {
        HStack(spacing: 8) {
            Button {
                NotificationCenter.default.post(name: .yapTranscribeFile, object: nil)
            } label: { Label("Transcribe File", systemImage: "waveform.badge.magnifyingglass") }
                .buttonStyle(FlatSmallButtonStyle())
            Spacer()
            Button("Export…") { export() }
                .buttonStyle(FlatSmallButtonStyle())
                .help(Self.exportHelpText(resultCount: results.count,
                                          exportableCount: Self.exportableRecords(results).count))
            Button("Clear All") { confirmClearAll = true }
                .buttonStyle(FlatSmallButtonStyle(destructive: true))
                .disabled(state.history.records.isEmpty)
        }
        .padding(10)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            FolderCaption(prefix: String(localized: "History lives on your Mac in the app's "),
                          linkText: String(localized: "data folder"),
                          url: Persistence.url("history.json"),
                          suffix: String(localized: "."))
                .padding(.horizontal, 10).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Filtering

    private func computeResults() -> [DictationRecord] {
        var results = state.history.search(query)
        if let cutoff = dateFilter.cutoff { results = results.filter { $0.date >= cutoff } }
        if let mode = modeFilter { results = results.filter { $0.modeName == mode } }
        if aiOnly { results = results.filter { $0.usedAI } }
        return results
    }

    private var distinctModes: [String] {
        Array(Set(state.history.records.map(\.modeName))).sorted()
    }

    private var hasActiveFilters: Bool {
        !query.isEmpty || dateFilter != .all || modeFilter != nil || aiOnly
    }

    private func clearFilters() {
        query = ""; dateFilter = .all; modeFilter = nil; aiOnly = false
    }

    /// The rows an export carries: delivered dictations only.
    /// Cancelled rows archive in History for diagnosis. They add
    /// blank sections to a user export, so the export skips them.
    /// Every other row keeps its place and its byte format.
    static func exportableRecords(_ records: [DictationRecord]) -> [DictationRecord] {
        records.filter(\.isDelivered)
    }

    /// The Markdown file body for a set of shown rows. Cancelled
    /// rows contribute no section. Kept rows use the one format.
    static func exportMarkdown(_ records: [DictationRecord]) -> String {
        exportableRecords(records).map { record in
            "### \(record.modeName) (\(record.date.formatted()))\n\n\(record.finalText)\n"
        }.joined(separator: "\n")
    }

    /// Why Export cannot run. Three empties read differently:
    /// no history at all, filters that match nothing, and shown
    /// rows that are all cancelled.
    static func exportEmptyMessage(totalCount: Int, resultCount: Int) -> String {
        if totalCount == 0 {
            return String(localized: "Dictate something first. Your exports will appear here.")
        }
        if resultCount > 0 {
            return String(localized: "No delivered dictations to export. Cancelled dictations stay in History but are left out of exports.")
        }
        return String(localized: "No dictations match the current filters. Clear the filters to export more.")
    }

    /// The Export button tip. It follows the exportable rows,
    /// not the shown rows: all-cancelled results read as nothing
    /// to export, as the click alert does.
    static func exportHelpText(resultCount: Int, exportableCount: Int) -> String {
        if exportableCount > 0 {
            return String(localized: "Export the dictations shown here as Markdown.")
        }
        if resultCount > 0 {
            return String(localized: "No delivered dictations to export here. Cancelled dictations are left out of exports.")
        }
        return String(localized: "No dictations to export yet. Dictate something first, or clear the filters.")
    }

    private func export() {
        let results = computeResults()
        let exportable = Self.exportableRecords(results)
        guard !exportable.isEmpty else {
            emptyExportMessage = Self.exportEmptyMessage(
                totalCount: state.history.records.count,
                resultCount: results.count)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "habla-history.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        let markdown = Self.exportMarkdown(exportable)
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
    }
}

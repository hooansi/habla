import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// History: every dictation on the same shared row as Home, with search and
/// filters kept, and Delete with Undo. The row's audio file stays on disk
/// until the undo window closes.
struct HistorySettingsView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var dateFilter: DateFilter = .all
    @State private var modeFilter: String?
    @State private var aiOnly = false
    @State private var showStats = false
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
            Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
            content(results: results)
            deleteBanner
            Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
            actionBar(results: results)
        }
        .animation(.easeOut(duration: 0.18), value: pendingDelete?.id)
        .navigationTitle("History")
        .onReceive(NotificationCenter.default.publisher(for: .init("yapDebugHistoryExpand"))) { _ in
            expandTargetID = results.first?.id
        }
        // Leaving the page settles a pending delete: the banner goes away
        // with this view, so Undo must not outlive it (and Clear All must
        // never resurrect a record through it).
        .onDisappear { commitPending() }
        .sheet(isPresented: $showStats) { StatsView().environment(state) }
    }

    // MARK: Filter bar

    private func filterBar(results: [DictationRecord]) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(NothingColor.faint)
                    TextField("Search text, mode, or app", text: $query)
                        .textFieldStyle(.plain)
                        .font(NothingFont.ui(13))
                        .foregroundStyle(NothingColor.ink)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark").foregroundStyle(NothingColor.faint)
                                .font(.system(size: 10, weight: .semibold))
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
                Text("\(results.count) of \(state.history.records.count)")
                    .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint).monospacedDigit()
                Button { showStats = true } label: {
                    Image(systemName: "chart.bar.xaxis").font(.system(size: 12))
                }
                .buttonStyle(FlatSmallButtonStyle())
                .help("Statistics and insights").accessibilityLabel("Statistics and insights")
            }
            HStack(spacing: 8) {
                ForEach(DateFilter.allCases) { filter in
                    flatChip(filter.label, selected: dateFilter == filter) { dateFilter = filter }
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
                    chipLabel(modeFilter ?? String(localized: "All modes"),
                              selected: modeFilter != nil)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(String(localized: "Filter by mode"))
                .accessibilityValue(modeFilter ?? String(localized: "All modes"))

                flatChip(String(localized: "AI only"), selected: aiOnly) { aiOnly.toggle() }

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

    private func chipLabel(_ label: String, selected: Bool, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)).frame(width: 12).opacity(selected ? 1 : 0)
            Text(label)
            if let icon { Image(systemName: icon).font(.system(size: 8, weight: .semibold)) }
        }
        .font(NothingFont.ui(12, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? NothingColor.ink : NothingColor.soft)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: NothingRadius.button)
            .fill(selected ? NothingColor.cardHover : NothingColor.cardAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.button)
            .strokeBorder(selected ? NothingColor.line : NothingColor.lineSoft, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button))
    }

    private func flatChip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(label, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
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
                                     onDelete: { delete(record) },
                                     showsExport: true,
                                     showsFullMeta: true,
                                     autoExpand: record.id == expandTargetID)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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
                .disabled(results.isEmpty)
            Button("Clear All") {
                // Settle any pending delete first, or its Undo would
                // resurrect one record right after the clear.
                commitPending()
                state.history.clear()
            }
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
        var r = state.history.search(query)
        if let cutoff = dateFilter.cutoff { r = r.filter { $0.date >= cutoff } }
        if let mode = modeFilter { r = r.filter { $0.modeName == mode } }
        if aiOnly { r = r.filter { $0.usedAI } }
        return r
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

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "habla-history.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModalInFront() == .OK, let url = panel.url else { return }
        let results = computeResults()
        let markdown = results.map { record in
            "### \(record.modeName) (\(record.date.formatted()))\n\n\(record.finalText)\n"
        }.joined(separator: "\n")
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
    }
}

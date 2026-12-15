import Foundation
import Observation

/// Owns the full mode catalog as one editable, persisted list. The built-in modes are seeded
/// into the store on first run and are then fully editable and saved just like custom modes;
/// `BuiltInModes` only supplies the factory defaults for "Reset to default" / "Restore".
@Observable
final class ModeStore {
    private(set) var modes: [Mode]

    /// Last rejection or rename note. Views show it. Nil after a clean save.
    var validationMessage: String?

    @ObservationIgnored private static let fileName = "modes.json"

    init() {
        // Lossy load (QA19 M1): one undecodable mode must not wipe the
        // custom modes and built-in edits. The original file is
        // quarantine-copied before the save below overwrites it.
        let loaded = Persistence.loadLossyArray(Mode.self, from: ModeStore.fileName).values
        // Keep the user's edits (reuse each loaded built-in where present), but always list the
        // built-ins in canonical order, then customs in saved order. A new built-in shipped in
        // an app update slots into its canonical position instead of jumping to the top.
        let byID = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedBuiltIns = BuiltInModes.all.map { byID[$0.id] ?? $0 }
        let customs = loaded.filter { !BuiltInModes.isBuiltIn($0.id) }
        modes = orderedBuiltIns + customs
        save()
    }

    var allModes: [Mode] { modes }

    /// Drag reorder from the modes list. Digits renumber automatically (they follow order).
    func moveModes(fromOffsets source: IndexSet, toOffset destination: Int) {
        rememberForUndo()
        modes.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Reorder: move a mode one step up or down in the master list. The switcher digits
    /// (1-9) follow this order, so moving a mode automatically renumbers everything.
    func move(_ mode: Mode, up: Bool) {
        guard let i = modes.firstIndex(where: { $0.id == mode.id }) else { return }
        let j = up ? i - 1 : i + 1
        guard modes.indices.contains(j) else { return }
        rememberForUndo()
        modes.swapAt(i, j)
        save()
    }

    // MARK: Undo (single-step, whole-list snapshots)

    /// The last few states of the mode list; any edit (rename, prompt change, reorder,
    /// delete) can be stepped back with Undo Mode Change.
    private var undoStack: [[Mode]] = []

    func rememberForUndo() {
        undoStack.append(modes)
        if undoStack.count > 25 { undoStack.removeFirst() }
    }

    var canUndo: Bool { !undoStack.isEmpty }

    func undoLastChange() {
        guard let previous = undoStack.popLast() else { return }
        modes = previous
        save()
    }
    var builtInModes: [Mode] { modes.filter { BuiltInModes.isBuiltIn($0.id) } }
    var customModes: [Mode] { modes.filter { !BuiltInModes.isBuiltIn($0.id) } }

    func mode(withID id: UUID) -> Mode? { modes.first { $0.id == id } }

    /// Whether Auto routing may pick this session's mode. Precedence: an explicit
    /// per-app binding for the frontmost app beats Auto; Auto beats the stored
    /// active mode. A binding whose mode no longer exists does not count.
    func autoRoutingApplies(autoContextMode: Bool, appBundleID: String?, overrides: [String: UUID]) -> Bool {
        guard autoContextMode else { return false }
        if let bundleID = appBundleID, let overrideID = overrides[bundleID], mode(withID: overrideID) != nil {
            return false
        }
        return true
    }

    /// Resolve the mode to use, honoring per-app overrides when present.
    func resolvedMode(activeID: UUID, appBundleID: String?, overrides: [String: UUID]) -> Mode {
        if let bundleID = appBundleID, let overrideID = overrides[bundleID], let m = mode(withID: overrideID) {
            return m
        }
        return mode(withID: activeID) ?? modes.first ?? BuiltInModes.raw
    }

    // MARK: Mutations (any mode, built-in or custom)

    /// Compare names with case and space runs removed. Two modes must not share one.
    static func normalizedName(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    func nameConflict(_ name: String, excludingID: UUID? = nil) -> Bool {
        let key = ModeStore.normalizedName(name)
        guard !key.isEmpty else { return false }
        return modes.contains { $0.id != excludingID && ModeStore.normalizedName($0.name) == key }
    }

    /// First free name for `base`: base, then "base 2", "base 3", and so on.
    func uniqueModeName(_ base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed
        var suffix = 2
        while nameConflict(candidate) {
            candidate = "\(trimmed) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    @discardableResult
    func update(_ mode: Mode) -> Bool {
        guard !nameConflict(mode.name, excludingID: mode.id) else {
            validationMessage = String(localized: "A mode named \u{201C}\(mode.name)\u{201D} already exists. Pick a different name.")
            return false
        }
        guard let idx = modes.firstIndex(where: { $0.id == mode.id }) else {
            // First edit of a virtual mode (Auto): adopt it into the store so the change persists.
            rememberForUndo()
            modes.insert(mode, at: 0)
            validationMessage = nil
            save()
            return true
        }
        // Draft edits stream in per keystroke; snapshot only when a NEW edit burst begins
        // (>2s since the last), so Undo steps back a whole edit, not one character.
        if Date().timeIntervalSince(lastEditAt) > 2 { rememberForUndo() }
        lastEditAt = Date()
        modes[idx] = mode
        validationMessage = nil
        save()
        return true
    }
    private var lastEditAt = Date.distantPast

    /// Add a custom mode. A name that is taken gets a number suffix. The stored copy
    /// (same ID, distinct name) is returned. The view navigates by ID, so it still works.
    @discardableResult
    func addCustomMode(_ mode: Mode) -> Mode {
        var m = mode
        m.isBuiltIn = false
        if nameConflict(m.name) {
            let unique = uniqueModeName(m.name)
            validationMessage = String(localized: "A mode named \u{201C}\(m.name)\u{201D} already exists. The new mode is called \u{201C}\(unique)\u{201D}.")
            m.name = unique
        }
        modes.append(m)
        save()
        return m
    }

    /// Delete a custom mode. Built-in modes are reset to their default instead of removed, so a
    /// core mode can never be lost by accident (use restoreBuiltIns to bring one back).
    func delete(_ mode: Mode) {
        rememberForUndo()
        if BuiltInModes.isBuiltIn(mode.id) {
            resetToDefault(mode)
        } else {
            modes.removeAll { $0.id == mode.id }
            save()
        }
    }

    /// The mode to land on after `id` goes away: the next mode, else the previous one, else the
    /// first remaining mode. Nil only when the store holds no other mode, so a caller can always
    /// move selection to a live mode instead of a dead one.
    func fallbackModeID(afterDeleting id: UUID) -> UUID? {
        Self.fallbackID(in: modes, deleting: id)
    }

    private static func fallbackID(in list: [Mode], deleting id: UUID) -> UUID? {
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return list.first?.id }
        if list.indices.contains(idx + 1) { return list[idx + 1].id }
        if list.indices.contains(idx - 1) { return list[idx - 1].id }
        return nil
    }

    /// Navigation path with `deletedID` replaced by its fallback sibling. Call before the delete,
    /// while the current list still holds the mode. Paths without the id pass through unchanged.
    func pathAfterDeleting(_ deletedID: UUID, in path: [UUID]) -> [UUID] {
        Self.pathAfterDeleting(deletedID, in: path, modes: modes)
    }

    static func pathAfterDeleting(_ deletedID: UUID, in path: [UUID], modes: [Mode]) -> [UUID] {
        guard path.contains(deletedID) else { return path }
        let fallback = fallbackID(in: modes, deleting: deletedID)
        var result: [UUID] = []
        for id in path {
            let next = id == deletedID ? fallback : id
            if let next, !result.contains(next) { result.append(next) }
        }
        return result
    }

    @discardableResult
    func duplicate(_ mode: Mode) -> Mode {
        var copy = mode
        copy.id = UUID()
        // A second copy gets a number. The name stays distinct and the user sees it.
        copy.name = uniqueModeName(String(localized: "\(mode.name) Copy"))
        copy.isBuiltIn = false
        modes.append(copy)
        save()
        return copy
    }

    /// Reset a built-in mode back to its shipped default.
    func resetToDefault(_ mode: Mode) {
        guard let def = BuiltInModes.all.first(where: { $0.id == mode.id }),
              let idx = modes.firstIndex(where: { $0.id == mode.id }) else { return }
        modes[idx] = def
        save()
    }

    /// Reset all built-ins to their defaults and re-add any that were removed.
    func restoreBuiltIns() {
        var insertIndex = 0
        for def in BuiltInModes.all {
            if let idx = modes.firstIndex(where: { $0.id == def.id }) {
                modes[idx] = def
                insertIndex = idx + 1
            } else {
                modes.insert(def, at: min(insertIndex, modes.count))
                insertIndex += 1
            }
        }
        save()
    }

    private func save() {
        Persistence.save(modes, to: ModeStore.fileName)
    }
}

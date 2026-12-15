import Foundation

/// Tiny JSON-file store under ~/Library/Application Support/Habla/.
/// Everything the user owns (modes, vocabulary, history) lives here as
/// human-readable JSON so it can be inspected, backed up, or edited by hand.
enum Persistence {
    /// Tests point this at a temporary folder so they never read or write real user data.
    static var overrideDirectory: URL?

    static var directory: URL {
        let dir: URL
        if let overrideDirectory {
            dir = overrideDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = base.appendingPathComponent("Habla", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Lossy salvage load (QA19 M1)

    /// Result of a lossy array load. `filePresent` is false only when no
    /// file exists. `corruptFile` is true when a file exists but is not a
    /// decodable array at all. `backupURL` holds the quarantine copy made
    /// when records were dropped or the file was corrupt.
    struct LossyArrayLoad<T> {
        var values: [T]
        var droppedCount: Int
        var backupURL: URL?
        var filePresent: Bool
        var corruptFile: Bool
    }

    /// Result of a lossy object-key array load (snapshot wrappers such as
    /// commands.json). `object` is the parsed top-level dictionary when the
    /// file holds one, so callers can salvage scalar fields from it.
    struct LossyObjectLoad<T> {
        var object: [String: Any]?
        var values: [T]
        var droppedCount: Int
        var backupURL: URL?
        var filePresent: Bool
        var corruptFile: Bool
    }

    /// Element decode that yields nil instead of throwing, so one bad
    /// element drops alone instead of failing the whole array.
    private struct LossyElement<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Decode an array element-wise. Valid elements survive in order;
    /// elements that fail to decode are counted as dropped. When anything
    /// drops (or the file is not an array at all), the original bytes are
    /// quarantine-copied to `<name>.bak` (one generation) before any save
    /// can overwrite them, and a diag line names the count and the backup.
    static func loadLossyArray<T: Decodable>(_ type: T.Type, from name: String) -> LossyArrayLoad<T> {
        guard let data = try? Data(contentsOf: url(name)) else {
            return LossyArrayLoad(values: [], droppedCount: 0, backupURL: nil,
                                  filePresent: false, corruptFile: false)
        }
        guard let elements = try? JSONDecoder().decode([LossyElement<T>].self, from: data) else {
            let backup = backupCorruptFile(named: name, data: data)
            yapdiag("persistence: quarantine \(name) dropped=undecodable kept=0 backup=\(backup?.path ?? "none")")
            return LossyArrayLoad(values: [], droppedCount: 0, backupURL: backup,
                                  filePresent: true, corruptFile: true)
        }
        let values = elements.compactMap(\.value)
        let dropped = elements.count - values.count
        guard dropped > 0 else {
            return LossyArrayLoad(values: values, droppedCount: 0, backupURL: nil,
                                  filePresent: true, corruptFile: false)
        }
        let backup = backupCorruptFile(named: name, data: data)
        yapdiag("persistence: salvage \(name) dropped=\(dropped) kept=\(values.count) backup=\(backup?.path ?? "none")")
        return LossyArrayLoad(values: values, droppedCount: dropped, backupURL: backup,
                              filePresent: true, corruptFile: false)
    }

    /// Lossy load of the array stored under `key` in a JSON-object file.
    /// Scalar fields are left to the caller, which reads them from
    /// `object`. A file that is not a JSON object, or whose key is missing
    /// or not an array, counts as corrupt and is quarantine-copied.
    static func loadLossyObjectArray<T: Decodable>(_ type: T.Type, key: String,
                                                   from name: String) -> LossyObjectLoad<T> {
        guard let data = try? Data(contentsOf: url(name)) else {
            return LossyObjectLoad(object: nil, values: [], droppedCount: 0, backupURL: nil,
                                   filePresent: false, corruptFile: false)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let backup = backupCorruptFile(named: name, data: data)
            yapdiag("persistence: quarantine \(name) dropped=undecodable kept=0 backup=\(backup?.path ?? "none")")
            return LossyObjectLoad(object: nil, values: [], droppedCount: 0, backupURL: backup,
                                   filePresent: true, corruptFile: true)
        }
        guard let elements = object[key] as? [Any] else {
            let backup = backupCorruptFile(named: name, data: data)
            yapdiag("persistence: quarantine \(name) dropped=undecodable kept=0 backup=\(backup?.path ?? "none")")
            return LossyObjectLoad(object: object, values: [], droppedCount: 0, backupURL: backup,
                                   filePresent: true, corruptFile: true)
        }
        let decoded = decodeLossyElements(type, elements: elements)
        guard decoded.dropped > 0 else {
            return LossyObjectLoad(object: object, values: decoded.values, droppedCount: 0,
                                   backupURL: nil, filePresent: true, corruptFile: false)
        }
        let backup = backupCorruptFile(named: name, data: data)
        yapdiag("persistence: salvage \(name) dropped=\(decoded.dropped) kept=\(decoded.values.count) backup=\(backup?.path ?? "none")")
        return LossyObjectLoad(object: object, values: decoded.values, droppedCount: decoded.dropped,
                               backupURL: backup, filePresent: true, corruptFile: false)
    }

    /// Decode JSON array elements one by one. Order is preserved.
    static func decodeLossyElements<T: Decodable>(_ type: T.Type,
                                                  elements: [Any]) -> (values: [T], dropped: Int) {
        var values: [T] = []
        var dropped = 0
        for element in elements {
            guard let data = try? JSONSerialization.data(withJSONObject: element),
                  let value = try? JSONDecoder().decode(type, from: data) else {
                dropped += 1
                continue
            }
            values.append(value)
        }
        return (values, dropped)
    }

    /// Raw file bytes and parsed JSON object for callers that salvage a
    /// nested shape themselves (vocabulary). No quarantine happens here.
    static func rawObject(from name: String) -> (data: Data?, object: [String: Any]?) {
        guard let data = try? Data(contentsOf: url(name)) else { return (nil, nil) }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (data, object)
    }

    /// Quarantine-copy the original bytes to `<name>.bak` (one generation:
    /// any older backup is replaced). Returns the backup URL, or nil when
    /// writes are suspended or the copy fails.
    @discardableResult
    static func backupCorruptFile(named name: String, data: Data) -> URL? {
        guard !writesSuspended else { return nil }
        let destination = url(name + ".bak")
        try? FileManager.default.removeItem(at: destination)
        do {
            try data.write(to: destination, options: [.atomic])
            return destination
        } catch {
            return nil
        }
    }

    /// Set by "Erase All Data" once the files are gone, so nothing re-creates them on the
    /// way out (stores flush and history clears during termination).
    nonisolated(unsafe) static var writesSuspended = false

    static func save<T: Encodable>(_ value: T, to name: String) {
        guard !writesSuspended else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url(name), options: [.atomic])
    }
}

import AppKit

/// A deep copy of everything on a pasteboard: every item and every type representation it
/// carries. Capturing the concrete data (not the live `NSPasteboardItem`s, which the system
/// invalidates on `clearContents()`) is what lets us restore images, files, and rich text -
/// the content a plain-text save silently loses. Lazily-promised data (e.g. some file promises)
/// can't be read ahead of time, so those types are skipped; everything with real bytes survives.
///
/// The snapshot holds plain data, never `NSPasteboardItem`s: an item can be written to a
/// pasteboard only once, and a second `writeObjects` with it raises NSInvalidArgumentException
/// ("already associated with another pasteboard"). Intelligent Insert restores the same
/// snapshot twice when a slow app answers its copy late (the read's own restore, then
/// settleUnansweredRead), and that exception, swallowed by AppKit mid-task, left the main
/// thread's concurrency state broken until the next main-actor check crashed (1.5.3, Gmail
/// in Safari). Every write therefore builds fresh items.
struct PasteboardSnapshot {
    /// One entry per pasteboard item, each holding every type that had real bytes, in order.
    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    /// The plain text the clipboard held when the snapshot was taken, if any.
    var string: String? {
        for item in items {
            if let data = item.first(where: { $0.type == .string })?.data,
               let s = String(data: data, encoding: .utf8) { return s }
        }
        return nil
    }

    static func capture(_ pb: NSPasteboard) -> PasteboardSnapshot {
        var copies: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
        for item in pb.pasteboardItems ?? [] {
            let entries = item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
            if !entries.isEmpty { copies.append(entries) }
        }
        return PasteboardSnapshot(items: copies)
    }

    var isEmpty: Bool { items.isEmpty }

    /// Restore the captured content, replacing whatever is currently on the pasteboard.
    /// Safe to call any number of times.
    func write(to pb: NSPasteboard) {
        pb.clearContents()
        if !items.isEmpty {
            pb.writeObjects(items.map { entries in
                let item = NSPasteboardItem()
                for entry in entries { item.setData(entry.data, forType: entry.type) }
                return item
            })
        }
        TextInserter.noteOwnWrite(pb)
    }
}

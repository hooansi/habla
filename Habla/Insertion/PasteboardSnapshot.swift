import AppKit

struct PasteboardSnapshot {

    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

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

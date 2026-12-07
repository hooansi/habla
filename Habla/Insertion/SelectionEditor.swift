import AppKit

@MainActor
enum SelectionEditor {
    static func captureSelection() async -> String? {

        guard !TextInserter.isSecureInputActive else { return nil }
        let pb = NSPasteboard.general
        let saved = PasteboardSnapshot.capture(pb)
        var before = pb.changeCount
        TextInserter.postCopy()

        var changed = false
        for _ in 0..<16 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            let now = pb.changeCount
            guard now != before else { continue }

            if now == TextInserter.ownWriteChangeCount {
                yapdiag("quickEdit: capture ignored our own clipboard write (changeCount \(now))")
                before = now
                continue
            }
            changed = true; break
        }
        var selection = changed ? pb.string(forType: .string) : nil

        if selection != nil,
           let meta = pb.string(forType: NSPasteboard.PasteboardType("vscode-editor-data")),
           meta.contains("\"isFromEmptySelection\":true") {
            yapdiag("quickEdit: capture was a whole-line copy from an empty selection - ignoring")
            selection = nil
        }
        yapdiag("quickEdit: capture changed=\(changed) text=\((selection ?? "").prefix(60).debugDescription)")

        if !saved.isEmpty { saved.write(to: pb) }
        return selection
    }
}

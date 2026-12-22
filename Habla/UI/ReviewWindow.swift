import AppKit
import SwiftUI

/// Review-before-insert: the finished dictation lands in this small floating editor instead of
/// being typed straight into the document. Return inserts (edited) text, Esc discards. The
/// window takes key focus ON PURPOSE - the whole point is one keystroke to accept.
@MainActor
final class ReviewWindow {
    static let shared = ReviewWindow()
    private var panel: NSPanel?
    private var onCommit: ((String) -> Void)?
    private var onDiscard: (() -> Void)?

    func present(text: String, appName: String?,
                 commit: @escaping (String) -> Void, discard: @escaping () -> Void) {
        // A superseded review resolves as discarded (its discard closure
        // owns cleanup), never silently dropped with its record unsaved.
        dismiss(fire: true)
        onCommit = commit
        onDiscard = discard

        let panel = ReviewPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSHostingView(rootView: ReviewSheet(
            text: text,
            appName: appName,
            onCommit: { [weak self] edited in self?.handleCommit(edited) },
            onDiscard: { [weak self] in self?.handleEscape() }))
        if let screen = NSScreen.main {
            let v = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: v.midX - 230, y: v.minY + v.height * 0.22))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func finish(_ action: () -> Void) {
        panel?.orderOut(nil)
        panel = nil
        action()
        onCommit = nil
        onDiscard = nil
    }

    func dismiss(fire: Bool) {
        guard panel != nil else { return }
        if fire { finish { onDiscard?() } } else { panel?.orderOut(nil); panel = nil; onCommit = nil; onDiscard = nil }
    }

    /// Esc (and the Discard button) resolves the review as discarded. The
    /// panel intercepts Esc itself: with the text editor focused, the
    /// keyDown goes to the field editor and the button's cancel shortcut
    /// never fires, which is why Esc used to do nothing.
    func handleEscape() {
        guard panel != nil else { return }
        finish { onDiscard?() }
    }

    /// Return / Insert resolves the review with the (possibly edited) text.
    func handleCommit(_ edited: String) {
        guard panel != nil else { return }
        finish { onCommit?(edited) }
    }
}

/// Panel that owns the Escape key for the review window. `cancelOperation:`
/// is AppKit's Esc route up the responder chain; the keyDown check covers
/// the focused-editor shape where that route is swallowed first.
private final class ReviewPanel: NSPanel {
    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Escape
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

private struct ReviewSheet: View {
    @State var text: String
    var appName: String?
    var onCommit: (String) -> Void
    var onDiscard: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "text.badge.checkmark").iconTint(Color.accentColor)
                Text("Review").font(.headline)
                Spacer()
                Text(appName.map { String(localized: "Return inserts into \($0)") } ?? String(localized: "Return inserts"))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                .frame(minHeight: 90, maxHeight: 200)
                .focused($focused)
            HStack {
                Button("Discard") { onDiscard() }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .clickableHover()
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text("Esc discards, \u{2318}Return inserts").font(.caption2).foregroundStyle(.tertiary)
                Button("Insert") { onCommit(text) }
                    .buttonStyle(.borderedProminent)
                    .pointerCursor()
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14)
        .frame(width: 460)
        .background(.regularMaterial)
        .onAppear { focused = true }
    }
}

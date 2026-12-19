import SwiftUI
import AppKit

/// Which binding a recorder field edits. The HUB commits through this role directly into
/// settings, so a commit works no matter which on-screen field instance started it.
enum KeyRecorderRole {
    case primaryDictation
    case quickEdit
}

/// Turns key events into one trigger. A bare modifier commits when it is released alone.
/// A chord commits on the other key, with every modifier that is held. There is no cap
/// on the modifier count. Escape cancels. Two ordinary keys are not a shortcut: the
/// first one commits on its own.
struct TriggerChordCapture {
    private var lone: PrimaryTriggerKey?
    private var mixed = false
    private var sawKey = false

    enum Effect: Equatable {
        case none
        case preview(String)
        case flash(String)
        case commit(PrimaryTriggerKey)
        case cancel
    }

    mutating func reset() {
        lone = nil
        mixed = false
        sawKey = false
    }

    /// `modifierDown` is the flag state of `keyCode` when that code is a known modifier.
    mutating func handleFlags(keyCode: UInt16, modifierDown: Bool, carbonModifiers: UInt32) -> Effect {
        if keyCode == 57 { return .commit(.capsLock) }
        if let picked = PrimaryTriggerKey.allCases.first(where: { $0.keyCode == keyCode }), picked != .capsLock {
            if modifierDown {
                if lone == nil, !mixed {
                    lone = picked
                } else if lone != picked {
                    mixed = true
                    lone = nil
                }
                return .preview(Self.previewText(lone: lone, modifiers: carbonModifiers))
            }
            if !sawKey, !mixed, carbonModifiers == 0, lone == picked {
                return .commit(picked)
            }
            if carbonModifiers == 0, !sawKey {
                lone = nil
                mixed = false
                return .flash(Self.hint)
            }
            return .preview(Self.previewText(lone: lone, modifiers: carbonModifiers))
        }
        // Left Command, Left Shift, and the other keys this app cannot watch alone.
        if carbonModifiers != 0 {
            mixed = true
            lone = nil
            return .preview(Self.previewText(lone: nil, modifiers: carbonModifiers))
        }
        if !sawKey {
            lone = nil
            mixed = false
            return .flash(Self.hint)
        }
        return .none
    }

    mutating func handleKeyDown(keyCode: UInt16, carbonModifiers: UInt32) -> Effect {
        if keyCode == 53 { return .cancel }
        sawKey = true
        if carbonModifiers == 0 { return .commit(.custom(keyCode)) }
        return .commit(.chord(keyCode: keyCode, modifiers: carbonModifiers))
    }

    static func previewText(lone: PrimaryTriggerKey?, modifiers: UInt32) -> String {
        if let lone, PrimaryTriggerKey.carbonBit(for: lone) == modifiers || modifiers == 0 {
            return lone.label + "\u{2026}"
        }
        let prefix = KeyCombo.modifierPrefix(modifiers)
        if prefix.isEmpty { return String(localized: "Press a shortcut\u{2026}") }
        return prefix + "\u{2026}"
    }

    static let hint = String(localized: "Hold it and press a key, or tap Right \u{2318}, Fn, or Caps Lock")
}

/// THE RECORDING SESSION LIVES HERE, NOT IN THE VIEW. SwiftUI freely destroys and
/// recreates the little NSViews on busy pages (Home re-renders on every status tick),
/// and a session owned by the view died the instant that happened: the field flashed
/// armed and reverted - "the app isn't letting me change my keybinds". The hub is a
/// singleton no re-render can touch; views are disposable displays of its state.
@MainActor
final class KeyRecorderHub {
    static let shared = KeyRecorderHub()
    static let changed = Notification.Name("yap.keyRecorderHub.changed")
    static let recordingBegan = Notification.Name("yap.keyRecorder.began")
    static let recordingEnded = Notification.Name("yap.keyRecorder.ended")

    private(set) var armedRole: KeyRecorderRole?
    /// A field recorder (RecorderNSView) is armed outside the hub. Both kinds count:
    /// while either is armed, queued Carbon hotkey deliveries stand down.
    private(set) var externalRecorderArmed = false
    var isAnyRecorderArmed: Bool { armedRole != nil || externalRecorderArmed }

    func noteExternalRecorder(armed: Bool) { externalRecorderArmed = armed }
    /// Live chord while the user is still holding modifiers ("⌥…").
    private(set) var preview: String?
    /// Transient guidance shown in the armed field when a press cannot be saved alone.
    private(set) var flash: String?
    private var capture = TriggerChordCapture()
    private var flashReset: Task<Void, Never>?
    private var monitor: Any?
    private var keyMonitor: Any?
    private var disarmTimer: Timer?
    private var resignObservers: [Any] = []

    func toggle(_ role: KeyRecorderRole) {
        if armedRole == role { stop() } else { begin(role) }
    }

    private func begin(_ role: KeyRecorderRole) {
        stop()
        armedRole = role
        capture.reset()
        yapdiag("keyRecorder: armed \(role)")
        // The live triggers stand down so the pressed key reaches the recorder instead
        // of starting a dictation or quick edit.
        NotificationCenter.default.post(name: Self.recordingBegan, object: nil)
        // Do not commit a modifier on the press. Wait for a key (a chord) or for the
        // modifier to come back up alone (a bare trigger, same as before).
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, self.armedRole != nil else { return event }
            yapdiag("keyRecorder: flagsChanged code=\(event.keyCode)")
            let code = event.keyCode
            let carbon = HotkeyRecorderField.carbonModifiers(from: event.modifierFlags, keyCode: UInt32(code))
            let down: Bool = {
                guard let picked = PrimaryTriggerKey.allCases.first(where: { $0.keyCode == code }) else { return false }
                return event.modifierFlags.contains(picked.flag)
            }()
            self.apply(self.capture.handleFlags(keyCode: code, modifierDown: down, carbonModifiers: carbon))
            return nil
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.armedRole != nil else { return event }
            yapdiag("keyRecorder: keyDown code=\(event.keyCode) mods=\(event.modifierFlags.rawValue)")
            let code = event.keyCode
            let carbon = HotkeyRecorderField.carbonModifiers(from: event.modifierFlags, keyCode: UInt32(code))
            self.apply(self.capture.handleKeyDown(keyCode: code, carbonModifiers: carbon))
            return nil
        }
        // An armed session must never outlive the user's attention: disarm when the app
        // deactivates or after 10 quiet seconds. (No per-window coupling - the hub can't
        // know which window its current field lives in, and it doesn't need to.)
        disarmTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { _ in
            Task { @MainActor in KeyRecorderHub.shared.stop() }
        }
        resignObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                if KeyRecorderHub.shared.armedRole != nil {
                    yapdiag("keyRecorder: auto-disarm (app deactivated)")
                    KeyRecorderHub.shared.stop()
                }
            }
        })
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func commit(_ key: PrimaryTriggerKey, for role: KeyRecorderRole) {
        guard let settings = AppDelegate.shared?.state.settings else { stop(); return }
        yapdiag("keyRecorder: committed \(key.label) for \(role)")
        switch role {
        case .primaryDictation:
            settings.primaryTriggerKey = key
            AppDelegate.shared?.reloadRightCommandTrigger()
        case .quickEdit:
            settings.quickEditTriggerKey = key
            AppDelegate.shared?.reloadQuickEditKey()
        }
        stop()
    }

    private func apply(_ effect: TriggerChordCapture.Effect) {
        guard let role = armedRole else { return }
        switch effect {
        case .none:
            break
        case .preview(let text):
            flashReset?.cancel()
            flash = nil
            preview = text
            NotificationCenter.default.post(name: Self.changed, object: nil)
        case .flash(let text):
            preview = nil
            showFlash(text)
        case .commit(let key):
            commit(key, for: role)
        case .cancel:
            stop()
        }
    }

    private func showFlash(_ message: String) {
        flash = message
        NotificationCenter.default.post(name: Self.changed, object: nil)
        flashReset?.cancel()
        flashReset = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            self?.flash = nil
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    func stop() {
        guard armedRole != nil || monitor != nil else { return }
        armedRole = nil
        preview = nil
        capture.reset()
        flash = nil
        flashReset?.cancel(); flashReset = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        disarmTimer?.invalidate(); disarmTimer = nil
        for o in resignObservers { NotificationCenter.default.removeObserver(o) }
        resignObservers.removeAll()
        NotificationCenter.default.post(name: Self.recordingEnded, object: nil)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// A click-to-scan field for a trigger key - the same interaction as every other shortcut
/// field (click, then press), but it listens for a bare MODIFIER tap (flagsChanged), which
/// ordinary key recorders can't see. The view is a pure display of the hub's state.
struct ModifierKeyRecorderField: NSViewRepresentable {
    @Binding var key: PrimaryTriggerKey
    var role: KeyRecorderRole = .primaryDictation
    /// Right-click "Turn Off": disables the feature this key drives (each site knows how).
    var onTurnOff: (() -> Void)? = nil

    func makeNSView(context: Context) -> ModifierRecorderNSView {
        let view = ModifierRecorderNSView()
        view.current = key
        view.role = role
        view.onTurnOff = onTurnOff
        return view
    }

    func updateNSView(_ nsView: ModifierRecorderNSView, context: Context) {
        nsView.current = key
        nsView.role = role
        nsView.onTurnOff = onTurnOff
        nsView.updateAppearance()
    }

    // Take the size SwiftUI gives. Do not report the text width. A long armed
    // or flash text once grew the field past the card and the window edge.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModifierRecorderNSView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 156
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 24
        return CGSize(width: width, height: height)
    }
}

final class ModifierRecorderNSView: NSView {
    var current: PrimaryTriggerKey = .rightCommand
    var role: KeyRecorderRole = .primaryDictation
    var onTurnOff: (() -> Void)?
    private var hubObserver: Any?
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        label.alignment = .center
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        // Truncate a long text in place. Do not push the field wider.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        hubObserver = NotificationCenter.default.addObserver(
            forName: KeyRecorderHub.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAppearance() }
        }
        updateAppearance()
    }

    deinit {
        if let hubObserver { NotificationCenter.default.removeObserver(hubObserver) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // NSViewRepresentable: the intrinsic width must be FLEXIBLE, not fixed - a hard 150
    // beat SwiftUI's .frame(width:) at required priority, so the view drew 150pt wide in a
    // 110pt slot and hung past its card's padding (the clipped-looking key fields).
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        yapdiag("keyRecorder: mouseDown role=\(role)")
        KeyRecorderHub.shared.toggle(role)
    }

    /// Same right-click grammar as every other shortcut field: Turn Off / Record.
    override func rightMouseDown(with event: NSEvent) {
        KeyRecorderHub.shared.stop()
        let menu = NSMenu()
        if onTurnOff != nil {
            let off = NSMenuItem(title: String(localized: "Turn Off"), action: #selector(turnOff), keyEquivalent: "")
            off.target = self
            menu.addItem(off)
        }
        let record = NSMenuItem(title: String(localized: "Record New Shortcut"), action: #selector(beginRecordingFromMenu), keyEquivalent: "")
        record.target = self
        menu.addItem(record)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func turnOff() { onTurnOff?() }
    @objc private func beginRecordingFromMenu() {
        if KeyRecorderHub.shared.armedRole != role { KeyRecorderHub.shared.toggle(role) }
    }

    /// The same physical key bound to BOTH the dictation and quick edit triggers is
    /// allowed - but it must be IMPOSSIBLE to miss. Both fields go red.
    private var conflicted: Bool {
        guard let st = AppDelegate.shared?.state.settings else { return false }
        return st.primaryTriggerKey == st.quickEditTriggerKey
            && st.rightCommandTrigger != .off && st.quickEditTrigger != .off
    }

    /// Carbon rejected the chord, usually because another app already owns it.
    private var unavailable: Bool {
        guard let state = AppDelegate.shared?.state else { return false }
        switch role {
        case .primaryDictation:
            return state.settings.rightCommandTrigger != .off && !state.primaryTriggerActive
        case .quickEdit:
            return state.settings.quickEditTrigger != .off && !state.quickEditTriggerActive
        }
    }

    func updateAppearance() {
        if KeyRecorderHub.shared.armedRole == role {
            label.stringValue = KeyRecorderHub.shared.flash
                ?? KeyRecorderHub.shared.preview
                ?? String(localized: "Press a shortcut\u{2026}")
            label.textColor = .secondaryLabelColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            toolTip = nil
        } else if unavailable {
            label.stringValue = current.label
            label.textColor = .systemRed
            layer?.borderColor = NSColor.systemRed.cgColor
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.10).cgColor
            toolTip = String(localized: "That shortcut is already in use by another app. Pick a different one.")
        } else if conflicted {
            label.stringValue = current.label
            label.textColor = .systemRed
            layer?.borderColor = NSColor.systemRed.cgColor
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.10).cgColor
            toolTip = String(localized: "This key is bound to BOTH dictation and Quick Edit - whichever fires first wins.")
        } else {
            label.stringValue = current.label
            label.textColor = .labelColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.clear.cgColor
            toolTip = nil
        }
    }
}

import AppKit
import ApplicationServices

/// Where a paste would land: read BEFORE delivery, because after the fact there
/// is no signal that says whether a Cmd+V inserted anything.
extension InsertionContext {
    // MARK: Paste destination

    /// Whether the focused UI element can receive pasted or typed text. There is no way
    /// to learn after the fact whether a Cmd+V landed (promised pasteboard data, the
    /// one signal, makes every paste slow - see TextInserter), so the test runs BEFORE
    /// delivery, on the element that holds focus in the app about to receive the keys.
    enum PasteDestination: Equatable {
        /// A text field, text area, or a settable value with a selection range.
        case editable
        /// There is positively nowhere for text to land: focus sits on a non-text
        /// surface (a web page with no input clicked, a file list, a button), or
        /// the frontmost app has no on-screen window at all (the desktop).
        /// Pasting there drops the text on the floor - and the
        /// clipboard restore that follows a paste then deletes it from the clipboard
        /// too. Delivery keeps the text on the clipboard instead and says so.
        case notEditable
        /// No focused element, or a role with no clear answer (some Electron and
        /// custom surfaces). Delivery pastes exactly as it always has.
        case unknown
    }

    /// The Accessibility facts the decision needs, kept plain so the decision is testable.
    struct FocusFacts: Equatable {
        var role: String?
        var hasSelectedTextRange: Bool
        var valueIsSettable: Bool?
    }

    /// Roles that receive text. Settability is NOT required: a terminal's text area
    /// refuses AX value writes but takes Cmd+V fine.
    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String,
    ]

    /// Roles that commonly hold focus when no text field does. A paste or a typed
    /// string here inserts nothing (typed text in a file list is worse: it drives
    /// type-selection). An editable cell in a table escapes this list through the
    /// settable-value rule in `classifyPasteDestination`, which runs first.
    private static let nonEditableRoles: Set<String> = [
        kAXApplicationRole as String, kAXWindowRole as String, "AXWebArea", kAXScrollAreaRole as String,
        kAXGroupRole as String, kAXLayoutAreaRole as String, kAXStaticTextRole as String, kAXImageRole as String,
        kAXButtonRole as String, kAXPopUpButtonRole as String, kAXMenuButtonRole as String, kAXCheckBoxRole as String,
        kAXRadioButtonRole as String, kAXListRole as String, kAXTableRole as String, kAXOutlineRole as String,
        kAXBrowserRole as String, kAXRowRole as String, kAXCellRole as String, kAXTabGroupRole as String,
        kAXToolbarRole as String, "AXLink", "AXHeading",
    ]

    static func classifyPasteDestination(_ facts: FocusFacts?) -> PasteDestination {
        guard let facts else { return .unknown }
        if let role = facts.role, editableRoles.contains(role) { return .editable }
        if facts.hasSelectedTextRange, facts.valueIsSettable == true { return .editable }
        if let role = facts.role, nonEditableRoles.contains(role) { return .notEditable }
        return .unknown
    }

    /// The sandbox-visible half of the decision: a frontmost app with no on-screen
    /// window has nowhere for text to land (dictating at the desktop, or into an app
    /// whose windows are all closed or minimized). Any window at all proves nothing
    /// about what is focused inside it, so that stays `unknown`. nil = not checked
    /// (no frontmost app, or the frontmost app is YapToText itself).
    static func classifyWindowFallback(hasOnScreenWindow: Bool?) -> PasteDestination {
        hasOnScreenWindow == false ? .notEditable : .unknown
    }

    /// Decide whether delivery has somewhere to go. Must run while the target app is
    /// frontmost. Two layers:
    ///
    /// 1. Accessibility focus facts, when readable. The shipped build is sandboxed,
    ///    and the sandbox refuses system-wide AX reads of other apps
    ///    (kAXErrorCannotComplete - the same failure the AX surround read falls back
    ///    from), so this layer mainly serves the non-sandboxed variant.
    /// 2. A window check the sandbox CAN see (CGWindowList, as in previousApp):
    ///    no on-screen window in the frontmost app means no paste target exists.
    static func pasteDestination() -> PasteDestination {
        if let ax = axPasteDestination(), ax != .unknown { return ax }
        let fallback = classifyWindowFallback(hasOnScreenWindow: frontmostAppHasOnScreenWindow())
        if fallback == .notEditable {
            yapdiag("insertctx: paste destination notEditable (frontmost app has no on-screen window)")
        }
        return fallback
    }

    /// True when the frontmost app owns at least one on-screen window at a normal or
    /// floating layer. Desktop elements are excluded by the window-list option, so
    /// Finder showing only the desktop counts as no window. nil when the frontmost
    /// app is unknown or is YapToText itself (delivery never targets our own app;
    /// its floating panel must not count as a destination).
    private static func frontmostAppHasOnScreenWindow() -> Bool? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        return info.contains { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid == front.processIdentifier,
                  let layer = entry[kCGWindowLayer as String] as? Int else { return false }
            return layer >= 0
        }
    }

    /// Read the focus facts from the system-wide focused element. nil = the focused
    /// element could not be read at all (the normal outcome inside the sandbox).
    private static func axPasteDestination() -> PasteDestination? {
        let element: AXUIElement
        switch focusedElement() {
        case let .element(el): element = el
        case let .refused(err):
            yapdiag("insertctx: paste destination unknown (no focused element readable, err=\(err.rawValue))")
            return nil
        }
        var roleRef: CFTypeRef?
        let role = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success
            ? roleRef as? String : nil
        var rangeRef: CFTypeRef?
        let hasRange = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success
        var settable = DarwinBoolean(false)
        let settableKnown = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
        let facts = FocusFacts(role: role, hasSelectedTextRange: hasRange,
                               valueIsSettable: settableKnown ? settable.boolValue : nil)
        let destination = classifyPasteDestination(facts)
        yapdiag("insertctx: paste destination \(destination) role=\(role ?? "nil") range=\(hasRange) settable=\(settableKnown ? String(settable.boolValue) : "?")")
        return destination
    }
}

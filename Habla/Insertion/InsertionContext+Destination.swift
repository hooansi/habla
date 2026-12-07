import AppKit
import ApplicationServices

extension InsertionContext {

    enum PasteDestination: Equatable {

        case editable

        case notEditable

        case unknown
    }

    struct FocusFacts: Equatable {
        var role: String?
        var hasSelectedTextRange: Bool
        var valueIsSettable: Bool?
    }

    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String,
    ]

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

    static func classifyWindowFallback(hasOnScreenWindow: Bool?) -> PasteDestination {
        hasOnScreenWindow == false ? .notEditable : .unknown
    }

    static func pasteDestination() -> PasteDestination {
        if let ax = axPasteDestination(), ax != .unknown { return ax }
        let fallback = classifyWindowFallback(hasOnScreenWindow: frontmostAppHasOnScreenWindow())
        if fallback == .notEditable {
            yapdiag("insertctx: paste destination notEditable (frontmost app has no on-screen window)")
        }
        return fallback
    }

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

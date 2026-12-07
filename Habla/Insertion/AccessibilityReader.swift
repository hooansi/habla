import AppKit
import ApplicationServices

enum AccessibilityReader {
    static func frontmostApp() -> (name: String?, bundleID: String?) {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.localizedName, app?.bundleIdentifier)
    }

    static func focusedSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()

        AXUIElementSetMessagingTimeout(system, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let any = focused, CFGetTypeID(any) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(any as AnyObject, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.2)

        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty else { return nil }
        return text
    }
}

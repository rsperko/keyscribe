import ApplicationServices
import KeyScribeKit

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXWindowID {
    nonisolated static func of(_ window: AXUIElement) -> CGWindowID? {
        var windowID = CGWindowID(0)
        return _AXUIElementGetWindow(window, &windowID) == .success && windowID != 0 ? windowID : nil
    }

    nonisolated static func owned(_ window: CGWindowID, by pid: pid_t, in app: AXUIElement, excluding excluded: CGWindowID? = nil) -> CGWindowID? {
        OwnedWindow.pick(window, pid: pid, owner: owner, focused: { focusedWindow(of: app) }, ownWindows: {
            onScreen(of: pid).filter { $0 != excluded }
        })
    }

    nonisolated static func owner(_ window: CGWindowID) -> pid_t? {
        guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]],
              let entry = info.first, (entry[kCGWindowNumber as String] as? CGWindowID) == window
        else { return nil }
        return entry[kCGWindowOwnerPID as String] as? pid_t
    }

    nonisolated static func owner(of id: String) -> pid_t? {
        guard id.hasPrefix("cg:"), let window = CGWindowID(id.dropFirst(3)) else { return nil }
        return owner(window)
    }

    nonisolated private static func focusedWindow(of app: AXUIElement) -> CGWindowID? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return of(focused as! AXUIElement)
    }

    nonisolated private static func onScreen(of pid: pid_t) -> [CGWindowID] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { entry in
            guard entry[kCGWindowOwnerPID as String] as? pid_t == pid, entry[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return entry[kCGWindowNumber as String] as? CGWindowID
        }
    }
}

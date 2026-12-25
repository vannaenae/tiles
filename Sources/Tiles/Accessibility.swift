import AppKit
import ApplicationServices
import TilesCore

typealias WindowID = CGWindowID

/// Private but long-stable API used by every macOS window manager (Amethyst,
/// Rectangle, yabai, AeroSpace) to map an AX element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
@discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Longest Tiles waits for any app to answer. macOS's own default is 6 seconds per question,
/// so one hung app could freeze every window for a minute.
func limitAccessibilityWaits() {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
}

enum AccessibilityPermission {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Clears Tiles' Accessibility entry, then asks again. Fixes the switch showing "on"
    /// for an older build of Tiles while this one is still blocked.
    static func reset() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "io.github.vannaenae.tiles"]
        try? task.run()
        task.waitUntilExit()
        request()
    }

    /// Quits and reopens Tiles. macOS sometimes applies a new permission only after a restart.
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this copy to be gone first: putting windows back can take a moment, and opening an
        // app that's still quitting does nothing.
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                          Bundle.main.bundlePath, "\(getpid())"]
        guard (try? task.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    /// Adds Tiles to the Accessibility list and opens that settings pane.
    static func request() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

extension AXUIElement {
    func attribute<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    func element(_ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func elements(_ name: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let array = value as? [AnyObject] else { return [] }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    func axValue<T>(_ name: String, type: AXValueType, initial: T) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = initial
        guard withUnsafeMutablePointer(to: &result, { AXValueGetValue(value as! AXValue, type, $0) }) else { return nil }
        return result
    }

    @discardableResult
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    /// This app's windows, or nil when the app didn't answer (busy or hung).
    func windowElements() -> [AXUIElement]? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(self, kAXWindowsAttribute as CFString, &value) {
        case .success:
            return (value as? [AnyObject] ?? []).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        case .cannotComplete:
            return nil
        default:
            return []
        }
    }

    func isSettable(_ name: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(self, name as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    var windowID: WindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(self, &id) == .success, id != 0 else { return nil }
        return id
    }
}

/// A top-level window of a running app, reached through Accessibility. Every property read
/// here is a round trip to that app, so the manager keeps these objects between refreshes
/// and reads what changes in one go with `snapshot()`.
final class Window {
    let element: AXUIElement
    let id: WindowID
    let pid: pid_t
    let bundleID: String?
    let appName: String?
    private var adjustable = false
    /// Whether the window can be moved and resized. Asked until the answer is yes, then remembered:
    /// a "no" can also mean the app was too busy to say.
    var isAdjustable: Bool {
        if !adjustable { adjustable = element.isSettable(kAXPositionAttribute) && element.isSettable(kAXSizeAttribute) }
        return adjustable
    }

    init?(element: AXUIElement, app: NSRunningApplication) {
        guard let id = element.windowID else { return nil }
        self.element = element
        self.id = id
        self.pid = app.processIdentifier
        self.bundleID = app.bundleIdentifier
        self.appName = app.localizedName
    }

    var title: String? { element.attribute(kAXTitleAttribute) }
    var isMinimized: Bool { element.attribute(kAXMinimizedAttribute) ?? false }

    struct Snapshot {
        let frame: Rect
        let isMinimized: Bool
        let isFullscreen: Bool
        /// Normal app windows only: no sheets, panels, popovers or palettes.
        let isStandard: Bool
    }

    private static let snapshotAttributes = [
        kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute, "AXFullScreen", kAXRoleAttribute, kAXSubroleAttribute,
    ] as CFArray

    /// Everything a refresh needs to know, in a single round trip instead of six.
    func snapshot() -> Snapshot? {
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.snapshotAttributes, AXCopyMultipleAttributeOptions(), &result) == .success,
              let values = result as? [AnyObject], values.count == 6 else { return nil }
        // An attribute the app doesn't have comes back as an error value, which fails these casts.
        var origin = CGPoint.zero, size = CGSize.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(), AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
              CFGetTypeID(values[1]) == AXValueGetTypeID(), AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
        return Snapshot(frame: CGRect(origin: origin, size: size).tilesRect,
                        isMinimized: values[2] as? Bool ?? false,
                        isFullscreen: values[3] as? Bool ?? false,
                        isStandard: values[4] as? String == kAXWindowRole && values[5] as? String == kAXStandardWindowSubrole)
    }

    /// Frame in top-left-origin global coordinates.
    var frame: CGRect? {
        guard let origin = element.axValue(kAXPositionAttribute, type: .cgPoint, initial: CGPoint.zero),
              let size = element.axValue(kAXSizeAttribute, type: .cgSize, initial: CGSize.zero) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func setFrame(_ rect: CGRect) {
        // Size → position → size: the first resize lets the window fit on a
        // smaller display, the second fixes apps that clamp size by position.
        var size = rect.size
        var origin = rect.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let originValue = AXValueCreate(.cgPoint, &origin) else { return }
        element.set(kAXSizeAttribute, sizeValue)
        element.set(kAXPositionAttribute, originValue)
        element.set(kAXSizeAttribute, sizeValue)
    }

    func setPosition(_ point: CGPoint) {
        var origin = point
        if let value = AXValueCreate(.cgPoint, &origin) { element.set(kAXPositionAttribute, value) }
    }

    /// One position and one size call: cheap enough for animation frames.
    func setPositionAndSize(_ rect: CGRect) {
        var size = rect.size
        var origin = rect.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let originValue = AXValueCreate(.cgPoint, &origin) else { return }
        element.set(kAXPositionAttribute, originValue)
        element.set(kAXSizeAttribute, sizeValue)
    }

    func focus() {
        let app = NSRunningApplication(processIdentifier: pid)
        let appElement = AXUIElementCreateApplication(pid)
        element.set(kAXMainAttribute, kCFBooleanTrue)
        appElement.set(kAXFocusedWindowAttribute, element)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        // Found on a real Mac: from a click on one of Tiles' own panels (a tab, a stack badge),
        // macOS 14+ can refuse activate() for another app, so the window rose behind the app in
        // front. Asking through Accessibility as well brings the app forward.
        if app?.isActive == false { appElement.set(kAXFrontmostAttribute, kCFBooleanTrue) }
        if #available(macOS 14.0, *) {
            app?.activate()
        } else {
            app?.activate(options: [.activateIgnoringOtherApps])
        }
    }
}

extension NSRunningApplication {
    var axElement: AXUIElement { AXUIElementCreateApplication(processIdentifier) }

}

/// Runs `body` with an app's "enhanced user interface" switched off. Chrome, Electron and some
/// other apps turn it on for VoiceOver, and it makes them animate and ignore programmatic
/// resizes. It stays off afterwards unless VoiceOver is running: switching it back on after
/// every move is what makes Chrome crawl.
func withEnhancedUIDisabled(pid: pid_t, thenRestore restore: Bool, _ body: () -> Void) {
    let app = AXUIElementCreateApplication(pid)
    let enhanced: Bool = app.attribute("AXEnhancedUserInterface") ?? false
    if enhanced { app.set("AXEnhancedUserInterface", kCFBooleanFalse) }
    body()
    if enhanced, restore { app.set("AXEnhancedUserInterface", kCFBooleanTrue) }
}

extension CGRect {
    init(_ r: Rect) {
        self.init(x: r.x, y: r.y, width: r.width, height: r.height)
    }

    var tilesRect: Rect {
        Rect(x: Double(origin.x), y: Double(origin.y), width: Double(size.width), height: Double(size.height))
    }
}

/// Windows visible on screen (on the active Space, not minimised or hidden), front to back:
/// the first is the one drawn on top. Needs no Screen Recording permission.
func onScreenWindows() -> [(id: WindowID, frame: Rect)] {
    guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
    return info.compactMap { entry in
        guard (entry[kCGWindowLayer as String] as? Int) == 0, let number = entry[kCGWindowNumber as String] as? Int,
              let b = entry[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return (WindowID(number), Rect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0))
    }
}

/// The app window drawn on top at a point (top-left coordinates), whatever app owns it.
func topWindow(atX x: Double, y: Double) -> WindowID? {
    onScreenWindows().first { $0.frame.contains(x: x, y: y) }?.id
}

/// Which of these windows still exist anywhere, including on other macOS desktops (Spaces).
func existingWindowIDs(among ids: Set<WindowID>) -> Set<WindowID> {
    guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
    return ids.intersection(info.compactMap { ($0[kCGWindowNumber as String] as? Int).map { WindowID($0) } })
}

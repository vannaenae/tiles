import AppKit
import ApplicationServices

/// What happened, as far as the tiling manager cares.
enum WindowEvent {
    /// Windows appeared, disappeared, or changed visibility. Re-tile.
    case structureChanged
    /// A window moved or resized. Might be the user dragging it.
    case frameChanged(AXUIElement)
    /// Focus moved to another window.
    case focusChanged
    /// macOS switched to another desktop (Space). Windows on the old one drop out of sight, not out of existence.
    case spaceChanged
}

/// Subscribes to Accessibility notifications for one app.
final class AppObserver {
    let pid: pid_t
    private let appElement: AXUIElement
    private var observer: AXObserver?
    private var observedWindows = Set<WindowID>()
    private var pendingNotifications = AppObserver.appNotifications
    fileprivate let handler: (WindowEvent) -> Void

    private static let appNotifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification]

    private static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]

    init?(pid: pid_t, handler: @escaping (WindowEvent) -> Void) {
        self.pid = pid
        self.handler = handler
        self.appElement = AXUIElementCreateApplication(pid)
        // Never let a frozen app freeze Tiles.
        AXUIElementSetMessagingTimeout(appElement, 0.5)

        var created: AXObserver?
        guard AXObserverCreate(pid, axCallback, &created) == .success, let created else { return nil }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)

        subscribeToApp()
        observe(appElement.windowElements() ?? [])
    }

    /// An app that's still starting refuses the subscription. (Its later windows then went
    /// unnoticed until something else happened.) So keep asking until it says yes.
    private func subscribeToApp() {
        guard let observer else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        pendingNotifications = pendingNotifications.filter { name in
            let result = AXObserverAddNotification(observer, appElement, name as CFString, refcon)
            return result != .success && result != .notificationAlreadyRegistered && result != .notificationUnsupported
        }
    }

    deinit {
        guard let observer else { return }
        for name in Self.appNotifications {
            AXObserverRemoveNotification(observer, appElement, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    /// Subscribes to per-window notifications for any of the app's `windows` not yet observed.
    func observe(_ windows: [AXUIElement]) {
        guard let observer else { return }
        if !pendingNotifications.isEmpty { subscribeToApp() }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var current = Set<WindowID>()
        for window in windows {
            guard let id = window.windowID else { continue }
            current.insert(id)
            guard !observedWindows.contains(id) else { continue }
            for name in Self.windowNotifications {
                AXObserverAddNotification(observer, window, name as CFString, refcon)
            }
        }
        observedWindows = current
    }

    fileprivate func handle(_ element: AXUIElement, _ notification: String) {
        switch notification {
        // The refresh this asks for subscribes to the new window.
        case kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
             kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            handler(.structureChanged)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            handler(.frameChanged(element))
        case kAXFocusedWindowChangedNotification:
            handler(.focusChanged)
        default:
            break
        }
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let appObserver = Unmanaged<AppObserver>.fromOpaque(refcon).takeUnretainedValue()
    appObserver.handle(element, notification as String)
}

/// Watches app launches/quits, Space switches and display changes, and keeps
/// an `AppObserver` for every regular app.
final class WorkspaceObserver {
    private var apps: [pid_t: AppObserver] = [:]
    private let handler: (WindowEvent) -> Void
    private let onDisplaysChanged: () -> Void
    /// (asleep, locked): nil for the one that didn't change.
    private let onScreenState: (Bool?, Bool?) -> Void
    private var tokens: [NSObjectProtocol] = []

    init(handler: @escaping (WindowEvent) -> Void, onDisplaysChanged: @escaping () -> Void,
         onScreenState: @escaping (Bool?, Bool?) -> Void) {
        self.handler = handler
        self.onScreenState = onScreenState
        self.onDisplaysChanged = onDisplaysChanged
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        let structural: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in structural {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if name == NSWorkspace.didTerminateApplicationNotification,
                   let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    self.apps[app.processIdentifier] = nil
                }
                // The refresh this leads to also starts following new apps.
                self.handler(name == NSWorkspace.activeSpaceDidChangeNotification ? .spaceChanged : .structureChanged)
                // Some apps create their first window a moment after launching, and after a
                // desktop (Space) switch macOS still reports the old desktop's windows until the
                // slide animation ends. Look again once things have settled.
                // (Found on a real Mac: other desktops never got tiled.)
                if name == NSWorkspace.didLaunchApplicationNotification || name == NSWorkspace.activeSpaceDidChangeNotification {
                    for delay in [0.4, 1.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            self?.handler(.structureChanged)
                        }
                    }
                }
            })
        }
        tokens.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handler(.focusChanged)
        })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onDisplaysChanged()
        })
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.onScreenState(asleep, nil) })
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            tokens.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.onScreenState(nil, locked)
            })
        }
        syncApps()
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
            DistributedNotificationCenter.default().removeObserver(token)
        }
        tokens.removeAll()
        apps.removeAll()
    }

    /// Apps whose windows Tiles manages: regular, visible, not Tiles itself.
    static func managedApps() -> [NSRunningApplication] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated
        }
    }

    /// Follows apps as they come and go. Their windows are picked up by the manager's next
    /// refresh, which already has the list, so nobody asks an app the same thing twice.
    func syncApps() {
        let running = Self.managedApps()
        let pids = Set(running.map(\.processIdentifier))
        for pid in apps.keys where !pids.contains(pid) {
            apps[pid] = nil
        }
        for app in running where apps[app.processIdentifier] == nil {
            apps[app.processIdentifier] = AppObserver(pid: app.processIdentifier, handler: handler)
        }
    }

    func observe(_ windows: [AXUIElement], of pid: pid_t) {
        apps[pid]?.observe(windows)
    }
}

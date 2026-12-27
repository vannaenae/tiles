import AppKit
import TilesCore

/// Owns the tiling state and keeps windows where they belong.
final class TilingManager {
    private let configStore: ConfigStore
    private var config: Config { configStore.config }
    private var observer: WorkspaceObserver?

    private(set) var isEnabled: Bool
    private(set) var displays: [Display] = []

    /// Tiling order per display. Includes minimised windows so they get their slot back.
    private var orders: [String: [WindowID]] = [:]
    private var layouts: [String: LayoutKind] = [:]
    private var parameters: [String: LayoutParameters] = [:]
    /// ⌃⌥F choices that beat the app rules (TilesCore.FloatOverride).
    private var floatOverrides: [WindowID: FloatOverride] = [:]

    private var windows: [WindowID: Window] = [:]
    /// Windows that float, for the window finder.
    private var floatingWindows: [WindowID: Window] = [:]
    private var visible = Set<WindowID>()
    private var targetFrames: [WindowID: Rect] = [:]

    private var ignoreMovesUntil = Date.distantPast
    private var autosaveBlockedUntil = Date.distantPast
    private var refreshWork: DispatchWorkItem?
    private var autosaveWork: DispatchWorkItem?
    private var displayWork: DispatchWorkItem?
    private var mouseTimer: Timer?
    private var trackedWindow: WindowID?
    /// Arrangement from just before the last restore, for one-step undo.
    private(set) var undoSnapshot: Arrangement?
    /// An arrangement to bring back: exactly, window by window, or by app from a saved scene.
    enum Remembered { case exact(Arrangement), scene(Scene) }
    /// How the windows were on every set of displays since Tiles started, for docking and undocking.
    private var remembered: [String: Arrangement] = [:]
    /// The same, for setups the user saved by hand. These are what comes back, not the last state.
    private var pinned: [String: Arrangement] = [:]
    /// Just after login or docking, apps are still opening windows: they go where this scene has them.
    /// `switched` are the displays where you've gone to another desktop since: those stay there.
    private var settling: (back: Remembered, until: Date, switched: Set<String>)?
    /// Known windows that are on another macOS desktop (Space) right now.
    private var away = Set<WindowID>()
    /// Window → the Tiles desktop its display showed when that Space was left, to show it again on return.
    private var desktopWhenLeft: [WindowID: Int] = [:]
    /// What macOS last said about the screen.
    private var isAsleep = false
    private var isLocked = false
    /// The screen is asleep or locked: apps answer oddly and displays come and go, so hold still.
    /// Checked with macOS as well, so a missed "unlocked" can't leave Tiles waiting forever.
    private var isScreenAway: Bool {
        if isAsleep, CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        return isLocked && (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }
    /// Windows that can't take their tile's size (a minimum width, say): what was asked, where they ended up.
    private var attempts: [WindowID: (target: Rect, result: Rect?)] = [:]
    /// Size and place of the dragged window when the drag began.
    private var dragStart: Rect?
    /// The desktop is empty, so Finder was given the keyboard. Its window coming forward means nothing.
    private var isResting = false
    private var lastSpaceChange = Date.distantPast

    /// Read from disk on use, so the Settings window and the manager never disagree.
    static let scenesURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Tiles/scenes.json")
    }()

    /// Called after every re-tile so the menu can update.
    var onStateChange: (() -> Void)?
    /// Short status text to flash in the menu bar ("Scene saved").
    var onMessage: ((String) -> Void)?
    /// Something worth reading on screen: a title and a line of explanation ("Desk", "Your windows are back…").
    var onNotice: ((String, String) -> Void)?
    /// Frame of the focused tiled window for the outline, or nil to hide it.
    var onFocusFrame: ((Rect?) -> Void)?
    /// ⌃⌥/ : show the shortcut cheat sheet (drawn by the app, not the manager).
    var onShowShortcuts: (() -> Void)?
    var onFindWindow: (() -> Void)?
    var onShowTour: (() -> Void)?
    /// Snap mode: where the dragged window would land, or nil to hide the preview.
    var onSnapPreview: ((Rect?) -> Void)?
    /// Each workspace remembers its own layout: "display#number" → layout.
    private var workspaceLayouts: [String: LayoutKind] = [:]
    /// A tile holding more than one window. With `tabs`, `frame` is the strip above the windows
    /// and each tab names one of them; without, `frame` is the tile and a count badge sits on it.
    struct StackInfo: Equatable {
        struct Tab: Equatable { let id: WindowID; let title: String; let pid: pid_t }
        let frame: Rect
        let ids: [WindowID]
        var tabs: [Tab]?
        var active: WindowID?
    }
    /// Tiles holding more than one window, for the tab strips and stack badges.
    var onStacks: (([StackInfo]) -> Void)?
    /// Height of the tab strip above windows sharing a tile.
    static let tabHeight = 30.0
    /// Tab strips from the last layout: where each is drawn and the windows it names.
    private var strips: [(frame: Rect, ids: [WindowID])] = []
    /// Hosts whose stack is laid out side by side inside the tile, instead of as tabs.
    private var nested = Set<WindowID>()
    /// Displays zoomed out to the overview: every window in a grid.
    private var overview = Set<String>()
    private var pinch = PinchGesture()
    private var mouseMonitor: Any?
    private var hoverWork: DispatchWorkItem?
    private var hovered: WindowID?
    /// Per display: the window temporarily filling it (Focus).
    private var zoomed: [String: WindowID] = [:]
    /// Scrolling layout: each window's width (share of the screen) and each display's scroll position.
    private var scrollWidths: [WindowID: Double] = [:]
    private var scrollOffsets: [String: Double] = [:]
    /// Where each window was when Tiles first saw it, to put it back on quit.
    private var originalFrames: [WindowID: Rect] = [:]
    /// Where each window was at the last refresh.
    private var lastFrames: [WindowID: Rect] = [:]
    /// Which workspace each display shows, and where each window lives.
    private var workspaces = Workspaces()
    /// Windows on a hidden workspace, parked just off screen, with the frame to bring them back to.
    private var parked: [WindowID: Rect] = [:]
    private var lastWorkspaceSwitch = Date.distantPast
    /// Focused window at the last focus event: only a newly focused hidden window switches workspace.
    private var lastFocused: WindowID?
    /// When a window last opened. The focus it takes then isn't you switching to it.
    private var lastArrival = Date.distantPast
    /// Option-drag: window → the window whose tile it shares.
    private var stackedOn: [WindowID: WindowID] = [:]
    /// Displays being panned with ⌃⌥ + scroll, so the strip doesn't snap back to the focused window.
    private var panning = Set<String>()
    private var panWork: DispatchWorkItem?
    private var panEndWork: DispatchWorkItem?
    private var scrollTap: CFMachPort?
    private var modifierMonitors: [Any] = []
    private var animation: (start: Date, moves: [WindowID: (from: Rect, to: Rect)])?
    private var animationTimer: Timer?

    init(configStore: ConfigStore) {
        self.configStore = configStore
        self.isEnabled = configStore.config.enabled
    }

    // MARK: - Lifecycle

    func start() {
        guard observer == nil else { return }
        limitAccessibilityWaits()
        isEnabled = config.enabled
        let observer = WorkspaceObserver(
            handler: { [weak self] event in self?.handle(event) },
            onDisplaysChanged: { [weak self] in self?.displaysChanged() },
            onScreenState: { [weak self] asleep, locked in self?.screenStateChanged(asleep: asleep, locked: locked) }
        )
        self.observer = observer
        observer.start()
        updateMouseMonitor()
        startScrollTap()
        startMagnifyMonitor()
        let back = config.autoRestoreScenes ? sceneForCurrentDisplays.map(Remembered.scene) : nil
        refresh(bringingBack: back)
        undoSnapshot = nil
        // After a restart, apps keep opening windows for a while. They go to their places too,
        // and a half-opened session is never saved over the real one.
        if let back { settling = (back, Date().addingTimeInterval(90), []) }
        autosaveBlockedUntil = Date().addingTimeInterval(settling == nil ? 20 : 90)
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            refresh()
        } else {
            unparkAll()
            clearOverlays()
            overview = []
            zoomed = [:]
            settling = nil
        }
        updateMouseMonitor()
        updateScrollTap()
        onMessage?(enabled ? "Tiling on" : "Tiling off")
        onStateChange?()
    }

    private func clearOverlays() {
        stopAnimation()
        targetFrames = [:]
        strips = []
        onFocusFrame?(nil)
        onSnapPreview?(nil)
        onStacks?([])
    }

    /// Accessibility was switched off: nothing can be moved, so nothing of ours stays on screen.
    func pause() {
        mouseTimer?.invalidate()
        mouseTimer = nil
        trackedWindow = nil
        clearOverlays()
        // macOS kills the event tap along with the permission.
        if let tap = scrollTap { CFMachPortInvalidate(tap) }
        scrollTap = nil
    }

    func resume() {
        startScrollTap()
        refresh()
    }

    func configDidChange(from old: Config, to new: Config) {
        updateMouseMonitor()
        updateScrollTap()
        // Colours, names and shortcuts don't move windows.
        func arranging(_ config: Config) -> Config {
            var c = config
            c.theme = .orange
            c.outlineColor = ""
            c.appearance = .system
            c.iconPlacement = .menuBar
            c.checkForUpdates = true
            c.workspaceNames = [:]
            c.hotkeys = [:]
            c.enabled = true
            return c
        }
        let rearrange = arranging(old) != arranging(new)
        defer {
            if old.enabled != new.enabled {
                setEnabled(new.enabled)
            } else if rearrange {
                refresh()
            } else {
                updateOutline(focusedWindow())
                reportStacks()
            }
        }
        // Re-derive layouts only if the layout settings themselves changed,
        // so editing gaps doesn't undo a layout picked from the menu.
        if old.defaultLayout != new.defaultLayout || old.ultrawideLayout != new.ultrawideLayout || old.displays != new.displays {
            layouts = [:]
            userChanged()
        }
        if old.workspaceLayouts != new.workspaceLayouts {
            workspaceLayouts = [:]
            for display in displays {
                if let kind = new.workspaceLayouts["\(workspaces.active(on: display.id))"] { layouts[display.id] = kind }
            }
        }
        for (id, p) in parameters {
            var updated = new.layout
            if old.layout.masterRatio == new.layout.masterRatio { updated.masterRatio = p.masterRatio }
            if old.layout.masterCount == new.layout.masterCount { updated.masterCount = p.masterCount }
            parameters[id] = updated
        }
    }

    /// The user arranged something themselves: that's the view to keep, starting now.
    private func userChanged() {
        settling = nil
        undoSnapshot = nil
        autosaveBlockedUntil = .distantPast
        scheduleAutosave()
    }

    // MARK: - Events

    private func handle(_ event: WindowEvent) {
        switch event {
        case .structureChanged:
            scheduleRefresh()
        case .spaceChanged:
            lastSpaceChange = Date()
            for display in displays {
                for id in orders[display.id] ?? [] where visible.contains(id) {
                    desktopWhenLeft[id] = workspaces.active(on: display.id)
                }
            }
            scheduleRefresh()
        case .focusChanged:
            let focused = focusedWindow()
            followFocusToWorkspace(focused?.id)
            updateOutline(focused)
            // The tab of the window now in front lights up.
            if !strips.isEmpty { reportStacks() }
            // Scrolling follows focus: clicking a sliver or ⌘-Tabbing to a window brings it into view.
            if layouts.values.contains(.scrolling) { scheduleRefresh() }
        case .frameChanged(let element):
            guard isEnabled, Date() > ignoreMovesUntil, trackedWindow == nil,
                  // Only a mouse drag or resize counts as the user rearranging.
                  NSEvent.pressedMouseButtons & 1 == 1,
                  let id = element.windowID else { return }
            if targetFrames[id] != nil {
                onFocusFrame?(nil)
                trackMouse(for: id)
            } else if windows[id] != nil {
                // Not tiled (Snap mode, or a display set to Float): offer the screen edges.
                trackSnap(for: id)
            }
        }
    }

    private static func setup(_ displays: [Display]) -> String { SceneStore.fingerprint(displayIDs: displays.map(\.id)) }

    /// A monitor was plugged in or unplugged (or the lid closed, or the Dock or resolution changed).
    /// macOS shuffles windows about for a moment, so nothing is touched until it has settled:
    /// every new change starts the wait again, and refreshes hold off meanwhile.
    private func displaysChanged() {
        let current = Display.current()
        // macOS also reports a "screen change" when the Dock, menu bar or resolution shifts, or
        // even when Tiles opens its window. Only a different set of displays means docking.
        guard displayWork != nil || Self.setup(current) != Self.setup(displays) else {
            scheduleRefresh()
            return
        }
        displayWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.displaysSettled() }
        displayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func displaysSettled() {
        displayWork = nil
        guard !isScreenAway else { return } // waking up or unlocking starts the wait again
        let old = displays, new = Display.current()
        // While tiling is off nothing moves; switching it on again picks the change up.
        guard isEnabled, !old.isEmpty, !new.isEmpty, Self.setup(old) != Self.setup(new) else {
            refresh()
            return
        }
        // Put the setup being left aside: every window in memory, every app on disk.
        if config.autoRestoreScenes, Date() > autosaveBlockedUntil { autosave() }
        autosaveWork?.cancel()
        remembered[Self.setup(old)] = arrangement
        autosaveBlockedUntil = Date().addingTimeInterval(8)
        undoSnapshot = nil
        settling = nil
        desktopWhenLeft = [:] // those were the other screens' desktops
        zoomed = [:]
        overview = []
        displays = new

        mouseTimer?.invalidate()
        mouseTimer = nil
        trackedWindow = nil
        let back = config.autoRestoreScenes ? rememberedForCurrentDisplays : nil
        refresh(bringingBack: back)
        // macOS and slow apps keep moving windows for a few seconds after docking. A refresh
        // only touches windows that aren't in place, so looking again costs nothing.
        for delay in [1.5, 4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
        guard config.autoRestoreScenes else { return }
        if let back {
            settling = (back, Date().addingTimeInterval(8), [])
            onNotice?(setupTitle, NSLocalizedString("Your windows are back where you left them.", comment: "Docking notice") + undoHint)
        } else {
            onNotice?(setupTitle, NSLocalizedString("New set of screens. Arrange your windows how you like and Tiles will bring them back like that next time.", comment: "Docking notice"))
        }
    }

    private func screenStateChanged(asleep: Bool?, locked: Bool?) {
        if let asleep { isAsleep = asleep }
        if let locked { isLocked = locked }
        guard !isScreenAway else {
            autosaveWork?.cancel()
            return
        }
        // Monitors take a moment to come back, some longer than others. Wait like after docking.
        displayWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.displaysSettled() }
        displayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func scheduleRefresh(after delay: TimeInterval = 0.03) {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flushPendingRefresh() {
        if let work = refreshWork {
            work.cancel()
            refresh()
        }
    }

    // MARK: - Core loop

    /// Re-reads every window, updates the tiling order and moves windows into place.
    /// With `bringingBack`, the windows go straight to that remembered arrangement.
    func refresh(bringingBack back: Remembered? = nil) {
        refreshWork = nil
        // Mid-docking, hold still: displaysSettled() refreshes when macOS has finished.
        guard isEnabled, displayWork == nil, !isScreenAway, AccessibilityPermission.isTrusted else { return }
        // Never pull a window out of the user's hand. The drag ends with a refresh of its own.
        guard trackedWindow == nil else { return }
        let connected = Display.current()
        guard !connected.isEmpty else { return }
        if !displays.isEmpty, Self.setup(connected) != Self.setup(displays) {
            displaysChanged()
            return
        }
        displays = connected
        observer?.syncApps()

        let onScreen = Set(onScreenWindows().map(\.id))
        let focused = focusedWindow()
        var found: [WindowID: Window] = [:]
        var frames: [WindowID: Rect] = [:]
        var nowVisible = Set<WindowID>()
        var floating: [WindowID: Window] = [:]
        /// Not minimised, not hidden, yet not on screen: on another Space, or behind a native tab.
        var unexplained = Set<WindowID>()

        /// No answer about this window: it stays as it is until the next look.
        func keep(_ id: WindowID) {
            if let window = floatingWindows[id] { floating[id] = window }
            guard let window = windows[id] else { return }
            found[id] = window
            frames[id] = targetFrames[id] ?? lastFrames[id]
            if visible.contains(id), onScreen.contains(id) { nowVisible.insert(id) }
        }

        for app in WorkspaceObserver.managedApps() {
            let pid = app.processIdentifier
            let appElement = app.axElement
            AXUIElementSetMessagingTimeout(appElement, 0.5)
            guard let elements = appElement.windowElements() else {
                // Too busy to answer: leave its windows where they are and ask again next time.
                for (id, window) in windows where window.pid == pid { keep(id) }
                for (id, window) in floatingWindows where window.pid == pid { keep(id) }
                continue
            }
            observer?.observe(elements, of: pid)
            let isHidden = app.isHidden
            for element in elements {
                guard let id = element.windowID else { continue }
                let window: Window
                if let known = windows[id] ?? floatingWindows[id], known.pid == pid { window = known } else {
                    guard let new = Window(element: element, app: app) else { continue }
                    window = new
                }
                guard let now = window.snapshot() else {
                    keep(id)
                    continue
                }
                guard now.isStandard else { continue }
                if isFloating(window) {
                    floating[id] = window
                    // Told to float while it was out of sight on another desktop: bring it back first.
                    if let back = parked.removeValue(forKey: id) {
                        window.setFrame(CGRect(Geometry.reachable(back, on: displays.map(\.area))))
                    }
                    continue
                }
                guard window.isAdjustable else { continue }
                found[id] = window
                frames[id] = now.frame
                if originalFrames[id] == nil { originalFrames[id] = now.frame }
                if !isHidden, !now.isMinimized, !now.isFullscreen {
                    if onScreen.contains(id) { nowVisible.insert(id) } else { unexplained.insert(id) }
                }
            }
        }

        // macOS's own window tabs (Finder, Terminal, Ghostty): every tab is secretly a window, and
        // switching tabs swaps one for another in the same spot. The new one takes the old one's tile.
        let known = Set(orders.values.joined())
        let vanished = Date().timeIntervalSince(lastSpaceChange) < 2 ? [] : known.filter {
            visible.contains($0) && !nowVisible.contains($0) && (found[$0] == nil || unexplained.contains($0))
        }
        if !vanished.isEmpty {
            let place: ([WindowID], [WindowID: Window], [WindowID: Rect]) -> [(id: UInt32, pid: Int32, frame: Rect)] = { ids, windows, frames in
                ids.sorted().compactMap { id in
                    guard let window = windows[id], let frame = frames[id] else { return nil }
                    return (id, window.pid, frame)
                }
            }
            let appeared = nowVisible.filter { !known.contains($0) }
            let taken = Arrangement.successors(of: place(Array(vanished), windows, lastFrames.merging(targetFrames) { $1 }),
                                               among: place(Array(appeared), found, frames))
            for (new, old) in taken {
                var state = arrangement
                state.replace(old, with: new)
                arrangement = state
                for key in remembered.keys { remembered[key]?.replace(old, with: new) }
                for key in pinned.keys { pinned[key]?.replace(old, with: new) }
                originalFrames[new] = originalFrames[old]
                floatOverrides[new] = floatOverrides.removeValue(forKey: old)
                for (d, id) in zoomed where id == old { zoomed[d] = new }
                windows[old] = nil
            }
        }

        // Windows on another macOS desktop disappear from Accessibility until you go back there.
        // They keep their tile, their number and their tabs meanwhile.
        // (Switching desktops and back used to scramble them.)
        let missing = Set(windows.keys).union(floatingWindows.keys).subtracting(found.keys).subtracting(floating.keys)
        let candidates = Date().timeIntervalSince(lastSpaceChange) < 2 ? missing : missing.intersection(away)
        let wereAway = away
        away = candidates.isEmpty ? [] : existingWindowIDs(among: candidates)
        for id in away {
            guard let window = windows[id] else {
                floating[id] = floatingWindows[id]
                continue
            }
            found[id] = window
            frames[id] = targetFrames[id] ?? lastFrames[id]
        }
        windows = found
        visible = nowVisible
        lastFrames = frames
        floatingWindows = floating
        originalFrames = originalFrames.filter { found[$0.key] != nil }
        scrollWidths = scrollWidths.filter { found[$0.key] != nil }
        attempts = attempts.filter { found[$0.key] != nil }
        desktopWhenLeft = desktopWhenLeft.filter { found[$0.key] != nil }
        floatOverrides = floatOverrides.filter { found[$0.key] != nil || floating[$0.key] != nil }

        // Windows keep the display they were tiled on; new ones go where they opened.
        let displayIDs = Set(displays.map(\.id))
        var knownDisplay: [WindowID: String] = [:]
        for (displayID, ids) in orders where displayIDs.contains(displayID) {
            for id in ids { knownDisplay[id] = displayID }
        }
        var present: [String: [WindowID]] = [:]
        var newMasters: [WindowID] = []
        for id in found.keys {
            if let d = knownDisplay[id] {
                present[d, default: []].append(id)
            } else if nowVisible.contains(id), let window = found[id], let frame = frames[id] {
                // A new window: a placement rule can send it to a display or the main tile.
                let rule = config.placement(bundleID: window.bundleID, appName: window.appName,
                                            title: config.rules.contains { $0.titleContains != nil } ? window.title : nil)
                let ruled = rule.display.flatMap { name in displays.first { $0.name.localizedCaseInsensitiveContains(name) } }
                guard let d = ruled ?? Display.best(for: frame, in: displays) else { continue }
                present[d.id, default: []].append(id)
                if rule.master { newMasters.append(id) }
            }
        }

        var newOrders: [String: [WindowID]] = [:]
        for display in displays {
            // New windows enter left-to-right, top-to-bottom.
            let ids = (present[display.id] ?? []).sorted { a, b in
                let fa = frames[a] ?? .zero, fb = frames[b] ?? .zero
                return (fa.minX, fa.minY, a) < (fb.minX, fb.minY, b)
            }
            newOrders[display.id] = TilingOrder.sync(
                orders[display.id] ?? [], present: ids,
                placement: config.newWindowPlacement, focused: focused?.id
            )
            if layouts[display.id] == nil {
                layouts[display.id] = config.layoutKind(forDisplayNamed: display.name, aspectRatio: display.aspectRatio)
            }
            if parameters[display.id] == nil {
                parameters[display.id] = config.layout
            }
        }
        for id in newMasters {
            for (d, ids) in newOrders where ids.contains(id) { newOrders[d] = TilingOrder.moveToFront(ids, id) }
        }
        for (d, ids) in newOrders { for id in ids { workspaces.adopt(id, on: d, connected: displayIDs) } }
        workspaces.keep(only: Set(found.keys))
        parked = parked.filter { found[$0.key] != nil }
        // The window a tile was built around closed: the next one in it takes over.
        for host in Set(stackedOn.values) where found[host] == nil { handOver(host) }
        stackedOn = stackedOn.filter { found[$0.key] != nil && found[$0.value] != nil }
        nested.formIntersection(stackedOn.values)
        overview.formIntersection(displayIDs)
        let structureChanged = newOrders != orders
        let arrivals = Set(newOrders.values.joined()).subtracting(orders.values.joined())
        orders = newOrders
        if !arrivals.isEmpty { lastArrival = Date() }

        // Back on a macOS desktop: show the Tiles desktop it had when you left it, or the one
        // with the window you came back for (picked in Find Window, or with ⌘-Tab).
        let returned = wereAway.intersection(nowVisible)
        if !returned.isEmpty {
            for display in displays {
                let here = (orders[display.id] ?? []).filter(returned.contains)
                if let id = focused?.id, here.contains(id) {
                    switchWorkspace(on: display.id, to: workspaces.workspace(of: id, on: display.id))
                } else if let n = here.lazy.compactMap({ self.desktopWhenLeft[$0] }).first {
                    switchWorkspace(on: display.id, to: n)
                }
            }
        }

        if let back {
            let before = arrangement
            arrangement = bringBack(back)
            undoSnapshot = arrangement == before ? nil : before
            forgetUndoLater()
        } else if let settling, !arrivals.isEmpty {
            if Date() < settling.until {
                let now = arrangement
                var next = bringBack(settling.back, switched: settling.switched)
                if !settling.switched.isEmpty { next.workspaceLayouts.merge(now.workspaceLayouts) { $1 } }
                for d in settling.switched {
                    next.workspaces.show(now.workspaces.active(on: d), on: d)
                    next.layouts[d] = now.layouts[d]
                }
                arrangement = next
            } else {
                self.settling = nil
            }
        }
        apply(currentFrames: frames, focused: focused)
        if structureChanged { scheduleAutosave() }
        onStateChange?()
    }

    /// Windows on screen on the workspace this display shows, in tiling order.
    private func visibleOrder(_ displayID: String) -> [WindowID] {
        (orders[displayID] ?? []).filter { visible.contains($0) && workspaces.isShown($0, on: displayID) }
    }

    /// One window per tile, in tiling order: windows sharing a tile are represented by its host.
    private func tileOrder(_ displayID: String) -> [WindowID] {
        let all = visibleOrder(displayID)
        return all.filter { id in stackedOn[id].map { !all.contains($0) } ?? true }
    }

    /// Windows on this display's other workspaces.
    private func hiddenOrder(_ displayID: String) -> [WindowID] {
        (orders[displayID] ?? []).filter { visible.contains($0) && !workspaces.isShown($0, on: displayID) }
    }

    private func apply(currentFrames: [WindowID: Rect], focused: Window?) {
        var targets: [WindowID: Rect] = [:]
        let focusedID = focused?.id
        for display in displays {
            guard effectiveLayout(display.id) != .float else { continue }
            // Zoomed out, every window gets its own tile in a grid, stacked or not.
            let showAll = overview.contains(display.id)
            let kind = showAll ? LayoutKind.grid : effectiveLayout(display.id)
            let all = visibleOrder(display.id)
            // Option-dragged windows share their host's tile instead of taking one.
            let ids = showAll ? all : tileOrder(display.id)
            var p = parameters[display.id] ?? config.layout
            if showAll { p.maxTiles = max(1, ids.count) }
            let rects: [Rect]
            if kind == .scrolling {
                let result = ScrollingLayout.layout(
                    widths: ids.map { scrollWidths[$0] ?? p.scrollWidth }, in: display.area, parameters: p,
                    focused: panning.contains(display.id) ? nil : focusedID.flatMap { ids.firstIndex(of: $0) },
                    offset: scrollOffsets[display.id] ?? 0,
                    hideLeft: hasNeighbor(display, left: true), hideRight: hasNeighbor(display, left: false))
                scrollOffsets[display.id] = result.offset
                rects = result.frames
            } else {
                rects = LayoutEngine.frames(count: ids.count, in: display.area, kind: kind, parameters: p, aspectRatio: display.aspectRatio)
            }
            for (id, rect) in zip(ids, rects) { targets[id] = rect }
            // A nested stack splits its tile between its windows instead of overlapping them.
            for host in ids where !showAll && nested.contains(host) {
                let group = [host] + all.filter { stackedOn[$0] == host }
                guard group.count > 1, let tile = targets[host] else { continue }
                for (id, rect) in zip(group, Nesting.frames(count: group.count, in: tile, gap: p.innerGap)) {
                    targets[id] = rect.integral
                }
            }
            for id in all where targets[id] == nil { targets[id] = stackedOn[id].flatMap { targets[$0] } }
        }
        // Windows left sharing a tile move down to make room for a strip of tabs.
        strips = []
        for display in displays where config.stackTabs && zoomed[display.id] == nil {
            let a = display.area
            let ids = visibleOrder(display.id).filter { id in
                guard let f = targets[id] else { return false }
                return f.minX >= a.minX - 1 && f.maxX <= a.maxX + 1
            }
            let carved = TabStrips.carve(ids.map { targets[$0]! }, height: Self.tabHeight)
            for (id, frame) in zip(ids, carved.frames) { targets[id] = frame }
            for strip in carved.strips { strips.append((strip.frame, strip.members.map { ids[$0] })) }
        }
        for (d, z) in zoomed {
            guard targets[z] != nil, displayID(of: z) == d, let display = displays.first(where: { $0.id == d }) else {
                zoomed[d] = nil
                continue
            }
            targets[z] = display.area.inset(by: (parameters[d] ?? config.layout).outerGap).integral
        }
        targetFrames = targets
        if panning.isEmpty { reportStacks() }

        // Hidden workspaces: park each window in the display's bottom corner, one point on screen.
        var moves = targets
        for display in displays {
            let others = displays.filter { $0.id != display.id }.map(\.fullFrame)
            for id in hiddenOrder(display.id) {
                guard let current = currentFrames[id] else { continue }
                if parked[id] == nil { parked[id] = current }
                moves[id] = Geometry.parkingFrame(width: current.width, height: current.height, area: display.area, full: display.fullFrame, others: others)
            }
        }
        // On a display that isn't tiled, windows coming back go where they were.
        for display in displays {
            for id in visibleOrder(display.id) where targets[id] == nil {
                if let back = parked.removeValue(forKey: id) { moves[id] = Geometry.reachable(back, on: displays.map(\.area)) }
            }
        }
        // Windows coming back from a hidden workspace are tiled again.
        for id in parked.keys where targets[id] != nil { parked[id] = nil }

        var pending: [WindowID: (from: Rect, to: Rect)] = [:]
        for (id, target) in moves {
            let current = animatedFrame(id) ?? currentFrames[id]
            // Panning adds up small steps, so none of them may be skipped as "close enough".
            if !panning.isEmpty {
                if current != target { pending[id] = (current ?? target, target) }
                continue
            }
            if let current, current.isClose(to: target) {
                attempts[id] = nil
                continue
            }
            // Some windows can't get to their tile (a minimum width, sizes that snap to character
            // cells). Two tries, then leave them in peace instead of nudging them on every refresh.
            if let tried = attempts[id], tried.target.isClose(to: target), let current {
                if let result = tried.result, result.isClose(to: current) { continue }
                attempts[id] = (target, current)
            } else {
                attempts[id] = (target, nil)
            }
            pending[id] = (current ?? target, target)
        }
        if !pending.isEmpty {
            ignoreMovesUntil = Date().addingTimeInterval(0.5)
            // Animate small, tiled rearrangements; jump for big ones and for parking.
            let animatable = pending.filter { targets[$0.key] != nil && currentFrames[$0.key] != nil }
            if config.animateWindows, panning.isEmpty, animatable.count == pending.count, pending.count <= 8 {
                animate(pending)
            } else {
                stopAnimation()
                setFrames(pending)
            }
        }
        // While panning, frames come 60 times a second: windows move, nothing else.
        guard panning.isEmpty else { return }

        // In monocle or Focus, keep the focused window on top.
        if let focused, let d = displayID(of: focused.id), effectiveLayout(d) == .monocle || zoomed[d] == focused.id {
            AXUIElementPerformAction(focused.element, kAXRaiseAction as CFString)
        }
        updateOutline(focused)
    }

    /// Tiles that hold several windows: Monocle, or more windows than a display has tiles.
    /// Scrolling's off-screen windows share an edge frame but aren't a stack, so only
    /// frames fully on a display count.
    private func reportStacks() {
        var stacks: [StackInfo] = []
        if config.stackTabs {
            guard !strips.isEmpty else {
                onStacks?([])
                return
            }
            let front = onScreenWindows()
            for strip in strips {
                let first = front.firstIndex { strip.ids.contains($0.id) }
                // A dialog or floating window lying over the strip is in front of it, so it stays hidden.
                let covered = front[..<(first ?? 0)].contains { $0.frame.intersection(strip.frame).area > 0 && targetFrames[$0.id] == nil }
                guard !covered else { continue }
                let tabs = strip.ids.map { id -> StackInfo.Tab in
                    let window = windows[id]
                    let title = window?.title ?? ""
                    return StackInfo.Tab(id: id, title: title.isEmpty ? (window?.appName ?? "") : title, pid: window?.pid ?? 0)
                }
                stacks.append(StackInfo(frame: strip.frame, ids: strip.ids, tabs: tabs, active: first.map { front[$0].id }))
            }
            onStacks?(stacks)
            return
        }
        for display in displays {
            let a = display.area
            let ids = visibleOrder(display.id).filter { id in
                guard let f = targetFrames[id] else { return false }
                return f.minX >= a.minX - 1 && f.maxX <= a.maxX + 1
            }
            for (_, group) in Dictionary(grouping: ids, by: { "\(targetFrames[$0]!)" }) where group.count > 1 {
                stacks.append(StackInfo(frame: targetFrames[group[0]]!, ids: group))
            }
        }
        onStacks?(stacks)
    }

    /// Moves windows, every app at the same time: one slow app no longer holds up the others.
    /// `light` is one position and one size call per window, for animation and panning.
    private func setFrames(_ moves: [WindowID: (from: Rect, to: Rect)], light: Bool = false) {
        let apps = Array(Dictionary(grouping: moves.keys.compactMap { windows[$0] }, by: \.pid).values)
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let move = {
                for window in apps[i] {
                    guard let (from, to) = moves[window.id] else { continue }
                    if abs(from.width - to.width) < 1, abs(from.height - to.height) < 1 {
                        window.setPosition(CGRect(to).origin)
                    } else if light {
                        window.setPositionAndSize(CGRect(to))
                    } else {
                        window.setFrame(CGRect(to))
                    }
                }
            }
            if light { move() } else { withEnhancedUIDisabled(pid: apps[i][0].pid, thenRestore: voiceOver, move) }
        }
    }

    // MARK: - Animation

    private static let animationDuration = 0.18

    private func animatedFrame(_ id: WindowID) -> Rect? {
        guard let animation, let move = animation.moves[id] else { return nil }
        return Self.interpolate(move.from, move.to, progress(of: animation.start))
    }

    private func progress(of start: Date) -> Double {
        let t = min(1, Date().timeIntervalSince(start) / Self.animationDuration)
        return 1 - pow(1 - t, 3) // ease out
    }

    private static func interpolate(_ a: Rect, _ b: Rect, _ t: Double) -> Rect {
        Rect(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t,
             width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t).integral
    }

    private func animate(_ moves: [WindowID: (from: Rect, to: Rect)]) {
        stopAnimation()
        animation = (Date(), moves)
        ignoreMovesUntil = Date().addingTimeInterval(Self.animationDuration + 0.5)
        animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self, let animation = self.animation else { return }
            let t = self.progress(of: animation.start)
            if t >= 1 {
                self.stopAnimation()
                // Last step uses the careful size → position → size move.
                self.setFrames(animation.moves.mapValues { (Self.interpolate($0.from, $0.to, 0.9), $0.to) })
            } else {
                self.setFrames(animation.moves.mapValues { ($0.from, Self.interpolate($0.from, $0.to, t)) }, light: true)
            }
        }
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        animation = nil
    }

    // MARK: - Workspaces

    func activeWorkspace(on displayID: String) -> Int { workspaces.active(on: displayID) }

    /// Workspaces in use on a display (always including the one showing).
    func occupiedWorkspaces(on displayID: String) -> [Int] {
        workspaces.occupied(by: (orders[displayID] ?? []).filter { visible.contains($0) }, on: displayID)
    }

    func showWorkspace(_ number: Int, on displayID: String?) {
        guard let d = displayID else { return }
        guard workspaces.active(on: d) != number else {
            onMessage?(config.workspaceName(number))
            return
        }
        settling?.switched.insert(d)
        switchWorkspace(on: d, to: number)
        refresh()
        if let first = visibleOrder(d).first { focus(first) } else { rest(on: d) }
        onMessage?(config.workspaceName(number))
    }

    /// The desktop just shown is empty. Leaving the keyboard with a window you can't see would send
    /// your typing (or ⌘W) to it, so Finder gets it, as when you click the desktop picture.
    private func rest(on d: String) {
        guard let focused = focusedWindow()?.id, displayID(of: focused) == d, !workspaces.isShown(focused, on: d) else { return }
        isResting = true
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: [])
    }

    /// Shows workspace `number`, swapping in the layout it had last time (or its configured one).
    private func switchWorkspace(on d: String, to number: Int) {
        let old = workspaces.active(on: d)
        guard old != number else { return }
        if let current = layouts[d] { workspaceLayouts["\(d)#\(old)"] = current }
        overview.remove(d)
        zoomed[d] = nil
        isResting = false
        workspaces.show(number, on: d)
        if let kind = workspaceLayouts["\(d)#\(number)"] ?? config.workspaceLayouts["\(number)"] { layouts[d] = kind }
        lastWorkspaceSwitch = Date()
    }

    /// Tiled by the display's layout, or left alone (Snap mode, or the Float layout).
    private func effectiveLayout(_ displayID: String) -> LayoutKind {
        config.mode == .snap ? .float : (layouts[displayID] ?? config.defaultLayout)
    }

    // MARK: - Window finder

    /// Every open window, floating ones included, front-most first.
    func windowList() -> [WindowSearch.Item] {
        refresh()
        let rank = Dictionary(onScreenWindows().enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (Array(windows.values) + floatingWindows.values)
            .sorted { (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $1.id) }
            .map { WindowSearch.Item(id: $0.id, app: $0.appName ?? "", title: $0.title ?? "") }
    }

    /// Brings a window forward wherever it is: another desktop, or minimised.
    func jump(to id: WindowID) {
        guard let window = windows[id] ?? floatingWindows[id] else { return }
        if let d = displayID(of: id), !workspaces.isShown(id, on: d) {
            settling?.switched.insert(d)
            switchWorkspace(on: d, to: workspaces.workspace(of: id, on: d))
            refresh()
        }
        if window.isMinimized { window.element.set(kAXMinimizedAttribute, kCFBooleanFalse) }
        focus(id)
    }

    // MARK: - Snap mode

    /// Follows a drag of an untiled window: shows where it would snap, and snaps it on release.
    private func trackSnap(for id: WindowID) {
        trackedWindow = id
        let start = windows[id]?.frame?.tilesRect
        mouseTimer?.invalidate()
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let target = self.snapTarget(for: id, start: start)
            if NSEvent.pressedMouseButtons & 1 == 1 {
                self.onSnapPreview?(target)
                return
            }
            timer.invalidate()
            self.mouseTimer = nil
            self.trackedWindow = nil
            self.onSnapPreview?(nil)
            if let target {
                self.ignoreMovesUntil = Date().addingTimeInterval(0.5)
                self.windows[id]?.setFrame(CGRect(target))
            }
            self.scheduleRefresh() // held off during the drag
        }
    }

    /// Where the dragged window would snap: nil away from the edges, or when it's being resized.
    private func snapTarget(for id: WindowID, start: Rect?) -> Rect? {
        guard let frame = windows[id]?.frame?.tilesRect else { return nil }
        if let start, abs(frame.width - start.width) > 2 || abs(frame.height - start.height) > 2 { return nil }
        let mouse = Display.mouseLocation()
        guard let display = Display.display(atX: mouse.x, y: mouse.y, in: displays), effectiveLayout(display.id) == .float,
              let zone = SnapZone.zone(atX: mouse.x, y: mouse.y, screen: display.fullFrame,
                                       skipLeft: hasNeighbor(display, left: true), skipRight: hasNeighbor(display, left: false))
        else { return nil }
        return zone.frame(in: display.area, parameters: parameters[display.id] ?? config.layout)
    }

    /// On an untiled display the arrow shortcuts place the focused window instead:
    /// left and right halves, up to fill the screen, down to centre it.
    private func snapWithKeyboard(_ command: Command, _ window: Window) -> Bool {
        guard let frame = window.frame?.tilesRect, let display = Display.best(for: frame, in: displays),
              effectiveLayout(display.id) == .float else { return false }
        let p = parameters[display.id] ?? config.layout
        let a = display.area
        let target: Rect
        switch command {
        case .focus(.left), .swap(.left): target = SnapZone.left.frame(in: a, parameters: p)
        case .focus(.right), .swap(.right): target = SnapZone.right.frame(in: a, parameters: p)
        case .focus(.up), .swap(.up), .toggleZoom: target = SnapZone.full.frame(in: a, parameters: p)
        case .focus(.down), .swap(.down):
            let w = (a.width * 0.6).rounded(), h = (a.height * 0.7).rounded()
            target = Rect(x: a.x + (a.width - w) / 2, y: a.y + (a.height - h) / 2, width: w, height: h)
        default: return false
        }
        ignoreMovesUntil = Date().addingTimeInterval(0.5)
        window.setFrame(CGRect(target))
        return true
    }

    /// ⌘-Tab or a Dock click to a window on a hidden workspace shows that workspace.
    /// (Found on a real Mac: a window sent away keeps focus for a moment, and its own focus
    /// event used to pull the display over to the workspace it was just sent to.)
    private func followFocusToWorkspace(_ focused: WindowID?) {
        if isResting {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
                lastFocused = nil // so ⌘-Tab back to the window you came from counts as a change
                return
            }
            isResting = false
        }
        defer { lastFocused = focused }
        guard isEnabled, Date().timeIntervalSince(lastWorkspaceSwitch) > 0.6, let id = focused, id != lastFocused,
              let d = displayID(of: id), !workspaces.isShown(id, on: d) else { return }
        if Date().timeIntervalSince(lastArrival) > 2 { settling?.switched.insert(d) }
        switchWorkspace(on: d, to: workspaces.workspace(of: id, on: d))
        scheduleRefresh()
        onMessage?(config.workspaceName(workspaces.active(on: d)))
    }

    /// Puts every parked window back on screen, e.g. when tiling is turned off or Tiles quits.
    func unparkAll() {
        stopAnimation()
        let areas = Display.current().map(\.area)
        for (id, frame) in parked { windows[id]?.setFrame(CGRect(Geometry.reachable(frame, on: areas))) }
        parked = [:]
    }

    // MARK: - Scroll to pan

    /// ⌃⌥ + trackpad or mouse wheel slides the Scrolling strip under the pointer.
    /// An event tap rather than a monitor, so the app under the pointer doesn't scroll too.
    private func startScrollTap() {
        guard scrollTap == nil else { return }
        // 29 is the trackpad gesture event (pinch, rotate, swipe); CGEventType has no name for it.
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue) | CGEventMask(1 << 29) | CGEventMask(1 << 30)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<TilingManager>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                manager.updateScrollTap()
                return Unmanaged.passUnretained(event)
            }
            if type.rawValue == 29 || type.rawValue == 30 {
                return manager.handleGesture(event) ? nil : Unmanaged.passUnretained(event)
            }
            return manager.handleScroll(event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        scrollTap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        if modifierMonitors.isEmpty {
            let update: (NSEvent) -> Void = { [weak self] _ in self?.updateScrollTap() }
            modifierMonitors = [
                NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: update),
                NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { update($0); return $0 },
            ].compactMap { $0 }
        }
        updateScrollTap()
    }

    /// While the tap is on, every scroll in every app waits for Tiles to look at it first. So it's
    /// only on while ⌥ is held, which both gestures need. The rest of the time scrolling is untouched.
    private func updateScrollTap() {
        guard let tap = scrollTap else { return }
        let wanted = isEnabled && NSEvent.modifierFlags.contains(.option)
            && (config.pinchToZoom || displays.contains { effectiveLayout($0.id) == .scrolling })
        if CGEvent.tapIsEnabled(tap: tap) != wanted { CGEvent.tapEnable(tap: tap, enable: wanted) }
    }

    /// What the pinch code has seen since launch, for `tiles status`: there is no way to test a
    /// trackpad on a build machine, so a pinch that does nothing has to explain itself.
    private(set) var pinchDiagnostics = PinchDiagnostics()

    struct PinchDiagnostics {
        var gestureEvents = 0, magnifyEvents = 0, withOption = 0, zooms = 0, fromMonitor = 0
        var summary: String {
            "gesture events \(gestureEvents), pinches \(magnifyEvents) (\(fromMonitor) via monitor), with ⌥ held \(withOption), zooms \(zooms)"
        }
    }
    /// When the event tap last recognised a pinch, so the monitor doesn't count the same one twice.
    private var lastTapMagnify = 0.0
    private var magnifyMonitor: Any?

    /// How much a trackpad gesture event magnifies, or nil if it isn't a pinch.
    /// Found on a real Mac: asking only NSEvent for `.magnify` recognised nothing, so the raw
    /// fields are read too (110 is the gesture kind, 8 means zoom; 113 is the amount).
    private func magnification(of event: CGEvent) -> Double? {
        if let kind = CGEventField(rawValue: 110), let amount = CGEventField(rawValue: 113), event.getIntegerValueField(kind) == 8 {
            return event.getDoubleValueField(amount)
        }
        if let gesture = NSEvent(cgEvent: event), gesture.type == .magnify { return Double(gesture.magnification) }
        return nil
    }

    /// ⌥ + pinch zooms the display under the pointer in or out one level.
    /// Returns true when the pinch was used, so the app under the pointer doesn't zoom too.
    private func handleGesture(_ event: CGEvent) -> Bool {
        pinchDiagnostics.gestureEvents += 1
        guard let amount = magnification(of: event) else { return false }
        lastTapMagnify = ProcessInfo.processInfo.systemUptime
        // Gesture events don't always carry the modifier keys, so ask the keyboard as well.
        var option = event.flags.contains(.maskAlternate), other = event.flags.contains(.maskControl) || event.flags.contains(.maskCommand)
        let held = NSEvent.modifierFlags
        option = option || held.contains(.option)
        other = other || held.contains(.control) || held.contains(.command)
        return pinched(amount, option: option, other: other)
    }

    /// Backup route for the same pinch: a plain event monitor, in case the tap sees no gestures.
    private func startMagnifyMonitor() {
        guard magnifyMonitor == nil else { return }
        magnifyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .magnify) { [weak self] event in
            guard let self, ProcessInfo.processInfo.systemUptime - self.lastTapMagnify > 0.5 else { return }
            self.pinchDiagnostics.fromMonitor += 1
            let held = event.modifierFlags.union(NSEvent.modifierFlags)
            _ = self.pinched(Double(event.magnification), option: held.contains(.option),
                             other: held.contains(.control) || held.contains(.command))
        }
    }

    private func pinched(_ amount: Double, option: Bool, other: Bool) -> Bool {
        pinchDiagnostics.magnifyEvents += 1
        guard isEnabled, config.pinchToZoom, option, !other else { return false }
        pinchDiagnostics.withOption += 1
        guard let step = pinch.feed(magnification: amount, at: ProcessInfo.processInfo.systemUptime) else { return true }
        pinchDiagnostics.zooms += 1
        let p = Display.mouseLocation()
        let display = Display.display(atX: p.x, y: p.y, in: displays)?.id
        let under = topWindow(atX: p.x, y: p.y).flatMap { targetFrames[$0] != nil ? $0 : nil }
        // Off the event tap: a retile talks to every app and must not hold up the trackpad.
        DispatchQueue.main.async { [weak self] in
            self?.zoom(step, target: under, on: display)
            self?.onStateChange?()
        }
        return true
    }

    // MARK: - Zoom

    private func zoomLevel(on d: String) -> ZoomLevel {
        if overview.contains(d) { return .overview }
        return zoomed[d] == nil ? .tiles : .focus
    }

    /// One step in or out on a display: overview ← tiles → one window filling it.
    /// `target` is the window to settle on when zooming in.
    private func zoom(_ step: PinchGesture.Zoom, target: WindowID?, on display: String?) {
        guard isEnabled, let d = display, effectiveLayout(d) != .float else { return }
        let from = zoomLevel(on: d)
        let to = from.stepped(zoomingIn: step == .zoomIn)
        guard to != from else { return }
        switch to {
        case .overview:
            overview.insert(d)
            onMessage?("Overview · zoom in on a window to open it")
        case .tiles:
            overview.remove(d)
            zoomed[d] = nil
        case .focus:
            guard let target, targetFrames[target] != nil, displayID(of: target) == d else { return }
            zoomed[d] = target
        }
        refresh()
        if step == .zoomIn, let target, targetFrames[target] != nil { focus(target) }
    }

    /// Tab click: bring that window to the front of its tile.
    func selectTab(_ id: WindowID) {
        focus(id)
    }

    /// Returns true when the scroll was used to pan, so it isn't passed on.
    private func handleScroll(_ event: CGEvent) -> Bool {
        let flags = event.flags
        guard isEnabled, flags.contains(.maskControl), flags.contains(.maskAlternate),
              !flags.contains(.maskCommand) else { return false }
        let p = Display.mouseLocation()
        guard let display = Display.display(atX: p.x, y: p.y, in: displays), effectiveLayout(display.id) == .scrolling,
              zoomLevel(on: display.id) == .tiles else { return false }
        let precise = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        // Sideways swipes pan directly; an ordinary wheel pans with its up/down motion.
        let delta = (abs(dx) > abs(dy) ? -dx : -dy) * (precise ? 1 : 8)
        guard delta != 0 else { return true }
        scrollOffsets[display.id, default: 0] += delta
        panning.insert(display.id)
        if panWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.panWork = nil
                self.apply(currentFrames: self.targetFrames, focused: nil)
            }
            panWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60, execute: work)
        }
        panEndWork?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.finishPan(display.id) }
        panEndWork = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: end)
        return true
    }

    /// When the scrolling stops, focus the window nearest the middle so the strip stays put.
    private func finishPan(_ displayID: String) {
        // Every display that was sliding stops, not just the last one touched.
        panning = []
        guard let display = displays.first(where: { $0.id == displayID }) else { return }
        let mid = display.area.midX
        let nearest = visibleOrder(displayID).filter { targetFrames[$0] != nil }
            .min { abs(targetFrames[$0]!.midX - mid) < abs(targetFrames[$1]!.midX - mid) }
        if let nearest, focusedWindow()?.id != nearest { focus(nearest) } else { scheduleRefresh() }
    }

    /// Badge click: bring forward the window after the one on top of the stack.
    /// (Found on a real Mac: going by the focused window, which is usually outside the stack,
    /// picked the window already on top, so clicking did nothing visible.)
    func cycleStack(_ ids: [WindowID]) {
        let top = onScreenWindows().first { ids.contains($0.id) }?.id
        if let next = TilingOrder.cycle(ids, from: top ?? ids.last, forward: true) { focus(next) }
    }

    /// Listens to the mouse only while "focus follows mouse" is on. Left on for everyone, it woke
    /// Tiles on every pointer movement, up to 120 times a second, to do nothing.
    private func updateMouseMonitor() {
        let wanted = isEnabled && config.focusFollowsMouse
        if wanted, mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.mouseMoved() }
        } else if !wanted, let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    /// Finding the window under the pointer means listing every window, so at most 20 times a second.
    private func mouseMoved() {
        guard hoverWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hoverWork = nil
            self?.focusUnderMouse()
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func focusUnderMouse() {
        guard isEnabled, NSEvent.pressedMouseButtons == 0 else { return }
        let p = Display.mouseLocation()
        // Only the window actually on top counts, so hovering a floating window
        // (Calculator, a dialog) never raises the tile behind it.
        guard let id = topWindow(atX: p.x, y: p.y), targetFrames[id] != nil else { hovered = nil; return }
        guard id != hovered else { return }
        hovered = id
        if focusedWindow()?.id != id { windows[id]?.focus() }
    }

    /// Whether another display touches this one's left or right edge.
    private func hasNeighbor(_ display: Display, left: Bool) -> Bool {
        let f = display.fullFrame
        return displays.contains { other in
            let o = other.fullFrame
            let touches = left ? abs(o.maxX - f.minX) < 2 : abs(o.minX - f.maxX) < 2
            return other.id != display.id && touches && o.minY < f.maxY && o.maxY > f.minY
        }
    }

    /// Puts every window Tiles tiles back where it first found it. Windows it leaves alone (Snap mode,
    /// a display set to Float, tiling off) stay where the user put them, and nothing goes to
    /// a place that can't be seen any more, like a monitor that has been unplugged since.
    func restoreOriginalFrames() {
        guard isEnabled else { return }
        stopAnimation()
        let areas = Display.current().map(\.area)
        for (id, window) in windows {
            guard let d = displayID(of: id) else { continue }
            guard let frame = effectiveLayout(d) == .float ? parked[id] : originalFrames[id] else { continue }
            window.setFrame(CGRect(Geometry.reachable(frame, on: areas)))
        }
    }

    private func updateOutline(_ focused: Window?) {
        guard !config.outlineColor.isEmpty else {
            onFocusFrame?(nil)
            return
        }
        onFocusFrame?(isEnabled ? focused.flatMap { targetFrames[$0.id] } : nil)
    }

    private func isFloating(_ window: Window) -> Bool {
        if let override = floatOverrides[window.id] { return override == .float }
        return ruleFloats(window)
    }

    private func ruleFloats(_ window: Window) -> Bool {
        let needsTitle = config.rules.contains { $0.titleContains != nil }
        return config.shouldFloat(bundleID: window.bundleID, appName: window.appName, title: needsTitle ? window.title : nil)
    }

    // MARK: - Mouse drag & resize

    private func trackMouse(for id: WindowID) {
        trackedWindow = id
        dragStart = windows[id]?.frame?.tilesRect
        mouseTimer?.invalidate()
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            self?.finishUserChange()
        }
    }

    private func finishUserChange() {
        mouseTimer = nil
        guard let id = trackedWindow else { return }
        trackedWindow = nil
        defer { refresh() }
        let fits = attempts.removeValue(forKey: id) == nil
        guard let window = windows[id], let frame = window.frame?.tilesRect,
              let target = targetFrames[id], let from = displayID(of: id) else { return }

        // A window that can't shrink to its tile is always a different size from it, and dragging
        // one used to count as resizing: compare that with the size it had when the drag began.
        let start = fits ? target : dragStart ?? target
        let resized = abs(frame.width - start.width) > 2 || abs(frame.height - start.height) > 2
        if resized {
            if config.resizeToAdjustRatio { adjustRatio(for: id, newFrame: frame, displayID: from) }
            return
        }
        guard config.dragToSwap else { return }
        let mouse = Display.mouseLocation()
        guard let destination = Display.display(atX: mouse.x, y: mouse.y, in: displays) else { return }
        let ids = visibleOrder(destination.id)
        let other = ids.first { $0 != id && targetFrames[$0]?.contains(x: mouse.x, y: mouse.y) == true }
        if NSEvent.modifierFlags.contains(.option), let other {
            // Option-drag onto a window: share its tile, as a stack.
            stack(id, onto: other, from: from, to: destination.id)
            userChanged()
            return
        }
        // A plain drag takes a window out of its stack. Dropped on its old tile, it just gets its own.
        let formerHost = leaveStack(id)
        if let other, stackHost(of: other) != formerHost {
            swapWindows(id, stackHost(of: other))
        } else if destination.id != from {
            move(id, from: from, to: destination.id)
        }
        userChanged()
    }

    /// Turns a mouse resize of a master or stack window into a new master ratio.
    private func adjustRatio(for id: WindowID, newFrame f: Rect, displayID d: String) {
        // Side by side in a shared tile, zoomed or in the overview, the edge isn't the layout's split.
        let id = stackHost(of: id)
        guard let display = displays.first(where: { $0.id == d }), zoomLevel(on: d) == .tiles, !nested.contains(id),
              var p = parameters[d], let kind = layouts[d] else { return }
        let ids = tileOrder(d)
        let area = display.area.inset(by: p.outerGap)
        let gap = p.innerGap
        if kind == .scrolling {
            // A window in the strip keeps the width you dragged it to.
            scrollWidths[id] = ScrollingLayout.share(forWidth: f.width, in: display.area, parameters: p)
            userChanged()
            return
        }
        guard let index = ids.firstIndex(of: id), ids.count > 1 else { return }
        let masterCount = max(1, p.masterCount)
        let isMaster = index < masterCount
        // The tile is taller than the window when a strip of tabs sits on top.
        let height = f.height + (strips.contains { $0.ids.contains(id) } ? Self.tabHeight : 0)
        var ratio: Double?

        switch kind {
        case .masterStack:
            guard ids.count > masterCount else { return }
            let w = f.width / max(1, area.width - gap)
            ratio = isMaster ? w : 1 - w
        case .wideMaster:
            guard ids.count > masterCount else { return }
            let h = height / max(1, area.height - gap)
            ratio = isMaster ? h : 1 - h
        case .dwindle:
            guard index <= 1 else { return }
            let landscape = area.width >= area.height
            let share = landscape ? f.width / max(1, area.width - gap) : height / max(1, area.height - gap)
            if index == 0 {
                ratio = share
            } else if ids.count == 2 {
                ratio = 1 - share
            }
        case .centeredMaster:
            guard ids.count > masterCount else { return }
            if ids.count - masterCount == 1 {
                let w = f.width / max(1, area.width - gap)
                ratio = isMaster ? w : 1 - w
            } else {
                let usable = max(1, area.width - 2 * gap)
                ratio = isMaster ? f.width / usable : (usable - 2 * f.width) / usable
            }
        default:
            return
        }
        guard let ratio else { return }
        p.masterRatio = min(0.9, max(0.1, ratio))
        parameters[d] = p
        userChanged()
    }

    // MARK: - Order helpers

    private func stackHost(of id: WindowID) -> WindowID { stackedOn[id] ?? id }

    /// `host` leaves the tile it shares: the next window in it takes over. Returns that window.
    @discardableResult
    private func handOver(_ host: WindowID) -> WindowID? {
        let guests = orders.values.joined().filter { stackedOn[$0] == host }
        guard let heir = guests.first else { return nil }
        stackedOn[heir] = nil
        for guest in guests.dropFirst() { stackedOn[guest] = heir }
        if nested.remove(host) != nil, guests.count > 1 { nested.insert(heir) }
        return heir
    }

    /// Takes a window out of the tile it shares, if any. Returns the window that tile belongs to now.
    @discardableResult
    private func leaveStack(_ id: WindowID) -> WindowID? {
        guard let host = stackedOn.removeValue(forKey: id) else { return handOver(id) }
        if !stackedOn.values.contains(host) { nested.remove(host) }
        return host
    }

    private func stack(_ id: WindowID, onto other: WindowID, from: String, to: String) {
        let host = stackHost(of: other)
        guard host != id else { return }
        if !stackedOn.values.contains(host) { nested.remove(host) } // a fresh pair starts as tabs
        // Windows stacked on the dragged one follow it to the new host.
        if from != to {
            moveGuests(of: id, from: from, to: to)
            move(id, from: from, to: to)
        }
        for (w, h) in stackedOn where h == id { stackedOn[w] = host }
        stackedOn[id] = host
        // Sit right after the host, so unstacking puts it next door.
        if var order = orders[to], let at = order.firstIndex(of: host) {
            order.removeAll { $0 == id }
            order.insert(id, at: min(at + 1, order.count))
            orders[to] = order
        }
        onMessage?(config.stackTabs
                   ? String(format: NSLocalizedString("Tabbed together · %@ puts them side by side", comment: "Message"), config.label(for: .toggleNest)) : "Stacked · click the badge to flip")
    }

    private func displayID(of id: WindowID) -> String? {
        orders.first { $0.value.contains(id) }?.key
    }

    private func swapWindows(_ a: WindowID, _ b: WindowID) {
        guard let da = displayID(of: a), let db = displayID(of: b),
              let ia = orders[da]?.firstIndex(of: a), let ib = orders[db]?.firstIndex(of: b) else { return }
        if da == db {
            orders[da]?.swapAt(ia, ib)
        } else {
            orders[da]?[ia] = b
            orders[db]?[ib] = a
            moveGuests(of: a, from: da, to: db)
            moveGuests(of: b, from: db, to: da)
        }
    }

    /// The windows sharing `host`'s tile go along when it changes display.
    private func moveGuests(of host: WindowID, from: String, to: String) {
        for id in orders[from] ?? [] where stackedOn[id] == host { move(id, from: from, to: to) }
    }

    private func move(_ id: WindowID, from: String, to: String) {
        orders[from]?.removeAll { $0 == id }
        orders[to, default: []].append(id)
        // Its workspace follows on the next refresh: Workspaces.adopt sees the new display.
    }

    // MARK: - Focus

    /// A question to the app in front, so ask once and pass the answer along.
    private func focusedWindow() -> Window? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let element = app.axElement.element(kAXFocusedWindowAttribute) else { return nil }
        return Window(element: element, app: app)
    }

    /// The display holding the focused window, or else the one under the mouse.
    func activeDisplayID() -> String? {
        if let id = focusedWindow()?.id, let d = displayID(of: id) { return d }
        let mouse = Display.mouseLocation()
        return Display.display(atX: mouse.x, y: mouse.y, in: displays)?.id ?? displays.first?.id
    }

    private func focus(_ id: WindowID) {
        guard let window = windows[id] ?? floatingWindows[id] else { return }
        window.focus()
        if config.mouseFollowsFocus, let frame = targetFrames[id] {
            CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    // MARK: - Commands

    func perform(_ command: Command) {
        switch command {
        case .showShortcuts: onShowShortcuts?(); return
        case .findWindow: onFindWindow?(); return
        case .showTour: onShowTour?(); return
        default: break
        }
        if command == .toggleTiling {
            // Saved like any other setting, so the menu, dashboard and next launch agree.
            configStore.update { $0.enabled.toggle() }
            return
        }
        guard isEnabled else {
            onMessage?("Tiling is off")
            return
        }
        flushPendingRefresh()
        let focused = focusedWindow()
        let focusedID = focused.flatMap { targetFrames[$0.id] != nil ? $0.id : nil }
        if let window = focused, targetFrames[window.id] == nil, windows[window.id] != nil,
           snapWithKeyboard(command, window) { return }

        switch command {
        case .focus(let direction):
            if let id = focusedID, let d = displayID(of: id), layouts[d] == .monocle {
                if let next = TilingOrder.cycle(visibleOrder(d), from: id, forward: direction == .right || direction == .down) {
                    focus(next)
                }
            } else if let target = neighbor(of: focusedID, direction: direction) {
                focus(target)
            }

        case .swap(let direction):
            // Whole tiles trade places, so a tab takes the tile it's in along.
            guard let id = focusedID, let other = neighbor(of: id, direction: direction),
                  stackHost(of: id) != stackHost(of: other) else { return }
            swapWindows(stackHost(of: id), stackHost(of: other))
            userChanged()
            refresh()

        case .promote:
            guard let id = focusedID.map(stackHost), let d = displayID(of: id) else { return }
            let ids = tileOrder(d)
            if ids.first == id, ids.count > 1 {
                swapWindows(id, ids[1])
            } else if let first = ids.first, var order = orders[d], let at = order.firstIndex(of: first) {
                order.removeAll { $0 == id }
                order.insert(id, at: min(at, order.count))
                orders[d] = order
            }
            userChanged()
            refresh()

        case .setLayout(let kind):
            setLayout(kind, for: activeDisplayID())

        case .nextLayout, .previousLayout:
            guard let d = activeDisplayID() else { return }
            let all = LayoutKind.allCases.filter { $0 != .float }
            let current = layouts[d] ?? config.defaultLayout
            let index = all.firstIndex(of: current) ?? 0
            let step = command == .nextLayout ? 1 : all.count - 1
            setLayout(all[(index + step) % all.count], for: d)

        case .growMaster, .shrinkMaster:
            if let id = focusedID, let d = displayID(of: id), layouts[d] == .scrolling {
                let current = scrollWidths[id] ?? (parameters[d] ?? config.layout).scrollWidth
                scrollWidths[id] = min(1, max(0.1, current + (command == .growMaster ? 0.05 : -0.05)))
                userChanged()
                refresh()
                return
            }
            adjustParameters { $0.masterRatio = min(0.9, max(0.1, $0.masterRatio + (command == .growMaster ? 0.05 : -0.05))) }

        case .increaseMasterCount, .decreaseMasterCount:
            adjustParameters { $0.masterCount = min(10, max(1, $0.masterCount + (command == .increaseMasterCount ? 1 : -1))) }

        case .increaseGaps, .decreaseGaps:
            let delta: Double = command == .increaseGaps ? 4 : -4
            setGaps(min(64, max(0, config.layout.innerGap + delta)))

        case .toggleFloat:
            guard let window = focused else { return }
            toggleFloat(window)

        case .retile:
            targetFrames = [:]
            attempts = [:]
            refresh()
            onMessage?("Retiled")

        case .focusNextWindow, .focusPreviousWindow:
            let d = focusedID.flatMap { displayID(of: $0) } ?? activeDisplayID()
            guard let d, let next = TilingOrder.cycle(visibleOrder(d), from: focusedID, forward: command == .focusNextWindow) else { return }
            focus(next)

        case .moveToNextDisplay, .moveToPreviousDisplay:
            guard displays.count > 1, let id = focusedID, let from = displayID(of: id),
                  let index = displays.firstIndex(where: { $0.id == from }) else { return }
            let step = command == .moveToNextDisplay ? 1 : displays.count - 1
            let to = displays[(index + step) % displays.count].id
            leaveStack(id)
            move(id, from: from, to: to)
            userChanged()
            refresh()
            focus(id)

        case .saveScene:
            saveScene()

        case .restoreScene:
            restoreScene()

        case .cycleWidth:
            guard let id = focusedID, let d = displayID(of: id), layouts[d] == .scrolling else {
                onMessage?("Widths work in the Scrolling layout")
                return
            }
            let current = scrollWidths[id] ?? (parameters[d] ?? config.layout).scrollWidth
            let next = ScrollingLayout.nextPreset(after: current)
            scrollWidths[id] = next
            userChanged()
            refresh()
            onMessage?(["⅓", "½", "⅔", "Full"][ScrollingLayout.widthPresets.firstIndex(of: next) ?? 0] + " width")

        case .centerWindow:
            if let id = focusedID, let d = displayID(of: id), layouts[d] == .scrolling,
               let display = displays.first(where: { $0.id == d }) {
                let ids = visibleOrder(d)
                let p = parameters[d] ?? config.layout
                if let index = ids.firstIndex(of: id) {
                    scrollOffsets[d] = ScrollingLayout.centeredOffset(
                        widths: ids.map { scrollWidths[$0] ?? p.scrollWidth }, index: index, in: display.area, parameters: p)
                    refresh()
                }
            } else if let window = focused, targetFrames[window.id] == nil,
                      let frame = window.frame?.tilesRect, let display = Display.best(for: frame, in: displays) {
                // A floating window: keep its size, move it to the middle of its display.
                let a = display.area
                window.setFrame(CGRect(x: a.midX - frame.width / 2, y: a.midY - frame.height / 2,
                                       width: frame.width, height: frame.height))
            } else {
                onMessage?("Centre works on floating windows and in Scrolling")
            }

        case .toggleZoom:
            guard let id = focusedID, let d = displayID(of: id) else { return }
            zoomed[d] = zoomed[d] == id ? nil : id
            overview.remove(d)
            refresh()

        case .zoomIn, .zoomOut:
            zoom(command == .zoomIn ? .zoomIn : .zoomOut, target: focusedID,
                 on: focusedID.flatMap { displayID(of: $0) } ?? activeDisplayID())

        case .toggleNest:
            guard let id = focusedID else { return }
            let host = stackHost(of: id)
            guard stackedOn.values.contains(host) else {
                onMessage?("Nothing shares this tile yet · ⌥-drag a window onto it")
                return
            }
            if nested.remove(host) == nil { nested.insert(host) }
            userChanged()
            refresh()
            onMessage?(nested.contains(host) ? "Side by side" : "Tabs")

        case .undoRestore:
            guard let snapshot = undoSnapshot else {
                onMessage?("Nothing to undo")
                return
            }
            arrangement = snapshot
            userChanged()
            refresh()
            onMessage?("Undone")

        case .workspace(let number):
            showWorkspace(number, on: activeDisplayID())

        case .moveToWorkspace(let number):
            guard let id = focusedID, let d = displayID(of: id) else { return }
            guard workspaces.workspace(of: id, on: d) != number else { return }
            let neighbour = TilingOrder.cycle(visibleOrder(d), from: id, forward: true)
            workspaces.move(id, to: number)
            lastWorkspaceSwitch = Date()
            leaveStack(id)
            userChanged()
            refresh()
            if let neighbour, neighbour != id { focus(neighbour) } else { rest(on: d) }
            onMessage?(String(format: NSLocalizedString("Sent to %@", comment: "Message: a desktop"), NSLocalizedString(config.workspaceName(number), comment: "Desktop")))

        case .toggleTiling, .showShortcuts, .findWindow, .showTour:
            break
        }
    }

    private func neighbor(of id: WindowID?, direction: Direction) -> WindowID? {
        guard let id, let source = targetFrames[id], let d = displayID(of: id) else {
            // Nothing tiled is focused: start from the first window on the active display.
            return activeDisplayID().flatMap { visibleOrder($0).first }
        }
        let front = onScreenWindows().map(\.id)
        // In Scrolling, left and right walk along the strip. Its off-screen windows all wait in
        // the same corner, so going by position jumped to whichever came first.
        if effectiveLayout(d) == .scrolling, zoomLevel(on: d) == .tiles, direction == .left || direction == .right {
            let strip = tileOrder(d)
            if let at = strip.firstIndex(of: stackHost(of: id)) {
                let next = at + (direction == .right ? 1 : -1)
                if strip.indices.contains(next) {
                    let tile = strip[next]
                    return front.first { $0 == tile || stackedOn[$0] == tile } ?? tile
                }
            }
        }
        // Front-most first: of the windows sharing a tile, the one showing is the one you go to.
        let rank = Dictionary(front.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = [id] + targetFrames.keys.filter { other in
            guard other != id, let f = targetFrames[other], let home = displayID(of: other).flatMap({ h in displays.first { $0.id == h } }) else { return false }
            return home.area.intersection(f).width > 20 // not waiting off screen
        }.sorted { (rank[$0] ?? Int.max, $0) < (rank[$1] ?? Int.max, $1) }
        return Geometry.neighbor(of: 0, in: [source] + ids.dropFirst().map { targetFrames[$0]! }, direction: direction).map { ids[$0] }
    }

    private func adjustParameters(_ change: (inout LayoutParameters) -> Void) {
        guard let d = activeDisplayID() else { return }
        var p = parameters[d] ?? config.layout
        change(&p)
        parameters[d] = p
        userChanged()
        refresh()
    }

    func setLayout(_ kind: LayoutKind, for displayID: String?) {
        guard let d = displayID else { return }
        layouts[d] = kind
        overview.remove(d)
        zoomed[d] = nil
        userChanged()
        refresh()
        updateScrollTap()
        onMessage?(kind.displayName)
    }

    /// What the dashboard shows: each display with its tiles, relative to the display's corner.
    struct DisplayStatus: Identifiable, Equatable {
        struct Tile: Equatable { let frame: Rect; let app: String }
        let id: String
        let name: String
        let size: Rect
        let layout: LayoutKind
        let tiles: [Tile]
        /// Every window on the display, whether it's in a tile or not (Snap mode, Float).
        var windows = 0
        var workspace = 1
        var workspaces: [Int] = [1]
    }

    func status() -> [DisplayStatus] {
        let current = displays.isEmpty || !isEnabled ? Display.current() : displays
        return current.map { display in
            let a = display.area
            let tiles = visibleOrder(display.id).compactMap { id -> DisplayStatus.Tile? in
                guard let f = targetFrames[id] else { return nil }
                return .init(frame: Rect(x: f.x - a.x, y: f.y - a.y, width: f.width, height: f.height),
                             app: windows[id]?.appName ?? "")
            }
            return DisplayStatus(id: display.id, name: display.name,
                                 size: Rect(x: 0, y: 0, width: a.width, height: a.height),
                                 layout: layout(for: display.id), tiles: tiles, windows: visibleOrder(display.id).count,
                                 workspace: workspaces.active(on: display.id),
                                 workspaces: occupiedWorkspaces(on: display.id))
        }
    }

    func layout(for displayID: String) -> LayoutKind {
        layouts[displayID] ?? config.defaultLayout
    }

    func setGaps(_ gap: Double) {
        configStore.update {
            $0.layout.innerGap = gap
            $0.layout.outerGap = gap
        }
    }

    private func toggleFloat(_ window: Window) {
        defer { userChanged() }
        let tiled = targetFrames[window.id] != nil
        floatOverrides[window.id] = FloatOverride.toggled(isTiled: tiled, ruleSaysFloat: ruleFloats(window))
        if tiled {
            refresh()
            // Make it obvious the window is floating: centre it at a comfortable size.
            if let frame = window.frame?.tilesRect, let display = Display.best(for: frame, in: displays) {
                let a = display.area
                let w = (a.width * 0.6).rounded(), h = (a.height * 0.7).rounded()
                window.setFrame(CGRect(x: a.x + (a.width - w) / 2, y: a.y + (a.height - h) / 2, width: w, height: h))
            }
            onMessage?("Floating")
        } else {
            refresh()
            onMessage?("Tiled")
        }
    }

    // MARK: - Setups: one arrangement per set of displays

    /// Everything about how the windows are arranged, as one value.
    private var arrangement: Arrangement {
        get {
            Arrangement(orders: orders, layouts: layouts, parameters: parameters, workspaces: workspaces,
                        workspaceLayouts: workspaceLayouts, stackedOn: stackedOn, nested: nested,
                        scrollWidths: scrollWidths, scrollOffsets: scrollOffsets, apps: windows.compactMapValues(\.bundleID))
        }
        set {
            orders = newValue.orders
            layouts = newValue.layouts
            parameters = newValue.parameters
            workspaces = newValue.workspaces
            workspaceLayouts = newValue.workspaceLayouts
            stackedOn = newValue.stackedOn
            nested = newValue.nested
            scrollWidths = newValue.scrollWidths
            scrollOffsets = newValue.scrollOffsets
        }
    }

    /// `back`, applied to the windows open now.
    private func bringBack(_ back: Remembered, switched: Set<String> = []) -> Arrangement {
        let ids = displays.map(\.id)
        let now = arrangement
        var old: Arrangement
        switch back {
        case .exact(let saved):
            old = saved.handingOver(to: now, open: Set(windows.keys).union(floatingWindows.keys), visible: visible)
            // Remember who took whose place, so two windows of one app don't trade places next time.
            let key = Self.setup(displays)
            if pinned[key] == saved { pinned[key] = old }
        case .scene(let scene):
            let open = displays.flatMap { display in
                (orders[display.id] ?? []).map { SceneWindow(id: $0, bundleID: windows[$0]?.bundleID ?? "", display: display.id) }
            }
            old = SceneMatcher.arrangement(scene: scene, windows: open, displays: ids)
        }
        // Where you've switched desktops since, new windows belong on the one you're looking at.
        for d in switched { old.workspaces.show(now.workspaces.active(on: d), on: d) }
        return old.restored(over: now, open: Set(windows.keys), displays: ids)
    }

    /// What to bring back for the displays connected now. A setup saved by hand comes back as it was
    /// saved; otherwise it's how things were when these displays were last connected.
    private var rememberedForCurrentDisplays: Remembered? {
        let key = Self.setup(displays), scene = sceneForCurrentDisplays
        if scene?.isLocked == true {
            return pinned[key].map(Remembered.exact) ?? scene.map(Remembered.scene)
        }
        return remembered[key].map(Remembered.exact) ?? scene.map(Remembered.scene)
    }

    private func scheduleAutosave() {
        guard config.autoRestoreScenes else { return }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.autosaveWork = nil
            guard !self.isScreenAway, self.displayWork == nil else { return }
            self.autosave()
        }
        autosaveWork = work
        // Not while windows are still finding their places after docking or login. Later, not never.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(3, autosaveBlockedUntil.timeIntervalSinceNow + 0.1), execute: work)
    }

    /// Quitting right after moving something: save it now instead of in a few seconds.
    func flushAutosave() {
        guard let work = autosaveWork, Date() > autosaveBlockedUntil, isEnabled else { return }
        work.cancel()
        autosaveWork = nil
        autosave()
    }

    /// Logging out or shutting down: macOS closes the other apps first, one by one. Save now and leave
    /// it at that, or the view that comes back after a restart is a half-empty screen.
    func sessionIsEnding() {
        flushAutosave()
        autosaveWork?.cancel()
        autosaveWork = nil
        autosaveBlockedUntil = Date().addingTimeInterval(300) // in case you change your mind
    }

    private func currentScene() -> Scene {
        Scene(arrangement, displays: displays.map { ($0.id, $0.name, $0.isBuiltIn) },
              apps: windows.compactMapValues(\.bundleID), defaultLayout: config.defaultLayout, defaults: config.layout)
    }

    private func autosave() {
        guard !displays.isEmpty, !visible.isEmpty else { return }
        var store = SceneStore.load(from: Self.scenesURL)
        guard store.autosave(currentScene(), for: displays.map(\.id)) else { return }
        pinned[Self.setup(displays)] = nil // this setup follows along again, so the view saved earlier is history
        try? store.write(to: Self.scenesURL)
    }

    /// Saves the arrangement for the connected displays because the user asked: from now on this is
    /// what comes back, until they save again or let it follow along (Settings → Setups).
    /// `name` renames it too; blank goes back to the automatic name.
    func saveScene(named name: String? = nil) {
        guard isEnabled, !displays.isEmpty, !windows.isEmpty else {
            onMessage?(isEnabled ? "No windows to save" : "Tiling is off")
            return
        }
        let ids = displays.map(\.id), key = Self.setup(displays)
        var store = SceneStore.load(from: Self.scenesURL)
        var scene = currentScene()
        scene.isLocked = true
        store.save(scene, for: ids)
        if let name { store.rename(key, to: name) }
        do {
            try store.write(to: Self.scenesURL)
        } catch {
            onNotice?(NSLocalizedString("Couldn't save this setup", comment: "Notice"), error.localizedDescription)
            return
        }
        pinned[key] = arrangement
        onNotice?(String(format: NSLocalizedString("Saved: %@", comment: "Notice"), store.scenes[key]?.title ?? setupTitle),
                  NSLocalizedString("This is how your windows come back whenever these screens are connected.", comment: "Notice"))
    }

    /// The saved scene for the displays connected right now, if any.
    var sceneForCurrentDisplays: Scene? {
        SceneStore.load(from: Self.scenesURL).scene(for: Display.current().map(\.id))
    }

    /// "Desk", "LG UltraFine + laptop", "Laptop only"…
    var setupTitle: String {
        sceneForCurrentDisplays?.title ?? Scene.automaticName(Display.current().map { ($0.name, $0.isBuiltIn) })
    }

    /// Settings: forgets how windows were arranged on one set of screens.
    func forgetSetup(_ key: String) {
        remembered[key] = nil
        pinned[key] = nil
        var store = SceneStore.load(from: Self.scenesURL)
        store.scenes[key] = nil
        try? store.write(to: Self.scenesURL)
    }

    private var undoHint: String {
        guard undoSnapshot != nil, let shortcut = config.shortcuts(for: .undoRestore).first else { return "" }
        return " " + String(format: NSLocalizedString("Press %@ to undo.", comment: "Docking notice"), "\(shortcut)")
    }

    private func restoreScene() {
        guard let back = rememberedForCurrentDisplays else {
            onMessage?("Nothing saved for these screens yet")
            return
        }
        refresh(bringingBack: back)
        onNotice?(setupTitle, NSLocalizedString("Your windows are back where you left them.", comment: "Docking notice") + undoHint)
    }

    /// "Undo" means the restore that just happened, not this morning's.
    private func forgetUndoLater() {
        let snapshot = undoSnapshot
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            if let self, self.undoSnapshot == snapshot { self.undoSnapshot = nil }
        }
    }
}

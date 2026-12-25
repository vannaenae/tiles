import AppKit
import Carbon
import SwiftUI
import ServiceManagement
import TilesCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let configStore = ConfigStore()
    private lazy var manager = TilingManager(configStore: configStore)
    private let hotKeys = HotKeyCenter()
    private var statusItem: NSStatusItem!
    private var lastConfig: Config = .default
    private var hotkeyErrors: [String] = []
    private var permissionTimer: Timer?
    private var messageWork: DispatchWorkItem?
    /// Permission and lifecycle, one value. Transitions live in TilesCore (AppPhase.next).
    private var phase = AppPhase.launching
    /// True while the shortcut recorder is listening, so a config reload can't re-arm global shortcuts under it.
    private var hotkeysPaused = false
    private var statusWork: DispatchWorkItem?
    private var lastStatus = ""
    private var shownSymbol: String?
    /// tiles:// links that arrived while Tiles was still starting.
    private var pendingURLs: [URL] = []
    private let notice = Notice()
    private let outline = FocusOutline()
    private let badges = StackBadges()
    private let tabBars = TabBars()
    private let cheatSheet = CheatSheet()
    private let finder = WindowFinder()
    private let tour = Tour()
    private let snapPreview = FocusOutline(filled: true)
    let updater = Updater()
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?

    static let repoURL = URL(string: "https://github.com/vannaenae/tiles")!
    static let howItWorksURL = URL(string: "https://the-tiles.vercel.app/how-it-works.html")!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = mainMenu()
        Shortcut.keyLabel = KeyCodes.label(for:)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        lastConfig = configStore.config
        applyAppearance()
        applyIconPlacement()
        configStore.onChange = { [weak self] config in self?.configChanged(config) }
        manager.onStateChange = { [weak self] in self?.updateIcon(); self?.scheduleStatusWrite() }
        manager.onMessage = { [weak self] text in self?.flash(text) }
        manager.onNotice = { [weak self] title, text in self?.notice.show(title, text) }
        manager.onStacks = { [weak self] stacks in
            guard let self else { return }
            let hex = self.configStore.config.theme.hex
            self.tabBars.show(stacks.filter { $0.tabs != nil }, hex: hex)
            self.badges.show(stacks.filter { $0.tabs == nil }.map { (frame: $0.frame, ids: $0.ids) }, hex: hex)
        }
        tabBars.onSelect = { [weak self] id in self?.manager.selectTab(id) }
        badges.onClick = { [weak self] ids in self?.manager.cycleStack(ids) }
        manager.onShowShortcuts = { [weak self] in
            guard let self else { return }
            self.cheatSheet.toggle(config: self.configStore.config)
        }
        manager.onFindWindow = { [weak self] in
            guard let self else { return }
            self.finder.toggle(items: self.manager.windowList())
        }
        finder.onChoose = { [weak self] id in self?.manager.jump(to: id) }
        manager.onShowTour = { [weak self] in self?.showTour() }
        manager.onSnapPreview = { [weak self] frame in
            guard let self else { return }
            self.snapPreview.show(around: frame, hex: self.configStore.config.theme.hex)
        }
        updater.onChange = { [weak self] in
            guard let self else { return }
            self.settingsModel?.objectWillChange.send()
            self.scheduleStatusWrite()
            // Something you asked for. The daily check stays quiet.
            switch self.updater.phase {
            case .downloading, .installing: self.flash(self.updater.status)
            // A whole sentence: too wide for the menu bar.
            case .failed: self.notice.show(NSLocalizedString("Tiles couldn't update", comment: "Notice"), self.updater.status)
            default: break
            }
        }
        updater.setAutomatic(configStore.config.checkForUpdates)
        manager.onFocusFrame = { [weak self] frame in
            guard let self else { return }
            self.outline.show(around: frame, hex: self.configStore.config.outlineColor)
        }
        NotificationCenter.default.addObserver(forName: .tilesShortcutRecording, object: nil, queue: .main) { [weak self] note in
            self?.hotkeysPaused = note.object as? Bool == true
            self?.registerHotKeys()
        }
        // Another keyboard language: the letters may be on other keys now.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in
            if KeyCodes.followKeyboard() { self?.registerHotKeys() }
        }

        configStore.onSetAside = { [weak self] copy in
            self?.notice.show(NSLocalizedString("Your settings file had a mistake in it", comment: "Notice"),
                              String(format: NSLocalizedString("Tiles started a new one and kept yours next to it, as %@.", comment: "Notice"), copy))
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.manager.sessionIsEnding() }

        if configStore.lastError != nil { flash("Config error") }
        checkPermission()
        if !AccessibilityPermission.isTrusted {
            // No blocking alert: it hid behind other windows and froze every Tiles window.
            AccessibilityPermission.request()
            openSettings()
        }
        let urls = pendingURLs
        pendingURLs = []
        application(NSApp, open: urls)
    }

    /// One watcher owns the permission state: it starts tiling the moment access is granted and keeps
    /// the menu bar icon and dashboard banner in step, both ways. Quick while waiting for you to flip
    /// the switch; relaxed once it's on.
    private func watchPermission() {
        let waiting = phase != .running
        permissionTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: waiting ? 1 : 5, repeats: true) { [weak self] _ in self?.checkPermission() }
        timer.tolerance = waiting ? 0.3 : 2
        permissionTimer = timer
    }

    private func checkPermission() {
        let (next, effect) = phase.next(trusted: AccessibilityPermission.isTrusted)
        guard next != phase || effect != .none else { return }
        phase = next
        watchPermission()
        registerHotKeys()
        switch effect {
        case .none: break
        case .start: startTiling()
        case .resume: manager.resume()
        case .pause: manager.pause()
        }
        updateIcon()
        scheduleStatusWrite()
    }

    func applicationWillTerminate(_ notification: Notification) {
        try? FileManager.default.removeItem(at: Self.statusURL)
        settingsModel?.close() // a setting changed a moment ago
        guard phase.hasStarted else { return }
        manager.flushAutosave()
        // Windows on hidden workspaces always come back, whatever the setting.
        if configStore.config.restoreWindowsOnQuit { manager.restoreOriginalFrames() } else { manager.unparkAll() }
    }

    /// `tiles://<command>` — lets Raycast, Alfred, Shortcuts or a shell script drive Tiles.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard statusItem != nil else {
            pendingURLs += urls
            return
        }
        for url in urls where url.scheme == "tiles" {
            let name = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let command = Command(name: name) {
                manager.perform(command)
            } else {
                flash(String(format: NSLocalizedString("Unknown command: %@", comment: "Message"), String(name.prefix(40))))
            }
        }
    }

    // MARK: - Permission

    private func startTiling() {
        manager.start()
        updateIcon()
        // First run (and once for people updating): a short tour of how Tiles works.
        if !UserDefaults.standard.bool(forKey: "didShowTour") {
            UserDefaults.standard.set(true, forKey: "didShowTour")
            showTour()
        }
    }

    // MARK: - Config & hotkeys

    private func configChanged(_ config: Config) {
        let old = lastConfig
        lastConfig = config
        applyAppearance()
        applyIconPlacement()
        if old.hotkeys != config.hotkeys || old.enabled != config.enabled { registerHotKeys() }
        if old.checkForUpdates != config.checkForUpdates { updater.setAutomatic(config.checkForUpdates) }
        if phase.hasStarted { manager.configDidChange(from: old, to: config) }
        // Keep an open Settings window current, so it never writes back a stale copy.
        if let model = settingsModel, model.config != config { model.config = config }
        if let error = configStore.lastError {
            flash("Config error")
            NSLog("Tiles config error: \(error)")
        }
        updateIcon()
        scheduleStatusWrite()
    }

    // MARK: - Status file (`tiles status`)

    static let statusURL: URL = TilingManager.scenesURL.deletingLastPathComponent().appendingPathComponent("status.json")

    /// Coalesces bursts of changes into one small write, and skips writes that change nothing.
    private func scheduleStatusWrite() {
        guard statusWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.statusWork = nil
            let snapshot = StatusSnapshot(
                version: self.updater.current,
                pid: ProcessInfo.processInfo.processIdentifier,
                phase: self.phase,
                tilingEnabled: self.manager.isEnabled,
                mode: self.configStore.config.mode,
                update: self.updater.phase,
                configError: self.configStore.lastError,
                displays: self.manager.status().map {
                    .init(name: $0.name, layout: $0.layout, workspace: $0.workspace, workspaces: $0.workspaces, windows: $0.windows)
                })
            // Every trackpad touch moves the pinch counters; only write when one means something new.
            let pinch = self.manager.pinchDiagnostics
            let key = "\(snapshot) \(pinch.gestureEvents > 0) \(pinch.magnifyEvents > 0) \(pinch.withOption) \(pinch.zooms)"
            guard key != self.lastStatus else { return }
            var withPinch = snapshot
            withPinch.pinch = pinch.summary
            guard let data = try? withPinch.encoded() else { return }
            self.lastStatus = key
            try? FileManager.default.createDirectory(at: Self.statusURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: Self.statusURL, options: .atomic)
        }
        statusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func applyAppearance() {
        switch configStore.config.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func registerHotKeys() {
        hotKeys.unregisterAll()
        guard !hotkeysPaused else { return }
        let (bindings, errors) = configStore.config.resolvedHotkeys()
        hotkeyErrors = errors
        // Switched off, or not allowed to do anything yet: other apps get their keys back.
        let idle = phase != .running || !configStore.config.enabled
        let always: [Command] = [.toggleTiling, .showShortcuts, .showTour]
        for binding in bindings where !idle || always.contains(binding.command) {
            let command = binding.command
            if !hotKeys.register(binding.shortcut, action: { [weak self] in self?.manager.perform(command) }) {
                hotkeyErrors.append(String(format: NSLocalizedString("%@ is already taken", comment: "Shortcut problem"), "\(binding.shortcut)"))
            }
        }
        for shortcut in HotKeyCenter.usedByMacOS(bindings.map(\.shortcut)) {
            hotkeyErrors.append(String(format: NSLocalizedString("%@ is used by macOS. Pick another one in Tiles → Shortcuts.", comment: "Shortcut problem"), "\(shortcut)"))
        }
        settingsModel?.shortcutProblems = hotkeyErrors
    }

    // MARK: - Status item

    private func updateIcon() {
        let symbol: String
        if phase != .running {
            symbol = "exclamationmark.triangle"
        } else if manager.isEnabled {
            symbol = "rectangle.split.2x2"
        } else {
            symbol = "rectangle.dashed"
        }
        guard symbol != shownSymbol else { return }
        shownSymbol = symbol
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Tiles")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    private func flash(_ text: String) {
        let text = NSLocalizedString(text, comment: "Message")
        // No menu bar icon to show it next to.
        guard configStore.config.iconPlacement != .dock else {
            notice.show(text)
            return
        }
        messageWork?.cancel()
        statusItem.button?.title = " " + text
        let work = DispatchWorkItem { [weak self] in self?.statusItem.button?.title = "" }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (text.count > 24 ? 5 : 1.6), execute: work)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let config = configStore.config

        if phase != .running {
            menu.addItem(item("Grant Accessibility Access…", #selector(grantAccess)))
            menu.addItem(item("Already Allowed? Reset Permission…", #selector(resetAccess)))
            menu.addItem(.separator())
        }

        if let error = configStore.lastError {
            let line = configStore.isBroken
                ? NSLocalizedString("⚠︎ Your config file has a mistake: %@", comment: "Menu item")
                : NSLocalizedString("⚠︎ Couldn't save your settings: %@", comment: "Menu item")
            menu.addItem(item(String(format: line, error), #selector(editConfig)))
            menu.addItem(.separator())
        }

        switch updater.phase {
        case .downloading, .installing: menu.addItem(note(updater.status))
        case .failed: menu.addItem(note("⚠︎ " + updater.status))
        default: break
        }
        if let version = updater.available {
            menu.addItem(item(String(format: NSLocalizedString("Install Tiles %@ and Reopen", comment: "Menu item"), version), #selector(installUpdate)))
            menu.addItem(.separator())
        }

        if phase == .running {
            let toggle = item(!manager.isEnabled ? "Tiling Off" : config.mode == .snap ? "Snap Mode On" : "Tiling On", #selector(toggleTiling))
            toggle.state = manager.isEnabled ? .on : .off
            menu.addItem(toggle)
        } else {
            menu.addItem(note(NSLocalizedString("Waiting for Accessibility access", comment: "Menu item")))
        }
        menu.addItem(.separator())

        let displays = manager.displays.isEmpty ? Display.current() : manager.displays
        for display in displays {
            let suffix = displays.count > 1 ? " — \(display.name)" : ""
            let title = NSLocalizedString("Layout", comment: "Menu") + suffix
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let current = manager.layout(for: display.id)
            for kind in LayoutKind.allCases {
                let entry = item(kind.displayName, #selector(pickLayout(_:)))
                entry.representedObject = [display.id, kind.rawValue]
                entry.state = kind == current ? .on : .off
                entry.toolTip = NSLocalizedString(kind.summary, comment: "Layout description")
                sub.addItem(entry)
            }
            parent.submenu = sub
            menu.addItem(parent)

            // Desktops 1–5 always, plus any higher one with windows in it.
            let active = manager.activeWorkspace(on: display.id)
            let used = manager.occupiedWorkspaces(on: display.id)
            let spaces = NSMenuItem(title: NSLocalizedString("Desktop", comment: "Menu") + suffix + " (\(active))",
                                    action: nil, keyEquivalent: "")
            let spaceMenu = NSMenu()
            for n in Workspaces.numbers where n <= 5 || used.contains(n) {
                let name = NSLocalizedString(config.workspaceName(n), comment: "Desktop")
                let title = name == "Desktop \(n)" ? name : "\(n) · \(name)"
                let entry = item(title + (used.contains(n) && n != active ? "  •" : ""), #selector(pickWorkspace(_:)))
                entry.representedObject = [display.id, String(n)]
                entry.state = n == active ? .on : .off
                spaceMenu.addItem(entry)
            }
            spaces.submenu = spaceMenu
            menu.addItem(spaces)
        }

        let gaps = NSMenuItem(title: NSLocalizedString("Gaps", comment: "Menu"), action: nil, keyEquivalent: "")
        let gapMenu = NSMenu()
        for (name, size) in [("None", 0.0), ("Small", 4.0), ("Medium", 8.0), ("Large", 16.0), ("Extra Large", 24.0)] {
            let entry = item(name, #selector(pickGap(_:)))
            entry.representedObject = size
            entry.state = config.layout.innerGap == size ? .on : .off
            gapMenu.addItem(entry)
        }
        gaps.submenu = gapMenu
        menu.addItem(gaps)

        menu.addItem(.separator())
        menu.addItem(item("Retile Now", #selector(retile)))
        menu.addItem(item("Float / Tile Focused Window", #selector(toggleFloat)))

        menu.addItem(.separator())
        // The view that belongs to the screens connected now, by name.
        menu.addItem(note(manager.setupTitle))
        menu.addItem(item("Save This Setup…", #selector(saveScene)))
        let restore = item("Put Windows Back as Saved", #selector(restoreScene))
        if manager.sceneForCurrentDisplays == nil { restore.action = nil } // greyed out
        menu.addItem(restore)
        if manager.undoSnapshot != nil { menu.addItem(item("Undo Putting Windows Back", #selector(undoRestore))) }

        menu.addItem(.separator())
        let options = NSMenuItem(title: NSLocalizedString("Options", comment: "Menu"), action: nil, keyEquivalent: "")
        let optionsMenu = NSMenu()
        optionsMenu.addItem(check("Drag Window onto Another to Swap", config.dragToSwap, #selector(toggleDragToSwap)))
        optionsMenu.addItem(check("Resize with Mouse Adjusts Layout", config.resizeToAdjustRatio, #selector(toggleResizeRatio)))
        optionsMenu.addItem(check("Bring Windows Back When Screens Change", config.autoRestoreScenes, #selector(toggleAutoScenes)))
        optionsMenu.addItem(check("Mouse Follows Keyboard Focus", config.mouseFollowsFocus, #selector(toggleMouseFollows)))
        optionsMenu.addItem(check("Animate Windows", config.animateWindows, #selector(toggleAnimate)))
        optionsMenu.addItem(check("Tabs on Windows Sharing a Tile", config.stackTabs, #selector(toggleStackTabs)))
        optionsMenu.addItem(check("⌥-Pinch to Zoom", config.pinchToZoom, #selector(togglePinchToZoom)))
        optionsMenu.addItem(check("Snap Mode (No Automatic Tiling)", config.mode == .snap, #selector(toggleSnapMode)))
        let placement = NSMenuItem(title: NSLocalizedString("New Windows Open", comment: "Menu"), action: nil, keyEquivalent: "")
        let placementMenu = NSMenu()
        let placements: [(String, NewWindowPlacement)] = [("At the End", .end), ("As the Main Window", .master), ("Next to Focused", .afterFocused)]
        for (name, value) in placements {
            let entry = item(name, #selector(pickPlacement(_:)))
            entry.representedObject = value.rawValue
            entry.state = config.newWindowPlacement == value ? .on : .off
            placementMenu.addItem(entry)
        }
        placement.submenu = placementMenu
        optionsMenu.addItem(placement)
        optionsMenu.addItem(.separator())
        let login = check("Launch at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin))
        if SMAppService.mainApp.status == .requiresApproval { login.state = .mixed }
        optionsMenu.addItem(login)
        options.submenu = optionsMenu
        menu.addItem(options)

        if manager.isEnabled { menu.addItem(item("Find Window…", #selector(findWindow))) }
        menu.addItem(item("Show Shortcuts", #selector(showShortcuts)))
        menu.addItem(item("Welcome Tour…", #selector(showTour)))
        menu.addItem(item("How Tiles Works…", #selector(openHowItWorks)))
        menu.addItem(shortcutsMenu())
        menu.addItem(item("Open Tiles…", #selector(openSettings), key: ","))
        for error in hotkeyErrors.prefix(3) { menu.addItem(note("⚠︎ \(error)")) }

        menu.addItem(.separator())
        menu.addItem(item("About Tiles", #selector(openAbout)))
        menu.addItem(item("Restart Tiles", #selector(restart)))
        menu.addItem(item("Quit Tiles", #selector(quit), key: "q"))
    }

    private func shortcutsMenu() -> NSMenuItem {
        let parent = NSMenuItem(title: NSLocalizedString("Keyboard Shortcuts", comment: "Menu"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let byCommand = Dictionary(grouping: configStore.config.resolvedHotkeys().bindings, by: { $0.command.name })
        for (title, commands) in Command.groups {
            let entries = commands.flatMap { byCommand[$0.name] ?? [] }
            guard !entries.isEmpty else { continue }
            if sub.numberOfItems > 0 { sub.addItem(.separator()) }
            sub.addItem(note(NSLocalizedString(title, comment: "Shortcut group")))
            for binding in entries {
                sub.addItem(note("\(binding.shortcut)\t" + NSLocalizedString(binding.command.title, comment: "Command")))
            }
        }
        parent.submenu = sub
        return parent
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: NSLocalizedString(title, comment: "Menu item"), action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// A line to read, not to click.
    private func note(_ title: String) -> NSMenuItem { NSMenuItem(title: title, action: nil, keyEquivalent: "") }

    /// Shown while a Tiles window is in front. Without it ⌘V, ⌘W and ⌘Q do nothing.
    private func mainMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: NSLocalizedString(title, comment: "Menu bar"))
            items.forEach(menu.addItem)
            let parent = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            parent.submenu = menu
            return parent
        }
        /// Goes to whatever has the keyboard, such as a text field.
        func standard(_ title: String, _ action: String, _ key: String) -> NSMenuItem {
            NSMenuItem(title: NSLocalizedString(title, comment: "Menu item"), action: Selector((action)), keyEquivalent: key)
        }
        let main = NSMenu()
        main.addItem(submenu("Tiles", [
            item("About Tiles", #selector(openAbout)), item("Settings…", #selector(openSettings), key: ","), .separator(),
            standard("Hide Tiles", "hide:", "h"), item("Quit Tiles", #selector(quit), key: "q"),
        ]))
        main.addItem(submenu("Edit", [
            standard("Undo", "undo:", "z"), standard("Redo", "redo:", "Z"), .separator(),
            standard("Cut", "cut:", "x"), standard("Copy", "copy:", "c"), standard("Paste", "paste:", "v"),
            standard("Select All", "selectAll:", "a"),
        ]))
        main.addItem(submenu("Window", [standard("Minimize", "performMiniaturize:", "m"), standard("Close", "performClose:", "w")]))
        return main
    }

    private func check(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let entry = item(title, action)
        entry.state = on ? .on : .off
        return entry
    }

    // MARK: - Actions

    @objc private func showShortcuts() { cheatSheet.toggle(config: configStore.config) }
    @objc private func findWindow() { manager.perform(.findWindow) }
    @objc private func toggleSnapMode() { configStore.update { $0.mode = $0.mode == .snap ? .automatic : .snap } }
    @objc private func showTour() {
        tour.show(config: configStore.config) { [weak self] command in self?.manager.perform(command) }
    }
    @objc private func grantAccess() { AccessibilityPermission.request() }
    @objc private func resetAccess() { AccessibilityPermission.reset() }
    @objc private func restart() { AccessibilityPermission.relaunch() }
    @objc private func installUpdate() { updater.install() }
    @objc private func toggleTiling() { manager.perform(.toggleTiling); updateIcon() }
    @objc private func retile() { manager.perform(.retile) }
    @objc private func toggleFloat() { manager.perform(.toggleFloat) }
    /// Asks for a name, prefilled with the current one, then saves.
    @objc private func saveScene() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = manager.sceneForCurrentDisplays?.name ?? ""
        field.placeholderString = NSLocalizedString("e.g. Desk, Laptop, Studio", comment: "Scene name placeholder")
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Save this setup", comment: "Alert title")
        alert.informativeText = NSLocalizedString("Your windows come back exactly like this whenever these screens are connected. Give it a name to tell your setups apart.", comment: "Alert text")
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Save", comment: "Button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Button"))
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manager.saveScene(named: field.stringValue)
        settingsModel?.reloadScenes()
    }
    @objc private func restoreScene() { manager.perform(.restoreScene) }
    @objc private func undoRestore() { manager.perform(.undoRestore) }

    @objc private func pickLayout(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String], info.count == 2,
              let kind = LayoutKind(rawValue: info[1]) else { return }
        manager.setLayout(kind, for: info[0])
    }

    @objc private func pickWorkspace(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String], info.count == 2, let n = Int(info[1]) else { return }
        manager.showWorkspace(n, on: info[0])
    }

    @objc private func toggleAnimate() { configStore.update { $0.animateWindows.toggle() } }

    @objc private func pickGap(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? Double else { return }
        manager.setGaps(size)
    }

    @objc private func pickPlacement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = NewWindowPlacement(rawValue: raw) else { return }
        configStore.update { $0.newWindowPlacement = value }
    }

    @objc private func toggleDragToSwap() { configStore.update { $0.dragToSwap.toggle() } }
    @objc private func toggleResizeRatio() { configStore.update { $0.resizeToAdjustRatio.toggle() } }
    @objc private func toggleAutoScenes() { configStore.update { $0.autoRestoreScenes.toggle() } }
    @objc private func toggleMouseFollows() { configStore.update { $0.mouseFollowsFocus.toggle() } }
    @objc private func toggleStackTabs() { configStore.update { $0.stackTabs.toggle() } }
    @objc private func togglePinchToZoom() { configStore.update { $0.pinchToZoom.toggle() } }

    @objc private func toggleLogin() {
        if !Self.setLaunchAtLogin(SMAppService.mainApp.status != .enabled) { flash("Couldn't change login item") }
    }

    /// macOS can want you to allow it first; then this opens the page where you do. False if it failed.
    @discardableResult
    static func setLaunchAtLogin(_ on: Bool) -> Bool {
        let login = SMAppService.mainApp
        do {
            try on ? login.register() : login.unregister()
        } catch {
            NSLog("Tiles login item error: \(error)")
        }
        if on, login.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return true
        }
        return (login.status == .enabled) == on
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(store: configStore, manager: manager, updater: updater)
            model.shortcutProblems = hotkeyErrors
            settingsModel = model
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "Tiles"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 900, height: 640))
            window.center()
            window.setFrameAutosaveName("TilesSettings")
            settingsWindow = window
        }
        // A real app while Settings is open: Dock icon and ⌘-Tab.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        manager.scheduleRefresh(after: 0.3) // tab strips under this window hide
    }

    func windowDidMove(_ notification: Notification) { manager.scheduleRefresh(after: 0.3) }

    func windowWillClose(_ notification: Notification) {
        guard let window = settingsWindow, (notification.object as? NSWindow) === window else { return }
        settingsModel?.close()
        settingsModel = nil
        settingsWindow = nil // everything in it goes too; opening Settings builds it fresh
        if hotkeysPaused {
            hotkeysPaused = false
            registerHotKeys()
        }
        // After macOS is done closing it.
        DispatchQueue.main.async {
            window.contentViewController = nil
            self.applyIconPlacement()
            self.manager.scheduleRefresh() // and the tab strips under it come back
        }
    }

    func windowDidMiniaturize(_ notification: Notification) { manager.scheduleRefresh() }

    /// Menu bar icon and/or Dock icon. The Dock icon also shows while the window is open.
    private func applyIconPlacement() {
        let placement = configStore.config.iconPlacement
        statusItem.isVisible = placement != .dock
        NSApp.setActivationPolicy(placement != .menuBar || settingsWindow != nil ? .regular : .accessory)
    }

    /// Right-clicking the Dock icon shows the same menu as the menu bar icon.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu
    }

    /// Opening Tiles again from Finder, Spotlight or the Dock shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @objc private func openAbout() {
        openSettings()
        settingsModel?.section = .about
    }
    /// Only offered when the file has a mistake in it.
    @objc private func editConfig() {
        if !NSWorkspace.shared.open(ConfigStore.fileURL) { NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.fileURL]) }
    }
    @objc private func openHowItWorks() { NSWorkspace.shared.open(Self.howItWorksURL) }
    @objc private func quit() { NSApp.terminate(nil) }
}

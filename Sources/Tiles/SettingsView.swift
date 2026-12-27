import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement
import TilesCore

// MARK: - Model

/// Edits a copy of the config and writes it back shortly after each change.
final class SettingsModel: ObservableObject {
    @Published var config: Config { didSet { scheduleSave() } }
    @Published var section: SettingsSection? = .dashboard { didSet { DispatchQueue.main.async { [weak self] in self?.look() } } }
    @Published var preset = Preset.laptop
    @Published var windowCount = 4
    /// Size for the "Custom" preview, in points.
    @Published var customWidth: Double = 2560
    @Published var customHeight: Double = 1440

    var previewArea: Rect {
        preset == .custom
            ? Rect(x: 0, y: 0, width: max(400, customWidth), height: max(300, customHeight))
            : preset.area
    }

    /// Fills the custom size from this Mac's main display.
    func useMainScreenSize() {
        guard let screen = NSScreen.main else { return }
        customWidth = Double(screen.visibleFrame.width).rounded()
        customHeight = Double(screen.visibleFrame.height).rounded()
    }
    @Published var scenes: [SavedScene] = []
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    /// Shortcuts that can't work, and why.
    @Published var shortcutProblems: [String] = []
    @Published var conflicts: [Conflict] = []
    /// The set of screens connected now, and what it's called.
    @Published var currentSetup = ""
    @Published var currentTitle = ""
    @Published var trusted = AccessibilityPermission.isTrusted
    @Published var live: [TilingManager.DisplayStatus] = []
    /// How the last save went. Nil until something changes.
    @Published var saved: Bool?
    @Published var profiles: [String] = []

    let updater: Updater
    private let manager: TilingManager
    private let store: ConfigStore
    private var saveWork: DispatchWorkItem?
    private var liveTimer: Timer?
    private var scenesModified: Date?

    init(store: ConfigStore, manager: TilingManager, updater: Updater) {
        self.store = store
        self.manager = manager
        self.updater = updater
        self.config = store.config
        reloadScenes()
        reloadProfiles()
        look()
        // The page you're on follows along as windows, screens and setups change.
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.look() }
        liveTimer?.tolerance = 0.3
    }

    private func look() {
        let trusted = AccessibilityPermission.isTrusted
        if trusted != self.trusted { self.trusted = trusted }
        switch section ?? .dashboard {
        case .dashboard:
            let live = manager.status(), conflicts = Conflict.current()
            if live != self.live { self.live = live }
            if conflicts != self.conflicts { self.conflicts = conflicts }
        case .scenes:
            let current = SceneStore.fingerprint(displayIDs: Display.current().map(\.id))
            if current != currentSetup || modified(TilingManager.scenesURL) != scenesModified { reloadScenes() }
        default: break
        }
    }

    /// The window is closing: save what's still waiting and stop looking.
    func close() {
        if let work = saveWork {
            work.perform()
            work.cancel()
        }
        saveWork = nil
        liveTimer?.invalidate()
    }

    func perform(_ command: Command) { manager.perform(command) }
    func setLayout(_ kind: LayoutKind, _ display: String) { manager.setLayout(kind, for: display) }
    func showWorkspace(_ number: Int, _ display: String) { manager.showWorkspace(number, on: display) }

    private func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    deinit { liveTimer?.invalidate() }

    // MARK: Profiles: named copies of the whole config in ~/.config/tiles/profiles

    static let profilesDirectory = ConfigStore.directory.appendingPathComponent("profiles", isDirectory: true)

    private static func profileURL(_ name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        return profilesDirectory.appendingPathComponent(safe).appendingPathExtension("json")
    }

    func reloadProfiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.profilesDirectory, includingPropertiesForKeys: nil)) ?? []
        profiles = files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    func saveProfile(_ name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        trying {
            try FileManager.default.createDirectory(at: Self.profilesDirectory, withIntermediateDirectories: true)
            try config.encoded().write(to: Self.profileURL(name), options: .atomic)
        }
        reloadProfiles()
    }

    func applyProfile(_ name: String) {
        trying { replaceSettings(with: try Config.decode(Data(contentsOf: Self.profileURL(name)))) }
    }

    /// The settings being replaced are kept as a profile, so this can always be undone.
    private func replaceSettings(with new: Config) {
        saveProfile(NSLocalizedString("Before last change", comment: "Profile name"))
        save(new)
    }

    /// Saves right away, even if nothing looks different: with a mistake in the settings file Tiles already
    /// runs on its last good settings, and only saving replaces the file.
    func save(_ new: Config) {
        config = new
        store.update { $0 = new }
        saved = store.lastError == nil
    }

    private func trying(_ work: () throws -> Void) {
        do { try work() } catch { tell(NSLocalizedString("That didn't work", comment: "Alert"), error.localizedDescription) }
    }

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    func deleteProfile(_ name: String) {
        try? FileManager.default.removeItem(at: Self.profileURL(name))
        reloadProfiles()
    }

    func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Tiles Settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        trying { try config.encoded().write(to: url, options: .atomic) }
    }

    func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        trying {
            let data = try Data(contentsOf: url)
            guard Config.looksLikeSettings(data) else {
                tell(NSLocalizedString("This isn't a Tiles settings file", comment: "Alert"),
                     NSLocalizedString("Nothing was changed. Choose a file you saved with Export Settings.", comment: "Alert"))
                return
            }
            replaceSettings(with: try Config.decode(data))
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.config != self.store.config else { return }
            let config = self.config
            self.store.update { $0 = config }
            self.saved = self.store.lastError == nil
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    var accent: Color { Color(nsColor: NSColor(hex: config.theme.hex) ?? .controlAccentColor) }

    /// Switching theme recolours the focus outline too, unless it's off or a colour you picked yourself.
    func setTheme(_ theme: Theme) {
        let follows = config.outlineColor.caseInsensitiveCompare(config.theme.hex) == .orderedSame
        config.theme = theme
        if follows { config.outlineColor = theme.hex }
    }

    func setLaunchAtLogin(_ on: Bool) {
        AppDelegate.setLaunchAtLogin(on)
        checkLogin()
    }

    func checkLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    }

    struct SavedScene: Identifiable, Equatable {
        let id: String
        var scene: TilesCore.Scene
    }

    func reloadScenes() {
        currentSetup = SceneStore.fingerprint(displayIDs: Display.current().map(\.id))
        currentTitle = manager.setupTitle
        scenes = SceneStore.load(from: TilingManager.scenesURL).scenes
            .map { SavedScene(id: $0.key, scene: $0.value) }
            // The one in use first, then the latest.
            .sorted { ($0.id == currentSetup ? 1 : 0, $0.scene.savedAt) > ($1.id == currentSetup ? 1 : 0, $1.scene.savedAt) }
        scenesModified = modified(TilingManager.scenesURL)
    }

    func renameScene(_ id: String, to name: String) { changeScenes { $0.rename(id, to: name) } }
    func lockScene(_ id: String, _ on: Bool) { changeScenes { $0.lock(id, on) } }

    private func changeScenes(_ change: (inout SceneStore) -> Void) {
        var store = SceneStore.load(from: TilingManager.scenesURL)
        change(&store)
        trying { try store.write(to: TilingManager.scenesURL) }
        reloadScenes()
    }

    func deleteScene(_ id: String) {
        manager.forgetSetup(id)
        reloadScenes()
    }

    func saveScene() {
        manager.saveScene()
        reloadScenes()
    }

    /// Typical usable areas, in points, for the preview.
    enum Preset: String, CaseIterable {
        case laptop = "MacBook 14″", studio = "27″", ultrawide = "34″ ultrawide", superUltrawide = "49″", custom = "Custom"

        var area: Rect {
            switch self {
            case .custom: return Rect(x: 0, y: 0, width: 2560, height: 1440)
            case .laptop: return Rect(x: 0, y: 0, width: 1512, height: 945)
            case .studio: return Rect(x: 0, y: 0, width: 2560, height: 1415)
            case .ultrawide: return Rect(x: 0, y: 0, width: 3440, height: 1415)
            case .superUltrawide: return Rect(x: 0, y: 0, width: 5120, height: 1415)
            }
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case dashboard, scenes, general, layouts, spacing, appearance, mouse, shortcuts, rules, profiles, about
    var id: String { rawValue }

    var title: String { NSLocalizedString(englishTitle, comment: "Sidebar section") }

    private var englishTitle: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .profiles: return "Profiles"
        case .general: return "General"
        case .layouts: return "Layouts"
        case .spacing: return "Gaps & Sizing"
        case .appearance: return "Appearance"
        case .mouse: return "Mouse"
        case .scenes: return "Setups"
        case .shortcuts: return "Shortcuts"
        case .rules: return "App Rules"
        case .about: return "About"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .profiles: return "tray.full"
        case .general: return "gearshape"
        case .layouts: return "rectangle.split.3x1"
        case .spacing: return "square.dashed"
        case .appearance: return "paintpalette"
        case .mouse: return "cursorarrow.motionlines"
        case .scenes: return "display.2"
        case .shortcuts: return "keyboard"
        case .rules: return "macwindow.on.rectangle"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Window

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $model.section) { section in
                Label(section.title, systemImage: section.icon).tag(section)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Group {
                switch model.section ?? .dashboard {
                case .dashboard: DashboardPane(model: model)
                case .profiles: ProfilesPane(model: model)
                case .general: GeneralPane(model: model)
                case .layouts: LayoutsPane(model: model)
                case .spacing: SpacingPane(model: model)
                case .appearance: AppearancePane(model: model)
                case .mouse: MousePane(model: model)
                case .scenes: SetupsPane(model: model)
                case .shortcuts: ShortcutsPane(model: model)
                case .rules: RulesPane(model: model)
                case .about: AboutPane(model: model)
                }
            }
            .formStyle(.grouped)
            .navigationTitle((model.section ?? .general).title)
            .navigationSubtitle(model.saved == nil ? "" : model.saved == true ? "All changes saved" : "Couldn't save your changes")
        }
        .frame(minWidth: 820, minHeight: 580)
        .tint(model.accent)
    }
}

// MARK: - Panes

private struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tiles").font(.title2.bold())
                        Text("Tiling for every display").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Picker("How Tiles works", selection: $model.config.mode) {
                    Text("Automatic").tag(TilingMode.automatic)
                    Text("Snap").tag(TilingMode.snap)
                }
                .pickerStyle(.segmented)
            } footer: {
                Footnote(LocalizedStringKey(model.config.mode == .snap
                     ? "Windows stay where you put them. Drag one to a screen edge or corner to snap it to half, a quarter or the whole screen, or use ⌃⌥ + arrows."
                     : "Every window is fitted into the layout as it opens, and the rest make room."))
            }
            Section {
                Toggle("Tile windows automatically", isOn: $model.config.enabled)
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                if model.loginNeedsApproval {
                    HStack {
                        Text("macOS is holding this back until you allow Tiles in Login Items.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                LabeledContent("Accessibility access") {
                    if model.trusted {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Grant Access…") { AccessibilityPermission.request() }
                    }
                }
            }
            Section {
                Picker("Show Tiles in", selection: $model.config.iconPlacement) {
                    Text("Menu bar").tag(IconPlacement.menuBar)
                    Text("Dock").tag(IconPlacement.dock)
                    Text("Both").tag(IconPlacement.both)
                }
                .pickerStyle(.segmented)
            } footer: {
                Footnote("You can also open Tiles any time from Spotlight or Finder.")
            }
            Section("Windows") {
                Picker("New windows open", selection: $model.config.newWindowPlacement) {
                    Text("At the end").tag(NewWindowPlacement.end)
                    Text("As the main window").tag(NewWindowPlacement.master)
                    Text("Next to the focused window").tag(NewWindowPlacement.afterFocused)
                }
                Toggle("Mouse follows keyboard focus", isOn: $model.config.mouseFollowsFocus)
                Toggle("Put windows back where they were when Tiles quits", isOn: $model.config.restoreWindowsOnQuit)
                Toggle("Focus follows mouse", isOn: $model.config.focusFollowsMouse)
                    .help("Hovering over a tiled window focuses it")
                Toggle("Show tabs on windows sharing a tile", isOn: $model.config.stackTabs)
                    .help("⌥-drag a window onto another to put them in one tile")
                Toggle("Hold ⌥ and pinch to zoom", isOn: $model.config.pinchToZoom)
                    .help("Pinch to see every window, spread your fingers on one to open it, spread again to fill the display")
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $model.config.checkForUpdates)
                HStack {
                    Text("Version \(model.updater.current)")
                    if !model.updater.status.isEmpty {
                        Text("· \(model.updater.status)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let version = model.updater.available {
                        Button("Install Tiles \(version)") { model.updater.install() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check Now") { model.updater.check() }
                            .disabled(!model.updater.phase.canCheck)
                    }
                }
            }
            Section {
                Button("Show the Welcome Tour") { model.perform(.showTour) }
                Button("Restore All Defaults…", role: .destructive) { confirmReset = true }
            } footer: {
                Footnote("Your settings save automatically the moment you change them.")
            }
        }
        .confirmationDialog("Restore all settings to their defaults?", isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) { model.save(.default) }
        }
        .onAppear { model.checkLogin() }
    }
}

private struct LayoutsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                PreviewPanel(model: model)
            }
            Section {
                LayoutGrid(selection: $model.config.defaultLayout, model: model)
            } header: {
                Text("Default layout")
            } footer: {
                Footnote(LocalizedStringKey(model.config.defaultLayout.summary))
            }
            Section {
                Picker("Ultrawide layout", selection: $model.config.ultrawideLayout) {
                    ForEach(LayoutKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            } footer: {
                Footnote("Used automatically on displays at least \(String(format: "%.1f", model.config.layout.ultrawideAspectRatio))× wider than tall.")
            }
            Section {
                ForEach(1...5, id: \.self) { n in
                    HStack(spacing: 12) {
                        Text("\(n)").font(.headline).monospacedDigit().frame(width: 18)
                        TextField("Name", text: Binding(
                            get: { model.config.workspaceNames["\(n)"] ?? "" },
                            set: { model.config.workspaceNames["\(n)"] = $0.isEmpty ? nil : $0 }
                        ), prompt: Text("Desktop \(n)"))
                        .labelsHidden()
                        Picker("Layout", selection: Binding<LayoutKind?>(
                            get: { model.config.workspaceLayouts["\(n)"] },
                            set: { model.config.workspaceLayouts["\(n)"] = $0 }
                        )) {
                            Text("Same as the screen").tag(LayoutKind?.none)
                            Divider()
                            ForEach(LayoutKind.allCases.filter { $0 != .float }, id: \.self) { Text($0.displayName).tag(LayoutKind?.some($0)) }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }
                }
            } header: {
                Text("Desktops")
            } footer: {
                Footnote("Give a desktop a name and its own layout, like \"Music\" in Columns. ⌃⌥ + its number takes you there. Each desktop also remembers the layout you last used on it.")
            }
            Section("Connected displays") {
                ForEach(Display.current(), id: \.id) { display in
                    Picker(display.name, selection: Binding<LayoutKind?>(
                        get: { model.config.displayKey(matching: display.name).flatMap { model.config.displays[$0] } },
                        set: { kind in
                            var displays = model.config.displays
                            // "Automatic" also has to clear a shorter name that matches, like "LG".
                            if kind == nil, let key = model.config.displayKey(matching: display.name) { displays[key] = nil }
                            displays[display.name] = kind
                            model.config.displays = displays
                        }
                    )) {
                        Text("Automatic").tag(LayoutKind?.none)
                        Divider()
                        ForEach(LayoutKind.allCases, id: \.self) { Text($0.displayName).tag(LayoutKind?.some($0)) }
                    }
                }
            }
        }
    }
}

private struct SpacingPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section { PreviewPanel(model: model) }
            Section("Gaps") {
                slider("Between windows", $model.config.layout.innerGap, 0...40, 2) { "\(Int($0)) pt" }
                slider("Screen edges", $model.config.layout.outerGap, 0...40, 2) { "\(Int($0)) pt" }
            }
            Section("Main window") {
                slider("Size", $model.config.layout.masterRatio, 0.2...0.8, 0.05) { "\(Int($0 * 100))%" }
                Stepper("Windows in main area: \(model.config.layout.masterCount)", value: $model.config.layout.masterCount, in: 1...6)
            }
            Section {
                slider("Widest a window can get", $model.config.layout.maxTileWidth, 0...4000, 100) { $0 == 0 ? "Off" : "\(Int($0)) pt" }
                slider("New window width (Scrolling)", $model.config.layout.scrollWidth, 0.2...1, 0.05) { "\(Int($0 * 100))% of the screen" }
                slider("Lone window on ultrawide", $model.config.layout.ultrawideSingleWindowRatio, 0.3...1, 0.05) { "\(Int($0 * 100))% wide" }
                Stepper("Tiles per display: \(model.config.layout.maxTiles == 0 ? "Automatic" : "\(model.config.layout.maxTiles)")",
                        value: $model.config.layout.maxTiles, in: 0...24)
            } header: {
                Text("Big and small screens")
            } footer: {
                Footnote("When a display is full, new windows share the last tile. \(model.config.label(for: .focusNextWindow)) flips through them.")
            }
        }
    }

    private func slider(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double,
                        format: @escaping (Double) -> String) -> some View {
        LabeledContent {
            HStack {
                Slider(value: value, in: range, step: step)
                    .accessibilityLabel(Text(title))
                    .accessibilityValue(format(value.wrappedValue))
                Text(format(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}

private struct AppearancePane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Mode") {
                Picker("Appearance", selection: $model.config.appearance) {
                    Label("System", systemImage: "circle.lefthalf.filled").tag(AppearanceMode.system)
                    Label("Light", systemImage: "sun.max").tag(AppearanceMode.light)
                    Label("Dark", systemImage: "moon").tag(AppearanceMode.dark)
                }
                .pickerStyle(.segmented)
            }
            Section("Theme") {
                HStack(spacing: 14) {
                    ForEach(Theme.allCases, id: \.self) { theme in themeCard(theme) }
                }
                .padding(.vertical, 4)
            }
            Section {
                Toggle("Outline the focused window", isOn: Binding(
                    get: { !model.config.outlineColor.isEmpty },
                    set: { model.config.outlineColor = $0 ? model.config.theme.hex : "" }
                ))
                if !model.config.outlineColor.isEmpty {
                    ColorPicker("Outline colour", selection: outlineColor, supportsOpacity: false)
                }
            } footer: {
                Footnote("A border around the focused tiled window, so you always know where your keystrokes go. It follows the theme unless you pick a colour.")
            }
            Section { PreviewPanel(model: model) }
        }
    }

    private func themeCard(_ theme: Theme) -> some View {
        let color = Color(nsColor: NSColor(hex: theme.hex) ?? .gray)
        let selected = model.config.theme == theme
        return Button { model.setTheme(theme) } label: {
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 44)
                    .overlay(selected ? Image(systemName: "checkmark").font(.headline).foregroundStyle(.white) : nil)
                Text(theme.displayName).font(.callout)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 12).fill(selected ? color.opacity(0.15) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? color : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var outlineColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(hex: model.config.outlineColor) ?? .gray) },
            set: { color in
                guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                model.config.outlineColor = String(format: "#%02X%02X%02X",
                    Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
        )
    }
}

private struct MousePane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Drag a window onto another to swap them", isOn: $model.config.dragToSwap)
                Toggle("Resizing a window moves the split", isOn: $model.config.resizeToAdjustRatio)
                Toggle("Animate windows into place", isOn: $model.config.animateWindows)
            } footer: {
                Footnote("Drag a window to another display to move it there. Hold ⌥ (Option) while dropping to stack it with the window underneath; drag it out again to unstack. Other resizes snap back to the grid.")
            }
            Section {
                Text("Hold ⌃⌥ and scroll, or swipe sideways on the trackpad, to slide the strip.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Scrolling layout")
            }
        }
    }
}

/// The explanation under a group. It starts where the group does; macOS puts these at the right edge.
struct Footnote: View {
    private let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            if !model.shortcutProblems.isEmpty {
                Section {
                    ForEach(model.shortcutProblems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                }
            }
            let shortcuts = Dictionary(grouping: model.config.resolvedHotkeys().bindings, by: { $0.command.name })
            ForEach(Command.groups.indices, id: \.self) { index in
                let group = Command.groups[index]
                Section(LocalizedStringKey(group.title)) {
                    ForEach(group.commands, id: \.name) { command in
                        LabeledContent(LocalizedStringKey(command.title)) {
                            ShortcutRecorder(title: command.title, shortcuts: (shortcuts[command.name] ?? []).map(\.shortcut)) {
                                model.config.bind($0, to: command)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Reset All Shortcuts") { model.config.hotkeys = [:] }
            } footer: {
                Footnote("Click a shortcut, then press the new keys. Esc cancels. Every command also works as a tiles:// link.")
            }
        }
        // Clicking away stops listening: Tiles' own shortcuts are off while it does.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in ShortcutRecorder.stopCurrent?() }
    }
}

private struct RulesPane: View {
    @ObservedObject var model: SettingsModel
    /// The rule whose app is being typed. It stays a text field until you're done: "com.apple.Safari"
    /// may be the start of something longer.
    @FocusState private var typing: Int?

    var body: some View {
        Form {
            Section {
                if model.config.rules.isEmpty {
                    Text("No rules yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(model.config.rules.enumerated()), id: \.offset) { index, rule in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            if typing != index, let app = AppInfo.find(rule.app) {
                                Image(nsImage: app.icon).resizable().frame(width: 20, height: 20)
                                Text(app.name).fontWeight(.medium).help(rule.app ?? "")
                                Spacer()
                            } else {
                                TextField("App or bundle ID", text: text(index, \.app)).focused($typing, equals: index)
                            }
                            TextField("Title contains (optional)", text: text(index, \.titleContains))
                            Button(role: .destructive) {
                                if model.config.rules.indices.contains(index) { model.config.rules.remove(at: index) }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete this rule")
                        }
                        HStack(spacing: 16) {
                            Toggle("Float", isOn: Binding(
                                get: { rule.float ?? false },
                                set: { on in edit(index) { $0.float = on } }
                            ))
                            Picker("Open on", selection: Binding<String>(
                                get: { rule.display ?? "" },
                                set: { name in edit(index) { $0.display = name.isEmpty ? nil : name } }
                            )) {
                                Text("Any display").tag("")
                                ForEach(displayNames(including: rule.display), id: \.self) { Text($0).tag($0) }
                            }
                            .fixedSize()
                            .disabled(rule.float == true)
                            Toggle("Main tile", isOn: Binding(
                                get: { rule.master ?? false },
                                // An explicit false, so a later rule can override an earlier "main tile" one.
                                set: { on in edit(index) { $0.master = on } }
                            ))
                            .disabled(rule.float == true)
                        }
                        .font(.callout)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("App rules")
            } footer: {
                Footnote("Float keeps an app's windows out of the tiles. Otherwise, new windows of that app open on the display you pick, optionally in the main tile. The last matching rule wins.")
            }
            Section {
                HStack {
                    Menu("Float an App") {
                        ForEach(runningApps, id: \.bundleIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                                model.config.rules.append(WindowRule(app: app.bundleIdentifier, float: true))
                            }
                        }
                    }
                    Menu("Place an App") {
                        ForEach(runningApps, id: \.bundleIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                                model.config.rules.append(WindowRule(app: app.bundleIdentifier, display: Display.current().first?.name))
                            }
                        }
                    }
                    Button("Add Empty Rule") { model.config.rules.append(WindowRule(app: "")) }
                }
                .fixedSize()
            }
        }
    }

    /// Connected displays, plus a saved name that isn't connected right now.
    private func displayNames(including saved: String?) -> [String] {
        var names = Display.current().map(\.name)
        if let saved, !saved.isEmpty, !names.contains(saved) { names.append(saved) }
        return names
    }

    private var runningApps: [NSRunningApplication] {
        WorkspaceObserver.managedApps()
            .filter { $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func text(_ index: Int, _ field: WritableKeyPath<WindowRule, String?>) -> Binding<String> {
        Binding(
            get: { model.config.rules.indices.contains(index) ? model.config.rules[index][keyPath: field] ?? "" : "" },
            set: { value in edit(index) { $0[keyPath: field] = value.isEmpty ? nil : value } }
        )
    }

    /// The rule may have been deleted, here or in the config file, while its row was still on screen.
    private func edit(_ index: Int, _ change: (inout WindowRule) -> Void) {
        guard model.config.rules.indices.contains(index) else { return }
        change(&model.config.rules[index])
    }
}

private struct AboutPane: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Tiles").font(.largeTitle.bold())
            Text("Version \(model.updater.current)")
                .foregroundStyle(.secondary)
            // The version you have, whether a newer one exists, and one button to get it.
            VStack(spacing: 8) {
                if !model.updater.status.isEmpty {
                    Text(model.updater.status).font(.callout).foregroundStyle(.secondary)
                }
                if let version = model.updater.available {
                    Button("Install Tiles \(version)") { model.updater.install() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Check for Updates") { model.updater.check() }
                        .disabled(!model.updater.phase.canCheck)
                }
            }
            .controlSize(.large)
            .padding(.vertical, 4)
            Text("A SOULSPCE Collective product")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text("Free and open source under the MIT License.")
            HStack {
                Link("GitHub", destination: AppDelegate.repoURL)
                Text("·").foregroundStyle(.secondary)
                Link("Privacy", destination: AppDelegate.repoURL.appendingPathComponent("blob/main/PRIVACY.md"))
                Text("·").foregroundStyle(.secondary)
                Link("Terms", destination: AppDelegate.repoURL.appendingPathComponent("blob/main/TERMS.md"))
                Text("·").foregroundStyle(.secondary)
                Link("Report an Issue", destination: AppDelegate.repoURL.appendingPathComponent("issues"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Opening About looks for a newer version straight away, unless you've switched that off.
        .onAppear { if model.config.checkForUpdates { model.updater.check() } }
    }
}

private struct DashboardPane: View {
    @ObservedObject var model: SettingsModel

    private var windowCount: Int { model.live.reduce(0) { $0 + $1.tiles.count } }
    private var snaps: Bool { model.config.mode == .snap }
    private var isTiling: Bool { model.trusted && model.config.enabled }

    private var state: (text: String, color: Color) {
        if !model.trusted { return (NSLocalizedString("Waiting for Accessibility access", comment: "Dashboard"), .orange) }
        if !model.config.enabled { return (NSLocalizedString("Tiling is paused", comment: "Dashboard"), .secondary) }
        if snaps { return (NSLocalizedString("Snap mode: windows stay where you put them", comment: "Dashboard"), .green) }
        return (String(format: NSLocalizedString("Windows tiled: %d", comment: "Dashboard"), windowCount), .green)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !model.trusted { permissionBanner }
                ForEach(model.conflicts) { conflict in banner(conflict) }
                ForEach(model.live) { display in displayCard(display) }
                actions
                tips
            }
            .padding(24)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text("Tiles").font(.title.bold())
                HStack(spacing: 6) {
                    Circle().fill(state.color).frame(width: 8, height: 8)
                    Text(state.text).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("Tiling", isOn: $model.config.enabled).toggleStyle(.switch).labelsHidden().controlSize(.large)
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var permissionBanner: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tiles needs Accessibility access to move windows.")
                Text("Already switched on in Settings? Click Reset, then switch Tiles on again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reset") { AccessibilityPermission.reset() }
            Button("Grant Access…") { AccessibilityPermission.request() }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    /// Something else on this Mac that moves windows too.
    private func banner(_ conflict: Conflict) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(conflict.title)
                Text(conflict.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Hide") { conflict.hide(); model.conflicts.removeAll { $0 == conflict } }
            if conflict.isMacOSSetting {
                Button("Open Settings…") { NSWorkspace.shared.open(Conflict.settingsURL) }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func emptyText(_ display: TilingManager.DisplayStatus) -> LocalizedStringKey {
        if !model.trusted { return "Waiting for Accessibility access" }
        if !model.config.enabled { return "Tiling is paused. Turn it on to arrange these windows." }
        if display.layout == .float || snaps { return "Windows stay where you put them. Drag one to a screen edge to snap it." }
        return "No windows on this display."
    }

    private func displayCard(_ display: TilingManager.DisplayStatus) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "display")
                Text(display.name).font(.headline)
                if isTiling, display.windows > 0 {
                    Text(display.windows == 1 ? "1 window" : "\(display.windows) windows").foregroundStyle(.secondary)
                }
                Spacer()
                if display.workspaces.count > 1 {
                    Picker("Desktop", selection: Binding(
                        get: { display.workspace },
                        set: { model.showWorkspace($0, display.id) }
                    )) {
                        ForEach(display.workspaces, id: \.self) { n in
                            Text((model.config.workspaceNames["\(n)"] ?? "").isEmpty ? "\(n)" : model.config.workspaceNames["\(n)"]!).tag(n)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help("Desktops on this display")
                }
                Menu(display.layout.displayName) {
                    ForEach(LayoutKind.allCases, id: \.self) { kind in
                        Button(kind.displayName) { model.setLayout(kind, display.id) }
                    }
                }
                .fixedSize()
                .disabled(!isTiling || snaps)
            }
            if display.tiles.isEmpty {
                Text(emptyText(display))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                let tiles = Self.merged(display.tiles)
                TilesCanvas(area: display.size, frames: tiles.frames, labels: tiles.labels, accent: model.accent)
                    .frame(maxHeight: 220)
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Windows sharing a tile (a stack) are drawn once, as "Safari +2", instead of on top of each other.
    private static func merged(_ tiles: [TilingManager.DisplayStatus.Tile]) -> (frames: [Rect], labels: [String]) {
        var frames: [Rect] = [], names: [String] = [], counts: [Int] = []
        for tile in tiles {
            if let i = frames.firstIndex(of: tile.frame) {
                counts[i] += 1
            } else {
                frames.append(tile.frame)
                names.append(tile.app)
                counts.append(1)
            }
        }
        return (frames, zip(names, counts).map { name, count in count > 1 ? "\(name) +\(count - 1)" : name })
    }

    private var actions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            action("Find Window", "magnifyingglass", .findWindow)
            action("Shortcuts", "keyboard", .showShortcuts)
            action("Tidy Up", "arrow.triangle.2.circlepath", .retile)
            action("Save This Setup", "square.and.arrow.down", .saveScene)
            action("Put Windows Back", "clock.arrow.circlepath", .restoreScene)
            action("Next Layout", "rectangle.split.3x1", .nextLayout)
        }
    }

    private func action(_ title: String, _ icon: String, _ command: Command) -> some View {
        Button { model.perform(command) } label: {
            Label(LocalizedStringKey(title), systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .controlSize(.large)
    }

    private func hint(_ command: Command) -> String {
        "\(model.config.label(for: command))  \(NSLocalizedString(command.title, comment: "Command"))"
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Handy shortcuts").font(.headline)
            Group {
                Text(verbatim: hint(.nextLayout) + "   ·   " + hint(.toggleZoom))
                Text(verbatim: hint(.toggleFloat) + "   ·   " + hint(.findWindow))
                Text(verbatim: hint(.workspace(2)) + "   ·   " + hint(.showShortcuts))
                Text("Drag a window onto another to swap them; hold ⌥ to stack them instead.")
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct ProfilesPane: View {
    @ObservedObject var model: SettingsModel
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("Profile name, e.g. Desk or Travel", text: $name)
                    Button("Save Current Settings") {
                        model.saveProfile(name)
                        name = ""
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Save your settings")
            } footer: {
                Footnote("A profile is a snapshot of every setting: layouts, gaps, colours, shortcuts and rules. Your current settings already save automatically.")
            }
            Section {
                if model.profiles.isEmpty {
                    Text("No profiles yet.").foregroundStyle(.secondary)
                }
                ForEach(model.profiles, id: \.self) { profile in
                    HStack {
                        Image(systemName: "tray.full")
                        Text(profile)
                        Spacer()
                        Button("Apply") { model.applyProfile(profile) }
                        Button(role: .destructive) { model.deleteProfile(profile) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(profile)")
                    }
                }
            } header: {
                Text("Saved profiles")
            } footer: {
                Footnote("Applying a profile or importing settings first saves what you have now as “Before last change”.")
            }
            Section("Move settings between Macs") {
                HStack {
                    Button("Export Settings…") { model.exportSettings() }
                    Button("Import Settings…") { model.importSettings() }
                }
            }
        }
        .onAppear { model.reloadProfiles() }
    }
}

// MARK: - Shared pieces

/// Live preview of the current settings on a chosen display size.
private struct PreviewPanel: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let area = model.previewArea
        let kind = model.config.layoutKind(forDisplayNamed: model.preset.rawValue, aspectRatio: area.width / area.height)
        VStack(spacing: 10) {
            Picker("Display", selection: $model.preset) {
                ForEach(SettingsModel.Preset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.preset == .custom {
                HStack(spacing: 8) {
                    TextField("Width", value: $model.customWidth, format: .number).frame(width: 80)
                    Text("×").foregroundStyle(.secondary)
                    TextField("Height", value: $model.customHeight, format: .number).frame(width: 80)
                    Text("points").foregroundStyle(.secondary)
                    Spacer()
                    Button("Use This Mac's Screen") { model.useMainScreenSize() }
                }
                .textFieldStyle(.roundedBorder)
                .font(.callout)
            }
            LayoutPreview(kind: kind, area: area, count: model.windowCount, parameters: model.config.layout, accent: model.accent)
                .frame(height: 200)
            HStack {
                Text("\(kind.displayName) on this display").foregroundStyle(.secondary).help(LocalizedStringKey(kind.summary))
                Spacer()
                Stepper("\(model.windowCount) windows", value: $model.windowCount, in: 1...12)
            }
            .font(.callout)
        }
        .padding(.vertical, 4)
    }
}

/// Clickable cards, each a small preview of one layout.
private struct LayoutGrid: View {
    @Binding var selection: LayoutKind
    @ObservedObject var model: SettingsModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
            ForEach(LayoutKind.allCases, id: \.self) { kind in
                Button { selection = kind } label: {
                    VStack(spacing: 6) {
                        LayoutPreview(kind: kind, area: Rect(x: 0, y: 0, width: 1600, height: 1000), count: 4,
                                      parameters: LayoutParameters(innerGap: 24, outerGap: 24, maxTiles: 12), accent: model.accent)
                            .frame(height: 64)
                        Text(kind.displayName).font(.caption).lineLimit(1)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(selection == kind ? model.accent.opacity(0.15) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selection == kind ? model.accent : Color.secondary.opacity(0.25),
                                                                       lineWidth: selection == kind ? 2 : 1))
                }
                .buttonStyle(.plain)
                .help(LocalizedStringKey(kind.summary))
                .accessibilityAddTraits(selection == kind ? .isSelected : [])
            }
        }
    }
}

struct LayoutPreview: View {
    let kind: LayoutKind
    let area: Rect
    let count: Int
    let parameters: LayoutParameters
    let accent: Color

    var body: some View {
        TilesCanvas(area: area, frames: LayoutEngine.frames(count: count, in: area, kind: kind, parameters: parameters),
                    labels: [], accent: accent)
    }
}

/// Draws tiles scaled into the available space, optionally labelled with app names.
struct TilesCanvas: View {
    let area: Rect
    let frames: [Rect]
    let labels: [String]
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / area.width, geo.size.height / area.height)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: area.width * scale, height: area.height * scale)
                ForEach(Array(frames.enumerated()), id: \.offset) { index, frame in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(accent.opacity(index == 0 ? 0.85 : 0.35))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.15)))
                        .overlay(alignment: .topLeading) {
                            if index < labels.count, !labels[index].isEmpty {
                                Text(labels[index])
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(index == 0 ? Color.white : Color.primary)
                                    .lineLimit(1)
                                    .padding(6)
                            }
                        }
                        .frame(width: frame.width * scale, height: frame.height * scale)
                        .offset(x: frame.x * scale, y: frame.y * scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped() // Scrolling windows waiting off screen stay inside the card
            .animation(.easeInOut(duration: 0.25), value: frames)
        }
        .aspectRatio(area.width / max(1, area.height), contentMode: .fit)
    }
}

/// Click, press keys, done. Esc cancels.
private struct ShortcutRecorder: View {
    /// Stops whichever one is listening.
    static var stopCurrent: (() -> Void)?

    let title: String
    let shortcuts: [Shortcut]
    let onChange: (Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    /// The last key press can't be a shortcut: say what's missing.
    @State private var hint = false

    private var label: String {
        if recording { return NSLocalizedString(hint ? "Add ⌃, ⌥ or ⌘" : "Press keys…", comment: "Shortcut recorder") }
        if shortcuts.isEmpty { return NSLocalizedString("Record", comment: "Shortcut recorder") }
        return shortcuts.map(\.description).joined(separator: "  ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(label) { recording ? stop() : start() }
                .frame(minWidth: 120)
                .accessibilityLabel("\(NSLocalizedString(title, comment: "Command")), \(label)")
            if !shortcuts.isEmpty {
                Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove shortcut")
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        Self.stopCurrent?()
        Self.stopCurrent = { stop() }
        recording = true
        hint = false
        // Tiles' own global shortcuts would swallow the keys before this window sees them.
        NotificationCenter.default.post(name: .tilesShortcutRecording, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stop()
            } else if let shortcut = Shortcut(event: event) {
                onChange(shortcut)
                stop()
            } else {
                hint = true
            }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        Self.stopCurrent = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.post(name: .tilesShortcutRecording, object: false)
    }
}

extension Notification.Name {
    /// Posted with `true` when the shortcut recorder starts listening and `false` when it stops.
    static let tilesShortcutRecording = Notification.Name("TilesShortcutRecording")
}

extension Shortcut {
    init?(event: NSEvent) {
        guard let key = KeyCodes.name(for: Int(event.keyCode)) else { return nil }
        var mods: Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.shift) { mods.insert(.shift) }
        guard Shortcut.isUsable(mods, key: key) else { return nil }
        self.init(modifiers: mods, key: key)
    }
}
